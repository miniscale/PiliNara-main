import 'lottery_action_ledger.dart';
import 'lottery_gift_policy.dart';
import 'lottery_response.dart';
import 'lottery_session.dart';

/// Captured-account transport. A gift is part of ONE Anchor/Join request,
/// never a separate gift-send request or a fallback free participation.
abstract interface class LotteryGiftTransport {
  Future<Map<String, dynamic>> readGiftWallet({required bool Function() allowed});
  Future<Object?> joinAnchorGift(LotteryActionPlan plan, {required bool Function() allowed});
}

class LotteryGiftGateway {
  LotteryGiftGateway({required this.accountId, required this.transport,
    required this.isCurrent, required this.now});
  final int accountId;
  final LotteryGiftTransport transport;
  final bool Function() isCurrent;
  final DateTime Function() now;

  bool _allowed(bool Function() allowed) {
    try {
      return accountId > 0 && accountId <= 9007199254740991 && isCurrent() && allowed();
    } catch (_) { return false; }
  }

  /// Currency proof must come from the adapter's independently verified source.
  /// A successful wallet response or a field named gold does not grant it.
  Future<LotteryGiftBalance> wallet({required bool Function() allowed,
    LotteryGiftCurrency currency = LotteryGiftCurrency.unknown}) async {
    if (!_allowed(allowed)) throw StateError('钱包账号或授权已失效');
    final started = now();
    final data = await transport.readGiftWallet(allowed: () => _allowed(allowed));
    final at = now();
    if (!_allowed(allowed) || at.isBefore(started) ||
        at.difference(started) > const Duration(seconds: 10)) {
      throw StateError('钱包响应已取消或过期');
    }
    final balance = LotteryGiftBalance.parse(data, accountId: accountId,
      checkedAt: started, currency: currency);
    if (balance == null) throw StateError('钱包金额或币种未知');
    return balance;
  }

  /// Called ONLY by the dual-intent session coordinator after preflight and
  /// durable writes. allowed must include quote/wallet freshness and grant.
  Future<LotteryPaidReceipt> submit(LotteryActionPlan plan, {
    required bool Function() allowed}) async {
    plan.validate();
    bool current() => _allowed(allowed) &&
        plan.endsAt.isAfter(now().add(const Duration(seconds: 3)));
    if (plan.accountId != accountId || plan.action != LotteryActionKind.gift || !current()) {
      throw StateError('付费计划身份或授权无效');
    }
    final raw = await transport.joinAnchorGift(plan, allowed: current);
    // Preserve late receipts under original identity. No charge wire evidence
    // has been established: never promote code=0 to chargeConfirmed=true.
    try { return LotteryPaidReceipt(joinCode: LotteryResponse.participation(raw)); }
    catch (_) { return const LotteryPaidReceipt(); }
  }
}
