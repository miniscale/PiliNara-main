import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_action_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_join_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_candidate.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_policy.dart';
import 'package:PiliPlus/models_new/live/lottery_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';

// Offline protocol fixtures only: none of these callbacks claims real-account
// qualification, sends HTTP, or authorizes production participation.
class _Relations implements LotteryActionTransport {
  Map<String, dynamic> data = {'attribute': 2};
  Future<void> Function()? beforeResponse;
  int reads = 0, writes = 0;
  int? requestedTarget;
  @override
  Future<Map<String, dynamic>> readRelation(int targetUid,
      {required bool Function() allowed}) async {
    if (!allowed()) throw StateError('cancelled');
    requestedTarget = targetUid;
    reads++;
    await beforeResponse?.call();
    return data;
  }
  @override
  Future<Object?> modifyRelation(int targetUid,
      {required bool follow, required bool Function() allowed}) async {
    writes++;
    throw StateError('qualification adapter must never change relations');
  }
}

class _Lotteries implements LotteryTransport {
  Map<String, dynamic> room = {'room_id': 2, 'uid': 4};
  late Map<String, dynamic> activity;
  final calls = <String>[];
  void Function()? afterRoom, afterActivity;
  Future<void> Function()? beforeSend;
  int joins = 0;
  int? sentHost;
  @override
  Future<Map<String, dynamic>> roomInit(int roomId) async {
    expect(roomId, 2);
    calls.add('room');
    afterRoom?.call();
    return room;
  }
  @override
  Future<Map<String, dynamic>> anchorCheck(int roomId) async {
    expect(roomId, 2);
    calls.add('anchor');
    afterActivity?.call();
    return activity;
  }
  @override
  Future<Object> redPocketInfo(int roomId, int lotId) async {
    expect(roomId, 2);
    expect(lotId, 3);
    calls.add('red');
    afterActivity?.call();
    return {'data': {'lot_info': activity}};
  }
  @override
  Future<int> joinAnchor(int roomId, int lotteryId,
      {required bool Function() allowed}) async {
    expect(roomId, 2);
    expect(lotteryId, 3);
    await beforeSend?.call();
    if (!allowed()) throw StateError('cancelled after signing');
    joins++;
    return 0;
  }
  @override
  Future<int> drawRedPocket(int roomId, int lotteryId, int anchorUid,
      {required bool Function() allowed}) async {
    sentHost = anchorUid;
    return joinAnchor(roomId, lotteryId, allowed: allowed);
  }
  @override
  Future<Map<String, dynamic>> redPocketWinners(int lotId) async => throw StateError('unexpected result read');
  @override
  Future<Map<String, dynamic>> anchorAwardRecord({int page = 1}) async => throw StateError('unexpected history read');
}

class _Harness {
  _Harness({this.target = LotteryFollowJoinTarget.anchor, bool ignoreFollow = false}) {
    final sender = target == LotteryFollowJoinTarget.redPocketSender;
    plan = LotteryActionPlan(accountId: 1, roomId: 2, lotteryId: 3,
        lotteryKind: target == LotteryFollowJoinTarget.anchor ? '天选' : '人气红包',
        targetUid: sender ? 99 : 4, action: LotteryActionKind.follow,
        endsAt: at.add(const Duration(minutes: 2)));
    lotteries.activity = target == LotteryFollowJoinTarget.anchor
        ? {'id': 3, 'join_type': 0, 'require_type': 1, 'joined': false,
            'require_text': '关注主播', 'end_time': plan.endsAt.millisecondsSinceEpoch ~/ 1000}
        : {'lot_id': 3, 'rp_type': sender ? 0 : 3, 'join_requirement': 1,
            'receive_type': 0, 'joined': false, 'sender_uid': 99,
            'require_text': sender ? '关注发红包的用户' : '关注主播',
            'end_time': plan.endsAt.millisecondsSinceEpoch ~/ 1000};
    references = LotteryFollowReferences(write: (_) async {
      referenceWrites++;
      await beforeReferenceSave?.call();
    });
    gateway = LotteryFollowJoinGateway(accountId: 1, plan: plan, target: target,
        transport: lotteries, relations: relations, references: references,
        isCurrent: () => current, authorized: () => authorized,
        now: () => clock, ignoreFollow: ignoreFollow);
    session = LotterySession(now: () => clock, persist: (_) async {
      participationWrites++;
      await beforeParticipationSave?.call();
    });
  }
  static final at = DateTime.utc(2026, 12, 11);
  final LotteryFollowJoinTarget target;
  DateTime clock = at;
  bool current = true, authorized = true;
  final lotteries = _Lotteries();
  final relations = _Relations();
  late LotteryFollowReferences references;
  late LotteryActionPlan plan;
  late LotteryFollowJoinGateway gateway;
  late LotterySession session;
  int referenceWrites = 0, participationWrites = 0;
  Future<void> Function()? beforeReferenceSave, beforeParticipationSave;
  LiveLottery get expected => LiveLottery(id: 3, kind: plan.lotteryKind,
      prize: '', requirement: '关注', joinSafety: false, endsAt: plan.endsAt);
  Future<LotteryFollowJoinDetail> check() => gateway.check(2, expected);
  Future<LotteryParticipation> join() => session.join(gateway: gateway,
      roomId: 2, expected: expected, allowed: () => current);
}

void main() {
  Future<void> discoverExisting(_Harness h) async {
    final ({LotteryActionPlan plan, LotteryFollowJoinTarget target}) candidate;
    bool allowed() => h.current && h.authorized;
    if (h.target == LotteryFollowJoinTarget.anchor) {
      candidate = (plan: await LotteryFollowCandidate.loadAnchor(accountId: 1,
        requestedRoomId: 2, lotteryId: 3, transport: h.lotteries,
        allowed: allowed, now: () => h.clock), target: LotteryFollowJoinTarget.anchor);
    } else {
      candidate = await LotteryFollowCandidate.loadRedPocket(accountId: 1,
        requestedRoomId: 2, lotteryId: 3, transport: h.lotteries,
        allowed: allowed, now: () => h.clock);
    }
    h.gateway = LotteryFollowJoinGateway(accountId: 1, plan: candidate.plan,
      target: candidate.target, transport: h.lotteries, relations: h.relations,
      references: h.references, isCurrent: () => h.current,
      authorized: () => h.authorized, now: () => h.clock, ignoreFollow: false);
  }

  for (final target in LotteryFollowJoinTarget.values) {
    test('$target existing follow candidate joins without any follow grant or relation write', () async {
      final h = _Harness(target: target);
      await discoverExisting(h);
      final first = await h.join();
      expect(first.confirmedJoined, true);
      expect(h.relations.writes, 0);
      expect(h.referenceWrites, 1);
      expect(h.participationWrites, 2);
      expect(h.lotteries.joins, 1);
      expect(h.expected.joinSafety, false);
      expect(h.lotteries.calls, ['room', target == LotteryFollowJoinTarget.anchor ? 'anchor' : 'red',
        'room', target == LotteryFollowJoinTarget.anchor ? 'anchor' : 'red']);
      // Another deliberate click may recheck, but cannot resubmit the durable key.
      await discoverExisting(h);
      final again = await h.join();
      expect(again.key, first.key);
      expect(h.session.records.length, 1);
      expect(h.lotteries.joins, 1);
      expect(h.relations.writes, 0);
    });
    test('$target existing follow entry never follows an unqualified relation', () async {
      for (final attribute in [0, 3, 128]) {
        final h = _Harness(target: target);
        h.relations.data = {'attribute': attribute};
        await discoverExisting(h);
        await expectLater(h.join(), throwsStateError);
        expect(h.relations.writes, 0);
        expect(h.references.entries, isEmpty);
        expect(h.session.records, isEmpty);
        expect(h.lotteries.joins, 0);
      }
    });
    test('$target candidate changes are rejected by repeated strict existing-follow qualification', () async {
      for (final patch in <Map<String, dynamic>>[
        {'need_pay': true}, {'anchor_uid': 55},
        {'end_time': (_Harness.at.millisecondsSinceEpoch ~/ 1000) + 121},
      ]) {
        final h = _Harness(target: target);
        await discoverExisting(h);
        h.lotteries.activity.addAll(patch);
        await expectLater(h.join(), throwsStateError, reason: '$patch');
        expect(h.relations.writes, 0);
        expect(h.session.records, isEmpty);
        expect(h.lotteries.joins, 0);
      }
    });
    test('$target existing follow permission revoked during reference save creates no participation', () async {
      final h = _Harness(target: target);
      await discoverExisting(h);
      h.beforeReferenceSave = () async { h.authorized = false; };
      await expectLater(h.join(), throwsStateError);
      expect(h.references.entries.length, 1); // Conservative reference survives cancellation.
      expect(h.session.records, isEmpty);
      expect(h.participationWrites, 0);
      expect(h.lotteries.joins, 0);
      expect(h.relations.writes, 0);
      h.authorized = true;
      await expectLater(h.join(), throwsStateError); // The captured run stays revoked.
    });
  }

  test('existing follow qualification rejects supported alias restrictions before references or participation intent', () async {
    for (final patch in <Map<String, dynamic>>[
      {'needFollow': false}, {'curGiftNum': 1}, {'lotStatus': 1},
    ]) {
      final h = _Harness();
      h.lotteries.activity.addAll(patch);
      await expectLater(h.join(), throwsStateError, reason: '$patch');
      expect(h.relations.reads, 0);
      expect(h.relations.writes, 0);
      expect(h.references.entries, isEmpty);
      expect(h.session.records, isEmpty);
      expect(h.lotteries.joins, 0);
    }
  });

  test('default ignoreFollow closes reads; independent run permission is required', () async {
    final filtered = _Harness(ignoreFollow: true);
    await expectLater(filtered.check(), throwsStateError);
    expect(filtered.lotteries.calls, isEmpty);
    expect(filtered.relations.reads, 0);
    final denied = _Harness()..authorized = false;
    await expectLater(denied.check(), throwsStateError);
    expect(denied.lotteries.calls, isEmpty);
    denied.authorized = true;
    await expectLater(denied.check(), throwsStateError); // Same run never revives.
  });

  test('only explicit following attributes qualify, preserving public classification', () async {
    for (final attribute in [1, 2, 6]) {
      final h = _Harness();
      h.relations.data = {'attribute': attribute, 'fid': 4};
      final detail = await h.check();
      expect(detail.lottery.joinSafety, isNot(true));
      expect(detail.qualificationCurrentFor(1), true);
      expect(detail.qualificationCurrentFor(7), false);
      expect(detail.plan.targetUid, 4);
      expect(h.references.entries.single.targetUid, 4);
      expect(h.referenceWrites, 1);
      expect(h.relations.writes, 0);
      expect(h.lotteries.joins, 0);
    }
  });

  test('unfollowed blocked unknown and wrong-target relations never issue evidence', () async {
    for (final data in <Map<String, dynamic>>[
      {'attribute': 0}, {'attribute': 128}, {'attribute': 3}, {},
      {'attribute': 2, 'fid': 99}, {'attribute': 2, 'mtime': -1},
    ]) {
      final h = _Harness();
      h.relations.data = data;
      await expectLater(h.join(), throwsStateError, reason: '$data');
      expect(h.referenceWrites, 0);
      expect(h.session.records, isEmpty);
      expect(h.lotteries.joins, 0);
    }
  });

  for (final target in LotteryFollowJoinTarget.values) {
    test('$target uses strict fresh checks and the session durable intent before one join', () async {
      final h = _Harness(target: target);
      h.lotteries.beforeSend = () async {
        expect(h.session.records.single.state, LotteryParticipationState.submitting);
        expect(h.participationWrites, 1);
        expect(h.referenceWrites, 1);
      };
      final record = await h.join();
      expect(record.confirmedJoined, true);
      expect(record.state, LotteryParticipationState.joined);
      expect(h.lotteries.calls, ['room', target == LotteryFollowJoinTarget.anchor ? 'anchor' : 'red']);
      expect(h.relations.requestedTarget, target == LotteryFollowJoinTarget.redPocketSender ? 99 : 4);
      expect(h.references.entries.single.targetUid, h.plan.targetUid);
      expect(h.lotteries.sentHost, target == LotteryFollowJoinTarget.anchor ? null : 4);
      expect(h.lotteries.joins, 1);
      expect(h.relations.writes, 0);
      expect(h.session.busy, false);
    });
  }

  test('extra conditions and missing explicit nonparticipation stay outside whitelist', () async {
    for (final target in LotteryFollowJoinTarget.values) {
      for (final patch in <Map<String, dynamic>>[
        {'gift_num': 1}, {'need_pay': true}, {'need_join_fans_club': true},
        {'require_text': '分享后参与'}, {'joined': true}, {'status': 0},
        {'disableText': 'blocked'}, {'join_type': 2},
      ]) {
        final h = _Harness(target: target);
        h.lotteries.activity.addAll(patch);
        await expectLater(h.check(), throwsStateError, reason: '$target $patch');
        expect(h.relations.reads, 0);
        expect(h.references.entries, isEmpty);
      }
      final h = _Harness(target: target);
      h.lotteries.activity.remove('joined');
      await expectLater(h.check(), throwsStateError);
    }
  });

  test('fresh room host activity id and exact end must still match captured plan', () async {
    for (final patch in <Map<String, dynamic>>[
      {'id': 9}, {'room_id': 9}, {'anchor_uid': 9},
      {'end_time': (_Harness.at.millisecondsSinceEpoch ~/ 1000) + 121},
    ]) {
      final h = _Harness();
      h.lotteries.activity.addAll(patch);
      await expectLater(h.check(), throwsStateError, reason: '$patch');
      expect(h.relations.reads, 0);
    }
    final h = _Harness();
    h.lotteries.room['uid'] = 9;
    await expectLater(h.check(), throwsStateError);
    expect(h.lotteries.calls, ['room']);
  });

  test('sender target never falls back to host or ambiguous activity uid', () async {
    final h = _Harness(target: LotteryFollowJoinTarget.redPocketSender);
    h.lotteries.activity.remove('sender_uid');
    h.lotteries.activity['uid'] = 99;
    await expectLater(h.check(), throwsStateError);
    expect(h.relations.reads, 0);
  });

  test('each check rereads room activity and relation and invalidates old signed detail', () async {
    final h = _Harness();
    final first = await h.check();
    final second = await h.check();
    expect(first.qualificationCurrentFor(1), false);
    expect(second.qualificationCurrentFor(1), true);
    expect(h.lotteries.calls, ['room', 'anchor', 'room', 'anchor']);
    expect(h.relations.reads, 2);
    await expectLater(h.gateway.submit(first, allowed: () => true), throwsStateError);
    expect(h.lotteries.joins, 0);
    h.relations.data = {'attribute': 0};
    await expectLater(h.check(), throwsStateError);
    expect(second.qualificationCurrentFor(1), false);
  });

  test('forged plain detail and another gateway signed object cannot submit', () async {
    final h = _Harness();
    final signed = await h.check();
    final forged = LotteryJoinDetail(roomId: signed.roomId, lottery: signed.lottery,
        joined: false, anchorUid: signed.anchorUid);
    await expectLater(h.gateway.submit(forged, allowed: () => true), throwsStateError);
    final other = _Harness();
    await other.check();
    await expectLater(other.gateway.submit(signed, allowed: () => true), throwsStateError);
    expect(h.lotteries.joins + other.lotteries.joins, 0);
  });

  test('room activity relation and reference awaits all observe cancellation', () async {
    for (final stage in ['room', 'activity', 'relation', 'reference']) {
      final h = _Harness();
      void cancel() { h.authorized = false; }
      switch (stage) {
        case 'room': h.lotteries.afterRoom = cancel;
        case 'activity': h.lotteries.afterActivity = cancel;
        case 'relation': h.relations.beforeResponse = () async { cancel(); };
        case 'reference': h.beforeReferenceSave = () async { cancel(); };
      }
      await expectLater(h.join(), throwsStateError, reason: stage);
      expect(h.session.records, isEmpty);
      expect(h.lotteries.joins, 0);
      expect(h.session.busy, false);
    }
  });

  test('late room or relation and aggregate preflight time expire at exactly 30 seconds', () async {
    for (final stage in ['room', 'relation', 'aggregate']) {
      final h = _Harness();
      if (stage == 'room') h.lotteries.afterRoom = () { h.clock = h.clock.add(const Duration(seconds: 30)); };
      if (stage == 'relation') h.relations.beforeResponse = () async { h.clock = h.clock.add(const Duration(seconds: 30)); };
      if (stage == 'aggregate') {
        h.lotteries.afterActivity = () { h.clock = h.clock.add(const Duration(seconds: 20)); };
        h.relations.beforeResponse = () async { h.clock = h.clock.add(const Duration(seconds: 10)); };
      }
      await expectLater(h.check(), throwsStateError, reason: stage);
      expect(h.referenceWrites, 0);
    }
  });

  for (final target in LotteryFollowJoinTarget.values) {
    test('$target pre-issuance rollback between activity and relation prevents participation', () async {
      final h = _Harness(target: target);
      var activityClockSamples = 0;
      h.lotteries.afterActivity = () {
        h.clock = _Harness.at.add(const Duration(seconds: 29));
      };
      h.gateway = LotteryFollowJoinGateway(accountId: 1, plan: h.plan, target: target,
        transport: h.lotteries, relations: h.relations, references: h.references,
        isCurrent: () => h.current, authorized: () => h.authorized,
        ignoreFollow: false, now: () {
          // The strict activity response guard and completion sample both see
          // 29 seconds. Roll back only after that successful activity check.
          if (h.clock == _Harness.at.add(const Duration(seconds: 29)) &&
              ++activityClockSamples > 2) {
            h.clock = _Harness.at.add(const Duration(seconds: 1));
          }
          return h.clock;
        });
      await expectLater(h.join(), throwsStateError);
      expect(activityClockSamples, 3);
      expect(h.relations.reads, 0);
      expect(h.referenceWrites, 0);
      expect(h.participationWrites, 0);
      expect(h.references.entries, isEmpty);
      expect(h.session.records, isEmpty);
      expect(h.lotteries.joins, 0);
      expect(h.session.busy, false);
    });
  }

  for (final target in LotteryFollowJoinTarget.values) {
    test('$target rollback inside permission sampling permanently revokes issued evidence', () async {
      final h = _Harness(target: target);
      var probe = false;
      var samples = 0;
      h.gateway = LotteryFollowJoinGateway(accountId: 1, plan: h.plan, target: target,
        transport: h.lotteries, relations: h.relations, references: h.references,
        isCurrent: () => h.current, authorized: () => h.authorized,
        ignoreFollow: false, now: () {
          if (probe && ++samples == 2) {
            h.clock = _Harness.at.add(const Duration(seconds: 28));
          }
          return h.clock;
        });
      final detail = await h.check();
      h.clock = _Harness.at.add(const Duration(seconds: 29));
      probe = true;
      expect(detail.qualificationCurrentFor(1), false);
      expect(samples, 2);
      probe = false;
      h.clock = _Harness.at.add(const Duration(seconds: 29));
      expect(detail.qualificationCurrentFor(1), false);
      await expectLater(h.gateway.submit(detail, allowed: () => true), throwsStateError);
      expect(h.lotteries.joins, 0);
    });
  }

  test('issued proof expires at 30 seconds and rejects clock rollback', () async {
    final h = _Harness();
    final detail = await h.check();
    h.clock = h.clock.add(const Duration(seconds: 29));
    expect(detail.qualificationCurrentFor(1), true);
    h.clock = h.clock.add(const Duration(seconds: 1));
    expect(detail.qualificationCurrentFor(1), false);
    await expectLater(h.gateway.submit(detail, allowed: () => true), throwsStateError);
    final rollback = _Harness();
    final rolled = await rollback.check();
    rollback.clock = rollback.clock.subtract(const Duration(microseconds: 1));
    expect(rolled.qualificationCurrentFor(1), false);
  });

  test('observed clock rollback permanently revokes the issued proof after recovery', () async {
    final h = _Harness();
    final detail = await h.check();
    h.clock = _Harness.at.add(const Duration(seconds: 29));
    expect(detail.qualificationCurrentFor(1), true);
    h.clock = _Harness.at.add(const Duration(seconds: 28));
    expect(detail.qualificationCurrentFor(1), false);
    h.clock = _Harness.at.add(const Duration(seconds: 29));
    expect(detail.qualificationCurrentFor(1), false);
    await expectLater(h.gateway.submit(detail, allowed: () => true), throwsStateError);
    expect(h.lotteries.joins, 0);
  });

  for (final target in LotteryFollowJoinTarget.values) {
    test('$target advancing clock keeps relative deadline anchored to activity request', () async {
      Future<({DateTime requestAt, LotteryFollowJoinDetail detail})> issue(DateTime? end) async {
        final h = _Harness(target: target);
        if (end != null) {
          h.plan = LotteryActionPlan(accountId: 1, roomId: 2, lotteryId: 3,
            lotteryKind: h.plan.lotteryKind, targetUid: h.plan.targetUid,
            action: LotteryActionKind.follow, endsAt: end);
          h.lotteries.activity.remove('end_time');
          if (target == LotteryFollowJoinTarget.anchor) {
            h.lotteries.activity['time'] = 120;
          } else {
            h.lotteries.activity.addAll({'end_time': 1120, 'current_time': 1000});
          }
        }
        late DateTime requestAt;
        h.lotteries.afterActivity = () { requestAt = h.clock; };
        h.gateway = LotteryFollowJoinGateway(accountId: 1, plan: h.plan, target: target,
          transport: h.lotteries, relations: h.relations, references: h.references,
          isCurrent: () => h.current, authorized: () => h.authorized,
          ignoreFollow: false, now: () => h.clock = h.clock.add(const Duration(microseconds: 1)));
        final detail = await h.check();
        expect(detail.qualificationCurrentFor(1), true);
        return (requestAt: requestAt, detail: detail);
      }
      // First observe the transport boundary using an absolute deadline, then
      // repeat the same advancing clock with a relative protocol response.
      final probe = await issue(null);
      final expectedEnd = probe.requestAt.add(const Duration(seconds: 120));
      final relative = await issue(expectedEnd);
      expect(relative.requestAt, probe.requestAt);
      expect(relative.detail.lottery.endsAt!.isAtSameMomentAs(expectedEnd), true);
    });
  }

  test('relative countdown uses verified request start and exact end', () async {
    final h = _Harness();
    h.lotteries.activity.remove('end_time');
    h.lotteries.activity['time'] = 120;
    h.lotteries.afterActivity = () { h.clock = h.clock.add(const Duration(seconds: 5)); };
    final detail = await h.check();
    expect(detail.lottery.endsAt, h.plan.endsAt);
    expect(detail.qualificationCurrentFor(1), true);
  });

  test('reference persistence failure prevents qualification and participation intent', () async {
    final h = _Harness();
    h.beforeReferenceSave = () async { throw StateError('reference disk failed'); };
    await expectLater(h.join(), throwsStateError);
    expect(h.references.storageFailed, true);
    expect(h.session.records, isEmpty);
    expect(h.lotteries.joins, 0);
  });

  test('qualification expiry during reference persistence never issues a detail', () async {
    final h = _Harness();
    h.beforeReferenceSave = () async { h.clock = h.clock.add(const Duration(seconds: 30)); };
    await expectLater(h.join(), throwsStateError);
    expect(h.referenceWrites, 1);
    expect(h.session.records, isEmpty);
    expect(h.lotteries.joins, 0);
  });

  test('participation intent persistence failure never sends', () async {
    final h = _Harness();
    h.beforeParticipationSave = () async { throw StateError('participation disk failed'); };
    await expectLater(h.join(), throwsStateError);
    expect(h.session.records.single.state, LotteryParticipationState.submitting);
    expect(h.lotteries.joins, 0);
  });

  test('expiry or cancellation during participation persistence keeps intent with zero sends', () async {
    for (final expire in [false, true]) {
      final h = _Harness();
      h.beforeParticipationSave = () async {
        if (expire) { h.clock = h.clock.add(const Duration(seconds: 30)); }
        else { h.authorized = false; }
      };
      await expectLater(h.join(), throwsStateError);
      expect(h.session.records.single.state, LotteryParticipationState.submitting);
      expect(h.lotteries.joins, 0);
    }
  });

  test('last transport callback rechecks run permission, freshness and exact deadline margin', () async {
    for (final change in ['permission', 'freshness', 'deadline']) {
      final h = _Harness();
      if (change == 'deadline') h.clock = h.plan.endsAt.subtract(const Duration(seconds: 4));
      h.lotteries.beforeSend = () async {
        if (change == 'permission') h.authorized = false;
        if (change == 'freshness') h.clock = h.clock.add(const Duration(seconds: 30));
        if (change == 'deadline') h.clock = h.clock.add(const Duration(seconds: 1));
      };
      final result = await h.join();
      expect(result.state, LotteryParticipationState.unknown);
      expect(h.lotteries.joins, 0, reason: change);
      expect(h.participationWrites, 2);
    }
  });

  test('signed detail is single-use and concurrent sends do not bypass signing guard', () async {
    final h = _Harness();
    final detail = await h.check();
    final signing = Completer<void>();
    h.lotteries.beforeSend = () => signing.future;
    final first = h.gateway.submit(detail, allowed: () => true);
    await expectLater(h.gateway.submit(detail, allowed: () => true), throwsStateError);
    signing.complete();
    expect(await first, 0);
    expect(detail.qualificationCurrentFor(1), false);
    await expectLater(h.gateway.submit(detail, allowed: () => true), throwsStateError);
    expect(h.lotteries.joins, 1);
  });

  test('plain follow activity detail remains blocked by session free check', () async {
    final h = _Harness();
    final ordinary = LotteryServiceGateway(accountId: 1, transport: h.lotteries, isCurrent: () => true);
    await expectLater(h.session.join(gateway: ordinary, roomId: 2,
        expected: h.expected, allowed: () => true), throwsStateError);
    expect(h.session.records, isEmpty);
    expect(h.lotteries.joins, 0);
  });
}
