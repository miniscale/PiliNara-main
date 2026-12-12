import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_gift_executor.dart';
import 'package:PiliPlus/models_new/live/lottery_gift_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_gift_policy.dart';
import 'package:PiliPlus/models_new/live/lottery_gift_preflight.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:flutter_test/flutter_test.dart';

class _Transport implements LotteryTransport, LotteryGiftTransport {
  Map<String, dynamic> room = {'room_id': 200, 'uid': 42};
  Map<String, dynamic> data = {};
  final reads = <String>[];
  int sends = 0;
  Future<void> Function()? onRoom, onActivity;
  @override
  Future<Map<String, dynamic>> roomInit(int roomId) async {
    expect(roomId, 200); reads.add('room'); await onRoom?.call(); return room;
  }
  @override
  Future<Map<String, dynamic>> anchorCheck(int roomId) async {
    expect(roomId, 200); reads.add('activity'); await onActivity?.call(); return data;
  }
  @override
  Future<Map<String, dynamic>> readGiftWallet({required bool Function() allowed}) async {
    expect(allowed(), true); reads.add('wallet'); return {'gold': 100};
  }
  @override
  Future<Object?> joinAnchorGift(LotteryActionPlan plan, {required bool Function() allowed}) async {
    expect(allowed(), true); sends++; return {'code': 0};
  }
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('Unexpected request ${invocation.memberName}');
}

void main() {
  final start = DateTime.utc(2026, 12, 11);
  late DateTime clock;
  late bool active, current;
  late _Transport transport;
  late LotteryGiftTarget target;
  late LotteryGiftPreflightGateway gateway;
  Map<String, dynamic> data() => {'id': 300, 'join_type': 1, 'require_type': 0,
    'require_value': 0, 'joined': false, 'gift_id': 7, 'gift_num': 2,
    'gift_price': 50, 'cur_gift_num': 0,
    'end_time': target.endsAt.millisecondsSinceEpoch ~/ 1000};
  setUp(() {
    clock = start; active = current = true;
    transport = _Transport();
    target = LotteryGiftTarget(accountId: 123, roomId: 200, lotteryId: 300,
      targetUid: 42, endsAt: start.add(const Duration(minutes: 1)));
    transport.data = data();
    gateway = LotteryGiftPreflightGateway(accountId: 123, transport: transport,
      isCurrent: () => current, now: () => clock);
  });
  Future<LotteryGiftPreflight> check() => gateway.check(target,
    allowed: () => active, currency: LotteryGiftCurrency.gold);

  test('strict gift detail binds real identity and timestamps without relabeling it free', () async {
    transport.onRoom = () async { clock = start.add(const Duration(seconds: 1)); };
    transport.onActivity = () async { clock = start.add(const Duration(seconds: 2)); };
    final result = await check();
    expect(result.observation.roomCheckedAt, start);
    expect(result.observation.checkedAt, start.add(const Duration(seconds: 1)));
    expect(result.observation.totalGold, 100);
    expect(result.detail.roomId, 200); expect(result.detail.anchorUid, 42);
    expect(result.detail.joined, false); expect(result.detail.lottery.joinSafety, false);
    expect(transport.reads, ['room', 'activity']); expect(transport.sends, 0);
  });
  test('same deadline local and UTC represent one instant without tolerating drift', () async {
    final result = await check();
    expect(result.detail.lottery.endsAt!.isUtc, false);
    expect(target.endsAt.isUtc, true);
    expect(result.detail.lottery.endsAt!.isAtSameMomentAs(target.endsAt), true);
    transport.data['end_time'] = target.endsAt.millisecondsSinceEpoch ~/ 1000 + 1;
    await expectLater(check(), throwsStateError);
  });
  test('unknown or unsupported currency refuses before network', () async {
    await expectLater(gateway.check(target, allowed: () => true), throwsStateError);
    for (final currency in [LotteryGiftCurrency.silver, LotteryGiftCurrency.bag]) {
      await expectLater(gateway.check(target, allowed: () => true, currency: currency), throwsStateError);
    }
    expect(transport.reads, isEmpty);
  });
  test('account and lifecycle refusal before reads and between awaits', () async {
    active = false; await expectLater(check(), throwsStateError);
    active = true; current = false; await expectLater(check(), throwsStateError);
    expect(transport.reads, isEmpty);
    current = true; transport.onRoom = () async { active = false; };
    await expectLater(check(), throwsStateError);
    expect(transport.reads, ['room']);
    active = true; transport.onRoom = null;
    transport.onActivity = () async { current = false; };
    await expectLater(check(), throwsStateError);
    expect(transport.sends, 0);
  });
  test('room and activity latency cannot refresh ten second evidence window', () async {
    transport.onRoom = () async { clock = start.add(const Duration(seconds: 8)); };
    transport.onActivity = () async { clock = start.add(const Duration(seconds: 11)); };
    await expectLater(check(), throwsStateError);
    clock = start;
    transport.onRoom = () async { clock = start.subtract(const Duration(milliseconds: 1)); };
    transport.onActivity = null;
    await expectLater(check(), throwsStateError);
  });
  test('stale or rolled-back room read stops before requesting activity', () async {
    expect((await check()).observation.giftId, 7);
    for (final elapsed in [const Duration(seconds: 11), const Duration(milliseconds: -1)]) {
      clock = start; transport.reads.clear();
      transport.onRoom = () async { clock = start.add(elapsed); };
      await expectLater(check(), throwsStateError);
      expect(transport.reads, ['room']);
    }
  });
  test('invalid real room or host stops before requesting activity', () async {
    expect((await check()).observation.giftId, 7);
    for (final room in <Map<String, dynamic>>[
      {'room_id': 201, 'uid': 42}, {'room_id': 200, 'uid': 43},
      {'room_id': 200, 'roomid': 201, 'uid': 42}, {'room_id': 200},
      {'room_id': 200, 'uid': 42, 'anchor_uid': 43},
      {'room_id': 200.0, 'uid': 42},
    ]) {
      transport.room = room; transport.reads.clear();
      await expectLater(check(), throwsStateError);
      expect(transport.reads, ['room'], reason: room.toString());
    }
  });
  test('room evidence exactly ten seconds old remains usable without refreshing its age', () async {
    transport.onRoom = () async { clock = start.add(const Duration(seconds: 10)); };
    final result = await check();
    expect(result.observation.roomCheckedAt, start);
    expect(result.observation.checkedAt, clock);
    expect(transport.reads, ['room', 'activity']);
  });
  test('real room host and activity identity aliases must agree', () async {
    expect((await check()).observation.giftId, 7);
    for (final room in <Map<String, dynamic>>[
      {'room_id': 201, 'uid': 42}, {'room_id': 200, 'uid': 43},
      {'room_id': 200, 'roomid': 201, 'uid': 42}, {'room_id': 200},
    ]) {
      transport.room = room; await expectLater(check(), throwsStateError);
    }
    transport.room = {'room_id': 200, 'uid': 42};
    for (final patch in [{'id': 301}, {'lottery_id': 301}, {'room_id': 201}, {'ruid': 43}]) {
      transport.data = {...data(), ...patch}; await expectLater(check(), throwsStateError);
    }
  });
  test('missing fractional string or conflicting unjoined status is refused', () async {
    transport.data.remove('joined'); await expectLater(check(), throwsStateError);
    for (final patch in <Map<String, dynamic>>[
      {'joined': true}, {'joined': 0.0}, {'is_join': true}, {'status': 0}, {'status': 2},
    ]) {
      transport.data = {...data(), ...patch}; await expectLater(check(), throwsStateError);
    }
  });
  test('missing conditions or follow membership and unknown text cannot piggyback', () async {
    for (final key in ['require_type', 'require_value']) {
      transport.data = data()..remove(key); await expectLater(check(), throwsStateError);
    }
    for (final patch in <Map<String, dynamic>>[
      {'require_type': 1}, {'require_value': 1}, {'requireType': 1}, {'requireValue': 1},
      {'need_follow': true}, {'need_join_fans_club': true}, {'need_pay': 1},
      {'danmu': 'chat'}, {'disableText': 'blocked'}, {'require_text': '会员'},
      {'join_type_text': 'unknown'}, {'join_requirement_text': '分享后参与'},
    ]) {
      transport.data = {...data(), ...patch}; await expectLater(check(), throwsStateError);
    }
  });
  test('extra condition aliases cannot bypass paid-only preflight', () async {
    for (final key in ['needFollow', 'needJoinFansClub', 'needJoinFanClub', 'needBuy', 'needPay']) {
      for (final value in <Object?>[true, 1, '1', 'true', null, 'unknown', 0.0]) {
        transport.data = {...data(), key: value};
        await expectLater(check(), throwsStateError, reason: '$key=$value');
      }
      for (final value in <Object>[false, 0, '0', 'false']) {
        transport.data = {...data(), key: value};
        expect((await check()).observation.giftId, 7, reason: '$key=$value');
      }
    }
    expect(transport.sends, 0);
  });
  test('gift quote missing unsafe partial or contradicting aliases is refused', () async {
    for (final key in ['gift_id', 'gift_num', 'gift_price', 'cur_gift_num']) {
      transport.data = data()..remove(key); await expectLater(check(), throwsStateError);
    }
    for (final patch in <Map<String, dynamic>>[
      {'gift_price': 50.0}, {'gift_num': 0}, {'giftId': 8}, {'giftPrice': 49},
      {'cur_gift_num': 1}, {'gift_num': 9007199254740992}, {'join_type': 0},
    ]) {
      transport.data = {...data(), ...patch}; await expectLater(check(), throwsStateError);
    }
  });
  test('exact deadline including extension unknown and near-end requires replanning', () async {
    for (final offset in [-1, 1]) {
      transport.data = {...data(), 'end_time': target.endsAt.millisecondsSinceEpoch ~/ 1000 + offset};
      await expectLater(check(), throwsStateError);
    }
    transport.data = data()..remove('end_time'); await expectLater(check(), throwsStateError);
    transport.data = data(); clock = target.endsAt.subtract(const Duration(seconds: 3));
    await expectLater(check(), throwsStateError);
  });
  test('relative deadline uses request start instead of late response receipt', () async {
    transport.data = data()..remove('end_time'); transport.data['time'] = 60;
    transport.onActivity = () async { clock = start.add(const Duration(seconds: 2)); };
    expect((await check()).detail.lottery.endsAt!.isAtSameMomentAs(target.endsAt), true);
  });
  test('nested payload supported but unknown id and transport failure stay closed', () async {
    transport.data = {'data': {'lottery': data()}};
    expect((await check()).observation.giftId, 7);
    transport.data = {'data': {'lottery': data()..remove('id')}};
    await expectLater(check(), throwsStateError);
    transport.onRoom = () async => throw StateError('offline read');
    await expectLater(check(), throwsStateError);
    expect(transport.sends, 0);
  });
  test('room mismatch during executor refresh creates neither intent nor paid send', () async {
    final initial = (await check()).observation;
    final session = LotterySession(now: () => clock, persist: (_) async {});
    final actions = LotteryActionLedger(now: () => clock, write: (_) async {});
    final gifts = LotteryGiftGateway(accountId: 123, transport: transport,
      isCurrent: () => current, now: () => clock);
    transport.room = {'room_id': 200, 'uid': 43}; transport.reads.clear();
    await expectLater(LotteryGiftExecutor(session: session, actions: actions, now: () => clock).join(
      expected: target, initial: initial,
      grant: LotteryActionGrant(accountId: 123, runId: 'mismatch', isCurrent: () => active,
        giftLimitGold: 100, totalGold: 100), allowed: () => active, enabled: true, ignoreGift: false,
      readWallet: (allowed) => gifts.wallet(allowed: allowed, currency: LotteryGiftCurrency.gold),
      refresh: (allowed) => gateway.check(target, allowed: allowed, currency: LotteryGiftCurrency.gold),
      send: (plan, allowed) => gifts.submit(plan, allowed: allowed)), throwsStateError);
    expect(transport.reads, isNot(contains('activity')));
    expect(transport.sends, 0); expect(actions.entries, isEmpty);
    expect(session.records, isEmpty); expect(session.busy, false);
  });
  test('extra condition appearing after wallet blocks both durable intents and paid send', () async {
    for (final key in ['needFollow', 'needJoinFansClub', 'needJoinFanClub', 'needBuy', 'needPay']) {
      transport.data = data(); transport.reads.clear();
      final initial = (await check()).observation;
      var sessionWrites = 0, actionWrites = 0;
      final session = LotterySession(now: () => clock, persist: (_) async { sessionWrites++; });
      final actions = LotteryActionLedger(now: () => clock, write: (_) async { actionWrites++; });
      final gifts = LotteryGiftGateway(accountId: 123, transport: transport,
        isCurrent: () => current, now: () => clock);
      transport.reads.clear();
      await expectLater(LotteryGiftExecutor(session: session, actions: actions, now: () => clock).join(
        expected: target, initial: initial,
        grant: LotteryActionGrant(accountId: 123, runId: key, isCurrent: () => active,
          giftLimitGold: 100, totalGold: 100), allowed: () => active, enabled: true, ignoreGift: false,
        readWallet: (allowed) => gifts.wallet(allowed: allowed, currency: LotteryGiftCurrency.gold),
        refresh: (allowed) {
          transport.data = {...data(), key: true};
          return gateway.check(target, allowed: allowed, currency: LotteryGiftCurrency.gold);
        },
        send: (plan, allowed) => gifts.submit(plan, allowed: allowed)), throwsStateError, reason: key);
      expect(transport.reads, ['wallet', 'room', 'activity'], reason: key);
      expect(transport.sends, 0, reason: key);
      expect(session.records, isEmpty, reason: key);
      expect(actions.entries, isEmpty, reason: key);
      expect(sessionWrites, 0, reason: key);
      expect(actionWrites, 0, reason: key);
      expect(session.busy, false, reason: key);
    }
  });
  test('ended alias during refresh stops before either intent or paid send', () async {
    final initial = (await check()).observation;
    var writes = 0;
    final session = LotterySession(now: () => clock, persist: (_) async { writes++; });
    final actions = LotteryActionLedger(now: () => clock, write: (_) async { writes++; });
    final gifts = LotteryGiftGateway(accountId: 123, transport: transport,
      isCurrent: () => current, now: () => clock);
    for (final patch in <Map<String, dynamic>>[
      {'lotStatus': 2}, {'lot_status': 0, 'lotStatus': 2},
      {'lot_status': 2, 'lotStatus': 0}, {'lotStatus': null},
    ]) {
      transport.data = {...data(), ...patch};
      await expectLater(LotteryGiftExecutor(session: session, actions: actions, now: () => clock).join(
        expected: target, initial: initial,
        grant: LotteryActionGrant(accountId: 123, runId: 'ended-alias', isCurrent: () => active,
          giftLimitGold: 100, totalGold: 100), allowed: () => active, enabled: true, ignoreGift: false,
        readWallet: (allowed) => gifts.wallet(allowed: allowed, currency: LotteryGiftCurrency.gold),
        refresh: (allowed) => gateway.check(target, allowed: allowed, currency: LotteryGiftCurrency.gold),
        send: (plan, allowed) => gifts.submit(plan, allowed: allowed)), throwsStateError);
      expect(transport.sends, 0); expect(writes, 0);
      expect(actions.entries, isEmpty); expect(session.records, isEmpty);
      expect(actions.busy, false); expect(session.busy, false);
    }
  });

  test('preflight gateway wallet executor and receipt compose into one durable send', () async {
    final initial = (await check()).observation;
    final session = LotterySession(now: () => clock, persist: (_) async {});
    final actions = LotteryActionLedger(now: () => clock, write: (_) async {});
    final gifts = LotteryGiftGateway(accountId: 123, transport: transport,
      isCurrent: () => current, now: () => clock);
    final result = await LotteryGiftExecutor(session: session, actions: actions, now: () => clock).join(
      expected: target, initial: initial,
      grant: LotteryActionGrant(accountId: 123, runId: 'preflight', isCurrent: () => active,
        giftLimitGold: 100, totalGold: 100), allowed: () => active, enabled: true, ignoreGift: false,
      readWallet: (allowed) => gifts.wallet(allowed: allowed, currency: LotteryGiftCurrency.gold),
      refresh: (allowed) => gateway.check(target, allowed: allowed, currency: LotteryGiftCurrency.gold),
      send: (plan, allowed) => gifts.submit(plan, allowed: allowed));
    expect(transport.sends, 1); expect(result.state, LotteryActionState.unknown);
    expect(session.records.single.confirmedJoined, true);
    expect(actions.spentGold(123, 'preflight'), 100);
  });
}
