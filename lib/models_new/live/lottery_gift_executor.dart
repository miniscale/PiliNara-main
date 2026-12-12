import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_gift_policy.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';

/// A runtime adapter supplies independently verified currency/conditions and
/// real joined/deadline evidence. This container does not establish that proof.
class LotteryGiftPreflight {
  const LotteryGiftPreflight({required this.observation, required this.detail});
  final LotteryGiftObservation observation;
  final LotteryJoinDetail detail;
}

/// Holds the same session gate throughout fresh preflight and dual-intent send.
/// Does not create currency proof, run permission, or a live transport.
class LotteryGiftExecutor {
  LotteryGiftExecutor({required this.session, required this.actions, required this.now});
  final LotterySession session;
  final LotteryActionLedger actions;
  final DateTime Function() now;

  Future<LotteryActionEntry> join({required LotteryGiftTarget expected,
    required LotteryGiftObservation initial, required LotteryActionGrant grant,
    required bool Function() allowed,
    required Future<LotteryGiftBalance> Function(bool Function() allowed) readWallet,
    required Future<LotteryGiftPreflight> Function(bool Function() allowed) refresh,
    required Future<LotteryPaidReceipt> Function(LotteryActionPlan plan, bool Function() allowed) send,
    bool enabled = false, bool ignoreGift = true}) async {
    if (!enabled || ignoreGift || !initial.target.same(expected)) {
      throw StateError('投喂被过滤或目标变化');
    }
    final plan = LotteryActionPlan(accountId: expected.accountId, roomId: expected.roomId,
      lotteryId: expected.lotteryId, lotteryKind: expected.kind, targetUid: expected.targetUid,
      action: LotteryActionKind.gift, endsAt: expected.endsAt, giftId: initial.giftId,
      quantity: initial.quantity, unitGold: initial.unitGold);
    plan.validate();
    LotteryGiftBalance? balance;
    LotteryGiftPreflight? checked;
    bool prepared = false;
    DateTime? latestAt;
    bool invalidated = false;
    // One monotonic history and a permanent failure latch per execution. Every
    // evidence age in a permission check uses the same clock sample.
    DateTime sample() {
      if (invalidated) throw StateError('投喂证据已失效');
      try {
        final at = now();
        if (latestAt != null && at.isBefore(latestAt!)) {
          throw StateError('投喂时钟回退');
        }
        latestAt = at;
        return at;
      } catch (_) {
        invalidated = true;
        rethrow;
      }
    }
    bool current() {
      if (invalidated) return false;
      try {
        final permitted = allowed() && grant.permits(plan);
        final at = sample();
        bool fresh(DateTime evidence) => !at.isBefore(evidence) &&
            at.difference(evidence) <= const Duration(seconds: 10);
        final valid = permitted && fresh(initial.checkedAt) &&
          fresh(initial.roomCheckedAt) && expected.endsAt.isAfter(at.add(const Duration(seconds: 3))) &&
          (!prepared || (balance != null && checked != null &&
            fresh(balance!.checkedAt) && fresh(checked!.observation.checkedAt) &&
            fresh(checked!.observation.roomCheckedAt)));
        if (!valid) invalidated = true;
        return !invalidated;
      } catch (_) {
        invalidated = true;
        return false;
      }
    }
    bool ready() => current();
    return session.executePaidJoin(ledger: actions, plan: plan, grant: grant,
      allowed: current, ready: ready, prepare: () async {
        if (!current()) throw StateError('投喂初次证据过期');
        balance = await readWallet(current);
        if (!current()) throw StateError('钱包读取期间授权或证据失效');
        checked = await refresh(current);
        if (!current()) throw StateError('投喂复核期间授权或证据失效');
        final decision = const LotteryGiftPolicy().evaluate(expected: expected,
          initial: initial, refreshed: checked!.observation, balance: balance,
          grant: grant, ledger: actions, now: sample(), enabled: enabled, ignoreGift: ignoreGift);
        if (!decision.allowed) throw StateError('投喂预检拒绝：${decision.reason}');
        prepared = true;
        return checked!.detail;
      }, send: (canSend) => send(plan, () => ready() && canSend()));
  }
}
