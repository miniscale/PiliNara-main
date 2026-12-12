import 'dart:async';
import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:flutter_test/flutter_test.dart';

final at = DateTime.utc(2026, 12, 11, 8);
LotteryActionPlan plan({int account = 123, int id = 1, int target = 42,
  LotteryActionKind action = LotteryActionKind.gift, int gold = 50, int gift = 1}) =>
  LotteryActionPlan(accountId: account, roomId: 200, lotteryId: id, lotteryKind: '天选',
    targetUid: target, action: action, endsAt: at.add(const Duration(minutes: 10)),
    giftId: action == LotteryActionKind.gift ? gift : 0,
    quantity: action == LotteryActionKind.gift ? 1 : 0,
    unitGold: action == LotteryActionKind.gift ? gold : 0);
LotteryActionGrant grant({int account = 123, String run = 'run_1', bool Function()? current,
  bool follow = true, bool unfollow = true, int limit = 1000, int total = 100}) =>
  LotteryActionGrant(accountId: account, runId: run, isCurrent: current ?? () => true,
    follow: follow, unfollow: unfollow, giftLimitGold: limit, totalGold: total);

class Gateway implements LotteryGateway {
  @override int get accountId => 123;
  @override bool get isCurrent => true;
  @override Future<LotteryJoinDetail> check(int roomId, LiveLottery expected) async =>
    LotteryJoinDetail(roomId: roomId, lottery: expected, joined: false);
  @override Future<int> submit(LotteryJoinDetail detail, {required bool Function() allowed}) async => 0;
  @override Future<LotteryOutcome> outcome(LotteryParticipation record) async =>
    const LotteryOutcome(LotteryParticipationState.unknown, 'read');
}

void main() {
  late LotteryActionLedger ledger;
  late List<Map<String, Object>> writes;
  late int sends;
  Future<LotteryActionEntry> execute(LotteryActionPlan value, {LotteryActionGrant? permission,
    Future<LotteryActionState> Function(bool Function())? send}) =>
    ledger.execute(plan: value, grant: permission ?? grant(), allowed: () => true,
      send: send ?? (_) async { sends++; return LotteryActionState.confirmed; });
  setUp(() {
    sends = 0; writes = [];
    ledger = LotteryActionLedger(now: () => at, write: (value) async { writes.add(value); });
  });
  test('default permission is closed and wrong account stale revision or bad limits never write', () async {
    final p = plan();
    final permissions = [LotteryActionGrant(accountId: 123, runId: 'run', isCurrent: () => true),
      grant(account: 456), grant(current: () => false), grant(current: () => throw StateError('gone')),
      grant(run: 'bad secret!'), grant(limit: 1001), grant(total: 100001), grant(limit: 0)];
    for (final permission in permissions) {
      await expectLater(execute(p, permission: permission), throwsStateError);
    }
    expect(sends, 0); expect(writes, isEmpty);
  });
  test('intent is durable before send and snapshot data cannot alter retained identity', () async {
    final entry = await execute(plan(), send: (allowed) async {
      expect(allowed(), true); expect(writes.length, 1);
      expect((writes.single['entries'] as List).single['state'], 'intent');
      expect(ledger.spentGold(123, 'run_1'), 50);
      sends++; return LotteryActionState.confirmed;
    });
    expect(entry.state, LotteryActionState.confirmed); expect(writes.length, 2);
    final snapshot = ledger.snapshot(); (snapshot['entries'] as List).clear();
    expect(ledger.entries.length, 1);
    expect(() => ledger.entries.clear(), throwsUnsupportedError);
    expect(entry.toMap().keys, isNot(contains('csrf')));
  });
  test('failed first save sends nothing retains guard and blocks further writes', () async {
    ledger = LotteryActionLedger(now: () => at, write: (_) async => throw StateError('disk'));
    await expectLater(execute(plan()), throwsStateError);
    expect(sends, 0); expect(ledger.storageFailed, true); expect(ledger.busy, false);
    expect(ledger.entries.single.state, LotteryActionState.intent);
    expect(ledger.spentGold(123, 'run_1'), 50);
    await expectLater(execute(plan(id: 2)), throwsStateError);
  });
  test('unknown or rejected responses retain budget and cannot replay with changed gift target price or run', () async {
    await execute(plan(), send: (_) async { sends++; throw StateError('timeout'); });
    expect(ledger.entries.single.state, LotteryActionState.unknown);
    await execute(plan(gift: 2, target: 80, gold: 1), permission: grant(run: 'new_run'));
    expect(sends, 1); expect(ledger.spentGold(123, 'run_1'), 50);
    await execute(plan(id: 2), send: (_) async => LotteryActionState.rejected);
    expect(ledger.spentGold(123, 'run_1'), 100);
    await expectLater(execute(plan(id: 3, gold: 1)), throwsStateError);
  });
  test('account and run budgets are isolated and equality at integer limit is allowed', () async {
    await execute(plan(gold: 100));
    await expectLater(execute(plan(id: 2, gold: 1)), throwsStateError);
    await execute(plan(account: 456, gold: 100), permission: grant(account: 456));
    await execute(plan(id: 2, gold: 100), permission: grant(run: 'run_2'));
    expect(sends, 3); expect(ledger.spentGold(123, 'run_1'), 100);
    expect(ledger.spentGold(456, 'run_1'), 100);
  });
  test('cancel during intent save prevents send and restored intent is unknown without permission revival', () async {
    var current = true;
    ledger = LotteryActionLedger(now: () => at, write: (value) async { writes.add(value); current = false; });
    final entry = await execute(plan(), permission: grant(current: () => current));
    expect(entry.state, LotteryActionState.unknown); expect(sends, 0);
    final saved = {'version': 1, 'entries': [entry.withState(LotteryActionState.intent).toMap()]};
    ledger = LotteryActionLedger(now: () => at, saved: saved, write: (_) async => fail('replayed write'));
    expect(ledger.entries.single.state, LotteryActionState.unknown);
    await execute(plan()); expect(sends, 0);
  });
  test('late success drains original identity after cancellation and a failed response save remains protected', () async {
    var current = true;
    var saves = 0;
    ledger = LotteryActionLedger(now: () => at, write: (value) async {
      saves++; if (saves == 2) throw StateError('full'); writes.add(value);
    });
    await expectLater(execute(plan(), permission: grant(current: () => current), send: (allowed) async {
      expect(allowed(), true); current = false; expect(allowed(), false);
      return LotteryActionState.confirmed;
    }), throwsStateError);
    expect(ledger.entries.single.plan.accountId, 123);
    expect(ledger.entries.single.state, LotteryActionState.confirmed);
    expect(ledger.storageFailed, true); expect(ledger.spentGold(123, 'run_1'), 50);
    final restored = LotteryActionLedger(now: () => at, saved: writes.single, write: (_) async {});
    expect(restored.entries.single.state, LotteryActionState.unknown);
  });
  test('malformed snapshots reject atomically and never allow overwrite or partial recovery', () async {
    final row = LotteryActionEntry(plan: plan(), runId: 'run_1', createdAt: at,
      state: LotteryActionState.confirmed).toMap();
    for (final saved in <Object?>[[], {}, {'version': 1.0, 'entries': []},
      {'version': 2, 'entries': []}, {'version': 1, 'entries': [row, row]},
      {'version': 1, 'entries': [row, {...row, 'unitGold': 0}]},
      {'version': 1, 'entries': [{...row, 'csrf': 'secret'}]},
      {'version': 1, 'entries': [{...row, 'createdAt': '123'}]},
      {'version': 1, 'entries': [{...row, 'state': 'unsupported'}]}]) {
      ledger = LotteryActionLedger(saved: saved, now: () => at, write: (_) async => fail('overwrite'));
      expect(ledger.storageFailed, true); expect(ledger.entries, isEmpty);
      await expectLater(execute(plan()), throwsStateError);
    }
  });
  test('uncertain relation prevents follow and unfollow for same target across rooms activities and runs', () async {
    await execute(plan(action: LotteryActionKind.follow), send: (_) async => LotteryActionState.unknown);
    await expectLater(execute(plan(id: 2, action: LotteryActionKind.follow), permission: grant(run: 'new')), throwsStateError);
    final ended = LotteryActionPlan(accountId: 123, roomId: 300, lotteryId: 3,
      lotteryKind: '天选', targetUid: 42, action: LotteryActionKind.unfollow, endsAt: at.subtract(const Duration(seconds: 5)));
    await expectLater(execute(ended), throwsStateError);
    await execute(plan(id: 2, target: 43, action: LotteryActionKind.follow));
    expect(sends, 1);
  });
  test('unfollow cooldown and pre-send deadline recheck cannot be bypassed', () async {
    final ended = LotteryActionPlan(accountId: 123, roomId: 200, lotteryId: 1,
      lotteryKind: '天选', targetUid: 42, action: LotteryActionKind.unfollow, endsAt: at);
    await expectLater(execute(ended), throwsStateError);
    var time = at;
    ledger = LotteryActionLedger(now: () => time, write: (_) async { time = at.add(const Duration(minutes: 10)); });
    expect((await execute(plan())).state, LotteryActionState.unknown); expect(sends, 0);
  });
  test('invalid plan prices identities and relation parameters fail before persistence', () {
    for (final value in [plan(account: 0), plan(id: -1), plan(target: 9007199254740992),
      plan(gold: 0), plan(gold: 1001), plan(gift: 0),
      LotteryActionPlan(accountId: 123, roomId: 200, lotteryId: 1, lotteryKind: '人气红包',
        targetUid: 42, action: LotteryActionKind.gift, endsAt: at, giftId: 1, quantity: 1, unitGold: 1)]) {
      expect(value.validate, throwsArgumentError);
    }
    expect(sends, 0); expect(writes, isEmpty);
  });
  test('full ledger refuses new intents without evicting old or uncertain records', () async {
    final rows = [for (var id = 1; id <= LotteryActionLedger.capacity; id++)
      LotteryActionEntry(plan: plan(id: id), runId: 'run_1', createdAt: at,
        state: LotteryActionState.unknown).toMap()];
    ledger = LotteryActionLedger(saved: {'version': 1, 'entries': rows}, now: () => at,
      write: (_) async => fail('unexpected write'));
    expect(ledger.storageFailed, false);
    await execute(plan()); // Existing intent is returned even when full.
    await expectLater(execute(plan(id: LotteryActionLedger.capacity + 1)), throwsStateError);
    expect(ledger.entries.length, LotteryActionLedger.capacity);
    expect(sends, 0);
  });
  test('session shares busy gate with participation capacity and action reentry through response draining', () async {
    final session = LotterySession(persist: (_) async {}, persistSnapshot: (_, _) async {}, now: () => at);
    final entered = Completer<void>(); final release = Completer<void>();
    final operation = session.executeAction(ledger: ledger, plan: plan(), grant: grant(), allowed: () => true,
      send: (_) async { entered.complete(); await release.future; return LotteryActionState.confirmed; });
    await entered.future; expect(session.busy, true);
    await expectLater(session.setCapacity(300), throwsStateError);
    await expectLater(session.executeAction(ledger: ledger, plan: plan(id: 2), grant: grant(), allowed: () => true,
      send: (_) async => fail('concurrent send')), throwsStateError);
    await expectLater(session.join(gateway: Gateway(), roomId: 200, expected: LiveLottery(
      id: 2, kind: '天选', prize: '', requirement: '', endsAt: at.add(const Duration(minutes: 1))), allowed: () => true), throwsStateError);
    release.complete(); await operation; expect(session.busy, false);
    await session.setCapacity(300); expect(session.capacity, 300);
  });
}
