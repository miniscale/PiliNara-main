import 'dart:async';

import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_lifecycle.dart';
import 'package:PiliPlus/models_new/live/lottery_monitor.dart';
import 'package:PiliPlus/models_new/live/lottery_rooms.dart';
import 'package:flutter_test/flutter_test.dart';

final _now = DateTime.utc(2026, 12, 11);
LiveLottery _item(int id, String kind, {String prize = '', DateTime? end}) =>
    LiveLottery(id: id, kind: kind, prize: prize, requirement: '', endsAt: end);

void main() {
  test('room disable and re-enable cancels each pending query stage', () async {
    for (var phase = 0; phase < 3; phase++) {
      for (final fail in [false, true]) {
        final room = LotteryRoomRunState();
        final captured = room.generation;
        final entered = Completer<void>();
        final release = Completer<void>();
        final calls = <int>[];
        Future<void> step(int index) async {
          calls.add(index);
          if (index == phase) {
            entered.complete();
            await release.future;
            if (fail) throw StateError('late failure');
          }
        }
        final pending = LotteryRoomRefresh.load(
          roomTitle: () async { await step(0); return 'late title'; },
          summary: () async { await step(1); return [_item(1, '天选')]; },
          redPockets: () async { await step(2); return []; },
          allowed: () => room.allows(captured), now: () => _now,
        );
        await entered.future;
        room.setEnabled(false);
        room.setEnabled(true);
        release.complete();
        expect(await pending, isNull);
        expect(calls, List.generate(phase + 1, (index) => index));
        expect(room.allows(room.generation), isTrue);
      }
    }
  });

  test('merges by kind and id, retaining last payload and original position', () async {
    final anchor = _item(7, '天选', end: _now.add(const Duration(seconds: 1)));
    final oldRed = _item(7, '人气红包', prize: 'old');
    final newRed = _item(7, '人气红包', prize: 'new');
    final ended = _item(9, '天选', end: _now);
    final snapshot = (await LotteryRoomRefresh.load(
      roomTitle: () async => '  标题  ',
      summary: () async => [anchor, oldRed, ended],
      redPockets: () async => [newRed],
      allowed: () => true, now: () => _now,
    ))!;
    expect(snapshot.title, '标题');
    expect(snapshot.lotteries, [anchor, newRed, ended]);
    expect(snapshot.status, '未结束 1 项，结束时间待确认 1 项');
    expect(snapshot.errors, isEmpty);
    expect(snapshot.checkedAt, _now);
  });

  test('empty successful activity sources are distinguished from query failures', () async {
    final snapshot = (await LotteryRoomRefresh.load(
      roomTitle: () async => '  ', summary: () async => [],
      redPockets: () async => [], allowed: () => true, now: () => _now,
    ))!;
    expect(snapshot.title, isNull);
    expect(snapshot.status, '未发现未结束的活动');
    expect(snapshot.errors, isEmpty);
  });

  test('room title failure does not prevent either activity source', () async {
    final calls = <String>[];
    final snapshot = (await LotteryRoomRefresh.load(
      roomTitle: () { calls.add('room'); throw StateError('room unavailable'); },
      summary: () async { calls.add('summary'); return []; },
      redPockets: () async { calls.add('red'); return []; },
      allowed: () => true, now: () => _now,
    ))!;
    expect(calls, ['room', 'summary', 'red']);
    expect(snapshot.title, isNull);
    expect(snapshot.errors.single, contains('房间信息：'));
    expect(snapshot.status, '部分查询失败；未发现未结束的活动');
  });

  test('each activity source can fail without hiding the other source', () async {
    final item = _item(1, '人气红包');
    for (final failSummary in [true, false]) {
      final snapshot = (await LotteryRoomRefresh.load(
        roomTitle: () async => 'title',
        summary: () async {
          if (failSummary) throw const FormatException('summary malformed');
          return [item];
        },
        redPockets: () async {
          if (!failSummary) throw StateError('red unavailable');
          return [item];
        }, allowed: () => true, now: () => _now,
      ))!;
      expect(snapshot.lotteries, [item]);
      expect(snapshot.errors.single, startsWith(failSummary ? '活动概览：' : '红包列表：'));
      expect(snapshot.status, '部分查询失败；未结束 0 项，结束时间待确认 1 项');
    }
  });

  test('both failed activity queries report failure rather than no activities', () async {
    final snapshot = (await LotteryRoomRefresh.load(
      roomTitle: () async => 'title',
      summary: () => Future.error(StateError('summary unavailable')),
      redPockets: () { throw const FormatException('red malformed'); },
      allowed: () => true, now: () => _now,
    ))!;
    expect(snapshot.title, 'title');
    expect(snapshot.status, '活动查询失败');
    expect(snapshot.lotteries, isEmpty);
    expect(snapshot.errors, hasLength(2));
    expect(snapshot.errors[0], startsWith('活动概览：'));
    expect(snapshot.errors[1], startsWith('红包列表：'));
  });

  test('work cancelled before entry starts no queries', () async {
    var calls = 0;
    expect(await LotteryRoomRefresh.load(
      roomTitle: () async { calls++; return ''; },
      summary: () async { calls++; return []; },
      redPockets: () async { calls++; return []; },
      allowed: () => false,
    ), isNull);
    expect(calls, 0);
  });

  test('cancellation at every await discards late success and failure responses', () async {
    for (final stage in [0, 1, 2]) {
      for (final reason in ['background-resume', 'monitor-toggle', 'remove', 'dispose']) {
        for (final fails in [false, true]) {
          final lifecycle = LotteryPageLifecycle();
          final generation = lifecycle.refreshGeneration;
          var present = true;
          final pending = Completer<void>();
          final entered = Completer<void>();
          final calls = <int>[];
          Future<void> query(int index) async {
            calls.add(index);
            if (index == stage) {
              entered.complete();
              await pending.future;
            }
          }
          final result = LotteryRoomRefresh.load(
            roomTitle: () async { await query(0); return 'late title'; },
            summary: () async { await query(1); return [_item(1, '天选')]; },
            redPockets: () async { await query(2); return [_item(2, '人气红包')]; },
            allowed: () => present && lifecycle.allowsRefresh(generation),
          );
          await entered.future;
          switch (reason) {
            case 'background-resume':
              lifecycle.setForeground(false);
              lifecycle.setForeground(true);
            case 'monitor-toggle':
              lifecycle.invalidateRefresh();
            case 'remove':
              present = false;
            case 'dispose':
              lifecycle.dispose();
          }
          if (fails) {
            pending.completeError(StateError('late failure'));
          } else {
            pending.complete();
          }
          expect(await result, isNull, reason: '$stage $reason $fails');
          expect(calls, List.generate(stage + 1, (index) => index),
            reason: 'later queries must not start: $stage $reason $fails');
        }
      }
    }
  });

  test('snapshots are immutable and independent between rooms', () async {
    final source = [_item(1, '天选')];
    final first = (await LotteryRoomRefresh.load(
      roomTitle: () async => 'first', summary: () async => source,
      redPockets: () async => [], allowed: () => true, now: () => _now,
    ))!;
    source.clear();
    final second = (await LotteryRoomRefresh.load(
      roomTitle: () async => 'second', summary: () async => source,
      redPockets: () async => [], allowed: () => true, now: () => _now,
    ))!;
    expect(first.lotteries, hasLength(1));
    expect(second.lotteries, isEmpty);
    expect(first.title, 'first');
    expect(second.title, 'second');
    expect(() => first.lotteries.clear(), throwsUnsupportedError);
    expect(() => first.errors.add('mutated'), throwsUnsupportedError);
  });
}
