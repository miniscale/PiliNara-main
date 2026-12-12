import 'lottery_action_ledger.dart';

const _maxSafeGiftInteger = 9007199254740991;

int? _integer(Object? value) {
  final int? number = value is int
      ? value
      : value is String && RegExp(r'^\d+$').stringMatch(value) == value
      ? int.tryParse(value)
      : null;
  return number != null && number >= 0 && number <= _maxSafeGiftInteger
      ? number
      : null;
}

int? _identity(Map data, List<String> keys) {
  int? result;
  for (final key in keys) {
    if (!data.containsKey(key)) continue;
    final value = _integer(data[key]);
    if (value == null || value == 0 || (result != null && result != value)) return null;
    result = value;
  }
  return result;
}

bool _id(int value) => value > 0 && value <= _maxSafeGiftInteger;
bool _fresh(DateTime observed, DateTime now) =>
    !now.isBefore(observed) &&
    now.difference(observed) <= const Duration(seconds: 10);

/// Normalized evidence, NOT a claim that any particular server currency field
/// has been established. The adapter must independently verify the gold unit
/// (one hundredth of a battery). Unknown/silver/bag currencies are unsupported.
/// Assigning this enum alone does not establish a verified service response.
enum LotteryGiftCurrency { unknown, gold, silver, bag }

/// Immutable target captured under the runtime's account/page/run generation.
/// roomId must be the freshly resolved real room, never an input alias.
/// endsAt must be normalized from verified activity details by the adapter;
/// unknown deadlines must not be replaced with a guessed future timestamp.
class LotteryGiftTarget {
  const LotteryGiftTarget({required this.accountId, required this.roomId,
    required this.lotteryId, required this.targetUid, required this.endsAt,
    this.kind = '天选'});
  final int accountId, roomId, lotteryId, targetUid;
  final DateTime endsAt;
  final String kind;
  bool get valid => [accountId, roomId, lotteryId, targetUid].every(_id) &&
      kind == '天选' && endsAt.millisecondsSinceEpoch > 0;
  /// Reused at the room-read boundary and again when binding the final quote.
  bool matchesRoom(Map roomInit) => valid &&
      _identity(roomInit, ['room_id', 'roomid', 'real_room_id']) == roomId &&
      _identity(roomInit, ['uid', 'ruid', 'anchor_uid']) == targetUid;
  bool same(LotteryGiftTarget other) => accountId == other.accountId &&
      roomId == other.roomId && lotteryId == other.lotteryId &&
      targetUid == other.targetUid && kind == other.kind && endsAt.isAtSameMomentAs(other.endsAt);
}

/// Already-bound observations. No network, clock, authorization or price lookup
/// happens here. Callers must obtain fresh room_init and activity details,
/// verify all other participation requirements, and explicitly establish joined
/// state and currency. Missing evidence defaults to refusal.
class LotteryGiftObservation {
  const LotteryGiftObservation._(this.target, this.giftId, this.quantity,
    this.unitGold, this.checkedAt, this.roomCheckedAt, this.currency);
  final LotteryGiftTarget target;
  final int giftId, quantity, unitGold;
  final DateTime checkedAt, roomCheckedAt;
  final LotteryGiftCurrency currency;
  int get totalGold => quantity * unitGold;

  /// Parses only fields evidenced by the original Anchor script/gateway. endsAt
  /// and account are normalized by the adapter, NOT inferred from ambiguous uid
  /// or award/total_price. Currency has no confirmed wire field in that script;
  /// the default remains unknown until an adapter has separate evidence.
  /// Partial/already-sent gifts are refused instead of calculating a remainder.
  static LotteryGiftObservation? parse({required LotteryGiftTarget target,
    required Map roomInit, required Map detail, required DateTime checkedAt,
    required DateTime roomCheckedAt,
    LotteryGiftCurrency currency = LotteryGiftCurrency.unknown,
    bool? joined, bool otherConditionsVerified = false}) {
    if (!target.valid || joined != false || !otherConditionsVerified ||
        currency != LotteryGiftCurrency.gold || !target.matchesRoom(roomInit) ||
        _identity(detail, ['id']) != target.lotteryId ||
        _integer(detail['join_type']) != 1 ||
        _integer(detail['cur_gift_num']) != 0) return null;
    // The gateway establishes status=2 as already joined. Other status codes
    // alone are unknown there; a caller-supplied false must not override either.
    if (detail.containsKey('status')) return null;
    for (final key in ['joined', 'is_join', 'is_joined', 'has_joined', 'join_status']) {
      if (!detail.containsKey(key)) continue;
      final value = detail[key];
      if (value != false && !(value is int && value == 0) &&
          value != '0' && value != 'false') return null;
    }
    // lot_status=2 is explicitly ended in the source; unfamiliar codes remain
    // unsupported. Only an absent/zero flag can accompany verified conditions.
    for (final key in ['lot_status', 'lotStatus']) {
      if (detail.containsKey(key) && _integer(detail[key]) != 0) return null;
    }
    // If extra binding fields are present they must agree. detail.uid is NOT
    // used as host identity: its meaning is ambiguous in lottery responses.
    for (final key in ['room_id', 'roomid', 'real_room_id']) {
      if (detail.containsKey(key) && _integer(detail[key]) != target.roomId) return null;
    }
    for (final key in ['ruid', 'anchor_uid']) {
      if (detail.containsKey(key) && _integer(detail[key]) != target.targetUid) return null;
    }
    final gift = _integer(detail['gift_id']);
    final count = _integer(detail['gift_num']);
    final unit = _integer(detail['gift_price']);
    // Check bounds BEFORE multiplication, including on native 64-bit Dart.
    if (gift == null || gift == 0 || count == null || count < 1 || count > 1000 ||
        unit == null || unit < 1 || unit > 1000 || count > 1000 ~/ unit) return null;
    // Reject contradictory legacy aliases without accepting them as evidence.
    for (final pair in <String, int>{'giftId': gift, 'giftNum': count,
      'giftPrice': unit, 'joinType': 1, 'curGiftNum': 0}.entries) {
      if (detail.containsKey(pair.key) && _integer(detail[pair.key]) != pair.value) return null;
    }
    return LotteryGiftObservation._(target, gift, count, unit, checkedAt, roomCheckedAt, currency);
  }

  bool sameQuote(LotteryGiftObservation other) => target.same(other.target) &&
      giftId == other.giftId && quantity == other.quantity &&
      unitGold == other.unitGold && currency == other.currency;
}

class LotteryGiftBalance {
  const LotteryGiftBalance._(this.accountId, this.gold, this.checkedAt, this.currency);
  final int accountId, gold;
  final DateTime checkedAt;
  final LotteryGiftCurrency currency;
  /// accountId belongs to the authenticated wallet read, not an arbitrary uid
  /// in a payload. The caller must bind that read to its current account lease.
  static LotteryGiftBalance? parse(Map wallet, {required int accountId,
    required DateTime checkedAt,
    LotteryGiftCurrency currency = LotteryGiftCurrency.unknown}) {
    final gold = _integer(wallet['gold']);
    if (!_id(accountId) || gold == null || currency != LotteryGiftCurrency.gold) return null;
    return LotteryGiftBalance._(accountId, gold, checkedAt, currency);
  }
}

class LotteryGiftDecision {
  const LotteryGiftDecision._(this.reason, [this.plan]);
  final String reason;
  final LotteryActionPlan? plan;
  bool get allowed => plan != null;
}

/// Pure synchronous preflight. This is not an execution capability: hand its
/// plan to the existing shared session gate + durable action ledger, rechecking
/// grant/allowed and observations after every await and immediately before send.
/// The ledger remains responsible for atomic budget reservation and deduplication.
/// A ready plan is not durable evidence of permission or currency verification.
class LotteryGiftPolicy {
  const LotteryGiftPolicy();

  /// Parse UI decimal text exactly, without floating point or truncation.
  /// Returns hundredths of a battery in the inclusive range 0..1000.
  static int? parseLimit(String text) {
    if (RegExp(r'^(0|[1-9]\d?)(\.\d{1,2})?$').stringMatch(text) != text) return null;
    final parts = text.split('.');
    final whole = int.parse(parts[0]);
    final fraction = parts.length == 1 ? 0 : int.parse(parts[1].padRight(2, '0'));
    final gold = whole * 100 + fraction;
    return gold <= 1000 ? gold : null;
  }

  LotteryGiftDecision evaluate({required LotteryGiftTarget expected,
    required LotteryGiftObservation? initial, required LotteryGiftObservation? refreshed,
    required LotteryGiftBalance? balance, required LotteryActionGrant grant,
    required LotteryActionLedger ledger, required DateTime now,
    bool enabled = false, bool ignoreGift = true}) {
    LotteryGiftDecision deny(String why) => LotteryGiftDecision._(why);
    if (!enabled || ignoreGift) return deny('disabledOrFiltered');
    if (!expected.valid || initial == null || refreshed == null || balance == null) return deny('unknownEvidence');
    if (!initial.target.same(expected) || !refreshed.target.same(expected) ||
        balance.accountId != expected.accountId || balance.currency != refreshed.currency) return deny('identityOrCurrencyChanged');
    if (!initial.sameQuote(refreshed)) return deny('quoteChanged');
    if (!_fresh(initial.checkedAt, now) || !_fresh(initial.roomCheckedAt, now) ||
        !_fresh(refreshed.checkedAt, now) || !_fresh(refreshed.roomCheckedAt, now) ||
        !_fresh(balance.checkedAt, now) || refreshed.checkedAt.isBefore(initial.checkedAt) ||
        refreshed.roomCheckedAt.isBefore(initial.roomCheckedAt)) return deny('staleEvidence');
    if (!expected.endsAt.isAfter(now.add(const Duration(seconds: 3)))) return deny('endedOrTooClose');
    final plan = LotteryActionPlan(accountId: expected.accountId, roomId: expected.roomId,
      lotteryId: expected.lotteryId, lotteryKind: expected.kind, targetUid: expected.targetUid,
      action: LotteryActionKind.gift, endsAt: expected.endsAt, giftId: refreshed.giftId,
      quantity: refreshed.quantity, unitGold: refreshed.unitGold);
    if (!grant.permits(plan)) return deny('unauthorizedOrZeroBudget');
    if (ledger.storageFailed || ledger.busy || ledger.entries.length >= LotteryActionLedger.capacity) return deny('ledgerUnavailable');
    if (ledger.entries.any((entry) => entry.plan.key == plan.key)) return deny('existingIntent');
    final spent = ledger.spentGold(expected.accountId, grant.runId);
    if (spent > grant.totalGold || plan.gold > grant.totalGold - spent) return deny('runBudget');
    if (balance.gold < plan.gold) return deny('insufficientBalance');
    plan.validate();
    return LotteryGiftDecision._('readyForLedger', plan);
  }
}
