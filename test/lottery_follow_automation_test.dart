import 'dart:async';
import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_eligibility.dart';
import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_automation.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_join_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_executor.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_policy.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:flutter_test/flutter_test.dart';

final _at = DateTime.utc(2026, 12, 11);
LotteryActionPlan _plan({int account = 1, int room = 2, int id = 3,
  int target = 4, String kind = '天选', LotteryActionKind action = LotteryActionKind.follow,
  DateTime? end}) => LotteryActionPlan(accountId: account, roomId: room,
    lotteryId: id, lotteryKind: kind, targetUid: target, action: action,
    endsAt: end ?? _at.add(const Duration(minutes: 10)));

class _Run {
  _Run({int random = 60, int urgent = 30, int capacity = 200, int attempts = 200,
    int delay = 60}) {
    queue = LotteryFollowAutomationQueue(randomSeconds: random, urgentSeconds: urgent,
      capacity: capacity, maxAttempts: attempts, chooseDelay: (max) {
        expect(max, random); samples++; return delay;
      });
  }
  late LotteryFollowAutomationQueue queue;
  var clock = _at;
  bool current = true, allowed = true, busy = false;
  int samples = 0;
  final actions = <String>{};
  final participations = <String>{};
  final dispatched = <LotteryFollowAutomationTask>[];
  final errors = <Object>[];
  LotteryActionGrant grant({String runId = 'run', int account = 1, bool follow = true}) =>
    LotteryActionGrant(accountId: account, runId: runId, follow: follow, isCurrent: () => current);
  LotteryFollowQueueOffer offer(LotteryActionPlan plan, {int requested = 20,
    bool enabled = true, DateTime? published,
    LotteryFollowJoinTarget target = LotteryFollowJoinTarget.anchor}) => queue.offer(requestedRoomId: requested,
      plan: plan, target: target, enabled: enabled, now: clock, actionRecorded: actions.contains,
      participated: participations.contains, publishedAt: published);
  Future<void> tick({Future<void> Function(LotteryFollowAutomationTask,
    LotteryActionGrant, bool Function())? dispatch,
    void Function(LotteryFollowAutomationTask, Object)? onError}) => queue.run(
      now: () => clock, allowed: () => allowed, busy: () => busy,
      actionRecorded: actions.contains, participated: participations.contains,
      dispatch: dispatch ?? (task, grant, allowed) async {
        expect(allowed(), true); expect(grant.permits(task.plan), true); dispatched.add(task);
      }, onError: onError ?? (task, error) => errors.add(error));
}

void main() {
  test('explicit identity candidates cannot exhaust discovery or delay a later follow read', () {
    final budget = LotteryFollowDiscoveryBudget();
    final reads = <int>[];
    for (var id = 1; id <= 201; id++) {
      final lottery = LiveLottery.anchor({'id': id, 'join_type': 0,
        'require_type': id == 201 ? 1 : [2, 3, 5][id % 3]});
      final at = _at.add(Duration(seconds: (id - 1) * 5));
      if (budget.reserveCandidate('2:天选:$id', lottery, at)) reads.add(id);
      if (id <= 200) {
        expect(budget.attempts, 0);
        expect(budget.ready(at), true);
        expect(LotteryEligibilityDiagnosis.diagnose(lottery.identityCondition!).status,
          LotteryEligibilityStatus.unknown);
      }
    }
    expect(reads, [201]);
    expect(budget.attempts, 1);
    expect(budget.ready(_at.add(const Duration(seconds: 1000))), false);
  });

  test('identity admission preserves unknowns, red pockets and reservation protections', () {
    final candidates = [
      for (final fields in <Map<String, Object?>>[
        {}, {'require_type': null}, {'require_type': 99},
        {'require_type': 2, 'requireType': 3},
        {'require_type': 5, 'requireType': null},
        {'require_type': 1},
      ]) LiveLottery.anchor({'id': 1, 'join_type': 0, ...fields}),
      LiveLottery.redPocket({'lot_id': 1, 'rp_type': 0,
        'join_requirement': 1, 'receive_type': 0}),
      const LiveLottery(id: 1, kind: '天选', prize: '', requirement: ''),
    ];
    for (final lottery in candidates) {
      final budget = LotteryFollowDiscoveryBudget(limit: 2);
      expect(budget.reserveCandidate('first', lottery, _at), true);
      expect(budget.reserveCandidate('first', lottery, _at.add(const Duration(seconds: 5))), false);
      expect(budget.reserveCandidate('second', lottery, _at), false);
      expect(budget.reserveCandidate('second', lottery, _at.subtract(const Duration(seconds: 1))), false);
      expect(budget.reserveCandidate('second', lottery, _at.add(const Duration(seconds: 5))), true);
      expect(budget.reserveCandidate('third', lottery, _at.add(const Duration(seconds: 10))), false);
      expect(budget.attempts, 2);
    }
  });

  test('explicit identity filtering precedes malformed threshold and budget reservation', () {
    for (final type in [2, 3, 5]) {
      for (final fields in <Map<String, Object?>>[
        {}, {'require_value': null}, {'require_value': -1},
        {'require_value': 1, 'requireValue': 2},
      ]) {
        final budget = LotteryFollowDiscoveryBudget();
        final lottery = LiveLottery.anchor({'id': 1, 'join_type': 0,
          'require_type': type, ...fields});
        expect(budget.reserveCandidate('same', lottery, _at), false);
        expect(budget.attempts, 0);
        final follow = LiveLottery.anchor({'id': 1, 'join_type': 0, 'require_type': 1});
        expect(budget.reserveCandidate('same', follow, _at), true);
      }
    }
  });
  for (final target in [LotteryFollowJoinTarget.redPocketAnchor, LotteryFollowJoinTarget.redPocketSender]) {
    test('red target $target is explicit, fresh type bound and dispatchable', () async {
      final run = _Run(delay: 0); run.queue.arm(run.grant());
      final plan = _plan(kind: '人气红包');
      expect(run.offer(plan, target: target), LotteryFollowQueueOffer.queued);
      final task = run.queue.pending.single;
      expect(task.target, target); expect(task.supportedTarget, true);
      expect(task.matchesFreshPlan(plan), false);
      expect(task.matchesFreshPlan(plan, freshTarget: target), true);
      final other = target == LotteryFollowJoinTarget.redPocketAnchor
        ? LotteryFollowJoinTarget.redPocketSender : LotteryFollowJoinTarget.redPocketAnchor;
      expect(task.matchesFreshPlan(plan, freshTarget: other), false);
      expect(task.matchesFreshPlan(_plan(kind: '人气红包', target: 99), freshTarget: target), false);
      await run.tick(); expect(run.dispatched.single.target, target);
      expect(run.offer(plan, target: target), LotteryFollowQueueOffer.remembered);
    });
  }
  test('kind and follow target must agree before admission', () {
    final run = _Run(delay: 0); run.queue.arm(run.grant());
    for (final target in [LotteryFollowJoinTarget.redPocketAnchor, LotteryFollowJoinTarget.redPocketSender]) {
      expect(run.offer(_plan(), target: target), LotteryFollowQueueOffer.unsafe);
    }
    expect(run.offer(_plan(kind: '人气红包')), LotteryFollowQueueOffer.unsafe);
    expect(run.offer(_plan(kind: 'other'), target: LotteryFollowJoinTarget.redPocketSender), LotteryFollowQueueOffer.unsafe);
    expect(run.queue.pending, isEmpty); expect(run.samples, 0);
  });
  test('same uid with changed red target type withdraws and cannot be substituted', () async {
    final run = _Run(delay: 0); run.queue.arm(run.grant());
    final plan = _plan(kind: '人气红包');
    expect(run.offer(plan, target: LotteryFollowJoinTarget.redPocketSender), LotteryFollowQueueOffer.queued);
    expect(run.offer(plan, target: LotteryFollowJoinTarget.redPocketAnchor), LotteryFollowQueueOffer.unsafe);
    expect(run.queue.pending, isEmpty);
    for (final target in [LotteryFollowJoinTarget.redPocketSender, LotteryFollowJoinTarget.redPocketAnchor]) {
      expect(run.offer(plan, target: target), LotteryFollowQueueOffer.remembered);
    }
    await run.tick(); expect(run.dispatched, isEmpty);
  });
  test('same room and lottery id across kinds remain independent in queue and record lookup', () async {
    final run = _Run(delay: 0); run.queue.arm(run.grant());
    final anchor = _plan(); final red = _plan(kind: '人气红包');
    run.actions.add(anchor.key); run.participations.add('1:2:天选:3');
    expect(run.offer(anchor), LotteryFollowQueueOffer.recorded);
    expect(run.offer(red, target: LotteryFollowJoinTarget.redPocketSender), LotteryFollowQueueOffer.queued);
    await run.tick(); expect(run.dispatched.single.key, red.key);
    run.queue.arm(run.grant(runId: 'second')); run.actions.clear(); run.participations.clear();
    expect(run.offer(anchor), LotteryFollowQueueOffer.queued);
    expect(run.offer(red, target: LotteryFollowJoinTarget.redPocketSender), LotteryFollowQueueOffer.queued);
    run.participations.add('1:2:人气红包:3');
    await run.tick(); expect(run.dispatched.last.key, anchor.key);
    await run.tick(); expect(run.dispatched.length, 2); expect(run.queue.pending, isEmpty);
  });
  test('discovery reserves kind-specific identities without extending the total budget', () {
    final budget = LotteryFollowDiscoveryBudget(limit: 2);
    expect(budget.reserve('2:天选:3', _at), true);
    expect(budget.reserve('2:人气红包:3', _at), false);
    expect(budget.reserve('2:人气红包:3', _at.add(const Duration(seconds: 5))), true);
    expect(budget.reserve('2:天选:4', _at.add(const Duration(seconds: 10))), false);
    expect(budget.attempts, 2);
  });
  for (final scenario in ['confirmed', 'cancel-during-save', 'late-response', 'save-failed']) {
    test('queue and shared follow executor preserve durable boundaries: $scenario', () async {
      final run = _Run(delay: 0)..queue.arm(LotteryActionGrant(
        accountId: 1, runId: 'flow', follow: true, isCurrent: () => true));
      final session = LotterySession(persist: (_) async {}, now: () => run.clock);
      var saves = 0, sends = 0;
      final actions = LotteryActionLedger(now: () => run.clock, write: (_) async {
        saves++;
        if (saves == 1 && scenario == 'cancel-during-save') run.allowed = false;
        if (scenario == 'save-failed') throw StateError('disk unavailable');
      });
      final references = LotteryFollowReferences(write: (_) async {});
      final executor = LotteryFollowExecutor(session: session, actions: actions,
        references: references, now: () => run.clock);
      run.offer(_plan());
      await run.tick(dispatch: (task, grant, allowed) async {
        expect(task.matchesFreshPlan(_plan()), true);
        final result = await executor.follow(plan: _plan(), grant: grant, allowed: allowed,
          checkActivity: (guarded) async { expect(session.busy, true); },
          readRelation: (guarded) async => LotteryRelationObservation.parse({'attribute': 0},
            accountId: 1, targetUid: 4, at: run.clock)!,
          send: (sendAllowed) async {
            expect(session.busy, true);
            expect(actions.entries.single.state, LotteryActionState.intent);
            expect(sendAllowed(), true);
            sends++;
            if (scenario == 'late-response') { run.allowed = false; run.queue.disarm(); }
            return LotteryActionState.confirmed;
          });
        expect(result.state, scenario == 'cancel-during-save'
          ? LotteryActionState.unknown : LotteryActionState.confirmed);
      });
      expect(sends, scenario == 'confirmed' || scenario == 'late-response' ? 1 : 0);
      expect(session.busy, false); expect(run.queue.running, false);
      expect(actions.entries.length, 1);
      if (scenario == 'save-failed') expect(actions.storageFailed, true);
      if (scenario == 'late-response') {
        expect(actions.entries.single.state, LotteryActionState.confirmed);
        expect(actions.entries.single.plan.accountId, 1);
      }
      await run.tick();
      expect(sends, scenario == 'confirmed' || scenario == 'late-response' ? 1 : 0);
      expect(run.dispatched, isEmpty);
    });
  }
  test('discovery reserves before reads, throttles and never retries failed identities', () {
    final budget = LotteryFollowDiscoveryBudget(limit: 2);
    expect(budget.reserve('2:3', _at), true);
    expect(budget.reserve('2:3', _at.add(const Duration(seconds: 5))), false);
    expect(budget.reserve('2:4', _at.add(const Duration(seconds: 4))), false);
    expect(budget.reserve('2:4', _at.add(const Duration(seconds: 5))), true);
    expect(budget.reserve('2:5', _at.add(const Duration(days: 1))), false);
    expect(budget.attempts, 2);
  });
  test('discovery rollback does not bypass cooldown and a new run has a new budget', () {
    final budget = LotteryFollowDiscoveryBudget();
    expect(budget.reserve('2:3', _at), true);
    expect(budget.reserve('2:4', _at.subtract(const Duration(days: 1))), false);
    expect(budget.reserve('2:4', _at.add(const Duration(seconds: 5))), true);
    expect(LotteryFollowDiscoveryBudget().reserve('2:3', _at), true);
  });
  test('discovery bounds and malformed keys cannot consume or expand the read budget', () {
    expect(() => LotteryFollowDiscoveryBudget(limit: 0), throwsArgumentError);
    expect(() => LotteryFollowDiscoveryBudget(limit: 1001), throwsArgumentError);
    expect(() => LotteryFollowDiscoveryBudget(interval: Duration.zero), throwsArgumentError);
    final budget = LotteryFollowDiscoveryBudget();
    expect(budget.reserve('', _at), false);
    expect(budget.reserve('a' * 201, _at), false);
    expect(budget.attempts, 0);
  });
  test('dispatch binds all queued identities and the exact deadline, including timezone equivalence', () {
    final task = LotteryFollowAutomationTask(requestedRoomId: 20,
      plan: _plan(), scheduledAt: _at);
    expect(task.matchesFreshPlan(_plan(end: task.plan.endsAt.toLocal())), true);
    for (final changed in [
      _plan(account: 10), _plan(room: 20), _plan(id: 30), _plan(target: 40),
      _plan(kind: '人气红包'), _plan(action: LotteryActionKind.unfollow),
      _plan(end: task.plan.endsAt.add(const Duration(milliseconds: 1))),
      _plan(target: 0),
    ]) { expect(task.matchesFreshPlan(changed), false); }
  });
  test('defaults closed, grants require explicit follow and a valid identity', () async {
    final run = _Run();
    expect(run.queue.authorized, false);
    expect(run.offer(_plan()), LotteryFollowQueueOffer.disabled);
    expect(run.samples, 0);
    for (final grant in [run.grant(follow: false), run.grant(account: 0),
      run.grant(account: 9007199254740992), run.grant(runId: ''), run.grant(runId: 'bad run')]) {
      expect(() => run.queue.arm(grant), throwsStateError);
    }
    await run.tick(); expect(run.dispatched, isEmpty);
    run.queue.arm(run.grant()); expect(run.queue.authorized, true);
  });
  test('validates scheduler bounds before admission', () {
    for (final create in <void Function()>[
      () => _Run(random: -1), () => _Run(random: 3601),
      () => _Run(urgent: 4), () => _Run(urgent: 121),
      () => _Run(capacity: 0), () => _Run(capacity: 1001),
      () => _Run(attempts: 0), () => _Run(attempts: 2001),
    ]) {
      expect(create, throwsArgumentError);
    }
    expect(() => _Run(random: 3600, urgent: 120, capacity: 1000, attempts: 2000), returnsNormally);
  });
  test('random wait sampled once across alias and deadline updates', () async {
    final run = _Run()..queue.arm(LotteryActionGrant(accountId: 1, runId: 'explicit', follow: true, isCurrent: () => true));
    expect(run.offer(_plan()), LotteryFollowQueueOffer.queued);
    final due = run.queue.pending.single.scheduledAt;
    run.clock = _at.add(const Duration(seconds: 10));
    expect(run.offer(_plan(end: _at.add(const Duration(minutes: 20))), requested: 200), LotteryFollowQueueOffer.updated);
    expect(run.samples, 1); expect(run.queue.pending.length, 1);
    expect(run.queue.pending.single.scheduledAt, due);
    expect(run.queue.pending.single.requestedRoomId, 200);
    expect(run.queue.pending.single.key, '1:2:天选:3:follow');
    await run.tick(); expect(run.dispatched, isEmpty);
    run.clock = due; await run.tick(); expect(run.dispatched.length, 1);
  });
  test('publication is used only on first offer, future publication cannot defer wait', () {
    final run = _Run(); run.queue.arm(run.grant());
    final past = _at.subtract(const Duration(seconds: 30));
    run.offer(_plan(), published: past);
    expect(run.queue.pending.single.scheduledAt, _at.add(const Duration(seconds: 30)));
    run.offer(_plan(), published: _at.add(const Duration(hours: 1)));
    expect(run.queue.pending.single.scheduledAt, _at.add(const Duration(seconds: 30)));
    run.offer(_plan(id: 5), published: _at.add(const Duration(hours: 1)));
    expect(run.queue.pending.last.scheduledAt, _at.add(const Duration(seconds: 60)));
  });
  test('persistent actions and participation records block both admission and dispatch', () async {
    final run = _Run(delay: 0); run.queue.arm(run.grant());
    final a = _plan(); final b = _plan(id: 5); final c = _plan(id: 6);
    run.actions.add(a.key); run.participations.add('1:2:天选:5');
    expect(run.offer(a), LotteryFollowQueueOffer.recorded);
    expect(run.offer(b), LotteryFollowQueueOffer.recorded);
    expect(run.offer(c), LotteryFollowQueueOffer.queued);
    run.participations.add('1:2:天选:6');
    await run.tick(); expect(run.dispatched, isEmpty); expect(run.queue.pending, isEmpty);
    expect(run.offer(c), LotteryFollowQueueOffer.recorded);
    run.participations.clear();
    expect(run.offer(c), LotteryFollowQueueOffer.remembered);
    final d = _plan(id: 7); run.offer(d); run.actions.add(d.key);
    await run.tick(); expect(run.dispatched, isEmpty);
  });
  test('unsupported plans unknown deadlines and mismatched accounts never queue', () {
    final run = _Run(); run.queue.arm(run.grant());
    for (final plan in [
      _plan(account: 2), _plan(room: 0), _plan(id: 0), _plan(target: 0),
      _plan(kind: '人气红包'), _plan(action: LotteryActionKind.unfollow),
      _plan(action: LotteryActionKind.gift),
      _plan(end: DateTime.fromMillisecondsSinceEpoch(0)),
      _plan(end: _at.add(const Duration(seconds: 3))),
    ]) {
      expect(run.offer(plan), LotteryFollowQueueOffer.unsafe);
    }
    expect(run.offer(_plan(), requested: 0), LotteryFollowQueueOffer.unsafe);
    expect(run.queue.pending, isEmpty); expect(run.samples, 0);
  });
  test('changed target withdraws pending work and memory blocks substitution', () async {
    final run = _Run(delay: 0); run.queue.arm(run.grant());
    run.offer(_plan());
    expect(run.offer(_plan(target: 8)), LotteryFollowQueueOffer.unsafe);
    expect(run.queue.pending, isEmpty);
    expect(run.offer(_plan()), LotteryFollowQueueOffer.remembered);
    expect(run.offer(_plan(target: 8)), LotteryFollowQueueOffer.remembered);
    await run.tick(); expect(run.dispatched, isEmpty);
  });
  test('thirty-second urgency prioritizes deadlines over normal due work, one per tick', () async {
    final run = _Run(); run.queue.arm(run.grant());
    run.offer(_plan(id: 1), published: _at.subtract(const Duration(seconds: 60)));
    run.offer(_plan(id: 2, end: _at.add(const Duration(seconds: 30))));
    run.offer(_plan(id: 3, end: _at.add(const Duration(seconds: 20))));
    run.offer(_plan(id: 4, end: _at.add(const Duration(seconds: 31))));
    await run.tick(); expect(run.dispatched.map((t) => t.plan.lotteryId), [3]);
    await run.tick(); expect(run.dispatched.map((t) => t.plan.lotteryId), [3, 2]);
    await run.tick(); expect(run.dispatched.map((t) => t.plan.lotteryId), [3, 2, 1]);
    await run.tick(); expect(run.dispatched.length, 3);
    expect(run.queue.pending.single.plan.lotteryId, 4);
  });
  test('expired tasks are removed while retaining memory', () async {
    final run = _Run(); run.queue.arm(run.grant());
    run.offer(_plan(end: _at.add(const Duration(seconds: 4))));
    run.clock = _at.add(const Duration(seconds: 1));
    await run.tick(); expect(run.queue.pending, isEmpty); expect(run.dispatched, isEmpty);
    expect(run.offer(_plan()), LotteryFollowQueueOffer.remembered);
  });
  test('same shared busy gate checked before admission and immediately before dispatch', () async {
    final run = _Run(delay: 0); run.queue.arm(run.grant()); run.offer(_plan());
    run.busy = true; await run.tick(); expect(run.queue.attempts, 0);
    var checks = 0;
    await run.queue.run(now: () => run.clock, allowed: () => true,
      busy: () => ++checks == 2, actionRecorded: (_) => false, participated: (_) => false,
      dispatch: (_, grant, allowed) async => fail('busy at dispatch'), onError: (_, error) => fail('$error'));
    expect(run.queue.pending.length, 1); expect(run.queue.running, false); expect(run.queue.attempts, 0);
    run.busy = false; await run.tick(); expect(run.dispatched.length, 1);
  });
  test('discovery checking pauses through busy without revoking the run or consuming budgets', () async {
    // Model composition for the page wiring, not a Widget/Timer execution test.
    final run = _Run(delay: 0);
    final grant = run.grant();
    run.queue.arm(grant);
    final discovery = LotteryFollowDiscoveryBudget();
    expect(discovery.reserve('2:天选:3', run.clock), true);
    expect(run.offer(_plan()), LotteryFollowQueueOffer.queued);
    expect(run.offer(_plan(id: 5)), LotteryFollowQueueOffer.queued);
    final pendingKeys = run.queue.pending.map((task) => task.key).toList();
    var checking = true;
    Future<void> tick() => run.queue.run(
      now: () => run.clock,
      allowed: () => run.allowed,
      busy: () => checking || run.busy,
      actionRecorded: run.actions.contains,
      participated: run.participations.contains,
      dispatch: (task, capturedGrant, allowed) async {
        expect(checking, false);
        expect(identical(capturedGrant, grant), true);
        expect(allowed(), true);
        run.dispatched.add(task);
      },
      onError: (_, error) => run.errors.add(error),
    );
    for (var tickIndex = 0; tickIndex < 3; tickIndex++) {
      await tick();
      expect(run.queue.authorized, true);
      expect(run.queue.pending.map((task) => task.key).toList(), pendingKeys);
      expect(run.queue.attempts, 0);
      expect(run.queue.running, false);
      expect(run.dispatched, isEmpty);
      expect(discovery.attempts, 1);
      expect(discovery.reserve('2:天选:3', run.clock), false);
      run.clock = run.clock.add(const Duration(seconds: 5));
    }
    checking = false;
    await tick();
    expect(run.dispatched, hasLength(1));
    expect(run.queue.pending, hasLength(1));
    expect(run.queue.attempts, 1);
    expect(discovery.attempts, 1);
    expect(run.offer(_plan()), LotteryFollowQueueOffer.remembered);
    // Genuine authorization loss must still revoke even during checking.
    checking = true;
    run.allowed = false;
    await tick();
    expect(run.queue.authorized, false);
    expect(run.queue.pending, isEmpty);
    checking = false;
    run.allowed = true;
    await tick();
    expect(run.queue.authorized, false);
    expect(run.dispatched, hasLength(1));
    expect(run.errors, isEmpty);
  });
  test('reentrant ticks cannot dispatch while accepted callback is in flight', () async {
    final run = _Run(delay: 0); run.queue.arm(run.grant()); run.offer(_plan()); run.offer(_plan(id: 5));
    final waiting = Completer<void>();
    final first = run.tick(dispatch: (task, grant, allowed) async {
      run.dispatched.add(task); await waiting.future; expect(allowed(), true);
    });
    expect(run.queue.running, true); await run.tick();
    expect(run.dispatched.length, 1); expect(run.queue.attempts, 1);
    waiting.complete(); await first; expect(run.queue.running, false);
    await run.tick(); expect(run.dispatched.length, 2);
  });
  test('failures report once and retain prevents rediscovery retries', () async {
    final run = _Run(delay: 0); run.queue.arm(run.grant());
    run.offer(_plan()); run.offer(_plan(id: 5));
    await run.tick(dispatch: (_, grant, allowed) async => throw StateError('unknown delivery'));
    expect(run.errors.length, 1); expect(run.queue.running, false); expect(run.queue.attempts, 1);
    expect(run.offer(_plan()), LotteryFollowQueueOffer.remembered);
    run.queue.retain((_) => false);
    expect(run.offer(_plan(id: 5)), LotteryFollowQueueOffer.remembered);
    await run.tick(); expect(run.queue.attempts, 1);
  });
  test('capacity attempts and remembered set have independent finite limits', () async {
    final run = _Run(capacity: 1, attempts: 2, delay: 0); run.queue.arm(run.grant());
    expect(run.offer(_plan()), LotteryFollowQueueOffer.queued);
    expect(run.offer(_plan(id: 4)), LotteryFollowQueueOffer.full);
    await run.tick(); expect(run.queue.attempts, 1);
    expect(run.offer(_plan(id: 4)), LotteryFollowQueueOffer.queued);
    await run.tick(); expect(run.queue.attempts, 2);
    expect(run.offer(_plan(id: 5)), LotteryFollowQueueOffer.queued);
    await run.tick(); expect(run.dispatched.length, 2); expect(run.queue.pending.length, 1);
    run.queue.retain((_) => false);
    expect(run.offer(_plan(id: 6)), LotteryFollowQueueOffer.full);
    expect(run.samples, 3);
  });
  test('bad random delay never admits a task or consumes an attempt', () {
    for (final delay in [-1, 61]) {
      final run = _Run(delay: delay); run.queue.arm(run.grant());
      expect(() => run.offer(_plan()), throwsStateError);
      expect(run.queue.pending, isEmpty); expect(run.queue.attempts, 0);
    }
  });
  test('observed grant revocation is latched and same grant cannot be rearmed', () async {
    final run = _Run(delay: 0); final grant = run.grant();
    run.queue.arm(grant); run.offer(_plan());
    run.current = false; expect(run.queue.authorized, false);
    run.current = true; expect(run.queue.authorized, false);
    expect(() => run.queue.arm(grant), throwsStateError);
    expect(run.queue.pending, isEmpty); await run.tick(); expect(run.dispatched, isEmpty);
    run.queue.arm(run.grant(runId: 'new')); expect(run.queue.authorized, true);
  });
  test('invalid initial grant and thrown permission callback cannot revive same instance', () {
    final run = _Run(); final grant = run.grant(); run.current = false;
    expect(() => run.queue.arm(grant), throwsStateError);
    run.current = true; expect(() => run.queue.arm(grant), throwsStateError);
    final throwing = LotteryActionGrant(accountId: 1, runId: 'throw', follow: true,
      isCurrent: () => throw StateError('revoked'));
    expect(() => run.queue.arm(throwing), throwsStateError);
  });
  test('run allowed cancellation is latched even if the callback later becomes true', () async {
    final run = _Run(delay: 0); final grant = run.grant();
    run.queue.arm(grant); run.offer(_plan());
    run.allowed = false; await run.tick(); expect(run.queue.authorized, false);
    run.allowed = true; await run.tick(); expect(run.dispatched, isEmpty); expect(run.queue.pending, isEmpty);
    expect(() => run.queue.arm(grant), throwsStateError);
  });
  test('deduplication read errors release running without dispatch or consuming attempts', () async {
    for (final actionRead in [true, false]) {
      final run = _Run(delay: 0); run.queue.arm(run.grant()); run.offer(_plan());
      bool read(String key, bool action) {
        if (action == actionRead) throw StateError('record store unavailable');
        return false;
      }
      await expectLater(run.queue.run(now: () => run.clock, allowed: () => true,
        busy: () => false, actionRecorded: (key) => read(key, true),
        participated: (key) => read(key, false),
        dispatch: (_, grant, allowed) async => fail('must not dispatch after read failure'),
        onError: (_, error) => fail('read errors propagate to caller')), throwsStateError);
      expect(run.queue.running, false); expect(run.queue.attempts, 0);
      expect(run.queue.pending.length, 1); expect(run.dispatched, isEmpty);
      await run.tick(); expect(run.dispatched.length, 1);
    }
  });
  test('stop during dispatch invalidates supplied callback and suppresses late failure', () async {
    final run = _Run(delay: 0); run.queue.arm(run.grant()); run.offer(_plan());
    final waiting = Completer<void>(); late bool Function() captured;
    final pending = run.tick(dispatch: (task, grant, allowed) async {
      captured = allowed; await waiting.future; throw StateError('late error');
    });
    expect(captured(), true); run.queue.disarm(); expect(captured(), false);
    expect(run.queue.running, true); waiting.complete(); await pending;
    expect(run.errors, isEmpty); expect(run.queue.running, false); expect(run.queue.authorized, false);
  });
  test('new run while old work drains cannot overlap or receive old failure feedback', () async {
    final run = _Run(delay: 0); final oldGrant = run.grant(); run.queue.arm(oldGrant); run.offer(_plan());
    final waiting = Completer<void>(); late bool Function() captured;
    final pending = run.tick(dispatch: (task, grant, allowed) async {
      expect(identical(grant, oldGrant), true); captured = allowed;
      await waiting.future; throw StateError('old run failed');
    });
    final newGrant = run.grant(runId: 'new'); run.queue.arm(newGrant); run.offer(_plan(id: 5));
    expect(captured(), false); expect(run.queue.running, true);
    await run.tick(); expect(run.dispatched, isEmpty); expect(run.queue.attempts, 0);
    waiting.complete(); await pending;
    expect(run.errors, isEmpty); expect(run.queue.authorized, true); expect(run.queue.pending.length, 1);
    await run.tick(dispatch: (task, grant, allowed) async {
      expect(identical(grant, newGrant), true); expect(allowed(), true); run.dispatched.add(task);
    });
    expect(run.dispatched.single.plan.lotteryId, 5); expect(run.queue.attempts, 1);
  });
  for (final boundary in ['activity', 'relation', 'reference-save']) {
    for (final transition in ['stop', 'restart-account', 'room-generation']) {
      test('executor cancels $transition while awaiting $boundary without retry', () async {
        final run = _Run(delay: 0); run.queue.arm(run.grant());
        final plan = _plan(); run.offer(plan);
        final entered = Completer<void>(), release = Completer<void>();
        var roomGeneration = 0, actionWrites = 0, sends = 0;
        var activityReads = 0, relationReads = 0, referenceWrites = 0;
        Future<void> pause(String stage) async {
          if (stage != boundary) return;
          entered.complete();
          await release.future;
        }
        final session = LotterySession(persist: (_) async {}, now: () => run.clock);
        final actions = LotteryActionLedger(now: () => run.clock,
          write: (_) async { actionWrites++; });
        final references = LotteryFollowReferences(write: (_) async {
          referenceWrites++; await pause('reference-save');
        });
        final executor = LotteryFollowExecutor(session: session, actions: actions,
          references: references, now: () => run.clock);
        late bool Function() captured;
        final pending = run.tick(dispatch: (task, grant, allowed) async {
          final generation = roomGeneration;
          // The runtime binds room generation in addition to queue/run identity.
          captured = () => allowed() && roomGeneration == generation;
          await executor.follow(plan: task.plan, grant: grant, allowed: captured,
            checkActivity: (guarded) async { activityReads++; await pause('activity'); },
            readRelation: (guarded) async {
              relationReads++; await pause('relation');
              return LotteryRelationObservation.parse({'attribute': 0},
                accountId: task.plan.accountId, targetUid: task.plan.targetUid, at: run.clock)!;
            }, send: (_) async { sends++; return LotteryActionState.confirmed; });
        });
        await entered.future;
        expect(captured(), true); expect(session.busy, true);
        expect(run.queue.running, true); expect(run.queue.attempts, 1);
        if (transition == 'room-generation') {
          roomGeneration++;
        } else {
          run.queue.disarm();
          if (transition == 'restart-account') {
            run.queue.arm(run.grant(runId: 'second-account', account: 2));
            expect(run.offer(_plan(account: 2, id: 5)), LotteryFollowQueueOffer.queued);
          }
        }
        expect(captured(), false);
        await run.tick(); // An old executor still holds both gates until drained.
        expect(run.dispatched, isEmpty); expect(session.busy, true);
        release.complete(); await pending;
        expect(sends, 0); expect(actionWrites, 0); expect(actions.entries, isEmpty);
        expect(activityReads, 1);
        expect(relationReads, boundary == 'activity' ? 0 : 1);
        expect(referenceWrites, boundary == 'reference-save' ? 1 : 0);
        expect(references.entries.length, referenceWrites);
        expect(references.busy, false); expect(session.busy, false);
        expect(run.queue.running, false);
        if (transition == 'room-generation') {
          expect(run.errors, hasLength(1));
          expect(run.queue.authorized, true);
          expect(run.offer(plan), LotteryFollowQueueOffer.remembered);
          await run.tick(); expect(run.queue.attempts, 1);
        } else {
          expect(run.errors, isEmpty); // Old cancellation cannot report into a new run.
          expect(run.queue.authorized, transition == 'restart-account');
          if (transition == 'restart-account') {
            expect(run.queue.attempts, 0);
            expect(run.queue.pending.single.plan.accountId, 2);
            await run.tick();
            expect(run.dispatched.single.plan.accountId, 2);
            expect(run.queue.attempts, 1);
            expect(captured(), false);
          } else {
            expect(run.queue.pending, isEmpty);
          }
        }
      });
    }
  }
  test('dispatch refresh cancellation and throwing error reporter always release running', () async {
    final run = _Run(delay: 0); run.queue.arm(run.grant()); run.offer(_plan());
    var freshReads = 0, sends = 0;
    await run.tick(dispatch: (task, grant, allowed) async {
      freshReads++; run.current = false;
      if (allowed()) sends++;
      throw StateError('fresh candidate rejected');
    });
    expect(freshReads, 1); expect(sends, 0); expect(run.errors, isEmpty); expect(run.queue.running, false);
    run.current = true; run.queue.arm(run.grant(runId: 'new')); run.offer(_plan(id: 5));
    await expectLater(run.tick(dispatch: (_, grant, allowed) async => throw StateError('rejected'),
      onError: (_, error) => throw StateError('report failed')), throwsStateError);
    expect(run.queue.running, false); expect(run.queue.attempts, 1);
  });
}
