import 'dart:async';

import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:PiliPlus/models_new/live/lottery_log.dart';
import 'package:PiliPlus/models_new/live/lottery_owner.dart';
import 'package:flutter_test/flutter_test.dart';

class _Gateway implements LotteryGateway {
  _Gateway(this.now);
  final DateTime now;
  final submitted = Completer<void>();
  final response = Completer<int>();
  int submits = 0;
  @override
  int get accountId => 123;
  @override
  bool get isCurrent => true;
  @override
  Future<LotteryJoinDetail> check(int roomId, LiveLottery expected) async =>
      LotteryJoinDetail(roomId: roomId, lottery: expected, joined: false);
  @override
  Future<int> submit(LotteryJoinDetail detail, {required bool Function() allowed}) {
    if (!allowed()) throw StateError('cancelled');
    submits++;
    submitted.complete();
    return response.future;
  }
  @override
  Future<LotteryOutcome> outcome(LotteryParticipation record) async =>
      const LotteryOutcome(LotteryParticipationState.unknown, 'unknown');
}

void main() {
  test('exclusive owner, takeover after release, stale release cannot unlock successor', () {
    final coordinator = LotteryPageCoordinator();
    final first = coordinator.acquire()!;
    expect(coordinator.acquire(), isNull);
    first.release();
    final next = coordinator.acquire();
    expect(next, isNotNull);
    first.release();
    expect(coordinator.acquire(), isNull);
    next!.release();
    expect(coordinator.acquire(), isNotNull);
  });

  test('closing waits for accepted operation, rejects new work without invoking it', () async {
    final coordinator = LotteryPageCoordinator();
    final lease = coordinator.acquire()!;
    final gate = Completer<int>();
    final pending = lease.run(() => gate.future);
    lease.release();
    expect(coordinator.acquire(), isNull);
    var invoked = false;
    await expectLater(lease.run(() async { invoked = true; }), throwsStateError);
    expect(invoked, false);
    gate.complete(42);
    expect(await pending, 42);
    expect(coordinator.acquire(), isNotNull);
  });

  test('synchronous and asynchronous failures propagate and release ownership', () async {
    for (final synchronous in [true, false]) {
      final coordinator = LotteryPageCoordinator();
      final lease = coordinator.acquire()!;
      final gate = Completer<void>();
      final pending = lease.run<void>(() {
        if (synchronous) throw StateError('sync');
        return gate.future;
      });
      final expectation = expectLater(pending, throwsStateError);
      lease.release();
      if (!synchronous) {
        expect(coordinator.acquire(), isNull);
        gate.completeError(StateError('async'));
      }
      await expectation;
      expect(coordinator.acquire(), isNotNull);
    }
  });

  test('all queued snapshots drain before a new page may read storage', () async {
    final coordinator = LotteryPageCoordinator();
    final lease = coordinator.acquire()!;
    final firstWrite = Completer<void>();
    final secondWrite = Completer<void>();
    final starts = <String>[];
    List<String> disk = [];
    final persistence = LotteryLogPersistence(write: (snapshot) async {
      starts.add(snapshot.single);
      await (snapshot.single == 'old' ? firstWrite.future : secondWrite.future);
      disk = snapshot;
    });
    final old = lease.run(() => persistence.save(['old']));
    final latest = lease.run(() => persistence.save(['latest']));
    lease.release();
    expect(coordinator.acquire(), isNull);
    firstWrite.complete();
    await old;
    expect(starts, ['old', 'latest']);
    expect(coordinator.acquire(), isNull);
    secondWrite.complete();
    await latest;
    final successor = coordinator.acquire();
    expect(successor, isNotNull);
    expect(disk, ['latest']);
    lease.release();
    expect(coordinator.acquire(), isNull);
  });

  test('one failed queued write does not release owner ahead of remaining writes', () async {
    final coordinator = LotteryPageCoordinator();
    final lease = coordinator.acquire()!;
    final queue = LotteryWriteQueue();
    final gate = Completer<void>();
    final failed = lease.run(() => queue.run(() => Future<void>.error(StateError('disk'))));
    final expectation = expectLater(failed, throwsStateError);
    final next = lease.run(() => queue.run(() => gate.future));
    lease.release();
    await expectation;
    expect(coordinator.acquire(), isNull);
    gate.complete();
    await next;
    expect(coordinator.acquire(), isNotNull);
  });

  test('submitted response persists after close before successor reloads dedup ledger', () async {
    final now = DateTime.utc(2026, 12, 11);
    final coordinator = LotteryPageCoordinator();
    final lease = coordinator.acquire()!;
    final gateway = _Gateway(now);
    var allowed = true;
    List<Map<String, Object?>> disk = [];
    final session = LotterySession(now: () => now, persist: (rows) async { disk = rows; });
    final lottery = LiveLottery(id: 20, kind: '天选', prize: '奖池', requirement: '',
        joinSafety: true, endsAt: now.add(const Duration(minutes: 5)));
    final pending = lease.run(() => session.join(gateway: gateway,
        roomId: 10, expected: lottery, allowed: () => allowed));
    await gateway.submitted.future;
    expect(disk.single['state'], LotteryParticipationState.submitting.name);
    allowed = false;
    lease.release();
    expect(coordinator.acquire(), isNull);
    gateway.response.complete(0);
    final result = await pending;
    expect(result.state, LotteryParticipationState.joined);
    final successor = coordinator.acquire()!;
    final restored = LotterySession(now: () => now,
        records: disk.map(LotteryParticipation.fromMap), persist: (_) async {});
    final duplicate = await successor.run(() => restored.join(gateway: gateway,
        roomId: 10, expected: lottery, allowed: () => true));
    expect(duplicate.state, LotteryParticipationState.joined);
    expect(gateway.submits, 1);
    expect(restored.records.single.confirmedJoined, true);
  });
}
