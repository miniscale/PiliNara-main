import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_gift_executor.dart';
import 'package:PiliPlus/models_new/live/lottery_gift_policy.dart';
import 'package:PiliPlus/models_new/live/lottery_payload.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';

/// Narrow paid-only adapter: no follow, membership, chat or other requirements.
/// Currency still needs independent proof; this class never infers it from price.
class LotteryGiftPreflightGateway {
  LotteryGiftPreflightGateway({required this.accountId, required this.transport,
    required this.isCurrent, required this.now});
  final int accountId;
  final LotteryTransport transport;
  final bool Function() isCurrent;
  final DateTime Function() now;

  Future<LotteryGiftPreflight> check(LotteryGiftTarget target, {
    required bool Function() allowed,
    LotteryGiftCurrency currency = LotteryGiftCurrency.unknown}) async {
    void guard() {
      if (!target.valid || target.accountId != accountId || !isCurrent() || !allowed()) {
        throw StateError('投喂预检身份或授权失效');
      }
    }
    guard();
    if (currency != LotteryGiftCurrency.gold) throw StateError('礼物币种未验证');
    final roomAt = now();
    final room = await transport.roomInit(target.roomId);
    guard();
    final activityAt = now();
    // Do not start another read after the room evidence has already failed.
    if (activityAt.isBefore(roomAt) || activityAt.difference(roomAt) > const Duration(seconds: 10)) {
      throw StateError('房间预检过期');
    }
    if (!target.matchesRoom(room)) throw StateError('房间主播与投喂目标不一致');
    final raw = await transport.anchorCheck(target.roomId);
    guard();
    final at = now();
    if (activityAt.isBefore(roomAt) || at.isBefore(activityAt) ||
        at.difference(roomAt) > const Duration(seconds: 10)) {
      throw StateError('房间或活动预检过期');
    }
    final data = lotteryPayloadWithId(raw, target.lotteryId);
    if (data == null) throw StateError('活动身份未知');
    bool zero(Object? value) => (value is int && value == 0) || value == '0';
    bool falseFlag(Object? value) => value == false || zero(value) || value == 'false';
    if (!zero(data['require_type']) || !zero(data['require_value'])) {
      throw StateError('礼物之外的参与条件未支持');
    }
    for (final key in ['requireType', 'requireValue']) {
      if (data.containsKey(key) && !zero(data[key])) throw StateError('条件别名冲突');
    }
    for (final key in ['need_follow', 'needFollow',
      'need_join_fans_club', 'needJoinFansClub', 'need_join_fan_club', 'needJoinFanClub',
      'need_buy', 'needBuy', 'need_pay', 'needPay']) {
      if (data.containsKey(key) && !falseFlag(data[key])) throw StateError('存在额外参与条件');
    }
    for (final key in ['danmu', 'disable_text', 'disabled_text', 'disableText',
      'require_text', 'requireText', 'join_type_text', 'join_requirement_text']) {
      if (data.containsKey(key) && (data[key] is! String || (data[key] as String).trim().isNotEmpty)) {
        throw StateError('条件描述未支持');
      }
    }
    var notJoined = false;
    for (final key in ['joined', 'is_join', 'is_joined', 'has_joined', 'join_status']) {
      if (!data.containsKey(key)) continue;
      if (!falseFlag(data[key])) throw StateError('参与状态未知或冲突');
      notJoined = true;
    }
    if (!notJoined || data.containsKey('status')) throw StateError('缺少明确未参与证据');
    // Relative server time is anchored to request START, so latency cannot
    // extend a deadline. Exact mismatch (including extension) requires replanning.
    final lottery = LiveLottery.anchor(data, now: activityAt);
    if (lottery.endsAt?.isAtSameMomentAs(target.endsAt) != true || !target.endsAt.isAfter(at.add(const Duration(seconds: 3)))) {
      throw StateError('活动截止变化或即将结束');
    }
    final observed = LotteryGiftObservation.parse(target: target, roomInit: room,
      detail: data, checkedAt: activityAt, roomCheckedAt: roomAt,
      joined: false, otherConditionsVerified: true, currency: currency);
    if (observed == null) throw StateError('房间主播、报价或活动字段未知');
    return LotteryGiftPreflight(observation: observed, detail: LotteryJoinDetail(
      roomId: target.roomId, anchorUid: target.targetUid, lottery: lottery, joined: false));
  }
}
