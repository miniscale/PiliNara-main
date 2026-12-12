import 'dart:async';

import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_discovery.dart';
import 'package:PiliPlus/models_new/live/lottery_monitor.dart';
import 'package:PiliPlus/models_new/live/lottery_lifecycle.dart';
import 'package:PiliPlus/models_new/live/lottery_rooms.dart';
import 'package:PiliPlus/utils/accounts/selection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final origin = DateTime.utc(2026, 12, 11);
  test('independent source periods reuse cached values and force explicitly refreshes', () async {
    var time = origin;
    final anchor = LotteryDiscoverySource<String>(const Duration(seconds: 10));
    final red = LotteryDiscoverySource<String>(const Duration(seconds: 60));
    var anchorCalls = 0;
    var redCalls = 0;
    Future<String> a({bool force = false}) => anchor.read(load: () async => 'a${++anchorCalls}',
        allowed: () => true, now: () => time, force: force);
    Future<String> r() => red.read(load: () async => 'r${++redCalls}',
        allowed: () => true, now: () => time);
    expect(await a(), 'a1');
    expect(await r(), 'r1');
    time = origin.add(const Duration(seconds: 10));
    expect(await a(), 'a2');
    expect(await r(), 'r1');
    time = origin.add(const Duration(seconds: 60));
    expect(await a(), 'a3');
    expect(await r(), 'r2');
    expect(await a(force: true), 'a4');
    expect(anchorCalls, 4);
    expect(redCalls, 2);
  });
  test('failures remain visible without extra reads until exponential bounded retry', () async {
    var time = origin;
    var calls = 0;
    final source = LotteryDiscoverySource<String>(const Duration(seconds: 60));
    Future<String> fail() => source.read(load: () async { calls++; throw StateError('offline'); },
        allowed: () => true, now: () => time);
    for (final offset in [0, 120, 360, 660, 960]) {
      time = origin.add(Duration(seconds: offset));
      expect(source.due(time), true);
      await expectLater(fail(), throwsStateError);
      expect(source.due(time), false);
      await expectLater(fail(), throwsStateError);
    }
    expect(calls, 5);
    time = origin.add(const Duration(seconds: 1260));
    expect(await source.read(load: () async => 'recovered', allowed: () => true, now: () => time), 'recovered');
    expect(source.due(time.add(const Duration(seconds: 59))), false);
    expect(source.due(time.add(const Duration(seconds: 60))), true);
  });
  test('next period starts at completion, clock rollback triggers a fresh read', () async {
    var time = origin;
    final source = LotteryDiscoverySource<String>(const Duration(seconds: 10));
    final result = Completer<String>();
    final pending = source.read(load: () => result.future, allowed: () => true, now: () => time);
    time = origin.add(const Duration(minutes: 1));
    result.complete('slow');
    expect(await pending, 'slow');
    expect(source.due(time), false);
    expect(source.due(time.add(const Duration(seconds: 10))), true);
    time = origin;
    expect(source.due(time), true);
  });
  for (final cancelledBy in ['foreground', 'room', 'account', 'reset']) {
    test('$cancelledBy cancellation rejects late success and failure without caching', () async {
      for (final fail in [false, true]) {
        final source = LotteryDiscoverySource<String>(const Duration(seconds: 10));
        final result = Completer<String>();
        final lifecycle = LotteryPageLifecycle();
        final lifeGeneration = lifecycle.refreshGeneration;
        final room = LotteryRoomRunState();
        final roomGeneration = room.generation;
        final a = Object();
        final accounts = AccountSelection<Object>(1, a);
        final accountRevision = accounts.revisionAt(0);
        bool allowed() => lifecycle.allowsRefresh(lifeGeneration) &&
            room.allows(roomGeneration) && accounts.revisionAt(0) == accountRevision;
        final pending = source.read(load: () => result.future,
            allowed: allowed, now: () => origin);
        final assertion = expectLater(pending, throwsStateError);
        switch (cancelledBy) {
          case 'foreground': lifecycle.setForeground(false); lifecycle.setForeground(true);
          case 'room': room.setEnabled(false); room.setEnabled(true);
          case 'account': accounts[0] = Object(); accounts[0] = a;
          case 'reset': source.reset();
        }
        if (fail) { result.completeError(StateError('late failure')); } else { result.complete('late'); }
        await assertion;
        expect(source.due(origin), true);
        expect(await source.read(load: () async => 'fresh', allowed: () => true, now: () => origin), 'fresh');
      }
    });
  }
  test('throttle accounts for request time and cancellation during wait prevents dispatch', () async {
    var time = origin;
    var allowed = true;
    var sends = 0;
    final waits = <Duration>[];
    final throttle = LotteryDiscoveryThrottle(now: () => time, wait: (delay) async {
      waits.add(delay);
      time = time.add(delay);
    });
    Future<void> load() async { sends++; time = time.add(const Duration(milliseconds: 500)); }
    await throttle.read(load, () => allowed);
    await throttle.read(load, () => allowed);
    expect(waits, [const Duration(milliseconds: 1000)]);
    expect(sends, 2);
    final release = Completer<void>();
    final waiting = Completer<void>();
    final cancelled = LotteryDiscoveryThrottle(now: () => time, wait: (_) { waiting.complete(); return release.future; });
    await cancelled.read(load, () => allowed);
    final pending = cancelled.read(load, () => allowed);
    final assertion = expectLater(pending, throwsStateError);
    await waiting.future;
    allowed = false;
    release.complete();
    await assertion;
    expect(sends, 3);
  });
  test('room loader preserves cached other-source activities and independent errors', () async {
    var time = origin;
    var redCalls = 0;
    var anchorCalls = 0;
    final anchor = LotteryDiscoverySource<List<LiveLottery>>(const Duration(seconds: 10));
    final red = LotteryDiscoverySource<List<LiveLottery>>(const Duration(seconds: 60));
    final item = LiveLottery(id: 1, kind: '人气红包', prize: 'prize', requirement: '',
        endsAt: origin.add(const Duration(minutes: 5)));
    Future<LotteryRoomRefresh?> read() => LotteryRoomRefresh.load(
      roomTitle: () async => 'room', allowed: () => true, now: () => time,
      summary: () => anchor.read(load: () async {
        anchorCalls++;
        if (anchorCalls > 1) throw StateError('anchor offline');
        return [];
      }, allowed: () => true, now: () => time),
      redPockets: () => red.read(load: () async { redCalls++; return [item]; },
          allowed: () => true, now: () => time),
    );
    expect((await read())!.lotteries, [item]);
    time = origin.add(const Duration(seconds: 10));
    final partial = (await read())!;
    expect(partial.lotteries, [item]);
    expect(partial.errors.single, contains('anchor offline'));
    expect(partial.status, contains('部分查询失败'));
    expect(redCalls, 1);
    expect(anchorCalls, 2);
    time = origin.add(const Duration(seconds: 11));
    expect((await read())!.errors.single, contains('anchor offline'));
    expect(anchorCalls, 2);
  });
}
