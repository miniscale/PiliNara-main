import 'package:PiliPlus/models_new/live/lottery_records.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:flutter_test/flutter_test.dart';

final at = DateTime.utc(2026, 12, 11, 1);
LotteryParticipation record({int account = 1, int id = 2, int room = 3,
  int? alias = 555, String kind = '人气红包', String prize = 'Star pool 100',
  String? personal, String message = '结果待确认',
  LotteryParticipationState state = LotteryParticipationState.unknown,
  DateTime? end, bool joined = false}) => LotteryParticipation(
    accountId: account, lotteryId: id, roomId: room, requestedRoomId: alias,
    kind: kind, prize: prize, personalPrize: personal, createdAt: at,
    endsAt: end, state: state, message: message, confirmedJoined: joined);

void main() {
  test('account scope is explicit, invalid account never means all, order stays intact', () {
    final source = [record(id: 8), record(account: 2), record(id: 4)];
    final result = const LotteryRecordQuery(accountId: 1).select(source);
    expect(result.map((item) => item.lotteryId), [8, 4]);
    expect(const LotteryRecordQuery(accountId: null).select(source), source);
    for (final account in [0, -1, 3]) {
      expect(LotteryRecordQuery(accountId: account).select(source), isEmpty);
    }
    expect(() => result.clear(), throwsUnsupportedError);
    expect(source.length, 3);
  });

  test('search includes identity alias prize state message and personal award', () {
    final source = [record(state: LotteryParticipationState.won, personal: '电池 × 1.25', message: 'Received')];
    for (final query in [' STAR ', '555', '账号 1', '房间 3', '活动 2', '已中奖', 'received', '电池 × 1.25']) {
      expect(LotteryRecordQuery(accountId: 1, query: query).select(source), source);
    }
    expect(const LotteryRecordQuery(accountId: 2, query: 'star').select(source), isEmpty);
    expect(const LotteryRecordQuery(accountId: 1, query: 'missing').select(source), isEmpty);
    expect(const LotteryRecordQuery(accountId: 1, query: '  ').select(source), source);
  });

  test('type state and text combine without changing participation proof', () {
    final source = [record(id: 1), record(id: 2, kind: '天选'),
      record(id: 3, kind: '天选', state: LotteryParticipationState.won, joined: true)];
    final selection = const LotteryRecordQuery(accountId: 1, kind: '天选',
      state: LotteryParticipationState.won, query: '100').select(source);
    expect(selection.single.lotteryId, 3);
    expect(selection.single.confirmedJoined, isTrue);
    expect(source.first.state, LotteryParticipationState.unknown);
    expect(source.first.confirmedJoined, isFalse);
  });

  test('full copy ignores text type state filters and UI pagination, preserves scope', () {
    final source = [for (var i = 1; i <= 45; i++) record(id: i), record(account: 2, id: 999)];
    const query = LotteryRecordQuery(accountId: 1, query: 'no match', kind: '天选',
      state: LotteryParticipationState.won);
    expect(query.select(source), isEmpty);
    final exported = query.exportAll(source);
    expect(exported.split('\n').length, 45);
    expect(exported, contains('活动 45'));
    expect(exported, isNot(contains('活动 999')));
    expect(const LotteryRecordQuery(accountId: null).exportAll(source).split('\n').length, 46);
    expect(const LotteryRecordQuery(accountId: 0).exportAll(source), isEmpty);
    expect(source.length, 46);
  });

  test('format flattens control characters and distinguishes pool personal prize and unknown proof', () {
    final won = record(prize: 'pool\r\n[fake]', message: 'text\u0000\tend',
      state: LotteryParticipationState.won);
    final text = LotteryRecordQuery.format(won);
    expect(text, contains('奖池：pool  [fake]'));
    expect(text, contains('个人所得：待确认'));
    expect(text, contains('参与确认：待确认'));
    expect(text, contains('截止：未知'));
    expect(text, contains(at.toIso8601String()));
    expect(RegExp(r'[\x00-\x1f\x7f]').hasMatch(text), isFalse);
    expect(LotteryRecordQuery.format(record(personal: 'unproven')), isNot(contains('unproven')));
  });

  test('selected account cleanup preserves other accounts and all uncertain or unfinished intents', () async {
    final expired = at.subtract(const Duration(seconds: 1));
    final source = [
      record(id: 1, state: LotteryParticipationState.won, end: expired),
      record(account: 2, id: 2, state: LotteryParticipationState.notWon, end: expired),
      for (final state in [LotteryParticipationState.submitting, LotteryParticipationState.unknown,
        LotteryParticipationState.joined]) record(id: 10 + state.index, state: state, end: expired),
      record(id: 20, state: LotteryParticipationState.won),
      record(id: 21, state: LotteryParticipationState.won, end: at.add(const Duration(seconds: 1))),
      record(id: 22, state: LotteryParticipationState.notWon, end: at),
    ];
    List<Map<String, Object?>>? saved;
    final session = LotterySession(records: source, now: () => at, persist: (rows) async { saved = rows; });
    await session.clearEnded(accountId: 1);
    expect(session.records.map((item) => item.lotteryId), [2, 10, 11, 12, 20, 21]);
    expect(saved!.length, 6);
    expect(source.length, 8);
    await session.clearEnded();
    expect(session.records.map((item) => item.lotteryId), [10, 11, 12, 20, 21]);
  });

  test('scoped cleanup rollback restores complete ledger and accepts a later retry', () async {
    var fail = true;
    final source = [record(state: LotteryParticipationState.won, end: at),
      record(account: 2, id: 8, state: LotteryParticipationState.won, end: at),
      record(id: 9, end: at.add(const Duration(seconds: 10)))];
    final session = LotterySession(records: source, now: () => at, persist: (_) async {
      if (fail) throw StateError('disk full');
    });
    expect(session.hasRunningInRoom(accountId: 1, roomId: 555, at: at), isTrue);
    await expectLater(session.clearEnded(accountId: 1), throwsStateError);
    expect(session.records, source);
    expect(session.busy, isFalse);
    expect(session.hasRunningInRoom(accountId: 1, roomId: 555, at: at), isTrue);
    fail = false;
    await session.clearEnded(accountId: 1);
    expect(session.records.map((item) => item.lotteryId), [8, 9]);
  });

  test('invalid cleanup account fails closed without writes or ledger mutation', () async {
    var writes = 0;
    final source = [record(state: LotteryParticipationState.won, end: at)];
    final session = LotterySession(records: source, now: () => at, persist: (_) async { writes++; });
    for (final account in [0, -1]) {
      await expectLater(session.clearEnded(accountId: account), throwsA(isA<ArgumentError>()));
      expect(session.records, source);
      expect(session.busy, isFalse);
    }
    expect(writes, 0);
  });
}
