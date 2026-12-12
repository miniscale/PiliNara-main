import 'package:PiliPlus/models_new/live/lottery_action_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_candidate.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_automation.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_join_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_executor.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_policy.dart';
import 'package:PiliPlus/models_new/live/lottery_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:flutter_test/flutter_test.dart';

class _Reads implements LotteryTransport, LotteryActionTransport {
  Map<String, dynamic> room = {'room_id': 2, 'uid': 4};
  Map<String, dynamic> detail = {'id': 3, 'join_type': 0, 'require_type': 1,
    'require_text': '关注主播', 'joined': false, 'time': 60};
  void Function()? afterRoom;
  void Function()? afterDetail;
  final rooms = <int>[];
  final activities = <int>[];
  int writes = 0;
  @override
  Future<Map<String, dynamic>> roomInit(int roomId) async {
    rooms.add(roomId); afterRoom?.call(); return room;
  }
  @override
  Future<Map<String, dynamic>> anchorCheck(int roomId) async {
    activities.add(roomId); afterDetail?.call(); return {'data': {'anchor': detail}};
  }
  @override
  Future<Map<String, dynamic>> readRelation(int targetUid, {required bool Function() allowed}) async {
    expect(targetUid, 4); expect(allowed(), true); return {'attribute': 0};
  }
  @override
  Future<Object?> modifyRelation(int targetUid, {required bool follow, required bool Function() allowed}) async {
    expect(targetUid, 4); expect(follow, true); expect(allowed(), true);
    writes++; return {'code': 0};
  }
  @override
  Future<Object> redPocketInfo(int roomId, int lotId) async => throw StateError('not a red pocket');
  @override
  Future<Map<String, dynamic>> redPocketWinners(int lotId) async => throw StateError('not a result query');
  @override
  Future<Map<String, dynamic>> anchorAwardRecord({int page = 1}) async => throw StateError('not a result query');
  @override
  Future<int> joinAnchor(int roomId, int lotteryId, {required bool Function() allowed}) async => throw StateError('must not participate');
  @override
  Future<int> drawRedPocket(int roomId, int lotteryId, int anchorUid, {required bool Function() allowed}) async => throw StateError('must not participate');
}

class _RedReads extends _Reads {
  _RedReads({int type = 0}) {
    target = type == 3 ? 4 : 99;
    detail = {'lot_id': 3, 'rp_type': type, 'join_requirement': 1,
      'receive_type': 0, 'sender_uid': 99, 'joined': false,
      'end_time': DateTime.utc(2026, 12, 11, 0, 2).millisecondsSinceEpoch ~/ 1000};
  }
  late int target;
  bool following = false;
  int joins = 0;
  @override
  Future<Object> redPocketInfo(int roomId, int lotId) async {
    expect(roomId, 2); expect(lotId, 3);
    activities.add(roomId); afterDetail?.call(); return {'data': {'lot_info': detail}};
  }
  @override
  Future<Map<String, dynamic>> readRelation(int targetUid, {required bool Function() allowed}) async {
    expect(allowed(), true); expect(targetUid, target);
    return {'attribute': following ? 2 : 0, 'fid': target};
  }
  @override
  Future<Object?> modifyRelation(int targetUid, {required bool follow, required bool Function() allowed}) async {
    expect(allowed(), true); expect(targetUid, target); expect(follow, true);
    writes++; following = true; return {'code': 0};
  }
  @override
  Future<int> drawRedPocket(int roomId, int lotteryId, int anchorUid, {required bool Function() allowed}) async {
    expect(allowed(), true); expect(roomId, 2); expect(lotteryId, 3);
    expect(anchorUid, 4); joins++; return 0;
  }
}

void main() {
  final at = DateTime.utc(2026, 12, 11);
  late DateTime clock;
  late bool current;
  late _Reads reads;
  Future<LotteryActionPlan> load({int account = 1, int requested = 20, int lottery = 3}) =>
    LotteryFollowCandidate.loadAnchor(accountId: account, requestedRoomId: requested,
      lotteryId: lottery, transport: reads, allowed: () => current, now: () => clock);
  setUp(() { clock = at; current = true; reads = _Reads(); });
  Future<({LotteryActionPlan plan, LotteryFollowJoinTarget target})> redLoad(_RedReads red,
      {int account = 1, int requested = 20, int lottery = 3}) =>
    LotteryFollowCandidate.loadRedPocket(accountId: account, requestedRoomId: requested,
      lotteryId: lottery, transport: red, allowed: () => current, now: () => clock);

  for (final type in [0, 1, 2, 3]) {
    test('red type $type resolves the explicit target without treating viewer uid as sender', () async {
      final red = _RedReads(type: type);
      red.detail['uid'] = 777;
      final candidate = await redLoad(red);
      expect(candidate.plan.roomId, 2); expect(candidate.plan.targetUid, type == 3 ? 4 : 99);
      expect(candidate.plan.lotteryKind, '人气红包');
      expect(candidate.target, type == 3 ? LotteryFollowJoinTarget.redPocketAnchor : LotteryFollowJoinTarget.redPocketSender);
      expect(red.rooms, [20]); expect(red.activities, [2]); expect(red.writes, 0);
    });
  }
  test('red nested sender identities must agree and can independently identify sender', () async {
    final red = _RedReads()..detail.remove('sender_uid');
    red.detail['sender_info'] = {'uid': '99'};
    red.detail['sender_uinfo'] = {'uid': 99};
    expect((await redLoad(red)).plan.targetUid, 99);
    red.detail['sender_uid'] = 98;
    await expectLater(redLoad(red), throwsStateError);
  });
  test('red missing malformed or conflicting sender fields never fall back to host or uid', () async {
    for (final patch in <Map<String, dynamic>>[
      {}, {'sender_uid': null}, {'sender_uid': 0}, {'sender_uid': 99.0},
      {'sender_uid': 9007199254740992}, {'sender_info': {}}, {'sender_uinfo': null},
      {'sender_uid': 99, 'sender_uinfo': {'uid': 98}},
      {'sender_info': {'uid': 99}, 'sender_uinfo': {'uid': 'oops'}},
    ]) {
      final red = _RedReads()..detail.remove('sender_uid');
      red.detail.addAll({'uid': 99, ...patch});
      await expectLater(redLoad(red), throwsStateError);
      expect(red.writes, 0);
    }
  });
  test('red room and host conflicts are independent of the sender', () async {
    for (final patch in <Map<String, dynamic>>[
      {'room_id': 20}, {'anchor_uid': 99}, {'ruid': null},
      {'ruid': 4, 'anchor_uid': 5}, {'lot_id': 5}, {'id': 7},
    ]) {
      final red = _RedReads()..detail.addAll(patch);
      await expectLater(redLoad(red), throwsStateError);
    }
    final red = _RedReads()..room = {'room_id': 2, 'uid': 4, 'anchor_uid': 99};
    await expectLater(redLoad(red), throwsStateError); expect(red.activities, isEmpty);
  });
  test('red unsupported types conditions and target-changing flags are rejected', () async {
    for (final patch in <Map<String, dynamic>>[
      {'rp_type': 4}, {'rp_type': null}, {'rp_type': 0.0}, {'rp_type': 'unknown'},
      {'join_requirement': 0}, {'receive_type': 1}, {'need_follow': true},
      {'needFollow': '1'},
    ]) {
      final red = _RedReads()..detail.addAll(patch);
      await expectLater(redLoad(red), throwsStateError);
    }
    final red = _RedReads(type: 3)..detail['need_follow'] = false;
    await expectLater(redLoad(red), throwsStateError);
  });
  test('red cancellation at either read boundary prevents any candidate or write', () async {
    final red = _RedReads(); current = false;
    await expectLater(redLoad(red), throwsStateError); expect(red.rooms, isEmpty);
    current = true; red.afterRoom = () => current = false;
    await expectLater(redLoad(red), throwsStateError); expect(red.activities, isEmpty);
    current = true;
    final after = _RedReads()..afterDetail = () => current = false;
    await expectLater(redLoad(after), throwsStateError); expect(after.writes, 0);
  });
  test('red room read 29 seconds can continue but 30 and 31 stop before detail', () async {
    for (final seconds in [29, 30, 31]) {
      clock = at;
      final red = _RedReads()..afterRoom = () => clock = at.add(Duration(seconds: seconds));
      if (seconds == 29) { await redLoad(red); expect(red.activities, [2]); }
      else { await expectLater(redLoad(red), throwsStateError); expect(red.activities, isEmpty); }
    }
  });
  test('red detail timeout and both clock rollback boundaries reject the candidate', () async {
    for (final seconds in [-1, 30]) {
      clock = at;
      final red = _RedReads()..afterDetail = () => clock = at.add(Duration(seconds: seconds));
      await expectLater(redLoad(red), throwsStateError);
    }
    clock = at;
    final red = _RedReads();
    red.afterRoom = () => clock = at.add(const Duration(seconds: 5));
    red.afterDetail = () => clock = at.add(const Duration(seconds: 4));
    await expectLater(redLoad(red), throwsStateError);
  });
  test('red unknown invalid or imminent deadline is not replaced with a default', () async {
    for (final value in [null, 'unknown', 0, -1, at.add(const Duration(seconds: 3)).millisecondsSinceEpoch ~/ 1000]) {
      final red = _RedReads()..detail['end_time'] = value;
      await expectLater(redLoad(red), throwsStateError);
    }
  });
  Future<LotteryActionEntry> redExecute(
    ({LotteryActionPlan plan, LotteryFollowJoinTarget target}) candidate, _RedReads red,
    LotterySession session, LotteryActionLedger actions, LotteryFollowReferences refs,
  ) {
    final gateway = LotteryActionGateway(accountId: 1, transport: red,
      isCurrent: () => current, now: () => clock);
    return LotteryFollowExecutor(session: session, actions: actions, references: refs,
      now: () => clock).follow(plan: candidate.plan,
      grant: LotteryActionGrant(accountId: 1, runId: 'red_explicit', follow: true,
        isCurrent: () => current), allowed: () => current,
      checkActivity: (guarded) => candidate.target == LotteryFollowJoinTarget.redPocketAnchor
        ? gateway.checkRedPocketAnchorFollow(candidate.plan, lotteries: red,
            allowed: guarded, ignoreFollow: false)
        : gateway.checkRedPocketSenderFollow(candidate.plan, lotteries: red,
            allowed: guarded, ignoreFollow: false),
      readRelation: (guarded) => gateway.relation(candidate.plan.targetUid, allowed: guarded),
      send: (allowed) => gateway.submit(candidate.plan, allowed: allowed));
  }
  for (final type in [0, 3]) {
    test('red type $type candidate follows its target then independently qualifies using host for draw', () async {
      final red = _RedReads(type: type);
      final candidate = await redLoad(red);
      final session = LotterySession(persist: (_) async {}, now: () => clock);
      final actions = LotteryActionLedger(write: (_) async {}, now: () => clock);
      final refs = LotteryFollowReferences(write: (_) async {});
      final followed = await redExecute(candidate, red, session, actions, refs);
      expect(followed.state, LotteryActionState.confirmed);
      expect(red.writes, 1); expect(red.joins, 0); expect(session.busy, false);
      expect(refs.entries.single.targetUid, red.target);
      final joined = await session.join(roomId: 2, expectedCanonicalRoomId: 2,
        expected: LiveLottery(id: 3, kind: '人气红包', prize: '', requirement: '',
          endsAt: candidate.plan.endsAt), allowed: () => current,
        gateway: LotteryFollowJoinGateway(accountId: 1, plan: followed.plan,
          target: candidate.target, transport: red, relations: red, references: refs,
          isCurrent: () => current, authorized: () => current, now: () => clock,
          ignoreFollow: false));
      expect(joined.confirmedJoined, true); expect(red.joins, 1);
      expect(session.records.single.accountId, 1); expect(red.writes, 1);
    });
  }
  for (final type in [0, 3]) {
    for (final scenario in ['confirmed', 'without-join', 'join-revoked', 'cancel-read', 'type-changed']) {
      test('red type $type bounded queue refresh and independent join: $scenario', () async {
        final red = _RedReads(type: type);
        // Same UID for host and sender proves target type itself is bound.
        red.target = 4; red.detail['sender_uid'] = 4;
        final candidate = await redLoad(red);
        final queue = LotteryFollowAutomationQueue(chooseDelay: (_) => 0);
        final grant = LotteryActionGrant(accountId: 1, runId: 'queued_red',
          follow: true, isCurrent: () => current);
        queue.arm(grant);
        var joinAuthorized = scenario != 'without-join';
        final session = LotterySession(persist: (_) async {}, now: () => clock);
        final actions = LotteryActionLedger(write: (_) async {
          if (scenario == 'join-revoked') joinAuthorized = false;
        }, now: () => clock);
        final refs = LotteryFollowReferences(write: (_) async {});
        expect(queue.offer(requestedRoomId: 20, plan: candidate.plan, target: candidate.target,
          enabled: true, now: clock, actionRecorded: (_) => false,
          participated: (_) => false), LotteryFollowQueueOffer.queued);
        if (scenario == 'type-changed') red.detail['rp_type'] = type == 3 ? 0 : 3;
        if (scenario == 'cancel-read') red.afterDetail = () => current = false;
        final errors = <Object>[];
        Future<void> tick() => queue.run(now: () => clock, allowed: () => current,
          busy: () => session.busy,
          actionRecorded: (key) => actions.entries.any((entry) => entry.plan.key == key),
          participated: (key) => session.records.any((entry) => entry.key == key),
          onError: (_, error) => errors.add(error),
          dispatch: (task, capturedGrant, allowed) async {
            final capturedJoin = joinAuthorized;
            final fresh = await LotteryFollowCandidate.loadRedPocket(accountId: 1,
              requestedRoomId: task.requestedRoomId, lotteryId: task.plan.lotteryId,
              transport: red, allowed: allowed, now: () => clock);
            if (!task.matchesFreshPlan(fresh.plan, freshTarget: fresh.target)) {
              throw StateError('target type changed');
            }
            final gateway = LotteryActionGateway(accountId: 1, transport: red,
              isCurrent: () => current, now: () => clock);
            final followed = await LotteryFollowExecutor(session: session, actions: actions,
              references: refs, now: () => clock).follow(plan: fresh.plan, grant: capturedGrant,
              allowed: allowed,
              checkActivity: (guarded) => fresh.target == LotteryFollowJoinTarget.redPocketAnchor
                ? gateway.checkRedPocketAnchorFollow(fresh.plan, lotteries: red, allowed: guarded, ignoreFollow: false)
                : gateway.checkRedPocketSenderFollow(fresh.plan, lotteries: red, allowed: guarded, ignoreFollow: false),
              readRelation: (guarded) => gateway.relation(fresh.plan.targetUid, allowed: guarded),
              send: (sendAllowed) async {
                expect(actions.entries.single.state, LotteryActionState.intent);
                return gateway.submit(fresh.plan, allowed: sendAllowed);
              });
            bool joinAllowed() => capturedJoin && joinAuthorized && allowed();
            if (followed.state == LotteryActionState.confirmed && joinAllowed()) {
              expect(session.busy, false);
              await session.join(roomId: 2, expectedCanonicalRoomId: 2,
                expected: LiveLottery(id: 3, kind: '人气红包', prize: '', requirement: '', endsAt: fresh.plan.endsAt),
                allowed: joinAllowed,
                gateway: LotteryFollowJoinGateway(accountId: 1, plan: followed.plan,
                  target: fresh.target, transport: red, relations: red, references: refs,
                  isCurrent: () => current, authorized: joinAllowed, now: () => clock, ignoreFollow: false));
            }
          });
        await tick();
        final stopped = scenario == 'cancel-read' || scenario == 'type-changed';
        expect(red.writes, stopped ? 0 : 1);
        expect(actions.entries.length, stopped ? 0 : 1);
        expect(refs.entries.length, stopped ? 0 : 1);
        expect(red.joins, scenario == 'confirmed' ? 1 : 0);
        expect(session.records.length, scenario == 'confirmed' ? 1 : 0);
        expect(errors.length, scenario == 'type-changed' ? 1 : 0);
        expect(queue.pending, isEmpty); expect(session.busy, false);
        await tick(); expect(red.writes, stopped ? 0 : 1);
      });
    }
  }
  test('red fresh candidate cannot bypass changed target or additional participation conditions', () async {
    for (final patch in <Map<String, dynamic>>[
      {'sender_uid': 98}, {'rp_type': 3}, {'need_pay': true}, {'joined': true},
      {'disableText': 'unsupported'}, {'rpType': 3},
    ]) {
      final red = _RedReads();
      final candidate = await redLoad(red);
      red.detail.addAll(patch);
      final actions = LotteryActionLedger(write: (_) async {}, now: () => clock);
      final refs = LotteryFollowReferences(write: (_) async {});
      await expectLater(redExecute(candidate, red,
        LotterySession(persist: (_) async {}, now: () => clock), actions, refs), throwsStateError);
      expect(actions.entries, isEmpty); expect(refs.entries, isEmpty);
      expect(red.writes, 0); expect(red.joins, 0);
    }
  });
  test('red invalid request identity is rejected before transport', () async {
    final red = _RedReads();
    for (final value in [0, -1, 9007199254740992]) {
      await expectLater(redLoad(red, account: value), throwsArgumentError);
      await expectLater(redLoad(red, requested: value), throwsArgumentError);
      await expectLater(redLoad(red, lottery: value), throwsArgumentError);
    }
    expect(red.rooms, isEmpty);
  });

  test('resolves alias to real room and host without using detail uid', () async {
    reads.room.addAll({'real_room_id': '2', 'anchor_uid': '4'});
    reads.detail['uid'] = 999; // May be the viewer; never a target source.
    final plan = await load();
    expect(reads.rooms, [20]); expect(reads.activities, [2]);
    expect(plan.roomId, 2); expect(plan.targetUid, 4); expect(plan.accountId, 1);
    expect(plan.lotteryId, 3); expect(plan.action, LotteryActionKind.follow);
    expect(plan.endsAt, at.add(const Duration(seconds: 60))); expect(reads.writes, 0);
  });
  test('rejects invalid request identities before reading', () async {
    for (final id in [0, -1, 9007199254740992]) {
      await expectLater(load(account: id), throwsArgumentError);
      await expectLater(load(requested: id), throwsArgumentError);
      await expectLater(load(lottery: id), throwsArgumentError);
    }
    expect(reads.rooms, isEmpty); expect(reads.activities, isEmpty);
  });
  test('rejects missing invalid and conflicting room identities', () async {
    for (final room in <Map<String, dynamic>>[
      {'room_id': 2}, {'uid': 4}, {'room_id': 2, 'uid': 0},
      {'room_id': 2, 'uid': 4, 'ruid': 5},
      {'room_id': 2, 'real_room_id': 7, 'uid': 4},
      {'room_id': 2.0, 'uid': 4}, {'room_id': 2, 'uid': 9007199254740992},
    ]) {
      reads = _Reads()..room = room;
      await expectLater(load(), throwsStateError);
      expect(reads.activities, isEmpty); expect(reads.writes, 0);
    }
  });
  test('rejects changed activity and explicit activity target conflicts', () async {
    for (final patch in <Map<String, dynamic>>[
      {'id': 5}, {'lot_id': 9}, {'room_id': 20}, {'ruid': 5},
      {'anchor_uid': null}, {'ruid': 4, 'anchor_uid': 5},
      {'join_type': 1}, {'require_type': 0}, {'require_type': null},
    ]) {
      reads = _Reads()..detail.addAll(patch);
      await expectLater(load(), throwsStateError); expect(reads.writes, 0);
    }
  });
  test('cancellation before or after either read prevents a plan', () async {
    current = false;
    await expectLater(load(), throwsStateError); expect(reads.rooms, isEmpty);
    current = true; reads.afterRoom = () => current = false;
    await expectLater(load(), throwsStateError); expect(reads.activities, isEmpty);
    current = true; reads = _Reads()..afterDetail = () => current = false;
    await expectLater(load(), throwsStateError); expect(reads.writes, 0);
  });
  test('relative deadline uses detail request start rather than response completion', () async {
    reads.afterRoom = () => clock = at.add(const Duration(seconds: 2));
    reads.afterDetail = () => clock = at.add(const Duration(seconds: 7));
    final plan = await load();
    expect(plan.endsAt, at.add(const Duration(seconds: 62)));
  });
  test('unknown malformed or imminent deadline never becomes a default', () async {
    for (final value in [null, 'unknown', -1, 0, 3]) {
      reads = _Reads()..detail['time'] = value;
      await expectLater(load(), throwsStateError);
    }
    reads = _Reads()..detail.remove('time');
    await expectLater(load(), throwsStateError);
    reads = _Reads()..detail['end_time'] = 'invalid';
    await expectLater(load(), throwsStateError);
  });
  test('slow reads and clock rollback invalidate candidate evidence', () async {
    for (final offset in [-1, 30]) {
      clock = at; reads = _Reads()..afterRoom = () => clock = at.add(Duration(seconds: offset));
      await expectLater(load(), throwsStateError); expect(reads.activities, isEmpty);
      clock = at; reads = _Reads()..afterDetail = () => clock = at.add(Duration(seconds: offset));
      await expectLater(load(), throwsStateError); expect(reads.writes, 0);
    }
  });

  test('room reaching thirty seconds stops before activity query', () async {
    reads.afterRoom = () => clock = at.add(const Duration(seconds: 30));
    await expectLater(load(), throwsStateError);
    expect(reads.rooms, [20]); expect(reads.activities, isEmpty);
  });
  test('clock rollback after activity request start rejects even above initial time', () async {
    reads.afterRoom = () => clock = at.add(const Duration(seconds: 5));
    reads.afterDetail = () => clock = at.add(const Duration(seconds: 4));
    await expectLater(load(), throwsStateError);
    expect(reads.activities, [2]); expect(reads.writes, 0);
  });
  test('clock advancing or reversing between room completion and activity start stops next read', () async {
    for (final next in [at.subtract(const Duration(seconds: 1)), at.add(const Duration(seconds: 30))]) {
      reads = _Reads();
      var samples = 0;
      await expectLater(LotteryFollowCandidate.loadAnchor(accountId: 1,
        requestedRoomId: 20, lotteryId: 3, transport: reads, allowed: () => true,
        now: () => ++samples <= 2 ? at : next), throwsStateError);
      expect(reads.rooms, [20]); expect(reads.activities, isEmpty);
    }
  });

  Future<LotteryActionEntry> execute(LotteryActionPlan plan, LotteryActionLedger ledger,
      LotteryFollowReferences refs) {
    final gateway = LotteryActionGateway(accountId: 1, transport: reads,
      isCurrent: () => current, now: () => clock);
    final executor = LotteryFollowExecutor(session: LotterySession(persist: (_) async {}, now: () => clock),
      actions: ledger, references: refs, now: () => clock);
    return executor.follow(plan: plan, grant: LotteryActionGrant(accountId: 1,
      runId: 'explicit', follow: true, isCurrent: () => current), allowed: () => current,
      checkActivity: (guarded) => gateway.checkAnchorFollow(plan, lotteries: reads, allowed: guarded, ignoreFollow: false),
      readRelation: (guarded) => gateway.relation(plan.targetUid, allowed: guarded),
      send: (allowed) => gateway.submit(plan, allowed: allowed));
  }
  test('candidate plus repeated strict preflight sends only follow and persists guards', () async {
    final plan = await load();
    final ledger = LotteryActionLedger(write: (_) async {}, now: () => clock);
    final refs = LotteryFollowReferences(write: (_) async {});
    final entry = await execute(plan, ledger, refs);
    expect(entry.state, LotteryActionState.confirmed); expect(entry.cleanupAllowed, false);
    expect(reads.rooms, [20, 2]); expect(reads.activities, [2, 2]); expect(reads.writes, 1);
    expect(ledger.entries.length, 1); expect(refs.entries.single.targetUid, 4);
  });
  test('changed relative deadline during repeated preflight rejects before intent', () async {
    final plan = await load();
    clock = at.add(const Duration(milliseconds: 1));
    final ledger = LotteryActionLedger(write: (_) async {}, now: () => clock);
    final refs = LotteryFollowReferences(write: (_) async {});
    await expectLater(execute(plan, ledger, refs), throwsStateError);
    expect(ledger.entries, isEmpty); expect(refs.entries, isEmpty); expect(reads.writes, 0);
  });
  test('candidate plus executor rejects conflicting supported aliases before any intent or relation write', () async {
    for (final patch in <Map<String, dynamic>>[
      {'needFollow': false}, {'curGiftNum': 1}, {'lotStatus': 1},
    ]) {
      reads = _Reads()..detail.addAll(patch);
      final plan = await load();
      final ledger = LotteryActionLedger(write: (_) async {}, now: () => clock);
      final refs = LotteryFollowReferences(write: (_) async {});
      await expectLater(execute(plan, ledger, refs), throwsStateError, reason: '$patch');
      expect(ledger.entries, isEmpty);
      expect(refs.entries, isEmpty);
      expect(reads.writes, 0);
    }
  });
  test('candidate never replaces strict qualification check for additional actions', () async {
    reads.detail['need_pay'] = true;
    final plan = await load();
    final ledger = LotteryActionLedger(write: (_) async {}, now: () => clock);
    final refs = LotteryFollowReferences(write: (_) async {});
    await expectLater(execute(plan, ledger, refs), throwsStateError);
    expect(reads.writes, 0); expect(ledger.entries, isEmpty); expect(refs.entries, isEmpty);
  });
}
