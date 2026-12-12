import 'lottery_action_ledger.dart';
import 'lottery_follow_policy.dart';
import 'lottery.dart';
import 'lottery_gateway.dart';
import 'lottery_payload.dart';

/// Implementations bind the captured account and disable retries/redirects.
abstract interface class LotteryActionTransport {
  Future<Map<String, dynamic>> readRelation(int targetUid, {required bool Function() allowed});
  Future<Object?> modifyRelation(int targetUid, {required bool follow, required bool Function() allowed});
}

class LotteryActionGateway {
  LotteryActionGateway({required this.accountId, required this.transport,
    required this.isCurrent, required this.now});
  final int accountId;
  final LotteryActionTransport transport;
  final bool Function() isCurrent;
  final DateTime Function() now;

  bool _allowed(bool Function() allowed) {
    try { return accountId > 0 && accountId <= 9007199254740991 && isCurrent() && allowed(); }
    catch (_) { return false; }
  }
  void _guard(int targetUid, bool Function() allowed) {
    if (targetUid <= 0 || targetUid > 9007199254740991 || !_allowed(allowed)) {
      throw StateError('关系账号、目标或授权已失效');
    }
  }

  Future<LotteryRelationObservation> relation(int targetUid, {required bool Function() allowed}) async {
    _guard(targetUid, allowed);
    final started = now();
    final data = await transport.readRelation(targetUid, allowed: () => _allowed(allowed));
    _guard(targetUid, allowed);
    final observation = LotteryRelationObservation.parse(data, accountId: accountId,
      targetUid: targetUid, at: started);
    if (observation == null || !observation.fresh(now())) throw StateError('关系响应未知或已过期');
    return observation;
  }

  /// Narrow first adapter: anchor requiring ONLY a follow, never gifts, chat,
  /// membership or unknown status. No free-classification fields are rewritten.
  Future<void> checkAnchorFollow(LotteryActionPlan plan, {
    required LotteryTransport lotteries, required bool Function() allowed,
    bool ignoreFollow = true}) async {
    plan.validate();
    if (ignoreFollow || plan.action != LotteryActionKind.follow || plan.lotteryKind != '天选' ||
        plan.accountId != accountId) throw StateError('关注活动被过滤或身份不符');
    _guard(plan.targetUid, allowed);
    final started = now();
    final room = await lotteries.roomInit(plan.roomId);
    _guard(plan.targetUid, allowed);
    int? integer(Object? value) {
      if (value is int && value >= 0 && value <= 9007199254740991) return value;
      if (value is String && RegExp(r'^[0-9]+$').stringMatch(value) == value) {
        final parsed = int.tryParse(value);
        if (parsed != null && parsed <= 9007199254740991) return parsed;
      }
      return null;
    }
    int? identity(Map data, List<String> keys) {
      int? result;
      for (final key in keys) {
        if (!data.containsKey(key)) continue;
        final value = integer(data[key]);
        if (value == null || value == 0 || (result != null && result != value)) return null;
        result = value;
      }
      return result;
    }
    if (identity(room, ['room_id', 'roomid', 'real_room_id']) != plan.roomId ||
        identity(room, ['uid', 'ruid', 'anchor_uid']) != plan.targetUid) {
      throw StateError('关注目标与真实房间主播不一致');
    }
    final activityStarted = now();
    if (activityStarted.isBefore(started)) throw StateError('活动预检时钟回退');
    if (activityStarted.difference(started) >= const Duration(seconds: 30)) {
      throw StateError('房间预检响应已过期');
    }
    final raw = await lotteries.anchorCheck(plan.roomId);
    _guard(plan.targetUid, allowed);
    final at = now();
    if (at.isBefore(activityStarted) || at.difference(started) >= const Duration(seconds: 30)) {
      throw StateError('活动预检响应已过期');
    }
    final detail = lotteryPayloadWithId(raw, plan.lotteryId);
    if (detail == null || integer(detail['join_type']) != 0 || integer(detail['require_type']) != 1) {
      throw StateError('活动不是明确的仅关注天选');
    }
    for (final pair in {'joinType': 0, 'requireType': 1, 'require_value': 0,
      'requireValue': 0, 'gift_id': 0, 'giftId': 0, 'gift_num': 0, 'giftNum': 0,
      'gift_price': 0, 'giftPrice': 0, 'cur_gift_num': 0, 'curGiftNum': 0,
      'lot_status': 0, 'lotStatus': 0}.entries) {
      if (detail.containsKey(pair.key) && integer(detail[pair.key]) != pair.value) {
        throw StateError('活动有其他条件或字段冲突');
      }
    }
    for (final key in ['room_id', 'roomid', 'real_room_id']) {
      if (detail.containsKey(key) && integer(detail[key]) != plan.roomId) throw StateError('活动房间冲突');
    }
    for (final key in ['ruid', 'anchor_uid']) {
      if (detail.containsKey(key) && integer(detail[key]) != plan.targetUid) throw StateError('活动主播冲突');
    }
    bool flag(Object? value, bool wanted) => value == wanted ||
      (value is int && value == (wanted ? 1 : 0)) || value == (wanted ? '1' : '0') || value == '$wanted';
    if (detail.containsKey('status')) throw StateError('参与状态不明确，停止关注');
    var notJoined = false;
    for (final key in ['joined', 'is_join', 'is_joined', 'has_joined', 'join_status']) {
      if (!detail.containsKey(key)) continue;
      if (!flag(detail[key], false)) throw StateError('活动已参与或状态冲突');
      notJoined = true;
    }
    if (!notJoined) throw StateError('缺少明确未参与证据');
    for (final key in ['need_join_fans_club', 'needJoinFansClub', 'need_join_fan_club', 'needJoinFanClub',
      'need_buy', 'needBuy', 'need_pay', 'needPay']) {
      if (detail.containsKey(key) && !flag(detail[key], false)) throw StateError('活动有其他未满足条件');
    }
    for (final key in ['need_follow', 'needFollow']) {
      if (detail.containsKey(key) && !flag(detail[key], true)) throw StateError('关注条件冲突');
    }
    for (final key in ['danmu', 'disable_text', 'disabled_text', 'disableText']) {
      if (detail.containsKey(key) && (detail[key] is! String || (detail[key] as String).trim().isNotEmpty)) {
        throw StateError('活动包含弹幕或禁用条件');
      }
    }
    for (final key in ['require_text', 'requireText', 'join_type_text', 'join_requirement_text']) {
      if (!detail.containsKey(key)) continue;
      final text = detail[key];
      if (text is! String || !{'', '关注', '关注主播', '需关注主播', '需要关注主播', '关注主播后参与'}.contains(text.trim())) {
        throw StateError('活动条件描述未支持');
      }
    }
    // Anchor relative countdowns bind to request start; latency cannot extend them.
    final fresh = LiveLottery.anchor(detail, now: activityStarted);
    if (fresh.endsAt == null || !fresh.endsAt!.isAfter(at.add(const Duration(seconds: 3))) ||
        !fresh.endsAt!.isAtSameMomentAs(plan.endsAt)) {
      throw StateError('活动截止时间已变化或即将结束');
    }
  }

  /// Narrow red-pocket adapter: the source's rp_type=3 follows the anchor.
  Future<void> checkRedPocketAnchorFollow(LotteryActionPlan plan, {
    required LotteryTransport lotteries, required bool Function() allowed,
    bool ignoreFollow = true}) => _checkRedPocketFollow(plan, lotteries: lotteries,
      allowed: allowed, ignoreFollow: ignoreFollow, sender: false);

  /// Types 0/1/2 without an anchor-follow flag require the sender. The UID
  /// must come from explicit, consistent sender fields, never detail.uid/host.
  Future<void> checkRedPocketSenderFollow(LotteryActionPlan plan, {
    required LotteryTransport lotteries, required bool Function() allowed,
    bool ignoreFollow = true}) => _checkRedPocketFollow(plan, lotteries: lotteries,
      allowed: allowed, ignoreFollow: ignoreFollow, sender: true);

  Future<void> _checkRedPocketFollow(LotteryActionPlan plan, {
    required LotteryTransport lotteries, required bool Function() allowed,
    required bool ignoreFollow, required bool sender}) async {
    plan.validate();
    if (ignoreFollow || plan.action != LotteryActionKind.follow || plan.lotteryKind != '人气红包' ||
        plan.accountId != accountId) throw StateError('红包关注被过滤或身份不符');
    _guard(plan.targetUid, allowed);
    bool number(Object? value, int expected) =>
        (value is int && value == expected) || value == '$expected';
    bool flag(Object? value, bool expected) => value == expected ||
        number(value, expected ? 1 : 0) || value == '$expected';
    bool identity(Map data, List<String> keys, int expected, {bool required = false}) =>
        (!required || keys.any(data.containsKey)) && keys.every((key) =>
          !data.containsKey(key) || number(data[key], expected));
    final started = now();
    final room = await lotteries.roomInit(plan.roomId);
    _guard(plan.targetUid, allowed);
    int? positive(Object? value) {
      final parsed = value is int ? value : value is String &&
          RegExp(r'^[0-9]+$').stringMatch(value) == value ? int.tryParse(value) : null;
      return parsed != null && parsed > 0 && parsed <= 9007199254740991 ? parsed : null;
    }
    final hostKeys = ['uid', 'ruid', 'anchor_uid'];
    int? host;
    for (final key in hostKeys) {
      if (!room.containsKey(key)) continue;
      final value = positive(room[key]);
      if (value == null || (host != null && host != value)) throw StateError('红包主播身份缺失或冲突');
      host = value;
    }
    if (!identity(room, ['room_id', 'roomid', 'real_room_id'], plan.roomId, required: true) ||
        host == null || (!sender && host != plan.targetUid)) {
      throw StateError('红包真实房间或主播身份不一致');
    }
    final activityStarted = now();
    if (activityStarted.isBefore(started) || activityStarted.difference(started) >= const Duration(seconds: 30)) {
      throw StateError('红包房间预检已过期');
    }
    final raw = await lotteries.redPocketInfo(plan.roomId, plan.lotteryId);
    _guard(plan.targetUid, allowed);
    final at = now();
    if (at.isBefore(activityStarted) || at.difference(started) >= const Duration(seconds: 30)) {
      throw StateError('红包活动预检已过期');
    }
    final detail = lotteryPayloadWithId(raw, plan.lotteryId);
    final types = sender ? [0, 1, 2] : [3];
    int? type;
    if (detail != null) {
      for (final candidate in types) {
        if (number(detail['rp_type'], candidate)) type = candidate;
      }
    }
    if (detail == null || type == null ||
        !number(detail['join_requirement'], 1) || !number(detail['receive_type'], 0)) {
      throw StateError('红包不是支持的仅关注类型');
    }
    if (!identity(detail, ['room_id', 'roomid', 'real_room_id'], plan.roomId) ||
        !identity(detail, ['ruid', 'anchor_uid'], host)) throw StateError('红包身份冲突');
    if (sender) {
      var hasSender = false;
      if (detail.containsKey('sender_uid')) {
        if (positive(detail['sender_uid']) != plan.targetUid) throw StateError('红包发送者身份冲突');
        hasSender = true;
      }
      for (final key in ['sender_uinfo', 'sender_info']) {
        if (!detail.containsKey(key)) continue;
        final info = detail[key];
        if (info is! Map || positive(info['uid']) != plan.targetUid) throw StateError('红包发送者身份缺失或冲突');
        hasSender = true;
      }
      if (!hasSender) throw StateError('缺少明确红包发送者身份');
    }
    for (final pair in {'rpType': type, 'joinRequirement': 1, 'receiveType': 0,
      'join_type': 0, 'joinType': 0, 'require_type': 0, 'requireType': 0,
      'require_value': 0, 'requireValue': 0, 'gift_id': 0, 'giftId': 0,
      'gift_num': 0, 'giftNum': 0, 'gift_price': 0, 'giftPrice': 0,
      'cur_gift_num': 0, 'curGiftNum': 0, 'lot_status': 0, 'lotStatus': 0}.entries) {
      if (detail.containsKey(pair.key) && !number(detail[pair.key], pair.value)) throw StateError('红包条件冲突');
    }
    for (final key in ['need_join_fans_club', 'needJoinFansClub', 'need_join_fan_club', 'needJoinFanClub',
      'need_buy', 'needBuy', 'need_pay', 'needPay']) {
      if (detail.containsKey(key) && !flag(detail[key], false)) throw StateError('红包有额外参与条件');
    }
    for (final key in ['need_follow', 'needFollow']) {
      // In the source, true changes the target to the anchor even for type 0/1/2.
      if (detail.containsKey(key) && !flag(detail[key], !sender)) throw StateError('红包关注条件冲突');
    }
    for (final key in ['danmu', 'disable_text', 'disabled_text', 'disableText']) {
      if (detail.containsKey(key) && (detail[key] is! String || (detail[key] as String).trim().isNotEmpty)) {
        throw StateError('红包含弹幕或禁用条件');
      }
    }
    final texts = sender
        ? {'', '关注', '关注发红包的用户', '需要关注发红包的用户', '关注发红包用户', '关注发红包的用户后参与'}
        : {'', '关注', '关注主播', '需关注主播', '需要关注主播', '关注主播后参与'};
    for (final key in ['require_text', 'requireText', 'join_requirement_text', 'join_type_text']) {
      if (!detail.containsKey(key)) continue;
      final text = detail[key];
      if (text is! String || !texts.contains(text.trim())) {
        throw StateError('红包条件描述未支持');
      }
    }
    if (detail.containsKey('user_status') || detail.containsKey('userStatus') || detail.containsKey('status')) {
      throw StateError('红包参与状态不明确');
    }
    var notJoined = false;
    for (final key in ['joined', 'is_join', 'is_joined', 'has_joined', 'join_status']) {
      if (!detail.containsKey(key)) continue;
      if (!flag(detail[key], false)) throw StateError('红包已参与或状态冲突');
      notJoined = true;
    }
    if (!notJoined) throw StateError('缺少明确未参与证据');
    final fresh = LiveLottery.redPocket(detail, now: activityStarted);
    if (fresh.kind != plan.lotteryKind || fresh.endsAt == null ||
        !fresh.endsAt!.isAtSameMomentAs(plan.endsAt) || !plan.endsAt.isAfter(at.add(const Duration(seconds: 3)))) {
      throw StateError('红包截止时间变化或即将结束');
    }
  }

  /// Must be invoked ONLY by the durable ledger's send callback. The executor
  /// owns activity checks, grants, persistence and the common session lock.
  /// Cleanup is deliberately unavailable without a continuity-capable adapter.
  Future<LotteryActionState> submit(LotteryActionPlan plan, {required bool Function() allowed}) async {
    plan.validate();
    if (plan.accountId != accountId || plan.action != LotteryActionKind.follow) {
      throw StateError('此网关仅接受本账号关注计划，自动清理尚缺连续性证据');
    }
    bool canSend() => _allowed(allowed) && plan.endsAt.isAfter(now().add(const Duration(seconds: 3)));
    _guard(plan.targetUid, canSend);
    final body = await transport.modifyRelation(plan.targetUid, follow: true, allowed: canSend);
    // A late explicit receipt still belongs to the original ledger/account.
    return responseState(body);
  }

  static LotteryActionState responseState(Object? body) {
    final code = body is Map ? body['code'] : null;
    if (code is! num || !code.isFinite || code != code.truncateToDouble()) {
      return LotteryActionState.unknown;
    }
    return code == 0 ? LotteryActionState.confirmed : LotteryActionState.rejected;
  }
}
