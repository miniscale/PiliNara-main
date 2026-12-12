import 'lottery_action_ledger.dart';
import 'lottery_follow_policy.dart';
import 'lottery_session.dart';

/// Share one instance with the activity/relation gateway for this execution.
/// Lazy sampling starts under the session gate, not during candidate discovery.
class LotteryFollowClock {
  LotteryFollowClock({required this.now});
  final DateTime Function() now;
  DateTime? _started, _latest;
  bool _invalidated = false;
  DateTime sample() {
    if (_invalidated) throw StateError('关注证据已失效');
    try {
      final at = now();
      final started = _started ??= at;
      if ((_latest != null && at.isBefore(_latest!)) ||
          at.difference(started) >= const Duration(seconds: 30)) {
        throw StateError('关注时钟回退或证据过期');
      }
      _latest = at;
      return at;
    } catch (_) {
      _invalidated = true;
      rethrow;
    }
  }
}

/// Runtime adapters repeat eligibility and share the execution clock; no live
/// transport or authorization is created here.
class LotteryFollowExecutor {
  LotteryFollowExecutor({required this.session, required this.actions,
    required this.references, required this.now});
  final LotterySession session;
  final LotteryActionLedger actions;
  final LotteryFollowReferences references;
  final DateTime Function() now;

  Future<LotteryActionEntry> follow({required LotteryActionPlan plan,
    required LotteryActionGrant grant, required bool Function() allowed,
    required Future<void> Function(bool Function() allowed) checkActivity,
    required Future<LotteryRelationObservation> Function(bool Function() allowed) readRelation,
    required Future<LotteryActionState> Function(bool Function() allowed) send}) {
    plan.validate();
    if (plan.action != LotteryActionKind.follow) throw ArgumentError('需要关注计划');
    final clock = LotteryFollowClock(now: now);
    var revoked = false;
    bool current() {
      if (revoked) return false;
      try {
        // Sample before AND after callbacks: nested permission observations may
        // advance the clock or observe a failure which must never be forgotten.
        clock.sample();
        final valid = grant.permits(plan) && allowed();
        final at = clock.sample();
        if (!valid || revoked || !plan.endsAt.isAfter(at.add(const Duration(seconds: 3)))) {
          revoked = true;
        }
      } catch (_) { revoked = true; }
      return !revoked;
    }
    void guard() {
      if (!current()) throw StateError('关注授权或证据已失效');
    }
    LotteryRelationObservation? observed;
    DateTime? activityCheckedAt;
    var existingIntent = false;
    bool activityFresh() {
      final at = clock.sample();
      final checked = activityCheckedAt;
      return checked != null && !at.isBefore(checked) &&
        at.difference(checked) < const Duration(seconds: 30);
    }
    bool fresh() {
      if (!current()) return false;
      try {
        if (!activityFresh() || observed?.fresh(clock.sample()) != true) revoked = true;
      } catch (_) { revoked = true; }
      return !revoked;
    }
    return session.executeAction(ledger: actions, plan: plan, grant: grant,
      allowed: () => existingIntent ? current() : fresh(), prepare: () async {
        guard();
        if (actions.storageFailed || references.storageFailed) throw StateError('关注存储不可用');
        // Refresh references even for an existing intent: deadlines can extend.
        existingIntent = actions.entries.any((entry) => entry.plan.key == plan.key);
        activityCheckedAt = clock.sample();
        await checkActivity(current); guard();
        if (existingIntent) {
          await references.track(LotteryFollowReference(accountId: plan.accountId,
            roomId: plan.roomId, lotteryId: plan.lotteryId, kind: plan.lotteryKind,
            targetUid: plan.targetUid, endsAt: plan.endsAt));
          guard();
          if (!activityFresh()) throw StateError('关注活动预检已过期');
          return;
        }
        final before = await readRelation(current); guard();
        observed = before;
        if (before.accountId != plan.accountId || before.targetUid != plan.targetUid ||
            !before.fresh(clock.sample()) || !before.canFollow) {
          throw StateError('关系不是新鲜且明确的未关注状态');
        }
        await references.track(LotteryFollowReference(accountId: plan.accountId,
          roomId: plan.roomId, lotteryId: plan.lotteryId, kind: plan.lotteryKind,
          targetUid: plan.targetUid, endsAt: plan.endsAt));
        guard();
        if (!fresh()) throw StateError('关注预检已过期');
      }, send: send);
  }
}
