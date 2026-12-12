import 'dart:async';

import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:PiliPlus/models_new/live/lottery_result_poll.dart';
import 'package:PiliPlus/models_new/live/lottery_lifecycle.dart';
import 'package:flutter_test/flutter_test.dart';

final _now = DateTime.utc(2026, 12, 11);
LotteryParticipation _record(int id, {int account = 123, DateTime? end,
  LotteryParticipationState state = LotteryParticipationState.joined}) =>
    LotteryParticipation(accountId: account, roomId: 10, lotteryId: id,
      kind: '天选', prize: '奖池', createdAt: _now, endsAt: end,
      state: state, message: '原证据', confirmedJoined: true);

class _Gateway implements LotteryGateway {
  @override
  int get accountId => 123;
  @override
  bool isCurrent = true;
  int reads = 0;
  Future<LotteryOutcome> Function()? onRead;
  @override
  Future<LotteryOutcome> outcome(LotteryParticipation record) async {
    reads++;
    return onRead != null ? await onRead!() :
      const LotteryOutcome(LotteryParticipationState.won, '明确 UID');
  }
  @override
  Future<LotteryJoinDetail> check(int roomId, LiveLottery expected) =>
      throw StateError('结果补查不得预检参与');
  @override
  Future<int> submit(LotteryJoinDetail detail, {required bool Function() allowed}) =>
      throw StateError('结果补查不得提交');
}

void main() {
  test('only saved current-account unresolved ended records within one day', () async {
    final poll = LotteryResultPoll();
    final seen = <int>[];
    await poll.run(accountId: 123, records: () => [
      _record(1, end: _now), _record(2, account: 456, end: _now),
      _record(3), _record(4, end: _now.add(const Duration(seconds: 1))),
      _record(5, end: _now.subtract(const Duration(days: 1, seconds: 1))),
      _record(6, end: _now, state: LotteryParticipationState.won),
      _record(7, end: _now, state: LotteryParticipationState.notWon),
      _record(8, end: _now.subtract(const Duration(days: 1))),
    ], allowed: () => true, now: () => _now,
      refresh: (row) async { seen.add(row.lotteryId); }, onError: (_, _) {});
    expect(seen, [1, 8]);
    expect(poll.running, false);
  });

  test('batch cap three and failure does not starve later records', () async {
    final rows = List.generate(5, (i) => _record(i, end: _now));
    final poll = LotteryResultPoll();
    final seen = <int>[];
    var errors = 0;
    Future<void> run() => poll.run(accountId: 123, records: () => rows,
      allowed: () => true, now: () => _now,
      refresh: (r) async { seen.add(r.lotteryId); throw StateError('offline'); },
      onError: (_, _) { errors++; });
    await run();
    expect(seen, [0, 1, 2]);
    await run();
    expect(seen, [0, 1, 2, 3, 4]);
    expect(errors, 5);
  });

  test('failures reserve six attempts with 1 2 4 8 16 minute backoff', () async {
    var time = _now;
    var calls = 0;
    final poll = LotteryResultPoll();
    final row = _record(1, end: _now);
    Future<void> run() => poll.run(accountId: 123, records: () => [row],
      allowed: () => true, now: () => time,
      refresh: (_) async { calls++; throw StateError('offline'); }, onError: (_, _) {});
    for (var i = 0; i < 6; i++) {
      await run();
      expect(calls, i + 1);
      time = time.add(Duration(minutes: 1 << i)).subtract(const Duration(microseconds: 1));
      await run();
      expect(calls, i + 1);
      time = time.add(const Duration(microseconds: 1));
    }
    await run();
    expect(calls, 6);
  });

  test('clock rollback rebases backoff without resetting the six-attempt budget', () async {
    var time = _now.add(const Duration(hours: 2));
    var calls = 0;
    final poll = LotteryResultPoll();
    final row = _record(1, end: _now);
    Future<void> run() => poll.run(accountId: 123, records: () => [row],
      allowed: () => true, now: () => time,
      refresh: (_) async { calls++; }, onError: (_, _) {});
    await run();
    expect(calls, 1);
    time = _now.add(const Duration(hours: 1));
    await run();
    expect(calls, 1);
    time = time.add(const Duration(minutes: 1));
    await run();
    expect(calls, 2);
    for (var count = 2; count < 6; count++) {
      time = time.add(Duration(minutes: 1 << (count - 1)));
      await run();
      expect(calls, count + 1);
    }
    time = time.subtract(const Duration(minutes: 30));
    await run();
    time = time.add(const Duration(hours: 2));
    await run();
    expect(calls, 6);
  });

  for (final consumed in [2, 3]) {
    test('rollback after $consumed attempts preserves exponential delay for future-ended rows', () async {
      var time = _now.add(const Duration(hours: 2));
      var calls = 0;
      var row = _record(1, end: _now);
      final poll = LotteryResultPoll();
      Future<void> run() => poll.run(accountId: 123, records: () => [row],
        allowed: () => true, now: () => time,
        refresh: (_) async { calls++; }, onError: (_, _) {});
      for (var i = 0; i < consumed; i++) {
        await run();
        if (i + 1 < consumed) time = time.add(Duration(minutes: 1 << i));
      }
      time = _now.add(const Duration(hours: 1));
      row = _record(1, end: time.add(const Duration(seconds: 10)));
      await run();
      expect(calls, consumed);
      time = time.add(Duration(minutes: 1 << (consumed - 1))).subtract(const Duration(microseconds: 1));
      await run();
      expect(calls, consumed);
      time = time.add(const Duration(microseconds: 1));
      await run();
      expect(calls, consumed + 1);
    });
  }

  test('disabled or invalid account never starts; concurrent ticks share one batch', () async {
    final poll = LotteryResultPoll();
    final wait = Completer<void>();
    var calls = 0;
    var enabled = false;
    Future<void> run({int account = 123}) => poll.run(accountId: account,
      records: () => [_record(1, end: _now)], allowed: () => enabled,
      now: () => _now, refresh: (_) async { calls++; await wait.future; }, onError: (_, _) {});
    await run();
    enabled = true;
    await run(account: 0);
    expect(calls, 0);
    final pending = run();
    expect(poll.running, true);
    await run();
    expect(calls, 1);
    wait.complete();
    await pending;
    expect(poll.running, false);
  });

  for (final cancel in ['background', 'stop', 'account', 'dispose']) {
    test('$cancel drops late outcome and stops remaining batch; resume permits new work', () async {
      final lifecycle = LotteryPageLifecycle();
      final gateway = _Gateway();
      final wait = Completer<LotteryOutcome>();
      gateway.onRead = () => wait.future;
      var enabled = true;
      var generation = 0;
      final captured = generation;
      final action = lifecycle.actionGeneration;
      var writes = 0;
      final rows = [_record(1, end: _now), _record(2, end: _now)];
      final session = LotterySession(records: rows, persist: (_) async { writes++; });
      bool allowed() => enabled && captured == generation &&
          lifecycle.allowsAction(action) && gateway.isCurrent;
      final poll = LotteryResultPoll();
      final pending = poll.run(accountId: 123, records: () => session.records,
        allowed: allowed, now: () => _now,
        refresh: (row) async { await session.refresh(gateway: gateway, record: row, allowed: allowed); },
        onError: (_, _) => fail('cancelled errors must not surface'));
      expect(gateway.reads, 1);
      switch (cancel) {
        case 'background': lifecycle.setForeground(false); lifecycle.setForeground(true);
        case 'stop': enabled = false; generation++; enabled = true;
        case 'account': gateway.isCurrent = false;
        case 'dispose': lifecycle.dispose();
      }
      wait.complete(const LotteryOutcome(LotteryParticipationState.won, 'late win'));
      await pending;
      expect(gateway.reads, 1);
      expect(writes, 0);
      expect(session.records.first.state, LotteryParticipationState.joined);
      expect(session.busy, false);
      expect(poll.running, false);
      gateway.isCurrent = true;
      gateway.onRead = null;
      await poll.run(accountId: 123, records: () => session.records,
        allowed: () => cancel != 'dispose', now: () => _now.add(const Duration(minutes: 1)),
        refresh: (row) async { await session.refresh(gateway: gateway, record: row, allowed: () => true); },
        onError: (_, error) => fail('$error'));
      expect(writes, cancel == 'dispose' ? 0 : 2);
    });
  }

  test('save failure rolls back original evidence, releases locks and allows retry', () async {
    final original = _record(1, end: _now);
    var failing = true;
    final session = LotterySession(records: [original], persist: (_) async {
      if (failing) throw StateError('disk full');
    });
    final gateway = _Gateway();
    final poll = LotteryResultPoll();
    var errors = 0;
    var time = _now;
    Future<void> run() => poll.run(accountId: 123, records: () => session.records,
      allowed: () => true, now: () => time,
      refresh: (row) async { await session.refresh(gateway: gateway, record: row, allowed: () => true); },
      onError: (_, _) { errors++; });
    await run();
    expect(errors, 1);
    expect(identical(session.records.single, original), true);
    expect(session.busy, false);
    failing = false;
    time = time.add(const Duration(minutes: 1));
    await run();
    expect(session.records.single.state, LotteryParticipationState.won);
    expect(gateway.reads, 2);
    // An old snapshot cannot downgrade a final result or issue another read.
    await session.refresh(gateway: gateway, record: original, allowed: () => true);
    expect(gateway.reads, 2);
  });
}
