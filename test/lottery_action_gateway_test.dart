import 'dart:async';
import 'package:PiliPlus/models_new/live/lottery_action_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_executor.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_policy.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:flutter_test/flutter_test.dart';

class _Transport implements LotteryActionTransport {
  Map<String, dynamic> relation = {'attribute': 0};
  Object? response = {'code': 0};
  Future<Map<String, dynamic>> Function()? reading;
  Future<Object?> Function()? sending;
  int reads = 0, writes = 0;
  int expectedTarget = 4;
  @override
  Future<Map<String, dynamic>> readRelation(int targetUid, {required bool Function() allowed}) async {
    expect(allowed(), true); reads++; return reading == null ? relation : await reading!();
  }
  @override
  Future<Object?> modifyRelation(int targetUid, {required bool follow, required bool Function() allowed}) async {
    expect(targetUid, expectedTarget); expect(follow, true); expect(allowed(), true);
    writes++; return sending == null ? response : await sending!();
  }
}
class _Lotteries implements LotteryTransport {
  Map<String, dynamic> room = {'room_id': 2, 'uid': 4};
  Map<String, dynamic> detail = {'id': 3, 'join_type': 0, 'require_type': 1,
    'require_text': '关注主播', 'joined': false, 'time': 60};
  void Function()? afterRoom;
  void Function()? afterDetail;
  final calls = <String>[];
  @override
  Future<Map<String, dynamic>> roomInit(int roomId) async { calls.add('room'); afterRoom?.call(); return room; }
  @override
  Future<Map<String, dynamic>> anchorCheck(int roomId) async { calls.add('detail'); afterDetail?.call(); return detail; }
  @override
  Future<Object> redPocketInfo(int roomId, int lotId) async => throw StateError('not expected');
  @override
  Future<Map<String, dynamic>> redPocketWinners(int lotId) async => throw StateError('not expected');
  @override
  Future<Map<String, dynamic>> anchorAwardRecord({int page = 1}) async => throw StateError('not expected');
  @override
  Future<int> joinAnchor(int roomId, int lotteryId, {required bool Function() allowed}) async => throw StateError('must not join');
  @override
  Future<int> drawRedPocket(int roomId, int lotteryId, int anchorUid, {required bool Function() allowed}) async => throw StateError('must not join');
}
class _RedLotteries extends _Lotteries {
  _RedLotteries(DateTime at) {
    detail = {'lot_id': 3, 'rp_type': 3, 'join_requirement': 1, 'receive_type': 0,
      'joined': false, 'require_text': '关注主播', 'sender_uid': 99,
      'end_time': at.add(const Duration(minutes: 1)).millisecondsSinceEpoch ~/ 1000};
  }
  bool nested = false;
  @override
  Future<Map<String, dynamic>> anchorCheck(int roomId) async => throw StateError('red preflight must not query anchor lottery');
  @override
  Future<Object> redPocketInfo(int roomId, int lotId) async {
    expect(roomId, 2); expect(lotId, 3); calls.add('red'); afterDetail?.call();
    return nested ? {'data': {'lot_info': detail}} : detail;
  }
}
void main() {
  final at = DateTime.utc(2026, 12, 11);
  LotteryActionPlan plan({int account = 1, LotteryActionKind action = LotteryActionKind.follow}) => LotteryActionPlan(
    accountId: account, roomId: 2, lotteryId: 3, lotteryKind: '天选', targetUid: 4,
    action: action, endsAt: at.add(const Duration(minutes: 1)));
  test('all follow targets reject membership and payment aliases before relation writes', () async {
    const aliases = {
      'needJoinFansClub': 'need_join_fans_club',
      'needJoinFanClub': 'need_join_fan_club',
      'needBuy': 'need_buy', 'needPay': 'need_pay',
    };
    final transport = _Transport();
    final gateway = LotteryActionGateway(accountId: 1, transport: transport,
      isCurrent: () => true, now: () => at);
    for (final target in ['anchor', 'redAnchor', 'redSender']) {
      final action = LotteryActionPlan(accountId: 1, roomId: 2, lotteryId: 3,
        lotteryKind: target == 'anchor' ? '天选' : '人气红包',
        targetUid: target == 'redSender' ? 99 : 4, action: LotteryActionKind.follow,
        endsAt: at.add(const Duration(minutes: 1)));
      Future<void> check(Map<String, dynamic> patch) {
        final data = target == 'anchor' ? _Lotteries() : _RedLotteries(at);
        if (target == 'redSender') {
          data.detail.addAll({'rp_type': 0, 'require_text': '关注发红包的用户'});
        }
        data.detail.addAll(patch);
        if (target == 'anchor') {
          return gateway.checkAnchorFollow(action, lotteries: data, allowed: () => true, ignoreFollow: false);
        }
        if (target == 'redAnchor') {
          return gateway.checkRedPocketAnchorFollow(action, lotteries: data, allowed: () => true, ignoreFollow: false);
        }
        return gateway.checkRedPocketSenderFollow(action, lotteries: data, allowed: () => true, ignoreFollow: false);
      }
      for (final pair in aliases.entries) {
        for (final value in <Object?>[true, 1, '1', 'true', null, 'unknown', 0.0]) {
          await expectLater(check({pair.key: value}), throwsStateError, reason: '$target ${pair.key}=$value');
          await expectLater(check({pair.value: false, pair.key: value}), throwsStateError);
        }
        for (final value in <Object>[false, 0, '0', 'false']) {
          await check({pair.key: value});
        }
      }
    }
    expect(transport.reads, 0); expect(transport.writes, 0);
  });

  test('membership aliases stop follow executor before relation and durable writes', () async {
    for (final key in ['needJoinFansClub', 'needJoinFanClub', 'needBuy', 'needPay']) {
      final transport = _Transport();
      final reads = _Lotteries()..detail[key] = true;
      final gateway = LotteryActionGateway(accountId: 1, transport: transport, isCurrent: () => true, now: () => at);
      var writes = 0;
      final session = LotterySession(persist: (_) async { writes++; }, now: () => at);
      final actions = LotteryActionLedger(write: (_) async { writes++; }, now: () => at);
      final references = LotteryFollowReferences(write: (_) async { writes++; });
      final executor = LotteryFollowExecutor(session: session, actions: actions,
        references: references, now: () => at);
      await expectLater(executor.follow(plan: plan(),
        grant: LotteryActionGrant(accountId: 1, runId: key, follow: true, isCurrent: () => true),
        allowed: () => true,
        checkActivity: (guarded) => gateway.checkAnchorFollow(plan(), lotteries: reads, allowed: guarded, ignoreFollow: false),
        readRelation: (guarded) => gateway.relation(4, allowed: guarded),
        send: (allowed) => gateway.submit(plan(), allowed: allowed)), throwsStateError, reason: key);
      expect(transport.reads, 0); expect(transport.writes, 0); expect(writes, 0);
      expect(actions.entries, isEmpty); expect(references.entries, isEmpty);
      expect(session.records, isEmpty); expect(session.busy, false);
    }
  });

  group('sender-follow red-pocket preflight', () {
    late DateTime clock;
    late bool current;
    late _Transport transport;
    late LotteryActionGateway gateway;
    LotteryActionPlan senderPlan() => LotteryActionPlan(accountId: 1, roomId: 2, lotteryId: 3,
      lotteryKind: '人气红包', targetUid: 99, action: LotteryActionKind.follow,
      endsAt: at.add(const Duration(minutes: 1)));
    _RedLotteries reads() => _RedLotteries(at)..detail.addAll({
      'rp_type': 0, 'require_text': '关注发红包的用户', 'anchor_uid': 4});
    Future<void> check(_RedLotteries data) => gateway.checkRedPocketSenderFollow(senderPlan(),
      lotteries: data, allowed: () => current, ignoreFollow: false);
    setUp(() {
      clock = at; current = true; transport = _Transport()..expectedTarget = 99;
      gateway = LotteryActionGateway(accountId: 1, transport: transport, isCurrent: () => current, now: () => clock);
    });
    test('defaults closed and accepts only evidenced sender identities across supported types', () async {
      final data = reads();
      await expectLater(gateway.checkRedPocketSenderFollow(senderPlan(), lotteries: data, allowed: () => true), throwsStateError);
      expect(data.calls, isEmpty);
      for (final type in [0, 1, 2]) {
        final good = reads()..detail['rp_type'] = type;
        await check(good); expect(good.calls, ['room', 'red']);
      }
      for (final key in ['sender_uinfo', 'sender_info']) {
        final good = reads()..nested = true;
        good.detail.remove('sender_uid'); good.detail[key] = {'uid': '99'};
        await check(good);
      }
      final consistent = reads()..detail.addAll({'sender_uinfo': {'uid': 99}, 'sender_info': {'uid': '99'}});
      await check(consistent); expect(transport.writes, 0);
    });
    test('missing conflicting malformed or imprecise sender fields never fall back to host or uid', () async {
      await check(reads());
      final missing = reads()..detail.remove('sender_uid'); missing.detail['uid'] = 99;
      await expectLater(check(missing), throwsStateError);
      for (final patch in <Map<String, dynamic>>[
        {'sender_uid': 4}, {'sender_uid': null}, {'sender_uid': 99.0},
        {'sender_uid': 9007199254740992}, {'sender_uinfo': {'uid': 4}},
        {'sender_uinfo': {}}, {'sender_uinfo': null}, {'sender_info': {'uid': 4}},
        {'sender_info': '99'}, {'sender_info': {'uid': 0}},
      ]) {
        await expectLater(check(reads()..detail.addAll(patch)), throwsStateError, reason: patch.toString());
      }
      expect(transport.writes, 0);
    });
    test('anchor-follow flags type aliases and anchor wording cannot silently change sender target', () async {
      await check(reads());
      for (final patch in <Map<String, dynamic>>[
        {'need_follow': true}, {'needFollow': '1'}, {'need_follow': null},
        {'need_follow': 0.0}, {'rp_type': 3}, {'rp_type': 4}, {'rp_type': 5},
        {'rpType': 3}, {'require_text': '关注主播'}, {'join_requirement_text': '分享后参与'},
      ]) {
        await expectLater(check(reads()..detail.addAll(patch)), throwsStateError, reason: patch.toString());
      }
      await check(reads()..detail.addAll({'need_follow': false, 'needFollow': '0'}));
    });
    test('host evidence stays independent of the sender and conflicting room or host refuses', () async {
      await check(reads());
      for (final room in <Map<String, dynamic>>[
        {'room_id': 2}, {'room_id': 2, 'uid': 4, 'ruid': 8}, {'room_id': 8, 'uid': 4},
      ]) {
        final data = reads()..room = room;
        await expectLater(check(data), throwsStateError); expect(data.calls, ['room']);
      }
      await expectLater(check(reads()..detail['anchor_uid'] = 99), throwsStateError);
      await expectLater(check(reads()..detail['room_id'] = 8), throwsStateError);
    });
    test('sender path preserves status extra-condition cancellation and deadline checks', () async {
      for (final patch in <Map<String, dynamic>>[
        {'joined': true}, {'user_status': 0}, {'gift_num': 1}, {'need_pay': true},
        {'need_join_fans_club': true}, {'disableText': 'blocked'},
        {'end_time': senderPlan().endsAt.millisecondsSinceEpoch ~/ 1000 + 1},
      ]) {
        await expectLater(check(reads()..detail.addAll(patch)), throwsStateError);
      }
      final cancelled = reads()..afterRoom = () { current = false; };
      await expectLater(check(cancelled), throwsStateError); expect(cancelled.calls, ['room']);
      current = true;
      final rolledBack = reads()..afterDetail = () { clock = at.subtract(const Duration(seconds: 1)); };
      await expectLater(check(rolledBack), throwsStateError);
      expect(transport.writes, 0);
    });
    test('executor persists sender rather than host and does not replay an unknown follow', () async {
      transport.response = {};
      final actions = LotteryActionLedger(now: () => clock, write: (_) async {});
      final refs = LotteryFollowReferences(write: (_) async {});
      final session = LotterySession(now: () => clock, persist: (_) async {});
      final executor = LotteryFollowExecutor(session: session, actions: actions, references: refs, now: () => clock);
      Future<LotteryActionEntry> run() => executor.follow(plan: senderPlan(),
        grant: LotteryActionGrant(accountId: 1, runId: 'sender_follow', follow: true, isCurrent: () => current),
        allowed: () => current, checkActivity: (guarded) => gateway.checkRedPocketSenderFollow(senderPlan(), lotteries: reads(), allowed: guarded, ignoreFollow: false),
        readRelation: (guarded) => gateway.relation(99, allowed: guarded),
        send: (allowed) => gateway.submit(senderPlan(), allowed: allowed));
      expect((await run()).state, LotteryActionState.unknown);
      expect((await run()).state, LotteryActionState.unknown);
      expect(transport.writes, 1); expect(actions.entries.single.plan.targetUid, 99);
      expect(refs.entries.single.targetUid, 99); expect(refs.entries.single.roomId, 2);
      expect(session.records, isEmpty); expect(session.busy, false);
    });
  });
  group('anchor-follow red-pocket preflight', () {
    late DateTime clock;
    late bool current;
    late _Transport transport;
    late LotteryActionGateway gateway;
    LotteryActionPlan redPlan() => LotteryActionPlan(accountId: 1, roomId: 2, lotteryId: 3,
      lotteryKind: '人气红包', targetUid: 4, action: LotteryActionKind.follow,
      endsAt: at.add(const Duration(minutes: 1)));
    Future<void> check(_RedLotteries reads) => gateway.checkRedPocketAnchorFollow(redPlan(),
      lotteries: reads, allowed: () => current, ignoreFollow: false);
    setUp(() {
      clock = at; current = true; transport = _Transport();
      gateway = LotteryActionGateway(accountId: 1, transport: transport, isCurrent: () => current, now: () => clock);
    });
    test('defaults closed and binds anchor rather than red-pocket sender', () async {
      final reads = _RedLotteries(at)..nested = true;
      await expectLater(gateway.checkRedPocketAnchorFollow(redPlan(), lotteries: reads, allowed: () => true), throwsStateError);
      expect(reads.calls, isEmpty);
      await check(reads);
      expect(reads.calls, ['room', 'red']); expect(transport.writes, 0);
      reads.detail.addAll({'rp_type': '3', 'join_requirement': '1', 'receive_type': '0', 'need_follow': true});
      await check(reads);
    });
    test('sender-follow legacy membership share and missing types stay unsupported', () async {
      await check(_RedLotteries(at));
      for (final patch in <Map<String, dynamic>>[
        for (final type in [0, 1, 2, 4, 5, 99]) {'rp_type': type},
        {'join_requirement': 0}, {'join_requirement': 2}, {'receive_type': 1},
        {'rpType': 0}, {'joinRequirement': 2}, {'receiveType': 1},
        {'rp_type': 3.0}, {'need_follow': false}, {'needFollow': false},
      ]) {
        final reads = _RedLotteries(at)..detail.addAll(patch);
        await expectLater(check(reads), throwsStateError, reason: patch.toString());
      }
      for (final key in ['rp_type', 'join_requirement', 'receive_type']) {
        final reads = _RedLotteries(at)..detail.remove(key);
        await expectLater(check(reads), throwsStateError);
      }
      expect(transport.writes, 0);
    });
    test('room and host conflicts stop before reading activity', () async {
      for (final room in <Map<String, dynamic>>[
        {'room_id': 9, 'uid': 4}, {'room_id': 2, 'uid': 99}, {'room_id': 2},
        {'room_id': 2, 'uid': 4, 'ruid': 99}, {'room_id': 2, 'roomid': 9, 'uid': 4},
      ]) {
        final reads = _RedLotteries(at)..room = room;
        await expectLater(check(reads), throwsStateError);
        expect(reads.calls, ['room']);
      }
    });
    test('explicit activity binding aliases must agree and ambiguous sender fields do not choose a target', () async {
      final good = _RedLotteries(at)..detail.addAll({'uid': 99, 'sender_uid': 99, 'anchor_uid': 4, 'room_id': 2});
      await check(good);
      for (final patch in <Map<String, dynamic>>[
        {'lot_id': 8}, {'id': 8}, {'room_id': 9}, {'anchor_uid': 99}, {'ruid': null},
      ]) {
        final reads = _RedLotteries(at)..detail.addAll(patch);
        await expectLater(check(reads), throwsStateError);
      }
      await expectLater(check(_RedLotteries(at)..detail.remove('lot_id')), throwsStateError);
    });
    test('only explicit unjoined evidence is accepted without status-code guesses', () async {
      await check(_RedLotteries(at));
      for (final patch in <Map<String, dynamic>>[
        {'joined': true}, {'joined': 0.0}, {'is_join': true}, {'user_status': 0},
        {'user_status': 1}, {'userStatus': 0}, {'status': 0}, {'lot_status': 2}, {'lotStatus': 2},
      ]) {
        await expectLater(check(_RedLotteries(at)..detail.addAll(patch)), throwsStateError);
      }
      await expectLater(check(_RedLotteries(at)..detail.remove('joined')), throwsStateError);
    });
    test('gifts extra requirements malformed text and conflicting aliases cannot piggyback', () async {
      await check(_RedLotteries(at));
      for (final patch in <Map<String, dynamic>>[
        {'gift_id': 7}, {'giftNum': 1}, {'gift_price': 50}, {'curGiftNum': 1},
        {'require_type': 2}, {'joinType': 1}, {'need_buy': true}, {'need_pay': 1},
        {'need_join_fans_club': true}, {'danmu': 'chat'}, {'disableText': 'blocked'},
        {'join_requirement_text': '分享后参与'}, {'requireText': '关注发红包的用户'},
        {'require_text': null}, {'disable_text': 0},
      ]) {
        await expectLater(check(_RedLotteries(at)..detail.addAll(patch)), throwsStateError, reason: patch.toString());
      }
      expect(transport.writes, 0);
    });
    test('deadline instants and request-start server-time correction remain exact', () async {
      final delayed = _RedLotteries(at)
        ..afterDetail = () { clock = at.add(const Duration(seconds: 2)); }
        ..detail['current_time'] = at.millisecondsSinceEpoch ~/ 1000;
      await check(delayed);
      for (final offset in [-1, 1]) {
        clock = at;
        final reads = _RedLotteries(at)..detail['end_time'] = redPlan().endsAt.millisecondsSinceEpoch ~/ 1000 + offset;
        await expectLater(check(reads), throwsStateError);
      }
      clock = at;
      await expectLater(check(_RedLotteries(at)..detail.remove('end_time')), throwsStateError);
      clock = redPlan().endsAt.subtract(const Duration(seconds: 3));
      await expectLater(check(_RedLotteries(at)), throwsStateError);
    });
    test('cancellation rollback and thirty-second age stop at each read boundary', () async {
      for (final elapsed in [const Duration(seconds: 30), const Duration(milliseconds: -1)]) {
        clock = at;
        final reads = _RedLotteries(at)..afterRoom = () { clock = at.add(elapsed); };
        await expectLater(check(reads), throwsStateError); expect(reads.calls, ['room']);
      }
      clock = at;
      final cancelled = _RedLotteries(at)..afterRoom = () { current = false; };
      await expectLater(check(cancelled), throwsStateError); expect(cancelled.calls, ['room']);
      current = true;
      for (final elapsed in [const Duration(seconds: 30), const Duration(milliseconds: -1)]) {
        clock = at;
        final reads = _RedLotteries(at)..afterDetail = () { clock = at.add(elapsed); };
        await expectLater(check(reads), throwsStateError);
      }
      clock = at;
      final lateCancel = _RedLotteries(at)..afterDetail = () { current = false; };
      await expectLater(check(lateCancel), throwsStateError);
      expect(transport.writes, 0);
    });
    test('red follow composes with shared ledger and references without replaying unknown receipts', () async {
      transport.response = {'message': 'unknown'};
      final actions = LotteryActionLedger(now: () => clock, write: (_) async {});
      final refs = LotteryFollowReferences(write: (_) async {});
      final executor = LotteryFollowExecutor(session: LotterySession(now: () => clock, persist: (_) async {}),
        actions: actions, references: refs, now: () => clock);
      Future<LotteryActionEntry> run() => executor.follow(plan: redPlan(),
        grant: LotteryActionGrant(accountId: 1, runId: 'red_follow', follow: true, isCurrent: () => current),
        allowed: () => current, checkActivity: (guarded) => gateway.checkRedPocketAnchorFollow(redPlan(), lotteries: _RedLotteries(at), allowed: guarded, ignoreFollow: false),
        readRelation: (guarded) => gateway.relation(4, allowed: guarded),
        send: (allowed) => gateway.submit(redPlan(), allowed: allowed));
      expect((await run()).state, LotteryActionState.unknown);
      expect((await run()).state, LotteryActionState.unknown);
      expect(transport.writes, 1); expect(actions.entries.length, 1);
      expect(refs.entries.single.kind, '人气红包'); expect(refs.entries.single.targetUid, 4);
    });
  });
  test('anchor follow preflight defaults to filtered and accepts only verified sole follow requirement', () async {
    final transport = _Transport();
    final reads = _Lotteries();
    final gateway = LotteryActionGateway(accountId: 1, transport: transport, isCurrent: () => true, now: () => at);
    await expectLater(gateway.checkAnchorFollow(plan(), lotteries: reads, allowed: () => true), throwsStateError);
    expect(reads.calls, isEmpty);
    await gateway.checkAnchorFollow(plan(), lotteries: reads, allowed: () => true, ignoreFollow: false);
    expect(reads.calls, ['room', 'detail']); expect(transport.writes, 0);
    for (final change in <Map<String, dynamic>>[
      {'join_type': 1}, {'require_type': 2}, {'gift_num': 1}, {'danmu': 'send'},
      {'need_pay': true}, {'need_follow': false}, {'joined': true}, {'status': 0},
      {'room_id': 9}, {'anchor_uid': 9}, {'require_text': '关注并分享'},
      {'time': 59}, {'time': 61}, {'disabled_text': '不可参与'}, {'joinType': 1},
    ]) {
      final bad = _Lotteries(); bad.detail.addAll(change);
      await expectLater(gateway.checkAnchorFollow(plan(), lotteries: bad, allowed: () => true, ignoreFollow: false),
        throwsStateError, reason: change.toString());
    }
    final missing = _Lotteries()..detail.remove('joined');
    await expectLater(gateway.checkAnchorFollow(plan(), lotteries: missing, allowed: () => true, ignoreFollow: false), throwsStateError);
  });
  test('follow condition aliases reject extra requirements after a valid baseline', () async {
    final transport = _Transport();
    final gateway = LotteryActionGateway(accountId: 1, transport: transport, isCurrent: () => true, now: () => at.toLocal());
    final reads = _Lotteries();
    await gateway.checkAnchorFollow(plan(), lotteries: reads, allowed: () => true, ignoreFollow: false);
    for (final key in ['join_requirement_text', 'disableText']) {
      for (final value in <Object?>['分享后参与', null, 1]) {
        final bad = _Lotteries()..detail[key] = value;
        await expectLater(gateway.checkAnchorFollow(plan(), lotteries: bad, allowed: () => true, ignoreFollow: false),
          throwsStateError, reason: '$key=$value');
      }
    }
    expect(transport.writes, 0);
  });
  test('anchor follow validates every supported target gift and status alias', () async {
    final transport = _Transport();
    final gateway = LotteryActionGateway(accountId: 1, transport: transport, isCurrent: () => true, now: () => at);
    for (final patch in <Map<String, Object?>>[
      {'needFollow': false}, {'needFollow': null}, {'needFollow': 2},
      {'curGiftNum': 1}, {'cur_gift_num': 0, 'curGiftNum': 1},
      {'lotStatus': 1}, {'lot_status': 0, 'lotStatus': null},
    ]) {
      final reads = _Lotteries()..detail.addAll(patch);
      await expectLater(gateway.checkAnchorFollow(plan(), lotteries: reads,
        allowed: () => true, ignoreFollow: false), throwsStateError, reason: '$patch');
    }
    final valid = _Lotteries()..detail.addAll({'need_follow': true, 'needFollow': '1',
      'cur_gift_num': 0, 'curGiftNum': '0', 'lot_status': 0, 'lotStatus': '0'});
    await gateway.checkAnchorFollow(plan(), lotteries: valid, allowed: () => true, ignoreFollow: false);
    expect(transport.reads, 0);
    expect(transport.writes, 0);
  });

  test('follow deadline compares instants while preserving exact deadline binding', () async {
    final gateway = LotteryActionGateway(accountId: 1, transport: _Transport(), isCurrent: () => true, now: () => at);
    final reads = _Lotteries()..detail['end_time'] = plan().endsAt.millisecondsSinceEpoch ~/ 1000;
    await gateway.checkAnchorFollow(plan(), lotteries: reads, allowed: () => true, ignoreFollow: false);
    reads.detail['end_time'] = plan().endsAt.millisecondsSinceEpoch ~/ 1000 + 1;
    await expectLater(gateway.checkAnchorFollow(plan(), lotteries: reads, allowed: () => true, ignoreFollow: false), throwsStateError);
  });
  test('follow relative deadline starts at activity request instead of response arrival', () async {
    var clock = at;
    final gateway = LotteryActionGateway(accountId: 1, transport: _Transport(), isCurrent: () => true, now: () => clock);
    final reads = _Lotteries()..afterDetail = () { clock = at.add(const Duration(seconds: 2)); };
    await gateway.checkAnchorFollow(plan(), lotteries: reads, allowed: () => true, ignoreFollow: false);
    expect(reads.calls, ['room', 'detail']);
  });
  test('follow preflight rejects clock rollback at either read boundary', () async {
    var clock = at;
    final gateway = LotteryActionGateway(accountId: 1, transport: _Transport(), isCurrent: () => true, now: () => clock);
    final first = _Lotteries()..afterRoom = () { clock = at.subtract(const Duration(milliseconds: 1)); };
    await expectLater(gateway.checkAnchorFollow(plan(), lotteries: first, allowed: () => true, ignoreFollow: false), throwsStateError);
    expect(first.calls, ['room']);
    clock = at;
    final second = _Lotteries()
      ..afterRoom = () { clock = at.add(const Duration(seconds: 1)); }
      ..afterDetail = () { clock = at; };
    await expectLater(gateway.checkAnchorFollow(plan(), lotteries: second, allowed: () => true, ignoreFollow: false), throwsStateError);
  });
  test('canonical host conflicts and cancellation between reads prevent activity preflight', () async {
    var current = true;
    final gateway = LotteryActionGateway(accountId: 1, transport: _Transport(), isCurrent: () => current, now: () => at);
    final wrong = _Lotteries()..room = {'room_id': 2, 'uid': 9};
    await expectLater(gateway.checkAnchorFollow(plan(), lotteries: wrong, allowed: () => true, ignoreFollow: false), throwsStateError);
    expect(wrong.calls, ['room']);
    final cancelled = _Lotteries()..afterRoom = () { current = false; };
    await expectLater(gateway.checkAnchorFollow(plan(), lotteries: cancelled, allowed: () => true, ignoreFollow: false), throwsStateError);
    expect(cancelled.calls, ['room']);
  });
  test('anchor room read reaching thirty seconds stops before activity request', () async {
    var clock = at;
    final transport = _Transport();
    final gateway = LotteryActionGateway(accountId: 1, transport: transport, isCurrent: () => true, now: () => clock);
    final fresh = _Lotteries()
      ..detail['end_time'] = plan().endsAt.millisecondsSinceEpoch ~/ 1000
      ..afterRoom = () { clock = at.add(const Duration(seconds: 29)); };
    await gateway.checkAnchorFollow(plan(), lotteries: fresh, allowed: () => true, ignoreFollow: false);
    expect(fresh.calls, ['room', 'detail']);
    for (final seconds in [30, 31]) {
      clock = at;
      final stale = _Lotteries()..afterRoom = () { clock = at.add(Duration(seconds: seconds)); };
      await expectLater(gateway.checkAnchorFollow(plan(), lotteries: stale, allowed: () => true, ignoreFollow: false), throwsStateError);
      expect(stale.calls, ['room'], reason: 'room read lasted $seconds seconds');
    }
    expect(transport.writes, 0);
  });
  test('expired preflight reads and ended plans cannot dispatch follow', () async {
    var clock = at;
    final transport = _Transport();
    final gateway = LotteryActionGateway(accountId: 1, transport: transport, isCurrent: () => true, now: () => clock);
    final slow = _Lotteries()..afterDetail = () { clock = at.add(const Duration(seconds: 30)); };
    await expectLater(gateway.checkAnchorFollow(plan(), lotteries: slow, allowed: () => true, ignoreFollow: false), throwsStateError);
    clock = at.add(const Duration(seconds: 57));
    await expectLater(gateway.submit(plan(), allowed: () => true), throwsStateError);
    expect(transport.writes, 0);
  });
  test('real gateway and follow executor persist before dispatch and stop unknown-intent replays', () async {
    final transport = _Transport()..response = {'message': 'delivery unknown'};
    final reads = _Lotteries();
    final gateway = LotteryActionGateway(accountId: 1, transport: transport, isCurrent: () => true, now: () => at);
    final writes = <Map<String, Object>>[];
    final ledger = LotteryActionLedger(now: () => at, write: (value) async { writes.add(value); });
    final executor = LotteryFollowExecutor(session: LotterySession(persist: (_) async {}, now: () => at),
      actions: ledger, references: LotteryFollowReferences(write: (_) async {}), now: () => at);
    Future<LotteryActionEntry> run() => executor.follow(plan: plan(),
      grant: LotteryActionGrant(accountId: 1, runId: 'run', follow: true, isCurrent: () => true),
      allowed: () => true,
      checkActivity: (guarded) => gateway.checkAnchorFollow(plan(), lotteries: reads, allowed: guarded, ignoreFollow: false),
      readRelation: (guarded) => gateway.relation(4, allowed: guarded),
      send: (allowed) {
        expect(writes.length, 1); expect(ledger.entries.single.state, LotteryActionState.intent);
        return gateway.submit(plan(), allowed: allowed);
      });
    expect((await run()).state, LotteryActionState.unknown);
    expect((await run()).state, LotteryActionState.unknown);
    expect(transport.writes, 1); expect(transport.reads, 1); expect(writes.length, 2);
  });
  test('strict response classification never accepts participation-only or malformed codes', () {
    for (final code in [0, 0.0]) { expect(LotteryActionGateway.responseState({'code': code}), LotteryActionState.confirmed); }
    for (final code in [9100001, -101, 1]) { expect(LotteryActionGateway.responseState({'code': code}), LotteryActionState.rejected); }
    for (final body in <Object?>[null, [], {}, {'code': '0'}, {'code': null}, {'code': true}, {'code': 0.1}, {'code': double.nan}]) {
      expect(LotteryActionGateway.responseState(body), LotteryActionState.unknown);
    }
  });
  test('requested identity binds strict fresh relation and rejects conflicts', () async {
    final transport = _Transport();
    final gateway = LotteryActionGateway(accountId: 1, transport: transport, isCurrent: () => true, now: () => at);
    final relation = await gateway.relation(4, allowed: () => true);
    expect(relation.accountId, 1); expect(relation.targetUid, 4); expect(relation.canFollow, true);
    for (final data in <Map<String, dynamic>>[{}, {'attribute': 2, 'fid': 5}, {'attribute': 99}]) {
      transport.relation = data;
      await expectLater(gateway.relation(4, allowed: () => true), throwsStateError);
    }
    await expectLater(gateway.submit(plan(account: 9), allowed: () => true), throwsStateError);
    await expectLater(gateway.submit(plan(action: LotteryActionKind.unfollow), allowed: () => true), throwsStateError);
    expect(transport.writes, 0);
  });
  test('cancellation before and during read rejects without subsequent write', () async {
    var current = false;
    final transport = _Transport();
    final gateway = LotteryActionGateway(accountId: 1, transport: transport, isCurrent: () => current, now: () => at);
    await expectLater(gateway.relation(4, allowed: () => true), throwsStateError); expect(transport.reads, 0);
    current = true;
    transport.reading = () async { current = false; return {'attribute': 0}; };
    await expectLater(gateway.relation(4, allowed: () => true), throwsStateError);
    await expectLater(gateway.submit(plan(), allowed: () => true), throwsStateError);
    expect(transport.writes, 0);
  });
  test('slow read cannot become a fresh relation merely by completing late', () async {
    var clock = at;
    final transport = _Transport()..reading = () async { clock = at.add(const Duration(seconds: 30)); return {'attribute': 0}; };
    final gateway = LotteryActionGateway(accountId: 1, transport: transport, isCurrent: () => true, now: () => clock);
    await expectLater(gateway.relation(4, allowed: () => true), throwsStateError);
  });
  test('late explicit write receipt survives cancellation for original ledger', () async {
    final response = Completer<Object?>();
    final started = Completer<void>();
    var current = true;
    final transport = _Transport()..sending = () { started.complete(); return response.future; };
    final gateway = LotteryActionGateway(accountId: 1, transport: transport, isCurrent: () => current, now: () => at);
    final pending = gateway.submit(plan(), allowed: () => true);
    await started.future; current = false; response.complete({'code': 0});
    expect(await pending, LotteryActionState.confirmed); expect(transport.writes, 1);
  });
}
