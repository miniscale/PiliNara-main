import 'dart:async';

import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _red({bool joined = false}) => {
  'lot_id': 20, 'rp_type': 0, 'join_requirement': 0, 'receive_type': 0,
  'joined': joined, 'end_time': 253402300799,
};

LiveLottery _expected({String kind = '人气红包'}) => LiveLottery(
  id: 20, kind: kind, prize: 'test', requirement: '',
);

LotteryParticipation _record({String kind = '人气红包', bool confirmed = false}) =>
    LotteryParticipation(accountId: 123, roomId: 1000, lotteryId: 20,
      kind: kind, prize: 'test', createdAt: DateTime.utc(2000),
      endsAt: DateTime.utc(2001), state: LotteryParticipationState.unknown,
      message: 'test', confirmedJoined: confirmed);

class _Transport implements LotteryTransport {
  Map<String, dynamic> room = {'room_id': 1000, 'uid': 30};
  Map<String, dynamic> anchor = {'id': 20, 'joined': false};
  Object red = _red();
  Map<String, dynamic> winners = {'lot_id': 20, 'winner_info': <Object>[]};
  final history = <int, Map<String, dynamic>>{};
  bool failHistory = false;
  bool failRoom = false;
  void Function(int)? afterHistory;
  bool failDetail = false;
  bool failWinners = false;
  void Function()? afterRoom;
  void Function()? afterDetail;
  void Function()? afterWinners;
  final calls = <String>[];
  // Signing waits before the final dispatch guard; receipt waits after dispatch.
  Future<void> Function(bool Function() allowed)? beforeDispatch;
  Future<int>? receipt;
  void Function()? afterDispatch;

  @override
  Future<Map<String, dynamic>> roomInit(int roomId) async {
    calls.add('room:$roomId');
    afterRoom?.call();
    if (failRoom) throw StateError('room unavailable');
    return room;
  }

  @override
  Future<Map<String, dynamic>> anchorCheck(int roomId) async {
    calls.add('anchor:$roomId');
    afterDetail?.call();
    if (failDetail) throw StateError('detail unavailable');
    return anchor;
  }

  @override
  Future<Object> redPocketInfo(int roomId, int lotId) async {
    calls.add('red:$roomId:$lotId');
    afterDetail?.call();
    if (failDetail) throw StateError('detail unavailable');
    return red;
  }

  @override
  Future<Map<String, dynamic>> redPocketWinners(int lotId) async {
    calls.add('winners:$lotId');
    afterWinners?.call();
    if (failWinners) throw StateError('winners unavailable');
    return winners;
  }

  @override
  Future<Map<String, dynamic>> anchorAwardRecord({int page = 1}) async {
    calls.add('history:$page');
    afterHistory?.call(page);
    if (failHistory) throw StateError('history unavailable');
    return history[page] ?? {'list': <Object>[], 'page_count': 0};
  }

  @override
  Future<int> joinAnchor(int roomId, int lotteryId,
      {required bool Function() allowed}) async {
    if (beforeDispatch != null) await beforeDispatch!(allowed);
    if (!allowed()) throw StateError('cancelled');
    calls.add('join:$roomId:$lotteryId');
    afterDispatch?.call();
    return receipt == null ? 0 : await receipt!;
  }

  @override
  Future<int> drawRedPocket(int roomId, int lotteryId, int anchorUid,
      {required bool Function() allowed}) async {
    if (beforeDispatch != null) await beforeDispatch!(allowed);
    if (!allowed()) throw StateError('cancelled');
    calls.add('draw:$roomId:$lotteryId:$anchorUid');
    afterDispatch?.call();
    return receipt == null ? 0 : await receipt!;
  }
}

void main() {
  late _Transport transport;
  late LotteryServiceGateway gateway;
  late bool current;

  setUp(() {
    current = true;
    transport = _Transport();
    gateway = LotteryServiceGateway(accountId: 123, transport: transport,
      isCurrent: () => current);
  });

  group('free participation request-start time evidence', () {
    final start = DateTime.utc(2026, 12, 11);
    late DateTime clock;
    setUp(() {
      clock = start;
      gateway = LotteryServiceGateway(accountId: 123, transport: transport,
        isCurrent: () => current, now: () => clock);
      transport.anchor = {'id': 20, 'joined': false, 'join_type': 0, 'require_type': 0, 'time': 10};
      transport.red = {..._red(), 'end_time': 110, 'current_time': 100};
    });
    test('relative anchor and server-delta red deadlines bind to detail request start', () async {
      for (final kind in ['天选', '人气红包']) {
        clock = start;
        transport.afterRoom = () { clock = start.add(const Duration(seconds: 2)); };
        transport.afterDetail = () { clock = start.add(const Duration(seconds: 6)); };
        final checked = await gateway.check(10, _expected(kind: kind));
        expect(checked.lottery.endsAt!.isAtSameMomentAs(start.add(const Duration(seconds: 12))), true, reason: kind);
      }
    });
    test('room expiry and rollback stop before requesting activity while 29 seconds remains usable', () async {
      for (final elapsed in [const Duration(seconds: 30), const Duration(seconds: 31), const Duration(microseconds: -1)]) {
        clock = start; transport.calls.clear();
        transport.afterRoom = () { clock = start.add(elapsed); };
        await expectLater(gateway.check(10, _expected()), throwsStateError);
        expect(transport.calls, ['room:10']);
      }
      clock = start; transport.calls.clear();
      transport.afterRoom = () { clock = start.add(const Duration(seconds: 29)); };
      await gateway.check(10, _expected());
      expect(transport.calls, ['room:10', 'red:1000:20']);
    });
    test('detail cannot refresh expired room evidence or accept a clock rollback', () async {
      transport.afterRoom = () { clock = start.add(const Duration(seconds: 2)); };
      for (final elapsed in [const Duration(seconds: 30), const Duration(seconds: 31), const Duration(seconds: 1)]) {
        clock = start;
        transport.afterDetail = () { clock = start.add(elapsed); };
        await expectLater(gateway.check(10, _expected()), throwsStateError);
      }
    });
    test('expired relative countdown refuses before durable intent and post for both kinds', () async {
      for (final kind in ['天选', '人气红包']) {
        for (final seconds in [7, 8, 11]) {
          clock = start; transport.calls.clear();
          transport.afterDetail = () { clock = start.add(Duration(seconds: seconds)); };
          var saves = 0;
          final session = LotterySession(now: () => clock, persist: (_) async { saves++; });
          await expectLater(session.join(gateway: gateway, roomId: 10, expected: _expected(kind: kind),
            allowed: () => true), throwsStateError, reason: '$kind latency=$seconds');
          expect(saves, 0); expect(session.records, isEmpty); expect(session.busy, false);
          expect(transport.calls.any((call) => call.startsWith('join:') || call.startsWith('draw:')), false);
        }
      }
    });
    test('usable request-start countdown records its original deadline and sends only once', () async {
      for (final kind in ['天选', '人气红包']) {
        clock = start; transport.calls.clear();
        transport.afterDetail = () { clock = start.add(const Duration(seconds: 6)); };
        final session = LotterySession(now: () => clock, persist: (_) async {});
        final record = await session.join(gateway: gateway, roomId: 10,
          expected: _expected(kind: kind), allowed: () => true);
        expect(record.confirmedJoined, true);
        expect(record.endsAt!.isAtSameMomentAs(start.add(const Duration(seconds: 10))), true);
        await session.join(gateway: gateway, roomId: 10,
          expected: _expected(kind: kind), allowed: () => true);
        expect(transport.calls.where((call) => call.startsWith('join:') || call.startsWith('draw:')).length, 1);
      }
    });
  });

  group('issued free participation lease', () {
    final start = DateTime.utc(2026, 12, 11);
    late DateTime clock;
    late bool authorized;
    late bool currentThrows;

    bool sent(String call) => call.startsWith('draw:') || call.startsWith('join:');

    setUp(() {
      clock = start;
      authorized = true;
      currentThrows = false;
      gateway = LotteryServiceGateway(accountId: 123, transport: transport,
        isCurrent: () {
          if (currentThrows) throw StateError('account lookup unavailable');
          return current;
        }, now: () => clock);
      transport.anchor = {'id': 20, 'joined': false, 'join_type': 0,
        'require_type': 0, 'time': 120};
      // Detail completion is deliberately later than room request start.
      transport.afterDetail = () { clock = start.add(const Duration(seconds: 6)); };
    });

    for (final kind in ['天选', '人气红包']) {
      test('$kind room evidence permits 29 seconds but expires at 30 without refresh', () async {
        final checked = await gateway.check(10, _expected(kind: kind));
        clock = start.add(const Duration(seconds: 29));
        expect(await gateway.submit(checked, allowed: () => true), 0);
        expect(transport.calls.where(sent), hasLength(1));
        clock = start.add(const Duration(seconds: 30));
        await expectLater(gateway.submit(checked, allowed: () => true), throwsStateError);
        expect(transport.calls.where(sent), hasLength(1));
      });

      test('$kind expiry between check and intent prevents any durable write', () async {
        var saves = 0;
        final session = LotterySession(now: () => clock,
          persist: (_) async { saves++; });
        await expectLater(session.join(gateway: gateway, roomId: 10,
          expected: _expected(kind: kind), allowed: () {
            // The session consults authorization again after check completes.
            if (transport.calls.any((call) => call.startsWith('anchor:') ||
                call.startsWith('red:'))) {
              clock = start.add(const Duration(seconds: 30));
            }
            return true;
          }), throwsStateError);
        expect(saves, 0);
        expect(session.records, isEmpty);
        expect(session.busy, isFalse);
        expect(transport.calls.where(sent), isEmpty);
      });

      test('$kind durable intent wait cannot outlive room evidence', () async {
        final saving = Completer<void>();
        final resume = Completer<void>();
        final writes = <List<Map<String, Object?>>>[];
        final session = LotterySession(now: () => clock, persist: (rows) async {
          writes.add(rows);
          if (writes.length == 1) {
            saving.complete();
            await resume.future;
          }
        });
        final pending = session.join(gateway: gateway, roomId: 10,
          expected: _expected(kind: kind), allowed: () => authorized);
        await saving.future;
        expect(writes.single.single['state'], 'submitting');
        expect(transport.calls.where(sent), isEmpty);
        final rejected = expectLater(pending, throwsStateError);
        clock = start.add(const Duration(seconds: 30));
        resume.complete();
        await rejected;
        expect(session.busy, isFalse);
        expect(session.records.single.state, LotteryParticipationState.submitting);
        expect(transport.calls.where(sent), isEmpty);
        clock = start.add(const Duration(seconds: 7));
        transport.afterDetail = null;
        final again = await session.join(gateway: gateway, roomId: 10,
          expected: _expected(kind: kind), allowed: () => true);
        expect(again.key, session.records.single.key);
        expect(transport.calls.where(sent), isEmpty);
        final restored = LotterySession(now: () => clock, persist: (_) async {},
          records: writes.first.map(LotteryParticipation.fromMap));
        await restored.join(gateway: gateway, roomId: 10,
          expected: _expected(kind: kind), allowed: () => true);
        expect(transport.calls.where(sent), isEmpty);
      });

      test('$kind asynchronous signing rechecks room evidence before dispatch', () async {
        final signing = Completer<void>();
        final resume = Completer<void>();
        transport.beforeDispatch = (_) async {
          signing.complete();
          await resume.future;
        };
        final writes = <List<Map<String, Object?>>>[];
        final session = LotterySession(now: () => clock,
          persist: (rows) async { writes.add(rows); });
        final pending = session.join(gateway: gateway, roomId: 10,
          expected: _expected(kind: kind), allowed: () => authorized);
        await signing.future;
        expect(writes.single.single['state'], 'submitting');
        clock = start.add(const Duration(seconds: 30));
        resume.complete();
        final result = await pending;
        expect(result.state, LotteryParticipationState.unknown);
        expect(result.confirmedJoined, isFalse);
        expect(writes.last.single, result.toMap());
        expect(session.busy, isFalse);
        expect(transport.calls.where(sent), isEmpty);
        clock = start.add(const Duration(seconds: 7));
        transport.afterDetail = null;
        await session.join(gateway: gateway, roomId: 10,
          expected: _expected(kind: kind), allowed: () => true);
        expect(transport.calls.where(sent), isEmpty);
      });

      for (final failure in ['expiry', 'rollback', 'authorization',
        'authorization exception', 'account', 'account exception']) {
        test('$kind $failure permanently revokes detail after recovery', () async {
          final checked = await gateway.check(10, _expected(kind: kind));
          clock = start.add(const Duration(seconds: 10));
          // Establish an observation newer than both room start and completion.
          expect(await gateway.submit(checked, allowed: () => true), 0);
          if (failure == 'expiry') clock = start.add(const Duration(seconds: 30));
          if (failure == 'rollback') clock = start.add(const Duration(seconds: 9));
          if (failure == 'authorization') authorized = false;
          if (failure == 'account') current = false;
          if (failure == 'account exception') currentThrows = true;
          await expectLater(gateway.submit(checked, allowed: () {
            if (failure == 'authorization exception') throw StateError('authorization unavailable');
            return authorized;
          }), throwsStateError);
          clock = start.add(const Duration(seconds: 11));
          authorized = true; current = true; currentThrows = false;
          await expectLater(gateway.submit(checked, allowed: () => true), throwsStateError);
          expect(transport.calls.where(sent), hasLength(1));
        });
      }

      for (final failure in ['expiry', 'rollback', 'authorization',
        'authorization exception', 'account', 'account exception']) {
        test('$kind transport guard permanently remembers $failure after signing', () async {
          final checked = await gateway.check(10, _expected(kind: kind));
          var authorizationThrows = false;
          transport.beforeDispatch = (allowed) async {
            clock = start.add(const Duration(seconds: 10));
            expect(allowed(), isTrue);
            if (failure == 'expiry') clock = start.add(const Duration(seconds: 30));
            if (failure == 'rollback') clock = start.add(const Duration(seconds: 9));
            if (failure == 'authorization') authorized = false;
            if (failure == 'authorization exception') authorizationThrows = true;
            if (failure == 'account') current = false;
            if (failure == 'account exception') currentThrows = true;
            expect(allowed(), isFalse);
            clock = start.add(const Duration(seconds: 11));
            authorized = true; current = true;
            authorizationThrows = false; currentThrows = false;
            expect(allowed(), isFalse);
          };
          await expectLater(gateway.submit(checked, allowed: () {
            if (authorizationThrows) throw StateError('authorization unavailable');
            return authorized;
          }), throwsStateError);
          transport.beforeDispatch = null;
          await expectLater(gateway.submit(checked, allowed: () => true), throwsStateError);
          expect(transport.calls.where(sent), isEmpty);
        });
      }

      test('$kind nested freshness observations preserve rollback and revocation', () async {
        final checked = await gateway.check(10, _expected(kind: kind));
        clock = start.add(const Duration(seconds: 8));
        final observations = <bool>[];
        transport.beforeDispatch = (_) async {
          // The outer observation at 8 must not overwrite the nested 10.
          clock = start.add(const Duration(seconds: 9));
        };
        await expectLater(gateway.submit(checked, allowed: () {
          clock = start.add(const Duration(seconds: 10));
          observations.add(checked.evidenceCurrent);
          return true;
        }), throwsStateError);
        expect(observations, [true]);
        transport.beforeDispatch = null;
        clock = start.add(const Duration(seconds: 11));
        expect(checked.evidenceCurrent, isFalse);
        await expectLater(gateway.submit(checked, allowed: () => true), throwsStateError);

        clock = start;
        final next = await gateway.check(10, _expected(kind: kind));
        clock = start.add(const Duration(seconds: 8));
        final nested = <bool>[];
        await expectLater(gateway.submit(next, allowed: () {
          clock = start.add(const Duration(seconds: 10));
          nested.add(next.evidenceCurrent);
          clock = start.add(const Duration(seconds: 9));
          nested.add(next.evidenceCurrent);
          clock = start.add(const Duration(seconds: 11));
          nested.add(next.evidenceCurrent);
          // A true external callback cannot override nested lease revocation.
          return true;
        }), throwsStateError);
        // Assert outside allowed: its exceptions intentionally revoke the lease.
        expect(nested, [true, false, false]);
        await expectLater(gateway.submit(next, allowed: () => true), throwsStateError);
        expect(transport.calls.where(sent), isEmpty);
      });

      test('$kind forged copies and other gateway details cannot authorize dispatch', () async {
        final checked = await gateway.check(10, _expected(kind: kind));
        final forged = LotteryJoinDetail(roomId: checked.roomId, lottery: checked.lottery,
          joined: checked.joined, anchorUid: checked.anchorUid);
        await expectLater(gateway.submit(forged, allowed: () => true), throwsStateError);
        final other = LotteryServiceGateway(accountId: 123, transport: transport,
          isCurrent: () => true, now: () => clock);
        await expectLater(other.submit(checked, allowed: () => true), throwsStateError);
        expect(transport.calls.where(sent), isEmpty);
        // An invalid submission does not poison the actual issuing gateway.
        expect(await gateway.submit(checked, allowed: () => true), 0);
        expect(transport.calls.where(sent), hasLength(1));
      });

      test('$kind dispatched success survives expired cancelled account and restart dedup', () async {
        final dispatched = Completer<void>();
        final response = Completer<int>();
        transport.receipt = response.future;
        transport.afterDispatch = dispatched.complete;
        final writes = <List<Map<String, Object?>>>[];
        final session = LotterySession(now: () => clock,
          persist: (rows) async { writes.add(rows); });
        final pending = session.join(gateway: gateway, roomId: 10,
          expected: _expected(kind: kind), allowed: () => authorized);
        await dispatched.future;
        expect(transport.calls.where(sent), hasLength(1));
        clock = start.add(const Duration(seconds: 60));
        authorized = false; current = false;
        response.complete(0);
        final result = await pending;
        expect(result.state, LotteryParticipationState.joined);
        expect(result.confirmedJoined, isTrue);
        expect(result.accountId, 123);
        expect(result.roomId, 1000);
        expect(writes.last.single, result.toMap());
        expect(session.busy, isFalse);
        authorized = true; current = true;
        transport.afterDetail = null;
        await session.join(gateway: gateway, roomId: 10,
          expected: _expected(kind: kind), allowed: () => true);
        final restored = LotterySession(now: () => clock, persist: (_) async {},
          records: writes.last.map(LotteryParticipation.fromMap));
        await restored.join(gateway: gateway, roomId: 10,
          expected: _expected(kind: kind), allowed: () => true);
        expect(transport.calls.where(sent), hasLength(1));
      });
    }
  });

  test('direct anchor result generates evidence while history remains positive-only evidence', () async {
    transport.anchor = {'id': 20, 'lot_status': 2, 'joined': true,
      'total_num': 1, 'award_users': [{'uid': 456}]};
    final loss = await gateway.outcome(_record(kind: '天选', confirmed: true));
    expect(loss.state, LotteryParticipationState.notWon);
    expect(loss.resultProof!.complete, isTrue);
    transport.anchor = {'id': 21};
    transport.history[1] = {'list': [
      {'id': 20, 'uid': 123, 'room_id': 1000},
    ], 'page_count': 1};
    final win = await gateway.outcome(_record(kind: '天选'));
    expect(win.state, LotteryParticipationState.won);
    expect(win.resultProof!.includesAccount, isTrue);
    expect(win.resultProof!.complete, isFalse);
    expect(win.resultProof!.toMap()['source'], 'anchorHistory');
    expect(win.resultProof!.description, contains('个人中奖历史'));
  });

  test('explicit result room mismatch rejects even an otherwise positive winner row', () async {
    transport.winners = {'lot_id': 20, 'room_id': 1001, 'winner_info': [{'uid': 123}]};
    final result = await gateway.outcome(_record(confirmed: true));
    expect(result.state, LotteryParticipationState.joined);
    expect(result.resultProof, isNull);
    expect(transport.calls.any((call) => call.startsWith('draw:') || call.startsWith('join:')), isFalse);
  });

  test('legacy win refinement performs result reads and never participation posts', () async {
    final original = _record().update(state: LotteryParticipationState.won,
        message: 'legacy win');
    final session = LotterySession(records: [original], persist: (_) async {});
    transport.winners = {'winner_info': [
      {'uid': 123, 'award_name': '电池', 'gift_num': 125},
    ]};
    final updated = await session.refreshPersonalPrize(
      gateway: gateway, record: original, allowed: () => true);
    expect(updated.state, LotteryParticipationState.won);
    expect(updated.message, 'legacy win');
    expect(updated.personalPrize, '1.25 电池');
    expect(transport.calls, ['red:1000:20', 'winners:20']);
  });

  test('red personal award survives gateway outcome wrapping', () async {
    transport.winners = {'winner_info': [
      {'uid': 123, 'award_name': '电池', 'gift_num': 125},
      {'uid': 456, 'award_name': '电池', 'gift_num': 1000},
    ]};
    final result = await gateway.outcome(_record());
    expect(result.state, LotteryParticipationState.won);
    expect(result.personalPrize, '1.25 电池');
    expect(transport.calls, ['red:1000:20', 'winners:20']);
  });

  test('only matching detail may supply intimacy type to winners', () async {
    transport.winners = {'winner_info': [[123, 0, 0, 0, 0, 500]]};
    transport.red = {..._red(), 'rp_type': 4};
    expect((await gateway.outcome(_record())).personalPrize, '500 亲密度');
    transport.red = {..._red(), 'lot_id': 21, 'rp_type': 4};
    final wrongDetail = await gateway.outcome(_record());
    expect(wrongDetail.state, LotteryParticipationState.won);
    expect(wrongDetail.personalPrize, isNull);
    transport.failDetail = true;
    expect((await gateway.outcome(_record())).personalPrize, isNull);
    transport.failDetail = false;
    transport.red = {..._red(), 'rp_type': 4};
    transport.winners = {'lot_id': 21, 'winner_info': [[123, 0, 0, 0, 0, 500]]};
    expect((await gateway.outcome(_record())).personalPrize, isNull);
  });

  test('red detail supports objects, wrapped objects and known list shapes', () async {
    final detail = _red();
    for (final payload in <Object>[
      detail, [detail], {'data': detail}, {'data': [detail]},
      {'list': [detail]}, {'lot_info': [detail]}, {'info': detail},
      {'data': {'items': [detail]}},
    ]) {
      transport.red = payload;
      final checked = await gateway.check(10, _expected());
      expect(checked.roomId, 1000);
      expect(checked.lottery.id, 20);
      expect(checked.lottery.joinSafety, isTrue);
      expect(checked.joined, isFalse);
      expect(checked.anchorUid, 30);
    }
  });

  test('normalizes short room once and submits with host identity from room data', () async {
    transport.red = {..._red(), 'uid': 999};
    final checked = await gateway.check(10, _expected());
    expect(await gateway.submit(checked, allowed: () => true), 0);
    expect(transport.calls, ['room:10', 'red:1000:20', 'draw:1000:20:30']);
  });

  test('unknown or conflicting room identity blocks the detail request', () async {
    for (final room in <Map<String, dynamic>>[
      {}, {'room_id': 0}, {'room_id': 'bad'},
      {'room_id': 1000, 'roomid': 2000}, {'room_id': 1000, 'roomid': null},
    ]) {
      transport.room = room;
      transport.calls.clear();
      await expectLater(gateway.check(10, _expected()), throwsStateError);
      expect(transport.calls, ['room:10']);
    }
  });

  test('host identity cannot fall back to ambiguous detail uid', () async {
    for (final room in <Map<String, dynamic>>[
      {'room_id': 1000}, {'room_id': 1000, 'uid': 30, 'anchor_uid': 31},
    ]) {
      transport.room = room;
      transport.red = {..._red(), 'uid': 999, 'ruid': 999};
      final checked = await gateway.check(10, _expected());
      expect(checked.anchorUid, isNull);
      await expectLater(gateway.submit(checked, allowed: () => true), throwsStateError);
    }
    expect(transport.calls.where((call) => call.startsWith('draw:')), isEmpty);
  });

  test('wrong activity ID and legacy red-pocket type block participation', () async {
    for (final payload in <Object>[
      {..._red(), 'lot_id': 21}, {..._red(), 'rp_type': 4},
      {..._red(), 'id': 21},
    ]) {
      transport.red = payload;
      await expectLater(gateway.check(10, _expected()), throwsStateError);
    }
  });

  test('conflicting participation flags stay unknown and prevent session submit', () async {
    transport.red = {..._red(), 'is_joined': true};
    final session = LotterySession(persist: (_) async {});
    await expectLater(session.join(gateway: gateway, roomId: 10,
      expected: _expected(), allowed: () => true), throwsStateError);
    expect(session.records, isEmpty);
    expect(transport.calls.where((call) => call.startsWith('draw:')), isEmpty);
  });

  test('detail failure does not hide exact positive winner evidence', () async {
    transport.failDetail = true;
    transport.winners = {'lot_id': 20, 'winner_info': [{'uid': 123}]};
    final result = await gateway.outcome(_record());
    expect(result.state, LotteryParticipationState.won);
    expect(transport.calls, ['red:1000:20', 'winners:20']);
  });

  test('direct detail confirms joined independently of failed winner service', () async {
    transport.red = _red(joined: true);
    transport.failWinners = true;
    final result = await gateway.outcome(_record());
    expect(result.state, LotteryParticipationState.joined);
    expect(result.confirmedJoined, isTrue);
  });

  test('persisted join proof survives failure of both query services', () async {
    transport.failDetail = true;
    transport.failWinners = true;
    final result = await gateway.outcome(_record(confirmed: true));
    expect(result.state, LotteryParticipationState.joined);
    expect(result.confirmedJoined, isTrue);
  });

  test('query failures without participation proof remain unknown', () async {
    transport.failDetail = true;
    transport.failWinners = true;
    final result = await gateway.outcome(_record());
    expect(result.state, LotteryParticipationState.unknown);
    expect(result.confirmedJoined, isFalse);
  });

  test('wrong winner activity cannot establish a self win', () async {
    transport.winners = {'lot_id': 21, 'winner_info': [{'uid': 123}]};
    expect((await gateway.outcome(_record())).state, LotteryParticipationState.unknown);
  });

  test('nested anchor uses same activity selector as preflight and result lookup', () async {
    transport.anchor = {'data': {'anchor': {
      'id': 20, 'joined': true, 'join_type': 0, 'require_type': 0,
      'award_users': [{'uid': 456}], 'total_num': 1, 'proof_complete': true,
    }}};
    final checked = await gateway.check(10, _expected(kind: '天选'));
    expect(checked.joined, isTrue);
    expect(checked.lottery.joinSafety, isTrue);
    final result = await gateway.outcome(_record(kind: '天选'));
    expect(result.state, LotteryParticipationState.notWon);
    expect(result.confirmedJoined, isTrue);
  });

  test('already-joined direct object is recorded without any POST', () async {
    transport.red = _red(joined: true);
    final session = LotterySession(persist: (_) async {});
    final record = await session.join(gateway: gateway, roomId: 10,
      expected: _expected(), allowed: () => true);
    expect(record.confirmedJoined, isTrue);
    expect(record.roomId, 1000);
    expect(transport.calls, ['room:10', 'red:1000:20']);
  });

  for (final phase in ['room', 'detail', 'winners']) {
    test('account change after $phase stops further requests and result acceptance', () async {
      void change() => current = false;
      if (phase == 'room') transport.afterRoom = change;
      if (phase == 'detail') transport.afterDetail = change;
      if (phase == 'winners') transport.afterWinners = change;
      if (phase == 'room') {
        await expectLater(gateway.check(10, _expected()), throwsStateError);
        expect(transport.calls, ['room:10']);
      } else {
        await expectLater(gateway.outcome(_record()), throwsStateError);
        expect(transport.calls, phase == 'detail'
          ? ['red:1000:20'] : ['red:1000:20', 'winners:20']);
      }
    });
  }

  test('wrong account and unknown kind reject outcome without network', () async {
    final record = _record();
    gateway = LotteryServiceGateway(accountId: 456, transport: transport,
      isCurrent: () => true);
    await expectLater(gateway.outcome(record), throwsStateError);
    gateway = LotteryServiceGateway(accountId: 123, transport: transport,
      isCurrent: () => true);
    await expectLater(gateway.outcome(_record(kind: '旧礼物红包')), throwsStateError);
    expect(transport.calls, isEmpty);
  });

  test('source protocol participation statuses confirm a join without POST', () async {
    for (final kind in ['天选', '人气红包']) {
      final payload = kind == '天选'
          ? <String, dynamic>{'id': 20, 'status': '2'}
          : <String, dynamic>{'lot_id': 20, 'rp_type': 0, 'user_status': '1'};
      if (kind == '天选') { transport.anchor = payload; } else { transport.red = payload; }
      final session = LotterySession(persist: (_) async {});
      final record = await session.join(gateway: gateway, roomId: 10,
        expected: _expected(kind: kind), allowed: () => true);
      expect(record.confirmedJoined, isTrue);
      expect(record.state, LotteryParticipationState.joined);
    }
    expect(transport.calls.where((call) => call.startsWith('draw:') || call.startsWith('join:')), isEmpty);
  });

  test('unknown status and contradictory participation flags never authorize POST', () async {
    for (final status in <Object?>[null, 0, 2, -1, 'bad', true, 1.5]) {
      transport.red = {..._red(), 'user_status': status};
      expect((await gateway.check(10, _expected())).joined, isNull);
    }
    transport.red = {..._red(), 'user_status': 1}; // joined=false conflicts
    expect((await gateway.check(10, _expected())).joined, isNull);
    transport.anchor = {'id': 20, 'status': 2, 'joined': false};
    expect((await gateway.check(10, _expected(kind: '天选'))).joined, isNull);
  });

  test('dedicated winners request can bind missing activity ID to positive proof', () async {
    transport.failDetail = true;
    transport.winners = {'winner_info': [{'uid': 123}]};
    expect((await gateway.outcome(_record())).state, LotteryParticipationState.won);
    expect(transport.winners.containsKey('lot_id'), isFalse);
  });

  test('dedicated response exact count generates request-bound completeness without a marker', () async {
    transport.failDetail = true;
    transport.winners = {'winner_info': [{'uid': 456}], 'award_num': 1};
    final result = await gateway.outcome(_record(confirmed: true));
    expect(result.state, LotteryParticipationState.notWon);
    expect(result.resultProof!.complete, isTrue);
    expect(result.resultProof!.lotteryId, 20);
    expect(transport.winners.containsKey('lot_id'), isFalse);
    transport.winners['proof_complete'] = false;
    expect((await gateway.outcome(_record(confirmed: true))).state,
      LotteryParticipationState.joined);
  });

  test('explicit invalid or conflicting winner ID cannot use request fallback', () async {
    transport.failDetail = true;
    for (final identity in <Map<String, dynamic>>[
      {'lot_id': null}, {'lot_id': 0}, {'lot_id': 21},
      {'lot_id': 20, 'id': 21}, {'lot_id': 'bad'},
    ]) {
      transport.winners = {...identity, 'winner_info': [{'uid': 123}]};
      expect((await gateway.outcome(_record())).state, LotteryParticipationState.unknown);
    }
  });

  test('anchor history provides only personal award name, not a guessed quantity', () async {
    transport.history[1] = {'list': [
      {'id': 20, 'uid': 123, 'room_id': 1000, 'award_name': ' 实物礼包 ',
        'award_num': 999, 'gift_num': 500, 'total_num': 1000},
    ], 'page_count': 1};
    final result = await gateway.outcome(_record(kind: '天选'));
    expect(result.state, LotteryParticipationState.won);
    expect(result.personalPrize, '实物礼包（数量待确认）');
    expect(result.confirmedJoined, isTrue);
  });

  test('invalid history award names do not invalidate positive identity proof', () async {
    for (final name in <Object?>[null, '', ' ', true, 50, 'x' * 301]) {
      transport.history[1] = {'list': [
        {'id': 20, 'uid': 123, 'anchor_uid': 30, 'award_name': name},
      ], 'page_count': 1};
      final result = await gateway.outcome(_record(kind: '天选'));
      expect(result.state, LotteryParticipationState.won);
      expect(result.personalPrize, isNull);
    }
  });

  test('history award names require the same account, activity and room evidence', () async {
    for (final identity in [
      {'id': 21, 'uid': 123, 'room_id': 1000},
      {'id': 20, 'uid': 456, 'room_id': 1000},
      {'id': 20, 'uid': 123, 'room_id': 2000},
      {'id': 20, 'uid': 123, 'room_id': 1000, 'anchor_uid': 99},
    ]) {
      transport.history[1] = {'list': [{...identity, 'award_name': '他人奖品'}],
        'page_count': 1};
      expect((await gateway.outcome(_record(kind: '天选'))).personalPrize, isNull);
    }
  });

  test('legacy anchor win can query and persist history name without changing proof', () async {
    final original = _record(kind: '天选').update(state: LotteryParticipationState.won,
        message: 'existing win');
    expect(original.canQueryPersonalPrize, isTrue);
    transport.anchor = {'id': 20, 'award_name': '奖池总奖',
      'award_users': [{'uid': 123}], 'award_num': 100};
    transport.history[1] = {'list': [
      {'id': 20, 'uid': 123, 'anchor_uid': 30, 'award_name': '个人礼包'},
    ], 'page_count': 1};
    final writes = <List<Map<String, Object?>>>[];
    final session = LotterySession(records: [original], persist: (rows) async { writes.add(rows); });
    final updated = await session.refreshPersonalPrize(
        gateway: gateway, record: original, allowed: () => true);
    expect(updated.state, LotteryParticipationState.won);
    expect(updated.message, 'existing win');
    expect(updated.personalPrize, '个人礼包（数量待确认）');
    expect(updated.canQueryPersonalPrize, isFalse);
    expect(writes.single.single['personalPrize'], updated.personalPrize);
    expect(transport.calls, ['anchor:1000', 'room:1000', 'history:1']);
  });

  test('replaced anchor detail recovers a win from paginated history', () async {
    transport.anchor = {'id': 21};
    transport.history[1] = {'list': [], 'page_count': '3'};
    transport.history[2] = {'list': [
      {'id': '20', 'uid': '123', 'anchor_uid': '30'},
    ], 'page_count': 3};
    final result = await gateway.outcome(_record(kind: '天选'));
    expect(result.state, LotteryParticipationState.won);
    expect(result.confirmedJoined, isTrue);
    expect(transport.calls, ['anchor:1000', 'room:1000', 'history:1', 'history:2']);
  });

  test('failed anchor detail still accepts exact room history evidence', () async {
    transport.failDetail = true;
    transport.room = {'room_id': 1000};
    transport.history[1] = {'list': [
      {'id': 20, 'uid': 123, 'room_id': 1000},
    ], 'page_count': 1};
    expect((await gateway.outcome(_record(kind: '天选'))).state,
      LotteryParticipationState.won);
  });

  test('history rejects mismatching, missing and conflicting identities', () async {
    for (final row in <Object?>[
      null, 'bad', {},
      {'id': 21, 'uid': 123, 'room_id': 1000},
      {'id': 20, 'uid': 124, 'room_id': 1000},
      {'id': 20, 'uid': 123},
      {'id': 20, 'uid': 123, 'room_id': 1001},
      {'id': 20, 'uid': 123, 'anchor_uid': 31},
      {'id': 20, 'uid': 123, 'room_id': 1000, 'roomid': 1001},
      {'id': 20, 'uid': 123, 'anchor_uid': 30, 'ruid': null},
      {'id': 20, 'uid': 123, 'room_id': 1000, 'anchor_uid': 31},
      {'id': 20, 'uid': 123, 'room_id': 1001, 'anchor_uid': 30},
    ]) {
      transport.history[1] = {'list': [row], 'page_count': 1};
      expect((await gateway.outcome(_record(kind: '天选'))).state,
        LotteryParticipationState.unknown, reason: '$row');
    }
  });

  test('untrusted room identity blocks history lookup', () async {
    for (final room in <Map<String, dynamic>>[
      {}, {'room_id': 2000}, {'room_id': 1000, 'roomid': 2000},
    ]) {
      transport.calls.clear();
      transport.room = room;
      expect((await gateway.outcome(_record(kind: '天选', confirmed: true))).state,
        LotteryParticipationState.joined);
      expect(transport.calls, ['anchor:1000', 'room:1000']);
    }
  });

  test('history requires a known host when row only identifies host', () async {
    transport.room = {'room_id': 1000, 'uid': 30, 'ruid': 31};
    transport.history[1] = {'list': [
      {'id': 20, 'uid': 123, 'anchor_uid': 30},
    ], 'page_count': 1};
    expect((await gateway.outcome(_record(kind: '天选'))).state,
      LotteryParticipationState.unknown);
  });

  test('history caps pagination at three and never infers a loss', () async {
    for (var page = 1; page <= 4; page++) {
      transport.history[page] = {'list': page == 4 ? [
        {'id': 20, 'uid': 123, 'room_id': 1000},
      ] : [], 'page_count': 100};
    }
    final result = await gateway.outcome(_record(kind: '天选', confirmed: true));
    expect(result.state, LotteryParticipationState.joined);
    expect(result.confirmedJoined, isTrue);
    expect(transport.calls, ['anchor:1000', 'room:1000', 'history:1', 'history:2', 'history:3']);
  });

  test('history stops at reported last page', () async {
    transport.history[1] = {'list': [], 'page_count': 1};
    await gateway.outcome(_record(kind: '天选'));
    expect(transport.calls, ['anchor:1000', 'room:1000', 'history:1']);
  });

  test('malformed history keeps confirmed participation and stops paging', () async {
    for (final data in <Map<String, dynamic>>[
      {}, {'list': [], 'page_count': -1}, {'list': [], 'page_count': 1.5},
      {'list': {}, 'page_count': 1}, {'list': [], 'page_count': true},
      {'list': List.filled(1001, {}), 'page_count': 2},
    ]) {
      transport.calls.clear();
      transport.history[1] = data;
      final result = await gateway.outcome(_record(kind: '天选', confirmed: true));
      expect(result.state, LotteryParticipationState.joined);
      expect(result.confirmedJoined, isTrue);
      expect(transport.calls, ['anchor:1000', 'room:1000', 'history:1']);
    }
  });

  for (final failure in ['room', 'history']) {
    test('$failure failure preserves direct participation proof', () async {
      transport.anchor = {'id': 20, 'joined': true};
      transport.failRoom = failure == 'room';
      transport.failHistory = failure == 'history';
      final result = await gateway.outcome(_record(kind: '天选'));
      expect(result.state, LotteryParticipationState.joined);
      expect(result.confirmedJoined, isTrue);
    });
  }

  for (final phase in ['room', 'history:1', 'history:2']) {
    test('account change during anchor $phase rejects result and stops requests', () async {
      transport.history[1] = {'list': [], 'page_count': 3};
      transport.history[2] = {'list': [
        {'id': 20, 'uid': 123, 'room_id': 1000},
      ], 'page_count': 3};
      if (phase == 'room') transport.afterRoom = () => current = false;
      transport.afterHistory = (page) {
        if (phase == 'history:$page') current = false;
      };
      await expectLater(gateway.outcome(_record(kind: '天选')), throwsStateError);
      final expected = ['anchor:1000', 'room:1000'];
      if (phase != 'room') expected.add('history:1');
      if (phase == 'history:2') expected.add('history:2');
      expect(transport.calls, expected);
    });
  }

  test('definitive anchor detail avoids history requests', () async {
    for (final won in [true, false]) {
      transport.calls.clear();
      transport.anchor = {'id': 20, 'joined': true, 'proof_complete': true,
        'award_users': [{'uid': won ? 123 : 456}], 'total_num': 1};
      expect((await gateway.outcome(_record(kind: '天选'))).state,
        won ? LotteryParticipationState.won : LotteryParticipationState.notWon);
      expect(transport.calls, ['anchor:1000']);
    }
  });

  test('cancelled submit never reaches transport', () async {
    final checked = await gateway.check(10, _expected());
    await expectLater(gateway.submit(checked, allowed: () => false), throwsStateError);
    expect(transport.calls, ['room:10', 'red:1000:20']);
  });
}
