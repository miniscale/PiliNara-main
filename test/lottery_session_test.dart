import 'dart:async';

import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:PiliPlus/models_new/live/lottery_rooms.dart';
import 'package:flutter_test/flutter_test.dart';

// No HTTP, account singleton, storage plugin, timers, or Flutter binding needed.
final _now = DateTime.utc(2026, 12, 10, 12);

LiveLottery _lottery({int id = 20, String kind = '人气红包',
  bool? safe = true, DateTime? endsAt}) => LiveLottery(
  id: id, kind: kind, prize: 'test prize', requirement: '',
  joinSafety: safe, endsAt: endsAt ?? _now.add(const Duration(minutes: 1)),
);

LotteryParticipation _record({
  int accountId = 123, int roomId = 10, int lotteryId = 20,
  String kind = '人气红包',
  LotteryParticipationState state = LotteryParticipationState.unknown,
  bool confirmedJoined = false, DateTime? endsAt,
}) => LotteryParticipation(
  accountId: accountId, roomId: roomId, lotteryId: lotteryId, kind: kind,
  prize: 'test prize', createdAt: _now, endsAt: endsAt,
  state: state, message: 'test message', confirmedJoined: confirmedJoined,
);

class _Gateway implements LotteryGateway {
  @override
  int accountId = 123;
  @override
  bool isCurrent = true;
  int checks = 0;
  int submits = 0;
  int outcomes = 0;
  LotteryJoinDetail? detail;
  Future<LotteryJoinDetail> Function()? onCheck;
  Future<int> Function()? onSubmit;
  Future<int> Function(bool Function() allowed)? onGuardedSubmit;
  Future<LotteryOutcome> Function()? onOutcome;
  LotteryParticipation? lastOutcomeRecord;

  @override
  Future<LotteryJoinDetail> check(int roomId, LiveLottery expected) async {
    checks++;
    return onCheck != null ? await onCheck!() :
        detail ?? LotteryJoinDetail(roomId: roomId, lottery: expected, joined: false);
  }

  @override
  Future<int> submit(
    LotteryJoinDetail detail, {
    required bool Function() allowed,
  }) async {
    submits++;
    if (onGuardedSubmit != null) return await onGuardedSubmit!(allowed);
    return onSubmit != null ? await onSubmit!() : 0;
  }

  @override
  Future<LotteryOutcome> outcome(LotteryParticipation record) async {
    lastOutcomeRecord = record;
    outcomes++;
    return onOutcome != null ? await onOutcome!() :
        const LotteryOutcome(LotteryParticipationState.joined, 'confirmed');
  }
}

void main() {
  late _Gateway gateway;
  late LotterySession session;
  late List<List<Map<String, Object?>>> writes;
  late bool allowed;

  Future<LotteryParticipation> join() => session.join(
    gateway: gateway, roomId: 10, expected: _lottery(), allowed: () => allowed,
  );
  Future<void> persist(List<Map<String, Object?>> rows) async {
    writes.add(rows.map((row) => Map<String, Object?>.of(row)).toList());
  }

  setUp(() {
    gateway = _Gateway();
    writes = [];
    allowed = true;
    session = LotterySession(persist: persist, now: () => _now);
  });

  group('personal award refinement', () {
    LotteryParticipation won({String? prize, String kind = '人气红包'}) =>
        _record(kind: kind, confirmedJoined: true).update(
          state: LotteryParticipationState.won, message: 'original win proof', personalPrize: prize);
    void load(LotteryParticipation record) {
      session = LotterySession(persist: persist, records: [record]);
    }
    Future<LotteryParticipation> query(LotteryParticipation record) =>
        session.refreshPersonalPrize(gateway: gateway, record: record, allowed: () => allowed);

    test('adds personal detail without modifying existing win proof or submitting', () async {
      final record = won();
      load(record);
      gateway.onOutcome = () async => const LotteryOutcome(LotteryParticipationState.won,
          'new query message', personalPrize: '1.25 电池');
      final updated = await query(record);
      final expected = record.toMap()..['personalPrize'] = '1.25 电池';
      expect(updated.toMap(), expected);
      expect(writes.single.single, expected);
      expect(gateway.checks, 0);
      expect(gateway.submits, 0);
      expect(session.busy, isFalse);
    });

    test('lost or unavailable results never downgrade a proven win', () async {
      for (final outcome in [
        for (final state in LotteryParticipationState.values)
          LotteryOutcome(state, 'changed'),
        const LotteryOutcome(LotteryParticipationState.notWon, 'negative', personalPrize: 'wrong'),
      ]) {
        final record = won();
        load(record);
        gateway.onOutcome = () async => outcome;
        expect(await query(record), same(record));
        expect(session.records.single, same(record));
      }
      expect(writes, isEmpty);
    });

    test('unknown quantity can be refined but new unknown text cannot replace it', () async {
      final record = won(prize: '电池（数量待确认）');
      load(record);
      gateway.onOutcome = () async => const LotteryOutcome(LotteryParticipationState.won,
          'win', personalPrize: '鲜花（数量待确认）');
      expect(await query(record), same(record));
      expect(writes, isEmpty);
      gateway.onOutcome = () async => const LotteryOutcome(LotteryParticipationState.won,
          'win', personalPrize: '1 电池');
      expect((await query(record)).personalPrize, '1 电池');
    });

    test('known amounts, non-wins and anchor names do not issue refinement queries', () async {
      for (final record in [won(prize: '1 电池'), won(kind: '天选', prize: '奖品（数量待确认）'),
        _record(), _record(state: LotteryParticipationState.notWon)]) {
        load(record);
        expect(record.canQueryPersonalPrize, isFalse);
        expect(await query(record), same(record));
      }
      expect(gateway.outcomes, 0);
      expect(writes, isEmpty);
    });

    test('stale or removed snapshots cannot overwrite or resurrect ledger entries', () async {
      final old = won();
      final latest = won(prize: '2 电池');
      load(latest);
      expect(await query(old), same(latest));
      expect(gateway.outcomes, 0);
      session = LotterySession(persist: persist);
      await expectLater(query(old), throwsStateError);
      expect(session.records, isEmpty);
      expect(writes, isEmpty);
    });

    test('cancellation and wrong account block the query before network work', () async {
      final record = won();
      load(record);
      allowed = false;
      await expectLater(query(record), throwsStateError);
      allowed = true;
      gateway.accountId = 456;
      await expectLater(query(record), throwsStateError);
      expect(gateway.outcomes, 0);
      expect(session.busy, isFalse);
    });

    test('late results after cancellation or account change are discarded', () async {
      for (final switchAccount in [false, true]) {
        final record = won();
        load(record);
        allowed = true;
        gateway.isCurrent = true;
        final response = Completer<LotteryOutcome>();
        gateway.onOutcome = () => response.future;
        final pending = query(record);
        if (switchAccount) { gateway.isCurrent = false; } else { allowed = false; }
        response.complete(const LotteryOutcome(LotteryParticipationState.won, 'win',
            personalPrize: '1 电池'));
        await expectLater(pending, throwsStateError);
        expect(session.records.single, same(record));
        expect(session.busy, isFalse);
      }
      expect(writes, isEmpty);
    });

    test('concurrent refinement, participation and clearing cannot overlap', () async {
      final record = won();
      load(record);
      final response = Completer<LotteryOutcome>();
      gateway.onOutcome = () => response.future;
      final pending = query(record);
      expect(session.busy, isTrue);
      await expectLater(query(record), throwsStateError);
      await expectLater(join(), throwsStateError);
      await expectLater(session.clearEnded(), throwsStateError);
      response.complete(const LotteryOutcome(LotteryParticipationState.won, 'win',
          personalPrize: '1 电池'));
      await pending;
      expect(gateway.outcomes, 1);
      expect(gateway.submits, 0);
    });

    test('query failure and invalid returned award preserve the record', () async {
      final record = won();
      load(record);
      gateway.onOutcome = () async => throw StateError('query failed');
      await expectLater(query(record), throwsStateError);
      expect(session.busy, isFalse);
      for (final prize in ['', ' ', 'x' * 501]) {
        gateway.onOutcome = () async => LotteryOutcome(LotteryParticipationState.won,
            'win', personalPrize: prize);
        expect(await query(record), same(record));
      }
      expect(session.records.single, same(record));
      expect(writes, isEmpty);
    });

    test('synchronous and asynchronous save failures roll back and allow retry', () async {
      for (final syncFailure in [true, false]) {
        final record = won();
        var fail = true;
        session = LotterySession(records: [record], persist: (rows) {
          if (!fail) return persist(rows);
          if (syncFailure) throw StateError('save failed');
          return Future<void>.error(StateError('save failed'));
        });
        gateway.onOutcome = () async => const LotteryOutcome(LotteryParticipationState.won,
            'win', personalPrize: '1 电池');
        await expectLater(query(record), throwsStateError);
        expect(session.records.single, same(record));
        expect(session.busy, isFalse);
        fail = false;
        expect((await query(record)).personalPrize, '1 电池');
      }
      expect(writes.length, 2);
      expect(gateway.submits, 0);
    });
  });

  group('personal red-pocket prizes', () {
    LotteryOutcome award(Object row, {Map<String, Object?> extra = const {}, Map? context}) =>
        redPocketOutcome({'winner_info': [row], ...extra}, _record(), context: context);
    Map<String, Object?> mine(String name, Object? count) =>
        {'uid': 123, 'award_name': name, 'gift_num': count};

    test('only a matching consistent UID can provide a personal award', () {
      for (final row in [
        {'uid': 456, 'award_name': '电池', 'gift_num': 100},
        {'uid': 123, 'user_id': 456, 'award_name': '电池', 'gift_num': 100},
        {'uid': 123, 'uinfo': {'uid': 456}, 'award_name': '电池', 'gift_num': 100},
      ]) {
        expect(award(row).personalPrize, isNull);
      }
      expect(award({...mine('鲜花', 2), 'user_id': '123', 'uinfo': {'uid': 123}}).personalPrize,
          '鲜花 ×2');
    });

    test('object battery hundredths use exact decimal formatting', () {
      for (final entry in <int, String>{
        1: '0.01 电池', 10: '0.1 电池', 100: '1 电池', 105: '1.05 电池',
        9007199254740991: '90071992547409.91 电池',
      }.entries) {
        expect(award(mine('电池红包', '${entry.key}')).personalPrize, entry.value);
      }
    });

    test('tuple amounts require an explicit award name and zero gift id', () {
      final row = [123, 0, 0, 0, 0, 125];
      expect(award(row, extra: {'awards': {'0': {'award_name': '电池红包'}}}).personalPrize,
          '1.25 电池');
      expect(award(row).personalPrize, isNull);
      expect(award([123, 0, 0, 1, 0, 125],
        extra: {'awards': {'1': {'award_name': '电池'}}}).personalPrize, '电池（数量待确认）');
    });

    test('intimacy amounts require explicit name or matching type context', () {
      final row = [123, 0, 0, 0, 0, 125];
      expect(award(row, extra: {'rp_type': 4}).personalPrize, '125 亲密度');
      expect(award(row, context: {'rp_type': 4}).personalPrize, '125 亲密度');
      expect(award(row, extra: {'rp_type': '04'}, context: {'rp_type': 4}).personalPrize,
          '125 亲密度');
      expect(award(mine('亲密度红包', 125)).personalPrize, '125 亲密度');
      expect(award(row, extra: {'rp_type': 0}, context: {'rp_type': 4}).personalPrize, isNull);
      expect(award(mine('电池', 125), context: {'rp_type': 4}).personalPrize, isNull);
    });

    test('ordinary tuple gifts never treat an amount column as a gift count', () {
      expect(award([123, 0, 0, 10, 0, 500], extra: {
        'awards': {'10': {'award_name': '鲜花', 'gift_num': 999}},
      }).personalPrize, '鲜花（数量待确认）');
    });

    test('shared pool amounts and prices cannot fill in a personal quantity', () {
      final result = award({'uid': 123, 'gift_id': 10}, extra: {
        'total_num': 1000, 'gift_num': 200, 'award_price': 900, 'total_price': 900,
        'awards': {'10': {'award_name': '鲜花', 'gift_num': 999, 'num': 100}},
      });
      expect(result.state, LotteryParticipationState.won);
      expect(result.personalPrize, '鲜花（数量待确认）');
      expect(award({'uid': 123}, extra: {'award_name': '电池', 'gift_num': 100}).personalPrize,
          isNull);
    });

    test('invalid or conflicting personal counts preserve only the known name', () {
      for (final count in <Object?>[null, 0, -1, 1.0, true, '1.5', 'x', 9007199254740992]) {
        expect(award(mine('电池', count)).personalPrize, '电池（数量待确认）');
      }
      for (final row in [
        {...mine('鲜花', 2), 'num': 3},
        {...mine('鲜花', 2), 'award': {'gift_num': 3}},
        {...mine('鲜花', 2), 'count': null},
      ]) {
        expect(award(row).personalPrize, '鲜花（数量待确认）');
      }
      expect(award({...mine('鲜花', 2), 'num': '2', 'award': {'count': 2}}).personalPrize,
          '鲜花 ×2');
    });

    test('conflicting or malformed award metadata cannot select a different gift', () {
      for (final row in [
        {...mine('电池', 100), 'gift_name': '鲜花'},
        {...mine('电池', 100), 'award': {'award_name': '鲜花'}},
        {...mine('电池', 100), 'award': 'bad'},
        {...mine('电池', 100), 'gift_id': 1, 'giftId': 2},
        {...mine('电池', 100), 'gift_id': null},
        mine('x' * 301, 1),
      ]) {
        expect(award(row).state, LotteryParticipationState.won);
        expect(award(row).personalPrize, isNull);
      }
      expect(award([123, 0, 0, 0.0, 0, 100], extra: {
        'awards': {'0.0': {'award_name': '电池'}},
      }).personalPrize, isNull);
    });

    test('duplicate self rows must agree on award and count', () {
      for (final other in [mine('电池', 200), {'uid': 123}]) {
        final result = redPocketOutcome({'winner_info': [mine('电池', 100), other]}, _record());
        expect(result.state, LotteryParticipationState.won);
        expect(result.personalPrize, isNull);
      }
      expect(redPocketOutcome({'winner_info': [mine('电池', 100), mine('电池', 100)]},
        _record()).personalPrize, '1 电池');
    });

    test('award text round-trips only on wins and legacy records remain usable', () {
      final won = _record().update(state: LotteryParticipationState.won,
          message: 'won', personalPrize: '1.25 电池');
      expect(LotteryParticipation.fromMap(won.toMap()).personalPrize, '1.25 电池');
      expect(won.update(state: LotteryParticipationState.won, message: 'kept').personalPrize,
          '1.25 电池');
      expect(won.update(state: LotteryParticipationState.joined, message: 'pending').personalPrize,
          isNull);
      expect(LotteryParticipation.fromMap(_record().toMap()).personalPrize, isNull);
      for (final value in <Object?>[null, '', ' ', 5, 'x' * 501]) {
        expect(LotteryParticipation.fromMap(won.toMap()..['personalPrize'] = value).personalPrize,
            isNull);
      }
      expect(LotteryParticipation.fromMap(_record().toMap()..['personalPrize'] = '1 电池')
          .personalPrize, isNull);
    });

    test('session refresh persists the personal award and stale snapshots cannot erase it', () async {
      final original = _record();
      session = LotterySession(persist: persist, records: [original]);
      gateway.onOutcome = () async => award(mine('电池', 125));
      final updated = await session.refresh(gateway: gateway, record: original, allowed: () => true);
      expect(updated.personalPrize, '1.25 电池');
      expect(writes.single.single['personalPrize'], '1.25 电池');
      expect((await session.refresh(gateway: gateway, record: original, allowed: () => true))
          .personalPrize, '1.25 电池');
      expect(gateway.outcomes, 1);
    });
  });

  group('persistence and recovery', () {
    test('round-trips every stable state and all identity/metadata fields', () {
      for (final state in LotteryParticipationState.values) {
        if (state == LotteryParticipationState.submitting) continue;
        final original = _record(state: state, confirmedJoined: true,
          endsAt: _now.add(const Duration(minutes: 1)));
        final restored = LotteryParticipation.fromMap(original.toMap());
        expect(restored.toMap(), original.toMap());
        expect(restored.key, '123:10:人气红包:20');
        expect(restored.finalResult, state == LotteryParticipationState.won ||
            state == LotteryParticipationState.notWon);
      }
    });

    test('room alias round-trips and matches only the same room activity', () {
      final map = _record(roomId: 1000).toMap()..['requestedRoomId'] = 10;
      final record = LotteryParticipation.fromMap(map);
      expect(record.requestedRoomId, 10);
      expect(record.toMap(), map);
      expect(record.update(state: LotteryParticipationState.joined,
        message: 'confirmed').requestedRoomId, 10);
      for (final room in [10, 1000]) {
        expect(record.matchesActivity(accountId: 123, roomId: room,
          lottery: _lottery()), isTrue);
      }
      expect(record.matchesActivity(accountId: 123, roomId: 11,
        lottery: _lottery()), isFalse);
      expect(record.matchesActivity(accountId: 456, roomId: 10,
        lottery: _lottery()), isFalse);
      expect(record.matchesActivity(accountId: 123, roomId: 10,
        lottery: _lottery(id: 21)), isFalse);
      expect(record.matchesActivity(accountId: 123, roomId: 10,
        lottery: _lottery(kind: '天选')), isFalse);
    });

    test('legacy records match canonical rooms without inventing an alias', () {
      final record = LotteryParticipation.fromMap(_record(roomId: 1000).toMap());
      expect(record.requestedRoomId, isNull);
      expect(record.matchesActivity(accountId: 123, roomId: 1000,
        lottery: _lottery()), isTrue);
      expect(record.matchesActivity(accountId: 123, roomId: 10,
        lottery: _lottery()), isFalse);
      expect(record.toMap().containsKey('requestedRoomId'), isFalse);
    });

    test('malformed room alias is rejected on restoration', () {
      for (final value in <Object>[0, -1, 1.5, true, 'bad']) {
        expect(() => LotteryParticipation.fromMap(
          _record().toMap()..['requestedRoomId'] = value), throwsFormatException);
      }
    });

    test('short aliases retain one canonical dedup key across restarts', () async {
      gateway.detail = LotteryJoinDetail(roomId: 1000,
        lottery: _lottery(), joined: false);
      final first = await join();
      expect(first.requestedRoomId, 10);
      expect(first.roomId, 1000);
      session = LotterySession(now: () => _now, persist: persist,
        records: writes.last.map(LotteryParticipation.fromMap));
      final again = await session.join(gateway: gateway, roomId: 11,
        expected: _lottery(), allowed: () => true);
      expect(again.key, first.key);
      expect(gateway.submits, 1);
      expect(session.records, hasLength(1));
    });

    test('interrupted submit restores as unknown, retaining dedup identity', () {
      final original = _record(state: LotteryParticipationState.submitting);
      final restored = LotteryParticipation.fromMap(original.toMap());
      expect(restored.state, LotteryParticipationState.unknown);
      expect(restored.key, original.key);
      expect(restored.confirmedJoined, isFalse);
      expect(restored.message, contains('不会自动重发'));
    });

    test('rejects corrupted identity, date, kind and state', () {
      for (final field in <String, Object?>{
        'accountId': 0, 'roomId': -1, 'lotteryId': 1.5,
        'createdAt': 'invalid', 'kind': '旧礼物红包', 'state': 'future-state',
      }.entries) {
        final map = _record().toMap()..[field.key] = field.value;
        expect(() => LotteryParticipation.fromMap(map), throwsFormatException,
          reason: field.key);
      }
    });

    test('awaits durable submitting intent before POST, then saves success', () async {
      final saved = Completer<void>();
      final entered = Completer<void>();
      session = LotterySession(now: () => _now, persist: (rows) async {
        await persist(rows);
        if (writes.length == 1) {
          entered.complete();
          await saved.future;
        }
      });
      final pending = join();
      await entered.future;
      expect(session.busy, isTrue);
      expect(gateway.submits, 0);
      expect(writes.single.single['state'], 'submitting');
      saved.complete();
      final result = await pending;
      expect(gateway.submits, 1);
      expect(result.state, LotteryParticipationState.joined);
      expect(result.confirmedJoined, isTrue);
      expect(writes.last.single, result.toMap());
      expect(writes, hasLength(2));
      expect(session.busy, isFalse);
    });

    test('failed intent persistence blocks POST and retains in-memory guard', () async {
      session = LotterySession(now: () => _now, persist: (_) async {
        throw StateError('offline disk failure');
      });
      await expectLater(join(), throwsStateError);
      expect(gateway.submits, 0);
      expect(session.records.single.state, LotteryParticipationState.submitting);
      expect(session.busy, isFalse);
      expect(await join(), same(session.records.single));
      expect(gateway.submits, 0);
    });

    test('failed response save still prevents a second POST', () async {
      session = LotterySession(now: () => _now, persist: (rows) async {
        await persist(rows);
        if (writes.length == 2) throw StateError('response write failed');
      });
      await expectLater(join(), throwsStateError);
      expect(gateway.submits, 1);
      expect(session.busy, isFalse);
      await join();
      expect(gateway.submits, 1);
      final restored = LotterySession(now: () => _now, persist: persist,
        records: writes.first.map(LotteryParticipation.fromMap));
      await restored.join(gateway: gateway, roomId: 10, expected: _lottery(),
        allowed: () => true);
      expect(gateway.submits, 1);
      expect(restored.records.single.state, LotteryParticipationState.unknown);
    });

    test('clearEnded removes only expired final results and rolls back on failure', () async {
      final past = _now.subtract(const Duration(seconds: 1));
      final records = [
        for (final state in LotteryParticipationState.values)
          _record(lotteryId: state.index + 1, state: state, endsAt: past),
        _record(lotteryId: 100, state: LotteryParticipationState.won),
        _record(lotteryId: 101, state: LotteryParticipationState.won,
          endsAt: _now.add(const Duration(days: 1))),
      ];
      session = LotterySession(records: records, now: () => _now,
        persist: (_) async => throw StateError('disk failure'));
      await expectLater(session.clearEnded(), throwsStateError);
      expect(session.records, records);
      session = LotterySession(records: records, now: () => _now, persist: persist);
      await session.clearEnded();
      expect(session.records.map((r) => r.lotteryId), [1, 2, 3, 100, 101]);
      expect(writes.single, session.records.map((r) => r.toMap()).toList());
    });
  });

  group('no resubmit and ambiguous POST', () {
    for (final state in LotteryParticipationState.values) {
      test('existing ${state.name} record is never submitted again', () async {
        final record = _record(state: state);
        session = LotterySession(records: [record], now: () => _now, persist: persist);
        expect(await join(), same(record));
        expect(gateway.submits, 0);
        expect(writes, isEmpty);
      });
    }

    test('already-joined detail is persisted without POST or free eligibility', () async {
      gateway.detail = LotteryJoinDetail(roomId: 10,
        lottery: _lottery(safe: false, endsAt: _now), joined: true);
      final result = await join();
      expect(result.state, LotteryParticipationState.joined);
      expect(result.confirmedJoined, isTrue);
      expect(gateway.submits, 0);
      expect(writes.single.single, result.toMap());
    });

    for (final code in [9100001, -1]) {
      test('unconfirmed POST code $code remains unknown and is not retried', () async {
        gateway.onSubmit = () async => code;
        final result = await join();
        expect(result.state, LotteryParticipationState.unknown);
        expect(result.confirmedJoined, isFalse);
        await join();
        expect(gateway.submits, 1);
        expect(writes.last.single['state'], 'unknown');
      });
    }

    test('lost POST response is durable unknown, including after restart', () async {
      gateway.onSubmit = () async => throw TimeoutException('response lost');
      final result = await join();
      expect(result.state, LotteryParticipationState.unknown);
      expect(result.confirmedJoined, isFalse);
      session = LotterySession(now: () => _now, persist: persist,
        records: writes.last.map(LotteryParticipation.fromMap));
      await join();
      expect(gateway.submits, 1);
      expect(session.records.single.state, LotteryParticipationState.unknown);
    });

    test('same lottery number in another account, room or kind is distinct', () async {
      session = LotterySession(now: () => _now, persist: persist, records: [
        _record(accountId: 456), _record(roomId: 11), _record(kind: '天选'),
      ]);
      await join();
      expect(gateway.submits, 1);
      expect(session.records, hasLength(4));
      expect(session.records.map((r) => r.key).toSet(), hasLength(4));
      expect(() => session.records.clear(), throwsA(isA<UnsupportedError>()));
    });
  });

  group('account, lifecycle and async guards', () {
    test('rejects stale account, anonymous account and inactive lifecycle before GET', () async {
      gateway.isCurrent = false;
      await expectLater(join(), throwsStateError);
      gateway.isCurrent = true;
      gateway.accountId = 0;
      await expectLater(join(), throwsStateError);
      gateway.accountId = 123;
      allowed = false;
      await expectLater(join(), throwsStateError);
      expect(gateway.checks, 0);
      expect(gateway.submits, 0);
      expect(writes, isEmpty);
      expect(session.busy, isFalse);
    });

    for (final switchAccount in [false, true]) {
      test('rechecks ${switchAccount ? 'account' : 'lifecycle'} after detail GET', () async {
        gateway.onCheck = () async {
          if (switchAccount) { gateway.isCurrent = false; } else { allowed = false; }
          return LotteryJoinDetail(roomId: 10, lottery: _lottery(), joined: false);
        };
        await expectLater(join(), throwsStateError);
        expect(gateway.submits, 0);
        expect(writes, isEmpty);
        expect(session.busy, isFalse);
      });

      test('rechecks ${switchAccount ? 'account' : 'lifecycle'} after intent save', () async {
        session = LotterySession(now: () => _now, persist: (rows) async {
          await persist(rows);
          if (switchAccount) { gateway.isCurrent = false; } else { allowed = false; }
        });
        await expectLater(join(), throwsStateError);
        expect(gateway.submits, 0);
        expect(session.records.single.state, LotteryParticipationState.submitting);
        expect(session.busy, isFalse);
      });
    }

    test('room re-enable cannot revive preflight or a signing operation', () async {
      for (final duringSigning in [false, true]) {
        final room = LotteryRoomRunState();
        final captured = room.generation;
        var sends = 0;
        gateway = _Gateway();
        session = LotterySession(persist: persist, now: () => _now);
        void toggle() { room.setEnabled(false); room.setEnabled(true); }
        if (duringSigning) {
          gateway.onGuardedSubmit = (canSend) async {
            toggle();
            if (!canSend()) throw StateError('room stopped');
            sends++;
            return 0;
          };
          final result = await session.join(gateway: gateway, roomId: 10,
            expected: _lottery(), allowed: () => room.allows(captured));
          expect(result.state, LotteryParticipationState.unknown);
          expect(session.records, hasLength(1));
        } else {
          gateway.onCheck = () async {
            toggle();
            return LotteryJoinDetail(roomId: 10, lottery: _lottery(), joined: false);
          };
          await expectLater(session.join(gateway: gateway, roomId: 10,
            expected: _lottery(), allowed: () => room.allows(captured)), throwsStateError);
          expect(gateway.submits, 0);
          expect(session.records, isEmpty);
        }
        expect(sends, 0);
      }
    });

    test('background then resume does not revive a cancelled preflight', () async {
      var generation = 0;
      final captured = generation;
      gateway.onCheck = () async {
        generation++; // Background invalidates the operation permanently.
        allowed = false;
        await Future<void>.value();
        allowed = true; // Foreground resumes before detail returns.
        return LotteryJoinDetail(roomId: 10, lottery: _lottery(), joined: false);
      };
      await expectLater(session.join(gateway: gateway, roomId: 10,
        expected: _lottery(), allowed: () => allowed && generation == captured),
        throwsStateError);
      expect(gateway.submits, 0);
      expect(writes, isEmpty);
    });

    test('removing selected room during signing blocks transport send', () async {
      var roomPresent = true;
      var sends = 0;
      gateway.onGuardedSubmit = (canSend) async {
        roomPresent = false;
        await Future<void>.value();
        if (!canSend()) throw StateError('room removed');
        sends++;
        return 0;
      };
      final result = await session.join(gateway: gateway, roomId: 10,
        expected: _lottery(), allowed: () => allowed && roomPresent);
      expect(sends, 0);
      expect(result.state, LotteryParticipationState.unknown);
      expect(session.records, hasLength(1));
    });

    test('checks expiry again after intent persistence', () async {
      var clock = _now;
      session = LotterySession(now: () => clock, persist: (rows) async {
        await persist(rows);
        clock = _now.add(const Duration(minutes: 1));
      });
      await expectLater(join(), throwsStateError);
      expect(gateway.submits, 0);
      expect(session.records.single.state, LotteryParticipationState.submitting);
    });

    for (final reason in ['lifecycle', 'account', 'expiry']) {
      test('submit callback rechecks $reason before transport sends', () async {
        var clock = _now;
        var sends = 0;
        bool? allowedBefore;
        bool? allowedAfter;
        session = LotterySession(now: () => clock, persist: persist);
        gateway.onGuardedSubmit = (canSend) async {
          allowedBefore = canSend();
          await Future<void>.value(); // Simulate awaiting signing keys.
          if (reason == 'lifecycle') {
            allowed = false;
          } else if (reason == 'account') {
            gateway.isCurrent = false;
          } else {
            clock = _now.add(const Duration(seconds: 57));
          }
          allowedAfter = canSend();
          if (!allowedAfter!) throw StateError('cancelled before transport');
          sends++;
          return 0;
        };
        final result = await join();
        expect(allowedBefore, isTrue);
        expect(allowedAfter, isFalse);
        expect(sends, 0);
        expect(result.state, LotteryParticipationState.unknown);
        expect(result.confirmedJoined, isFalse);
        expect(writes.last.single, result.toMap());
        expect(session.busy, isFalse);
      });
    }

    for (final failSave in [false, true]) {
      test('cleanup locks concurrent operations and releases after save failure=$failSave', () async {
        final saving = Completer<void>();
        final entered = Completer<void>();
        final record = _record(state: LotteryParticipationState.won, endsAt: _now);
        session = LotterySession(now: () => _now, records: [record],
          persist: (_) async {
            entered.complete();
            await saving.future;
            if (failSave) throw StateError('cleanup persistence failed');
          });
        final pending = session.clearEnded();
        final assertion = failSave ? expectLater(pending, throwsStateError) : pending;
        await entered.future;
        expect(session.busy, isTrue);
        await expectLater(join(), throwsStateError);
        await expectLater(session.refresh(gateway: gateway, record: _record(),
          allowed: () => true), throwsStateError);
        await expectLater(session.clearEnded(), throwsStateError);
        expect(gateway.checks, 0);
        expect(gateway.outcomes, 0);
        saving.complete();
        await assertion;
        expect(session.busy, isFalse);
        expect(session.records, failSave ? [record] : isEmpty);
      });
    }

    test('saves POST result even after account change and page cancellation', () async {
      gateway.onSubmit = () async {
        gateway.isCurrent = false;
        allowed = false;
        return 0;
      };
      final result = await join();
      expect(result.accountId, 123);
      expect(result.state, LotteryParticipationState.joined);
      expect(writes.last.single, result.toMap());
      expect(session.busy, isFalse);
    });

    test('busy join blocks another join, refresh and cleanup', () async {
      final response = Completer<int>();
      final submitted = Completer<void>();
      gateway.onSubmit = () {
        submitted.complete();
        return response.future;
      };
      final pending = join();
      await submitted.future;
      await expectLater(join(), throwsStateError);
      await expectLater(session.refresh(gateway: gateway, record: _record(),
        allowed: () => true), throwsStateError);
      await expectLater(session.clearEnded(), throwsStateError);
      response.complete(0);
      await pending;
      expect(gateway.submits, 1);
      expect(session.busy, isFalse);
    });

    test('refresh rejects wrong account and ignores late stale outcome', () async {
      final record = _record();
      gateway.accountId = 456;
      await expectLater(session.refresh(gateway: gateway, record: record,
        allowed: () => true), throwsStateError);
      expect(gateway.outcomes, 0);
      gateway.accountId = 123;
      gateway.onOutcome = () async {
        gateway.isCurrent = false;
        return const LotteryOutcome(LotteryParticipationState.won, 'late result');
      };
      await expectLater(session.refresh(gateway: gateway, record: record,
        allowed: () => true), throwsStateError);
      expect(writes, isEmpty);
      expect(session.busy, isFalse);
      gateway.isCurrent = true;
      gateway.onOutcome = () async {
        allowed = false;
        return const LotteryOutcome(LotteryParticipationState.won, 'late result');
      };
      await expectLater(session.refresh(gateway: gateway, record: record,
        allowed: () => allowed), throwsStateError);
      expect(writes, isEmpty);
    });

    for (final confirmed in [false, true]) {
      test('refresh joined preserves confirmedJoined=$confirmed', () async {
        final updated = await session.refresh(gateway: gateway,
          record: _record(confirmedJoined: confirmed), allowed: () => true);
        expect(updated.state, LotteryParticipationState.joined);
        expect(updated.confirmedJoined, confirmed);
        expect(writes.single.single, updated.toMap());
        expect(gateway.outcomes, 1);
        expect(gateway.submits, 0);
      });
    }

    test('refresh explicit win confirms previously uncertain participation', () async {
      gateway.onOutcome = () async =>
          const LotteryOutcome(LotteryParticipationState.won, 'explicit self uid');
      final updated = await session.refresh(gateway: gateway, record: _record(),
        allowed: () => true);
      expect(updated.state, LotteryParticipationState.won);
      expect(updated.confirmedJoined, isTrue);
      expect(writes.single.single, updated.toMap());
      expect(gateway.submits, 0);
    });

    test('stale refresh cannot overwrite a stored final result', () async {
      final stale = _record();
      final won = stale.update(state: LotteryParticipationState.won,
        message: 'confirmed win', confirmedJoined: true);
      session = LotterySession(records: [won], now: () => _now, persist: persist);
      expect(await session.refresh(gateway: gateway, record: stale,
        allowed: () => true), same(won));
      expect(session.records.single, same(won));
      expect(gateway.outcomes, 0);
      expect(writes, isEmpty);
    });

    test('stale refresh passes stored participation proof to the gateway', () async {
      final stale = _record();
      final joined = stale.update(state: LotteryParticipationState.joined,
        message: 'confirmed join', confirmedJoined: true);
      session = LotterySession(records: [joined], now: () => _now, persist: persist);
      gateway.onOutcome = () async => const LotteryOutcome(
        LotteryParticipationState.unknown, 'winner service unavailable');
      final updated = await session.refresh(gateway: gateway, record: stale,
        allowed: () => true);
      expect(gateway.lastOutcomeRecord, same(joined));
      expect(updated.confirmedJoined, isTrue);
      expect(session.records.single.confirmedJoined, isTrue);
      expect(gateway.submits, 0);
    });

    test('refresh never queries or writes terminal records', () async {
      for (final state in [LotteryParticipationState.won,
        LotteryParticipationState.notWon]) {
        final record = _record(state: state);
        expect(await session.refresh(gateway: gateway, record: record,
          allowed: () => true), same(record));
      }
      expect(gateway.outcomes, 0);
      expect(gateway.submits, 0);
      expect(writes, isEmpty);
    });
  });

  group('anchorOutcome safety', () {
    LotteryParticipation joined({DateTime? endsAt}) => _record(
      kind: '天选', state: LotteryParticipationState.joined,
      confirmedJoined: true, endsAt: endsAt ?? _now,
    );
    LotteryOutcome outcome(Map data, LotteryParticipation record) =>
        anchorOutcome(data, record, now: () => _now);

    test('only exact self uid across supported fields proves a win', () {
      for (final field in ['uid', 'mid', 'user_id']) {
        for (final uid in <Object>[123, '123']) {
          expect(outcome({'award_users': [{field: uid}]},
            _record(kind: '天选')).state, LotteryParticipationState.won,
            reason: '$field: $uid');
        }
      }
      for (final uid in <Object>[12, 1234, '1234', '123x', 123.0, true, -123]) {
        expect(outcome({'award_users': [{'uid': uid}]}, joined()).state,
          LotteryParticipationState.joined, reason: '$uid');
      }
    });

    test('conflicting or invalid winner aliases prove neither win nor loss', () {
      for (final row in <Map>[
        {'uid': 123, 'mid': 456}, {'uid': 456, 'mid': 123},
        {'uid': 123, 'user_id': 456}, {'uid': 456, 'user_id': 123},
        {'uid': 123, 'mid': null}, {'uid': null, 'mid': 123},
        {'uid': 123, 'user_id': true}, {'uid': 123, 'mid': 123.0},
        {'uid': 456, 'mid': 789}, {'uid': 456, 'user_id': 'bad'},
      ]) {
        final data = {'award_users': [row], 'total_num': 1, 'proof_complete': true};
        expect(outcome(data, joined()).state, LotteryParticipationState.joined,
          reason: '$row');
        expect(outcome(data, _record(kind: '天选', endsAt: _now)).state,
          LotteryParticipationState.unknown, reason: '$row');
      }
    });

    test('consistent identity aliases preserve positive and complete negative proof', () {
      expect(outcome({'award_users': [{'uid': 123, 'mid': '123', 'user_id': 123}]},
        _record(kind: '天选')).state, LotteryParticipationState.won);
      expect(outcome({'award_users': [{'uid': 456, 'mid': '456', 'user_id': 456}],
        'total_num': 1, 'proof_complete': true}, joined()).state,
        LotteryParticipationState.notWon);
      expect(outcome({'award_users': [{'uid': 123, 'mid': 456}, {'uid': 123}]},
        joined()).state, LotteryParticipationState.won);
    });

    test('self uid proves win despite duplicates, incomplete proof or end guards', () {
      expect(outcome({
        'award_users': [null, {'uid': 123}, {'uid': 123}],
        'total_num': 99, 'proof_complete': false,
      }, _record(kind: '天选', endsAt: _now.add(const Duration(days: 1)))).state,
        LotteryParticipationState.won);
    });

    test('complete unique counts prove loss at or after end time', () {
      for (final countField in ['total_num', 'award_num']) {
        for (final count in <Object>[2, '2']) {
          for (final end in [_now, _now.subtract(const Duration(seconds: 1))]) {
            expect(outcome({
              'award_users': [{'uid': 456}, {'mid': '789'}],
              countField: count, 'proof_complete': true,
            }, joined(endsAt: end)).state, LotteryParticipationState.notWon,
              reason: '$countField: $count, end: $end');
          }
        }
      }
    });

    test('missing or malformed list remains unknown', () {
      for (final data in <Map>[
        {}, {'award_users': null}, {'award_users': {}}, {'award_users': '123'},
      ]) {
        expect(outcome(data, joined()).state, LotteryParticipationState.unknown,
          reason: '$data');
      }
    });

    test('incomplete, duplicate, malformed or mismatched counts cannot prove loss', () {
      for (final data in <Map>[
        {'award_users': [], 'total_num': 0},
        {'award_users': [{'uid': 456}]},
        {'award_users': [{'uid': 456}], 'total_num': 2},
        {'award_users': [{'uid': 456}, {'uid': 789}], 'total_num': 1},
        {'award_users': [{'uid': 456}], 'total_num': 0},
        {'award_users': [{'uid': 456}], 'total_num': 1.5},
        {'award_users': [{'uid': 456}], 'total_num': '1x'},
        {'award_users': [{'uid': 456}, {'uid': '456'}], 'total_num': 2},
        {'award_users': [{'uid': 456}, {'uid': '456'}], 'total_num': 1},
        {'award_users': [{'uid': 456}, null], 'total_num': 2},
        {'award_users': [{'uid': 456}, {'uid': -1}], 'total_num': 2},
        {'award_users': [{'uid': true}], 'total_num': 1},
        {'award_users': [[456]], 'total_num': 1},
      ]) {
        expect(outcome({...data, 'proof_complete': true}, joined()).state,
          LotteryParticipationState.joined, reason: '$data');
      }
    });

    test('proof_complete false vetoes otherwise complete negative evidence', () {
      expect(outcome({
        'award_users': [{'uid': 456}], 'total_num': 1, 'proof_complete': false,
      }, joined()).state, LotteryParticipationState.joined);
      expect(outcome({
        'award_users': [{'uid': 456}], 'total_num': 1, 'proof_complete': true,
      }, joined()).state, LotteryParticipationState.notWon);
    });

    test('only explicit boolean completeness markers establish negative proof', () {
      final data = {'award_users': [{'uid': 456}], 'total_num': 1};
      for (final proof in <Map>[
        {}, {'proof_complete': null}, {'proof_complete': false},
        {'proof_complete': 'true'}, {'proof_complete': 1},
        {'proof_complete': true, 'proofComplete': false},
        {'proof_complete': false, 'proofComplete': true},
        {'proof_complete': true, 'proofComplete': null},
      ]) {
        expect(outcome({...data, ...proof}, joined()).state,
          LotteryParticipationState.joined, reason: '$proof');
        expect(outcome({...data, ...proof}, _record(kind: '天选', endsAt: _now)).state,
          LotteryParticipationState.unknown, reason: '$proof');
      }
      expect(outcome({...data, 'proofComplete': true}, joined()).state,
        LotteryParticipationState.notWon);
    });

    test('negative result requires confirmed participation and known ended event', () {
      final data = {
        'award_users': [{'uid': 456}], 'total_num': 1, 'proof_complete': true,
      };
      expect(outcome(data, _record(kind: '天选', endsAt: _now)).state,
        LotteryParticipationState.unknown);
      expect(outcome(data, _record(kind: '天选',
        state: LotteryParticipationState.joined, endsAt: _now)).state,
        LotteryParticipationState.unknown);
      expect(outcome(data, _record(kind: '天选', confirmedJoined: true)).state,
        LotteryParticipationState.joined);
      expect(outcome(data, joined(endsAt: _now.add(const Duration(seconds: 1)))).state,
        LotteryParticipationState.joined);
    });
  });

  group('redPocketOutcome safety', () {
    // The outcome helper uses wall time rather than the session's injected now.
    // Wide margins keep these fixtures stable without sleeps or fake timers.
    final past = DateTime.utc(2000);
    final future = DateTime.utc(9999);
    LotteryParticipation joined({DateTime? endsAt}) => _record(
      state: LotteryParticipationState.joined, confirmedJoined: true,
      endsAt: endsAt ?? past,
    );

    test('only explicit matching uid proves a win across supported row shapes', () {
      for (final row in <Object>[
        {'uid': 123}, {'user_id': 123}, {'uinfo': {'uid': 123}},
        [123], [0, 0, 0, 0, 0, 0, 0, 0, {'uid': 123}],
      ]) {
        for (final key in ['winner_info', 'winner_list', 'winners']) {
          expect(redPocketOutcome({key: [row]}, _record()).state,
            LotteryParticipationState.won, reason: '$key: $row');
        }
      }
    });

    test('conflicting direct or nested red-pocket identities are not evidence', () {
      for (final row in <Map>[
        {'uid': 123, 'user_id': 456}, {'uid': 456, 'user_id': 123},
        {'uid': 123, 'user_id': null}, {'uid': null, 'user_id': 123},
        {'uid': 123, 'uinfo': {'uid': 456}},
        {'uid': 456, 'uinfo': {'uid': 123}},
        {'uid': null, 'uinfo': {'uid': 123}},
        {'user_id': 456, 'uinfo': {'uid': 123}},
        {'uid': 123, 'uinfo': null}, {'uid': 123, 'uinfo': {}},
        {'uid': 123, 'uinfo': {'uid': true}},
        {'uid': 456, 'user_id': 789},
      ]) {
        for (final key in ['winner_info', 'winner_list', 'winners']) {
          final data = {key: [row], 'award_num': 1, 'proof_complete': true};
          expect(redPocketOutcome(data, joined()).state,
            LotteryParticipationState.joined, reason: '$key: $row');
          expect(redPocketOutcome(data, _record(endsAt: past)).state,
            LotteryParticipationState.unknown, reason: '$key: $row');
        }
      }
    });

    test('consistent red-pocket aliases preserve wins and complete negative proof', () {
      expect(redPocketOutcome({'winner_info': [
        {'uid': 123, 'user_id': '123', 'uinfo': {'uid': 123}},
      ]}, _record()).state, LotteryParticipationState.won);
      expect(redPocketOutcome({'winner_info': [
        {'uid': 456, 'user_id': '456', 'uinfo': {'uid': 456}},
      ], 'award_num': 1, 'proof_complete': true}, joined()).state,
        LotteryParticipationState.notWon);
      expect(redPocketOutcome({'winner_info': [
        {'uid': 123, 'user_id': 456}, {'uid': 123},
      ]}, joined()).state, LotteryParticipationState.won);
    });

    test('complete unique list plus confirmed participation and ended event proves loss', () {
      expect(redPocketOutcome({'winner_info': [{'uid': 456}], 'award_num': 1, 'proof_complete': true},
        joined()).state, LotteryParticipationState.notWon);
    });

    test('only explicit consistent completeness markers can prove a loss', () {
      final record = joined();
      final data = {'winner_info': [{'uid': 456}], 'award_num': 1};
      for (final proof in <Map>[
        {}, {'proof_complete': null}, {'proof_complete': false},
        {'proof_complete': 'true'}, {'proof_complete': 1},
        {'proof_complete': true, 'proofComplete': false},
        {'proof_complete': false, 'proofComplete': true},
        {'proof_complete': true, 'proofComplete': null},
      ]) {
        expect(redPocketOutcome({...data, ...proof}, record).state,
          LotteryParticipationState.joined, reason: '$proof');
      }
      for (final proof in <Map>[
        {'proof_complete': true}, {'proofComplete': true},
        {'proof_complete': true, 'proofComplete': true},
      ]) {
        expect(redPocketOutcome({...data, ...proof}, record).state,
          LotteryParticipationState.notWon, reason: '$proof');
      }
    });

    test('absent or malformed list never proves a win or loss', () {
      for (final payload in <Map>[
        {}, {'winner_info': null}, {'winner_info': {}}, {'winner_info': '123'},
      ]) {
        expect(redPocketOutcome(payload, joined()).state,
          LotteryParticipationState.unknown);
      }
    });

    test('incomplete, duplicate, malformed or mismatched evidence cannot prove loss', () {
      for (final payload in <Map>[
        {'winner_info': [], 'award_num': 0},
        {'winner_info': [{'uid': 456}]},
        {'winner_info': [{'uid': 456}], 'award_num': 2},
        {'winner_info': [{'uid': 456}], 'award_num': 0},
        {'winner_info': [{'uid': 456}], 'award_num': 1.5},
        {'winner_info': [{'uid': 456}, {'uid': 456}], 'award_num': 2},
        {'winner_info': [{'uid': 456}, null], 'award_num': 2},
        {'winner_info': [{'uid': 456}, {'uid': -1}], 'award_num': 2},
        {'winner_info': [{'uid': true}], 'award_num': 1},
        {'winner_info': [[]], 'award_num': 1},
      ]) {
        expect(redPocketOutcome(payload, joined()).state,
          LotteryParticipationState.joined, reason: '$payload');
      }
    });

    test('unconfirmed participation or unknown/future end time cannot prove loss', () {
      final payload = {'winner_info': [{'uid': 456}], 'award_num': 1, 'proof_complete': true};
      expect(redPocketOutcome(payload, _record(endsAt: past)).state,
        LotteryParticipationState.unknown);
      expect(redPocketOutcome(payload, _record(confirmedJoined: true)).state,
        LotteryParticipationState.joined);
      expect(redPocketOutcome(payload, joined(endsAt: future)).state,
        LotteryParticipationState.joined);
    });

    test('explicit self uid wins even when remaining list is incomplete', () {
      expect(redPocketOutcome({
        'winner_info': [{'uid': 123}, null, {'uid': 123}], 'award_num': 99,
      }, _record()).state, LotteryParticipationState.won);
    });
  });
}
