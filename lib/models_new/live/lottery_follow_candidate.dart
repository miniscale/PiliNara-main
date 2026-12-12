import 'lottery.dart';
import 'lottery_action_ledger.dart';
import 'lottery_gateway.dart';
import 'lottery_payload.dart';
import 'lottery_follow_join_gateway.dart';

/// Read-only identity discovery, not eligibility or authorization. The executor
/// must repeat checkAnchorFollow under the shared session gate before writing.
abstract final class LotteryFollowCandidate {
  static int? _integer(Object? value) {
    final parsed = value is int ? value : value is String &&
        RegExp(r'^[0-9]+$').stringMatch(value) == value ? int.tryParse(value) : null;
    return parsed != null && parsed >= 0 && parsed <= 9007199254740991 ? parsed : null;
  }

  static int _identity(Map data, List<String> keys) {
    int? result;
    for (final key in keys) {
      if (!data.containsKey(key)) continue;
      final value = _integer(data[key]);
      if (value == null || value == 0 || (result != null && result != value)) {
        throw StateError('关注候选身份缺失或冲突');
      }
      result = value;
    }
    if (result == null) throw StateError('关注候选缺少明确身份');
    return result;
  }

  /// Sender and host identities remain separate. The later executor must repeat
  /// the selected strict activity preflight before it may alter a relation.
  static Future<({LotteryActionPlan plan, LotteryFollowJoinTarget target})> loadRedPocket({
    required int accountId, required int requestedRoomId, required int lotteryId,
    required LotteryTransport transport, required bool Function() allowed,
    required DateTime Function() now,
  }) async {
    for (final id in [accountId, requestedRoomId, lotteryId]) {
      if (_integer(id) == null || id <= 0) throw ArgumentError('红包关注候选请求身份无效');
    }
    if (!allowed()) throw StateError('红包关注候选查询已取消');
    final started = now();
    var lastAt = started;
    DateTime fresh() {
      if (!allowed()) throw StateError('红包关注候选查询已取消');
      final at = now();
      if (at.isBefore(lastAt) || at.difference(started) >= const Duration(seconds: 30)) {
        throw StateError('红包关注候选查询已过期');
      }
      lastAt = at;
      return at;
    }
    final room = await transport.roomInit(requestedRoomId);
    fresh();
    final canonical = _identity(room, ['room_id', 'roomid', 'real_room_id']);
    final host = _identity(room, ['uid', 'ruid', 'anchor_uid']);
    final activityStarted = fresh();
    final raw = await transport.redPocketInfo(canonical, lotteryId);
    fresh();
    final detail = lotteryPayloadWithId(raw, lotteryId);
    final type = detail == null ? null : _integer(detail['rp_type']);
    if (detail == null || type == null || ![0, 1, 2, 3].contains(type) ||
        _integer(detail['join_requirement']) != 1 || _integer(detail['receive_type']) != 0) {
      throw StateError('不是支持的仅关注红包候选');
    }
    for (final keys in [
      ['room_id', 'roomid', 'real_room_id'], ['ruid', 'anchor_uid'],
    ]) {
      if (keys.any(detail.containsKey) && _identity(detail, keys) !=
          (keys.first == 'room_id' ? canonical : host)) {
        throw StateError('红包关注候选房间或主播冲突');
      }
    }
    final sender = type != 3;
    for (final key in ['need_follow', 'needFollow']) {
      if (!detail.containsKey(key)) continue;
      final value = detail[key];
      final expected = !sender;
      if (!(value == expected || value == (expected ? 1 : 0) ||
          value == (expected ? '1' : '0') || value == '$expected')) {
        throw StateError('红包关注候选目标类型冲突');
      }
    }
    var targetUid = host;
    if (sender) {
      final identities = <String, Object?>{};
      if (detail.containsKey('sender_uid')) identities['sender_uid'] = detail['sender_uid'];
      for (final key in ['sender_uinfo', 'sender_info']) {
        if (!detail.containsKey(key)) continue;
        final info = detail[key];
        if (info is! Map) throw StateError('红包关注候选发送者身份无效');
        identities[key] = info['uid'];
      }
      targetUid = _identity(identities, ['sender_uid', 'sender_uinfo', 'sender_info']);
    }
    final end = LiveLottery.redPocket(detail, now: activityStarted).endsAt;
    final checkedAt = fresh();
    if (end == null || !end.isAfter(checkedAt.add(const Duration(seconds: 3)))) {
      throw StateError('红包关注候选截止未知或即将结束');
    }
    final plan = LotteryActionPlan(accountId: accountId, roomId: canonical,
      lotteryId: lotteryId, lotteryKind: '人气红包', targetUid: targetUid,
      action: LotteryActionKind.follow, endsAt: end);
    plan.validate();
    return (plan: plan, target: sender ? LotteryFollowJoinTarget.redPocketSender :
      LotteryFollowJoinTarget.redPocketAnchor);
  }

  static Future<LotteryActionPlan> loadAnchor({required int accountId,
    required int requestedRoomId, required int lotteryId,
    required LotteryTransport transport, required bool Function() allowed,
    required DateTime Function() now}) async {
    void guard() {
      if (!allowed()) throw StateError('关注候选查询已取消');
    }
    for (final id in [accountId, requestedRoomId, lotteryId]) {
      if (_integer(id) == null || id <= 0) throw ArgumentError('关注候选请求身份无效');
    }
    guard();
    final started = now();
    var lastAt = started;
    DateTime fresh() {
      guard();
      final at = now();
      if (at.isBefore(lastAt) || at.difference(started) >= const Duration(seconds: 30)) {
        throw StateError('关注候选查询已过期');
      }
      lastAt = at;
      return at;
    }
    final room = await transport.roomInit(requestedRoomId);
    fresh();
    final canonical = _identity(room, ['room_id', 'roomid', 'real_room_id']);
    final target = _identity(room, ['uid', 'ruid', 'anchor_uid']);
    final activityStarted = fresh();
    final raw = await transport.anchorCheck(canonical);
    fresh();
    final detail = lotteryPayloadWithId(raw, lotteryId);
    if (detail == null || _integer(detail['join_type']) != 0 ||
        _integer(detail['require_type']) != 1) {
      throw StateError('不是明确的仅关注天选候选');
    }
    for (final keys in [
      ['room_id', 'roomid', 'real_room_id'], ['ruid', 'anchor_uid'],
    ]) {
      if (keys.any(detail.containsKey) && _identity(detail, keys) !=
          (keys.first == 'room_id' ? canonical : target)) {
        throw StateError('关注候选活动目标冲突');
      }
    }
    final end = LiveLottery.anchor(detail, now: activityStarted).endsAt;
    final checkedAt = fresh();
    if (end == null || !end.isAfter(checkedAt.add(const Duration(seconds: 3)))) {
      throw StateError('关注候选截止时间未知或即将结束');
    }
    final plan = LotteryActionPlan(accountId: accountId, roomId: canonical,
      lotteryId: lotteryId, lotteryKind: '天选', targetUid: target,
      action: LotteryActionKind.follow, endsAt: end);
    plan.validate();
    return plan;
  }
}
