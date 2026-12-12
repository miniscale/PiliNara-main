import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_policy.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_executor.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:PiliPlus/models_new/live/lottery_action_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_gateway.dart';

class _ClockActivity implements LotteryTransport {
  _ClockActivity(this.kind, this.target, this.end, this.afterActivity);
  final String kind;
  final int target;
  final DateTime end;
  final void Function() afterActivity;
  bool relative = false;
  @override
  Future<Map<String, dynamic>> roomInit(int roomId) async => {'room_id': 2, 'uid': 4};
  Map<String, dynamic> detail() {
    afterActivity();
    return {'id': 3, 'lot_id': 3, 'joined': false,
      if (relative && kind == '天选') 'time': 120
      else if (relative) ...{'end_time': 1120, 'current_time': 1000}
      else 'end_time': end.millisecondsSinceEpoch ~/ 1000,
      if (kind == '天选') ...{'join_type': 0, 'require_type': 1}
      else ...{'rp_type': target == 4 ? 3 : 0, 'join_requirement': 1,
        'receive_type': 0, 'sender_uid': target}};
  }
  @override
  Future<Map<String, dynamic>> anchorCheck(int roomId) async => detail();
  @override
  Future<Object> redPocketInfo(int roomId, int lotId) async => detail();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
class _ClockRelations implements LotteryActionTransport {
  _ClockRelations(this.beforeSend);
  final void Function(bool Function()) beforeSend;
  int writes = 0;
  @override
  Future<Map<String, dynamic>> readRelation(int targetUid, {required bool Function() allowed}) async => {'attribute': 0};
  @override
  Future<Object?> modifyRelation(int targetUid, {required bool follow, required bool Function() allowed}) async {
    beforeSend(allowed);
    if (!allowed()) throw StateError('cancelled');
    writes++;
    return {'code': 0};
  }
}


void main() {
  final now = DateTime.utc(2026, 12, 11);
  final plan = LotteryActionPlan(accountId: 1, roomId: 2, lotteryId: 3,
    lotteryKind: '天选', targetUid: 4, action: LotteryActionKind.follow,
    endsAt: now.add(const Duration(minutes: 1)));
  for (final target in ['anchor', 'redAnchor', 'redSender']) {
    test('$target cross-component rollback rejects before references or intent', () async {
      var clock = now;
      final end = now.add(const Duration(minutes: 2));
      final action = LotteryActionPlan(accountId: 1, roomId: 2, lotteryId: 3,
        lotteryKind: target == 'anchor' ? '天选' : '人气红包',
        targetUid: target == 'redSender' ? 99 : 4, action: LotteryActionKind.follow, endsAt: end);
      final shared = LotteryFollowClock(now: () => clock);
      final relation = _ClockRelations((_) {});
      final gateway = LotteryActionGateway(accountId: 1, transport: relation,
        isCurrent: () => true, now: shared.sample);
      final activity = _ClockActivity(action.lotteryKind, action.targetUid, end,
        () { clock = now.add(const Duration(seconds: 29)); });
      final actions = LotteryActionLedger(write: (_) async {}, now: () => clock);
      final refs = LotteryFollowReferences(write: (_) async {});
      final executor = LotteryFollowExecutor(session: LotterySession(persist: (_) async {}, now: () => clock),
        actions: actions, references: refs, now: shared.sample);
      await expectLater(executor.follow(plan: action,
        grant: LotteryActionGrant(accountId: 1, runId: 'clock', follow: true, isCurrent: () => true),
        allowed: () => true,
        checkActivity: (guarded) => target == 'anchor'
          ? gateway.checkAnchorFollow(action, lotteries: activity, allowed: guarded, ignoreFollow: false)
          : target == 'redAnchor'
            ? gateway.checkRedPocketAnchorFollow(action, lotteries: activity, allowed: guarded, ignoreFollow: false)
            : gateway.checkRedPocketSenderFollow(action, lotteries: activity, allowed: guarded, ignoreFollow: false),
        readRelation: (guarded) {
          clock = now.add(const Duration(seconds: 28));
          return gateway.relation(action.targetUid, allowed: guarded);
        }, send: (allowed) => gateway.submit(action, allowed: allowed)), throwsStateError);
      expect(refs.entries, isEmpty); expect(actions.entries, isEmpty); expect(relation.writes, 0);
    });
  }
  for (final target in ['anchor', 'redAnchor', 'redSender']) {
    test('$target advancing clock preserves the relative activity request instant', () async {
      Future<({DateTime requestAt, LotteryActionEntry entry})> run(DateTime? expectedEnd) async {
        var clock = now;
        DateTime tick() => clock = clock.add(const Duration(microseconds: 1));
        final shared = LotteryFollowClock(now: tick);
        final action = LotteryActionPlan(accountId: 1, roomId: 2, lotteryId: 3,
          lotteryKind: target == 'anchor' ? '天选' : '人气红包', targetUid: target == 'redSender' ? 99 : 4,
          action: LotteryActionKind.follow, endsAt: expectedEnd ?? now.add(const Duration(minutes: 2)));
        final relations = _ClockRelations((_) {});
        final gateway = LotteryActionGateway(accountId: 1, transport: relations,
          isCurrent: () => true, now: shared.sample);
        late DateTime requestAt;
        final activity = _ClockActivity(action.lotteryKind, action.targetUid, action.endsAt,
          () { requestAt = clock; })..relative = expectedEnd != null;
        final refs = LotteryFollowReferences(write: (_) async {});
        final actions = LotteryActionLedger(write: (_) async {}, now: tick);
        final executor = LotteryFollowExecutor(session: LotterySession(persist: (_) async {}, now: tick),
          actions: actions, references: refs, now: shared.sample);
        final entry = await executor.follow(plan: action,
          grant: LotteryActionGrant(accountId: 1, runId: 'normal', follow: true, isCurrent: () => true),
          allowed: () => true,
          checkActivity: (guarded) => target == 'anchor'
            ? gateway.checkAnchorFollow(action, lotteries: activity, allowed: guarded, ignoreFollow: false)
            : target == 'redAnchor'
              ? gateway.checkRedPocketAnchorFollow(action, lotteries: activity, allowed: guarded, ignoreFollow: false)
              : gateway.checkRedPocketSenderFollow(action, lotteries: activity, allowed: guarded, ignoreFollow: false),
          readRelation: (guarded) => gateway.relation(action.targetUid, allowed: guarded),
          send: (guarded) => gateway.submit(action, allowed: guarded));
        expect(entry.state, LotteryActionState.confirmed); expect(relations.writes, 1);
        expect(refs.entries.single.endsAt!.isAtSameMomentAs(action.endsAt), true);
        return (requestAt: requestAt, entry: entry);
      }
      final probe = await run(null);
      final expectedEnd = probe.requestAt.add(const Duration(seconds: 120));
      final relative = await run(expectedEnd);
      expect(relative.requestAt, probe.requestAt);
      expect(relative.entry.plan.endsAt.isAtSameMomentAs(expectedEnd), true);
    });
  }
  test('gateway-only response clock sample remains visible before executor continuation', () async {
    var activityReturned = false;
    var responseSamples = 0;
    final shared = LotteryFollowClock(now: () {
      if (!activityReturned) return now;
      // Permission samples see 28. Only the gateway's final response timestamp
      // sees 29; the next executor sample must reject 28 against that history.
      return now.add(Duration(seconds: ++responseSamples == 3 ? 29 : 28));
    });
    final relations = _ClockRelations((_) {});
    final gateway = LotteryActionGateway(accountId: 1, transport: relations,
      isCurrent: () => true, now: shared.sample);
    final activity = _ClockActivity('天选', 4, plan.endsAt, () { activityReturned = true; });
    final actions = LotteryActionLedger(write: (_) async {}, now: () => now);
    final refs = LotteryFollowReferences(write: (_) async {});
    final executor = LotteryFollowExecutor(session: LotterySession(persist: (_) async {}, now: () => now),
      actions: actions, references: refs, now: shared.sample);
    await expectLater(executor.follow(plan: plan,
      grant: LotteryActionGrant(accountId: 1, runId: 'response_clock', follow: true, isCurrent: () => true),
      allowed: () => true,
      checkActivity: (guarded) => gateway.checkAnchorFollow(plan, lotteries: activity, allowed: guarded, ignoreFollow: false),
      readRelation: (guarded) => gateway.relation(4, allowed: guarded),
      send: (guarded) => gateway.submit(plan, allowed: guarded)), throwsStateError);
    expect(responseSamples, 4); expect(refs.entries, isEmpty); expect(actions.entries, isEmpty);
    expect(relations.writes, 0);
  });
  for (final failure in ['rollback', 'age', 'clock-error', 'permission']) {
    test('$failure observed inside a permission callback cannot revive after recovery', () async {
      var clock = now;
      var clockError = false, permission = true, probing = false, nested = false;
      late bool Function() captured;
      final shared = LotteryFollowClock(now: () {
        if (clockError) throw StateError('clock unavailable');
        return clock;
      });
      final actions = LotteryActionLedger(write: (_) async {}, now: () => clock);
      final refs = LotteryFollowReferences(write: (_) async {});
      final executor = LotteryFollowExecutor(session: LotterySession(persist: (_) async {}, now: () => clock),
        actions: actions, references: refs, now: shared.sample);
      final result = await executor.follow(plan: plan,
        grant: LotteryActionGrant(accountId: 1, runId: 'nested', follow: true, isCurrent: () => true),
        allowed: () {
          if (probing && !nested) {
            nested = true;
            clock = now.add(const Duration(seconds: 29));
            expect(captured(), true);
            if (failure == 'rollback') clock = now.add(const Duration(seconds: 28));
            if (failure == 'age') clock = now.add(const Duration(seconds: 30));
            if (failure == 'clock-error') clockError = true;
            if (failure == 'permission') permission = false;
            expect(captured(), false);
            clockError = false; permission = true; clock = now.add(const Duration(seconds: 29));
            expect(captured(), false);
          }
          return permission;
        },
        checkActivity: (guarded) async {},
        readRelation: (guarded) async => LotteryRelationObservation.parse({'attribute': 0},
          accountId: 1, targetUid: 4, at: now)!,
        send: (guarded) async {
          captured = guarded; probing = true;
          expect(guarded(), false);
          // A transport that received a revoked callback must not dispatch.
          return LotteryActionState.unknown;
        });
      expect(result.state, LotteryActionState.unknown);
      expect(actions.entries.length, 1); expect(refs.entries.length, 1);
    });
  }
  test('preflight reference and intent persist before single send, duplicates never resend', () async {
    final events = <String>[];
    final session = LotterySession(persist: (_) async {}, now: () => now);
    final ledger = LotteryActionLedger(write: (_) async { events.add('intent'); }, now: () => now);
    final refs = LotteryFollowReferences(write: (_) async { events.add('reference'); });
    final executor = LotteryFollowExecutor(session: session, actions: ledger, references: refs, now: () => now);
    Future<LotteryActionEntry> run() => executor.follow(plan: plan,
      grant: LotteryActionGrant(accountId: 1, runId: 'run', follow: true, isCurrent: () => true),
      allowed: () => true, checkActivity: (guarded) async { events.add('check'); },
      readRelation: (guarded) async => LotteryRelationObservation.parse({'attribute': 0}, accountId: 1, targetUid: 4, at: now)!,
      send: (_) async { expect(session.busy, true); events.add('send'); return LotteryActionState.confirmed; });
    expect((await run()).state, LotteryActionState.confirmed);
    expect(events, ['check', 'reference', 'intent', 'send', 'intent']);
    await run(); expect(events, ['check', 'reference', 'intent', 'send', 'intent', 'check']); expect(session.busy, false);
  });
  test('preflight holds shared gate and cancellation prevents reference intent and send', () async {
    final wait = Completer<void>();
    var current = true;
    final session = LotterySession(persist: (_) async {}, now: () => now);
    final ledger = LotteryActionLedger(write: (_) async {}, now: () => now);
    final refs = LotteryFollowReferences(write: (_) async {});
    final executor = LotteryFollowExecutor(session: session, actions: ledger, references: refs, now: () => now);
    final pending = executor.follow(plan: plan,
      grant: LotteryActionGrant(accountId: 1, runId: 'run', follow: true, isCurrent: () => current),
      allowed: () => true, checkActivity: (guarded) => wait.future,
      readRelation: (guarded) async => throw StateError('must not read'), send: (_) async => throw StateError('must not send'));
    expect(session.busy, true);
    await expectLater(session.executeAction(ledger: ledger, plan: plan,
      grant: LotteryActionGrant(accountId: 1, runId: 'run', follow: true, isCurrent: () => true),
      allowed: () => true, send: (_) async => LotteryActionState.confirmed), throwsStateError);
    current = false; wait.complete();
    await expectLater(pending, throwsStateError);
    expect(refs.entries, isEmpty); expect(ledger.entries, isEmpty); expect(session.busy, false);
  });
  test('existing intent refreshes extended reference without another relationship read or send', () async {
    final session = LotterySession(persist: (_) async {}, now: () => now);
    final ledger = LotteryActionLedger(saved: {'version': 1, 'entries': [LotteryActionEntry(
      plan: plan, runId: 'run', createdAt: now, state: LotteryActionState.confirmed).toMap()]},
      write: (_) async => fail('must not rewrite action'), now: () => now);
    final refs = LotteryFollowReferences(write: (_) async {});
    await refs.track(LotteryFollowReference(accountId: 1, roomId: 2, lotteryId: 3,
      kind: '天选', targetUid: 4, endsAt: plan.endsAt));
    final extended = LotteryActionPlan(accountId: 1, roomId: 2, lotteryId: 3, lotteryKind: '天选',
      targetUid: 4, action: LotteryActionKind.follow, endsAt: now.add(const Duration(minutes: 10)));
    final executor = LotteryFollowExecutor(session: session, actions: ledger, references: refs, now: () => now);
    await executor.follow(plan: extended,
      grant: LotteryActionGrant(accountId: 1, runId: 'run', follow: true, isCurrent: () => true),
      allowed: () => true, checkActivity: (guarded) async {},
      readRelation: (guarded) async => throw StateError('must not read'), send: (_) async => throw StateError('must not send'));
    expect(refs.entries.single.endsAt, extended.endsAt); expect(ledger.entries.length, 1);
  });
  test('slow reference persistence invalidates preflight before creating an intent', () async {
    var clock = now;
    final session = LotterySession(persist: (_) async {}, now: () => clock);
    final ledger = LotteryActionLedger(write: (_) async {}, now: () => clock);
    final refs = LotteryFollowReferences(write: (_) async { clock = now.add(const Duration(seconds: 30)); });
    final executor = LotteryFollowExecutor(session: session, actions: ledger, references: refs, now: () => clock);
    await expectLater(executor.follow(plan: plan,
      grant: LotteryActionGrant(accountId: 1, runId: 'run', follow: true, isCurrent: () => true),
      allowed: () => true, checkActivity: (guarded) async {},
      readRelation: (guarded) async => LotteryRelationObservation.parse({'attribute': 0}, accountId: 1, targetUid: 4, at: now)!,
      send: (_) async => throw StateError('must not send')), throwsStateError);
    expect(refs.entries.length, 1); expect(ledger.entries, isEmpty); expect(session.busy, false);
  });
  test('preflight expiration while saving intent retains unknown guard with zero sends', () async {
    var clock = now;
    var writes = 0;
    final session = LotterySession(persist: (_) async {}, now: () => clock);
    final ledger = LotteryActionLedger(write: (_) async {
      if (++writes == 1) clock = now.add(const Duration(seconds: 30));
    }, now: () => clock);
    final executor = LotteryFollowExecutor(session: session, actions: ledger,
      references: LotteryFollowReferences(write: (_) async {}), now: () => clock);
    final result = await executor.follow(plan: plan,
      grant: LotteryActionGrant(accountId: 1, runId: 'run', follow: true, isCurrent: () => true),
      allowed: () => true, checkActivity: (guarded) async {},
      readRelation: (guarded) async => LotteryRelationObservation.parse({'attribute': 0}, accountId: 1, targetUid: 4, at: now)!,
      send: (_) async => throw StateError('must not send'));
    expect(result.state, LotteryActionState.unknown); expect(writes, 2); expect(ledger.entries.length, 1);
  });
  test('cancelled send drains explicit late result while shared gate remains held until save completes', () async {
    final sending = Completer<void>();
    final response = Completer<LotteryActionState>();
    final saving = Completer<void>();
    final release = Completer<void>();
    var current = true;
    var writes = 0;
    final session = LotterySession(persist: (_) async {}, now: () => now);
    final ledger = LotteryActionLedger(write: (_) async {
      if (++writes == 2) { saving.complete(); await release.future; }
    }, now: () => now);
    final executor = LotteryFollowExecutor(session: session, actions: ledger,
      references: LotteryFollowReferences(write: (_) async {}), now: () => now);
    final pending = executor.follow(plan: plan,
      grant: LotteryActionGrant(accountId: 1, runId: 'run', follow: true, isCurrent: () => current),
      allowed: () => true, checkActivity: (guarded) async {},
      readRelation: (guarded) async => LotteryRelationObservation.parse({'attribute': 0}, accountId: 1, targetUid: 4, at: now)!,
      send: (allowed) { expect(allowed(), true); sending.complete(); return response.future; });
    await sending.future; current = false;
    response.complete(LotteryActionState.confirmed); await saving.future;
    expect(session.busy, true); expect(ledger.busy, true);
    release.complete(); expect((await pending).state, LotteryActionState.confirmed);
    expect(ledger.entries.single.plan.accountId, 1); expect(session.busy, false);
  });
  test('preexisting or mismatched relations and reference save failure prevent sending', () async {
    for (final variant in [0, 1, 2]) {
      final session = LotterySession(persist: (_) async {}, now: () => now);
      final ledger = LotteryActionLedger(write: (_) async {}, now: () => now);
      final refs = LotteryFollowReferences(write: (_) async { throw StateError('disk'); });
      final executor = LotteryFollowExecutor(session: session, actions: ledger, references: refs, now: () => now);
      await expectLater(executor.follow(plan: plan,
        grant: LotteryActionGrant(accountId: 1, runId: 'run', follow: true, isCurrent: () => true),
        allowed: () => true, checkActivity: (guarded) async {},
        readRelation: (guarded) async => LotteryRelationObservation.parse({'attribute': variant == 0 ? 2 : 0},
          accountId: variant == 1 ? 9 : 1, targetUid: 4, at: now)!,
        send: (_) async => throw StateError('must not send')), throwsStateError);
      expect(ledger.entries, isEmpty); expect(session.busy, false);
    }
  });
}
