import 'package:PiliPlus/models_new/live/lottery_proof.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:PiliPlus/models_new/live/lottery_records.dart';
import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:flutter_test/flutter_test.dart';

class _Gateway implements LotteryGateway {
  _Gateway(this.result);
  final LotteryOutcome result;
  @override
  int get accountId => 123;
  @override
  bool get isCurrent => true;
  @override
  Future<LotteryJoinDetail> check(int roomId, LiveLottery expected) async => throw StateError('read only');
  @override
  Future<int> submit(LotteryJoinDetail detail, {required bool Function() allowed}) async => throw StateError('no writes');
  @override
  Future<LotteryOutcome> outcome(LotteryParticipation record) async => result;
}

void main() {
  final at = DateTime.utc(2026, 12, 11, 15);
  LotteryParticipation record({String kind = '人气红包', bool confirmed = true, DateTime? end}) =>
    LotteryParticipation(accountId: 123, roomId: 1000, lotteryId: 20, kind: kind,
      prize: 'pool', createdAt: at.subtract(const Duration(hours: 1)),
      endsAt: end ?? at.subtract(const Duration(minutes: 1)),
      confirmedJoined: confirmed, state: LotteryParticipationState.unknown, message: 'intent');
  LotteryOutcome red(Map payload, {LotteryParticipation? original}) => redPocketOutcome(
    payload, original ?? record(), source: LotteryProofSource.redPocketWinners, now: () => at);
  LotteryResultProof proof() => red({'lot_id': 20, 'award_num': 1,
    'winner_info': [{'uid': 456}]}).resultProof!;
  LotteryResultProof? restore(Map value) => LotteryResultProof.restore(value,
    accountId: 123, roomId: 1000, lotteryId: 20, kind: '人气红包');

  test('dedicated single response generates versioned exact-count completeness without mutating payload', () {
    final payload = {'lot_id': 20, 'award_num': 1, 'total_num': 100,
      'winner_info': [{'uid': 456, 'name': 'PRIVATE_PROFILE', 'cookie': 'SECRET'}]};
    final result = red(payload);
    expect(result.state, LotteryParticipationState.notWon);
    final evidence = result.resultProof!;
    expect(evidence.complete, isTrue);
    expect(evidence.includesAccount, isFalse);
    expect(evidence.expectedWinners, 1);
    expect(evidence.toMap()['version'], 1);
    expect(evidence.toMap().toString(), isNot(contains('PRIVATE_PROFILE')));
    expect(evidence.toMap().toString(), isNot(contains('SECRET')));
    expect(evidence.toMap().toString(), isNot(contains('456')));
    expect(payload.containsKey('proof_complete'), isFalse);
  });

  test('pool capacity missing counts invalid markers duplicate and truncated rows cannot prove loss', () {
    for (final payload in <Map>[
      {'total_num': 1, 'winner_info': [{'uid': 456}]},
      {'award_num': 2, 'winner_info': [{'uid': 456}]},
      {'award_num': 1, 'winner_info': [{'uid': 456}, {'uid': 456}]},
      {'award_num': 1, 'winner_info': [null]},
      {'award_num': 1, 'winner_info': []},
      {'award_num': 0, 'winner_info': []},
      for (final marker in <Object?>[false, null, 1, 'true'])
        {'award_num': 1, 'winner_info': [{'uid': 456}], 'proof_complete': marker},
      {'award_num': 1, 'winner_info': [{'uid': 456}], 'proof_complete': true, 'proofComplete': false},
    ]) {
      expect(red(payload).state, LotteryParticipationState.joined, reason: '$payload');
      expect(red(payload).resultProof!.complete, isFalse);
    }
    expect(red({}).state, LotteryParticipationState.unknown);
    expect(red({'award_num': 5001, 'winner_info': List.generate(5001, (i) => {'uid': i + 1000})}).resultProof, isNull);
  });

  test('complete list still requires independently confirmed join and elapsed end time', () {
    final payload = {'award_num': 1, 'winner_info': [{'uid': 456}]};
    final unconfirmed = red(payload, original: record(confirmed: false));
    expect(unconfirmed.resultProof!.complete, isTrue);
    expect(unconfirmed.state, LotteryParticipationState.unknown);
    final running = red(payload, original: record(end: at.add(const Duration(minutes: 1))));
    expect(running.state, LotteryParticipationState.joined);
  });

  test('anchor evidence requires explicit draw or explicit completion and agreeing count aliases', () {
    LotteryOutcome anchor(Map payload) => anchorOutcome(payload, record(kind: '天选'),
      source: LotteryProofSource.anchorCheck, now: () => at);
    final data = {'id': 20, 'total_num': 1, 'award_users': [{'uid': 456}]};
    expect(anchor(data).state, LotteryParticipationState.joined);
    expect(anchor({...data, 'lot_status': 2}).state, LotteryParticipationState.notWon);
    expect(anchor({...data, 'proof_complete': true}).state, LotteryParticipationState.notWon);
    expect(anchor({...data, 'lot_status': 2, 'award_num': 2}).state, LotteryParticipationState.joined);
    expect(anchor({...data, 'lot_status': 2, 'proof_complete': false}).state, LotteryParticipationState.joined);
  });

  test('conflicting room activity and winner identities cannot be rebound to another request', () {
    for (final identities in <Map>[
      {'lot_id': 21}, {'lot_id': 20, 'id': 21}, {'lot_id': null},
      {'room_id': 1001}, {'room_id': 1000, 'roomid': 1001},
    ]) {
      final result = red({'award_num': 1, 'winner_info': [{'uid': 123}], ...identities});
      expect(result.state, LotteryParticipationState.unknown);
      expect(result.resultProof, isNull);
    }
    expect(red({'award_num': 1, 'winner_info': [{'uid': 123, 'user_id': 456}]}).state,
      LotteryParticipationState.joined);
  });

  test('partial positive rows preserve winning evidence but never invent personal pool quantities', () {
    final result = red({'award_num': 999, 'total_num': 999, 'proof_complete': false,
      'winner_info': [null, {'uid': 123, 'gift_name': '礼包'}]});
    expect(result.state, LotteryParticipationState.won);
    expect(result.resultProof!.includesAccount, isTrue);
    expect(result.resultProof!.complete, isFalse);
    expect(result.personalPrize, '礼包（数量待确认）');
  });

  test('summary restore binds exact version account room activity and kind and rejects malformed facts', () {
    final value = proof().toMap();
    expect(restore(value)!.toMap(), value);
    for (final invalid in <Map>[
      {...value, 'version': 0}, {...value, 'version': 2}, {...value, 'accountId': 456},
      {...value, 'roomId': 1001}, {...value, 'lotteryId': 21}, {...value, 'kind': '天选'},
      {...value, 'source': 'websocket'}, {...value, 'observedAt': 'bad'},
      {...value, 'rows': -1}, {...value, 'rows': 5001}, {...value, 'uniqueWinners': 2},
      {...value, 'expectedWinners': '1'}, {...value, 'complete': 1},
      {...value, 'rows': 0, 'uniqueWinners': 0, 'includesAccount': true},
      {...value, 'expectedWinners': null},
    ]) {
      expect(restore(invalid), isNull, reason: '$invalid');
    }
    expect(proof().usableAt(at.subtract(const Duration(seconds: 1))), isFalse);
    expect(proof().usableAt(at.add(const Duration(days: 1))), isTrue);
    expect(proof().usableAt(at.add(const Duration(days: 1, seconds: 1))), isFalse);
  });

  test('evidence persists atomically with record and is available to full export and search', () async {
    final original = record();
    final result = red({'award_num': 1, 'winner_info': [{'uid': 456}]});
    final writes = <List<Map<String, Object?>>>[];
    final session = LotterySession(records: [original], persist: (rows) async { writes.add(rows); });
    final updated = await session.refresh(gateway: _Gateway(result), record: original, allowed: () => true);
    expect(updated.state, LotteryParticipationState.notWon);
    final restored = LotteryParticipation.fromMap(writes.single.single);
    expect(restored.resultProof!.toMap(), updated.resultProof!.toMap());
    expect(const LotteryRecordQuery(accountId: null).exportAll([restored]), contains('名单完整性已核验'));
    expect(const LotteryRecordQuery(accountId: null, query: '名单完整性已核验').select([restored]), [restored]);
    final bad = {...restored.toMap(), 'resultProof': {'version': 999}};
    expect(LotteryParticipation.fromMap(bad).resultProof, isNull);
    expect(LotteryParticipation.fromMap({...original.toMap()}), isNotNull);
  });

  test('failed evidence persistence rolls back record instead of publishing an uncommitted result', () async {
    final original = record();
    final session = LotterySession(records: [original], persist: (_) async => throw StateError('disk'));
    await expectLater(session.refresh(gateway: _Gateway(red({'award_num': 1,
      'winner_info': [{'uid': 456}]})), record: original, allowed: () => true), throwsStateError);
    expect(session.records.single, original);
    expect(session.records.single.resultProof, isNull);
  });

  test('final winning evidence cannot be replaced by later absence or a stale loss', () async {
    final winning = red({'award_num': 1, 'winner_info': [{'uid': 123}]});
    final original = record().update(state: winning.state, message: winning.message,
      resultProof: winning.resultProof);
    var writes = 0;
    final session = LotterySession(records: [original], persist: (_) async { writes++; });
    final unchanged = await session.refresh(gateway: _Gateway(red({'award_num': 1,
      'winner_info': [{'uid': 456}]})), record: original, allowed: () => true);
    expect(unchanged.state, LotteryParticipationState.won);
    expect(unchanged.resultProof!.includesAccount, isTrue);
    expect(writes, 0);
  });
}
