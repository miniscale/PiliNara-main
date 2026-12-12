import 'dart:async';

import 'package:PiliPlus/utils/accounts/selection.dart';
import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:flutter_test/flutter_test.dart';

class _Account {
  _Account(this.id);
  final int id;
  @override
  bool operator ==(Object other) => other is _Account && other.id == id;
  @override
  int get hashCode => id.hashCode;
}

class _Gateway implements LotteryGateway {
  _Gateway(this.current);
  final bool Function() current;
  @override
  int get accountId => 123;
  @override
  bool get isCurrent => current();
  final checking = Completer<LotteryJoinDetail>();
  final reading = Completer<LotteryOutcome>();
  int submits = 0;
  @override
  Future<LotteryJoinDetail> check(int roomId, LiveLottery expected) => checking.future;
  @override
  Future<int> submit(LotteryJoinDetail detail, {required bool Function() allowed}) async {
    submits++;
    return 0;
  }
  @override
  Future<LotteryOutcome> outcome(LotteryParticipation record) => reading.future;
}

void main() {
  test('A to B to same A cannot revive captured revision', () {
    final a = _Account(123);
    final b = _Account(456);
    final slots = AccountSelection<_Account>(2, a);
    final revision = slots.revisionAt(0);
    slots[0] = b;
    slots[0] = a;
    expect(identical(slots[0], a), true);
    expect(slots.revisionAt(0), revision + 2);
    expect(slots.revisionAt(1), 0);
  });
  test('equal UID replacement increments, identical assignment leaves capture valid', () {
    final a = _Account(123);
    final slots = AccountSelection<_Account>(1, a);
    slots[0] = a;
    expect(slots.revisionAt(0), 0);
    slots[0] = _Account(123);
    expect(slots[0], a);
    expect(slots.revisionAt(0), 1);
  });
  test('fixed-size List interface supports existing reads and assignment helpers', () {
    final a = _Account(123);
    final b = _Account(456);
    final slots = AccountSelection<_Account>(3, a);
    final List<_Account> exposed = slots;
    exposed.setAll(1, [b, a]);
    expect(List.of(exposed), [a, b, a]);
    expect(exposed.toSet(), {a, b});
    expect(slots.revisionAt(1), 1);
    exposed.fillRange(0, 2, a);
    expect(slots.revisionAt(0), 0);
    expect(slots.revisionAt(1), 2);
    expect(slots.revisionAt(2), 0);
    expect(() => exposed.add(b), throwsUnsupportedError);
    expect(() => exposed.length = 0, throwsUnsupportedError);
    expect(exposed.length, 3);
    expect(() => exposed[3] = b, throwsRangeError);
    expect(() => exposed[-1], throwsRangeError);
    expect(slots.revisionAt(0), 0);
  });
  test('independent slots do not cancel main-account capture', () {
    final a = _Account(123);
    final slots = AccountSelection<_Account>(3, a);
    final revision = slots.revisionAt(0);
    slots[1] = _Account(456);
    slots[2] = _Account(789);
    expect(slots.revisionAt(0), revision);
    expect(identical(slots[0], a), true);
  });
  for (final operation in ['join', 'result']) {
    test('$operation rejects late response after same-instance account return', () async {
      final a = _Account(123);
      final slots = AccountSelection<_Account>(1, a);
      final captured = slots.revisionAt(0);
      final gateway = _Gateway(() => identical(slots[0], a) && slots.revisionAt(0) == captured);
      final now = DateTime.utc(2026, 12, 11);
      final lottery = LiveLottery(id: 20, kind: '天选', prize: '奖池', requirement: '',
          joinSafety: true, endsAt: now.add(const Duration(minutes: 5)));
      final record = LotteryParticipation(accountId: 123, roomId: 10, lotteryId: 20,
          kind: '天选', prize: '奖池', createdAt: now, endsAt: now,
          state: LotteryParticipationState.joined, message: '原证据', confirmedJoined: true);
      var writes = 0;
      final session = LotterySession(records: operation == 'result' ? [record] : [],
          now: () => now, persist: (_) async { writes++; });
      final pending = operation == 'join'
          ? session.join(gateway: gateway, roomId: 10, expected: lottery, allowed: () => true)
          : session.refresh(gateway: gateway, record: record, allowed: () => true);
      final assertion = expectLater(pending, throwsStateError);
      slots[0] = _Account(456);
      slots[0] = a;
      if (operation == 'join') {
        gateway.checking.complete(LotteryJoinDetail(roomId: 10, lottery: lottery, joined: false));
      } else {
        gateway.reading.complete(const LotteryOutcome(LotteryParticipationState.won, 'late win'));
      }
      await assertion;
      expect(writes, 0);
      expect(gateway.submits, 0);
      expect(session.busy, false);
      if (operation == 'result') expect(identical(session.records.single, record), true);
    });
  }
}
