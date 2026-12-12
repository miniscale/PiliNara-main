import 'lottery.dart';
import 'lottery_action_gateway.dart';
import 'lottery_action_ledger.dart';
import 'lottery_follow_policy.dart';
import 'lottery_gateway.dart';
import 'lottery_payload.dart';
import 'lottery_session.dart';

/// Reads an already satisfied follow qualification. Never creates a follow,
/// buys a qualification, or changes the activity's public free classification.
enum LotteryFollowJoinTarget { anchor, redPocketAnchor, redPocketSender }

/// Only this library can issue this detail. Permission is a live run callback;
/// relation evidence comes from readRelation, never a boolean eligibility hook.
final class LotteryFollowJoinDetail extends LotteryJoinDetail {
  LotteryFollowJoinDetail._({required super.roomId, required super.lottery,
    required super.anchorUid, required this.plan, required bool Function() current})
      : _current = current, super(joined: false);
  final LotteryActionPlan plan;
  final bool Function() _current;

  bool qualificationCurrentFor(int accountId) {
    try {
      return accountId == plan.accountId && roomId == plan.roomId &&
          lottery.id == plan.lotteryId && lottery.kind == plan.lotteryKind &&
          lottery.endsAt?.isAtSameMomentAs(plan.endsAt) == true && _current();
    } catch (_) { return false; }
  }
}

/// One captured plan and run. isCurrent must bind the account revision/page
/// generation; authorized must bind explicit participation permission for THIS
/// run. Neither a saved preference nor a successful follow response grants it.
class LotteryFollowJoinGateway implements LotteryGateway {
  LotteryFollowJoinGateway({required this.accountId, required this.plan,
    required this.target, required this.transport, required this.relations,
    required this.references,
    required bool Function() isCurrent, required bool Function() authorized,
    required this.now, this.ignoreFollow = true})
      : _isCurrent = isCurrent, _authorized = authorized;

  @override
  final int accountId;
  final LotteryActionPlan plan;
  final LotteryFollowJoinTarget target;
  final LotteryTransport transport;
  final LotteryActionTransport relations;
  final LotteryFollowReferences references;
  final bool Function() _isCurrent, _authorized;
  final DateTime Function() now;
  final bool ignoreFollow;
  LotteryFollowJoinDetail? _issued;
  bool _checking = false, _submitted = false, _revoked = false;

  @override
  bool get isCurrent {
    try {
      if (!_revoked && (!_isCurrent() || !_authorized())) _revoked = true;
    } catch (_) { _revoked = true; }
    return !_revoked;
  }

  bool _allowed(DateTime Function() sample) {
    try {
      plan.validate();
      return !ignoreFollow && isCurrent && accountId == plan.accountId &&
          plan.action == LotteryActionKind.follow &&
          (target == LotteryFollowJoinTarget.anchor ? plan.lotteryKind == '天选' : plan.lotteryKind == '人气红包') &&
          plan.endsAt.isAfter(sample().add(const Duration(seconds: 3)));
    } catch (_) { return false; }
  }

  @override
  Future<LotteryFollowJoinDetail> check(int roomId, LiveLottery expected) async {
    if (_checking || _submitted) throw StateError('资格检查进行中或已提交');
    _issued = null;
    final started = now();
    var latestAt = started;
    var invalidated = false;
    // One clock history spans all reads, permission checks and the issued proof.
    // Keep the activity request anchor separate from permission clock samples.
    DateTime sample() {
      if (invalidated) throw StateError('关注资格证据已失效');
      try {
        final at = now();
        if (at.isBefore(latestAt) || at.difference(started) >= const Duration(seconds: 30)) {
          throw StateError('关注资格时钟回退或证据过期');
        }
        latestAt = at;
        return at;
      } catch (_) {
        invalidated = true;
        rethrow;
      }
    }
    bool permitted() => _allowed(sample);
    if (!permitted() || roomId != plan.roomId || expected.id != plan.lotteryId ||
        expected.kind != plan.lotteryKind ||
        expected.endsAt?.isAtSameMomentAs(plan.endsAt) != true) {
      throw StateError('关注参与授权、计划或截止时间不一致');
    }
    _checking = true;
    try {
      final reads = _QualificationReads(transport);
      final actions = LotteryActionGateway(accountId: accountId, transport: relations,
          isCurrent: () => isCurrent, now: () {
            final at = sample();
            reads.lastClock = at;
            return at;
          });
      switch (target) {
        case LotteryFollowJoinTarget.anchor:
          await actions.checkAnchorFollow(plan, lotteries: reads, allowed: permitted, ignoreFollow: false);
        case LotteryFollowJoinTarget.redPocketAnchor:
          await actions.checkRedPocketAnchorFollow(plan, lotteries: reads, allowed: permitted, ignoreFollow: false);
        case LotteryFollowJoinTarget.redPocketSender:
          await actions.checkRedPocketSenderFollow(plan, lotteries: reads, allowed: permitted, ignoreFollow: false);
      }
      if (!permitted()) throw StateError('关注参与已取消');
      final map = lotteryPayloadWithId(reads.activity, plan.lotteryId);
      if (map == null || reads.activityStarted == null) throw StateError('缺少核验后的活动');
      final lottery = target == LotteryFollowJoinTarget.anchor
          ? LiveLottery.anchor(map, now: reads.activityStarted)
          : LiveLottery.redPocket(map, now: reads.activityStarted);
      // Preflight verified consistent host aliases. Red sender is NOT the host.
      final host = reads.room['uid'] ?? reads.room['ruid'] ?? reads.room['anchor_uid'];
      final hostId = host is int ? host : int.tryParse('$host');
      if (hostId == null || hostId <= 0) throw StateError('缺少主播身份');
      final relation = await actions.relation(plan.targetUid, allowed: permitted);
      bool evidenceCurrent() {
        if (invalidated) return false;
        try {
          final at = sample();
          final valid = permitted() && !invalidated &&
              relation.accountId == accountId && relation.targetUid == plan.targetUid &&
              relation.following && relation.fresh(at) &&
              !references.storageFailed && !references.busy;
          // An observed failure permanently revokes this evidence. Wall-clock
          // recovery or a transient callback cannot resurrect an old signature.
          if (!valid) invalidated = true;
          return valid;
        } catch (_) {
          invalidated = true;
          return false;
        }
      }
      if (!evidenceCurrent()) throw StateError('关注关系未满足、已取消或资格证据过期');
      // Even pre-existing follows must keep conservative activity references.
      // This never establishes assistant ownership or permission to unfollow.
      await references.track(LotteryFollowReference(accountId: accountId,
          roomId: plan.roomId, lotteryId: plan.lotteryId, kind: plan.lotteryKind,
          targetUid: plan.targetUid, endsAt: plan.endsAt));
      if (!evidenceCurrent()) throw StateError('保存关注引用期间授权失效或证据过期');
      late final LotteryFollowJoinDetail detail;
      detail = LotteryFollowJoinDetail._(roomId: plan.roomId,
          lottery: lottery, anchorUid: hostId, plan: plan,
          current: () => identical(_issued, detail) && evidenceCurrent());
      _issued = detail;
      return detail;
    } finally { _checking = false; }
  }

  /// Invoke only within the session's durable participation send callback. The
  /// captured detail is single-use even if transport throws or times out.
  @override
  Future<int> submit(LotteryJoinDetail detail, {required bool Function() allowed}) async {
    bool current() {
      try {
        return identical(_issued, detail) && detail is LotteryFollowJoinDetail &&
            detail.qualificationCurrentFor(accountId) && allowed();
      } catch (_) { return false; }
    }
    if (_submitted || !current()) throw StateError('参与详情非本次签发或资格已失效');
    _submitted = true;
    try {
      if (target == LotteryFollowJoinTarget.anchor) {
        return await transport.joinAnchor(plan.roomId, plan.lotteryId, allowed: current);
      }
      return await transport.drawRedPocket(plan.roomId, plan.lotteryId, detail.anchorUid!, allowed: current);
    } finally { _issued = null; }
  }

  @override
  Future<LotteryOutcome> outcome(LotteryParticipation record) =>
      LotteryServiceGateway(accountId: accountId, transport: transport,
        isCurrent: _isCurrent).outcome(record);
}

/// Observe the SAME reads accepted by the existing strict whitelist. lastClock
/// captures its request-start instant exactly, so relative countdown parsing
/// cannot gain microseconds from taking a second clock sample in this wrapper.
class _QualificationReads implements LotteryTransport {
  _QualificationReads(this.source);
  final LotteryTransport source;
  DateTime? lastClock;
  Map<String, dynamic> room = {};
  Object? activity;
  DateTime? activityStarted;
  @override
  Future<Map<String, dynamic>> roomInit(int roomId) async => room = await source.roomInit(roomId);
  @override
  Future<Map<String, dynamic>> anchorCheck(int roomId) async {
    activityStarted = lastClock;
    final result = await source.anchorCheck(roomId);
    activity = result;
    return result;
  }
  @override
  Future<Object> redPocketInfo(int roomId, int lotId) async {
    activityStarted = lastClock;
    final result = await source.redPocketInfo(roomId, lotId);
    activity = result;
    return result;
  }
  @override
  Future<Map<String, dynamic>> redPocketWinners(int lotId) => throw UnsupportedError('qualification read only');
  @override
  Future<Map<String, dynamic>> anchorAwardRecord({int page = 1}) => throw UnsupportedError('qualification read only');
  @override
  Future<int> joinAnchor(int roomId, int lotteryId, {required bool Function() allowed}) => throw UnsupportedError('qualification read only');
  @override
  Future<int> drawRedPocket(int roomId, int lotteryId, int anchorUid, {required bool Function() allowed}) => throw UnsupportedError('qualification read only');
}
