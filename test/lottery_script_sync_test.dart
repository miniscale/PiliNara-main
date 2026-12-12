import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_activity.dart';
import 'package:PiliPlus/models_new/live/lottery_discovery.dart';
import 'package:PiliPlus/models_new/live/lottery_result_poll.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:flutter_test/flutter_test.dart';

class _Gateway implements LotteryGateway {
  @override
  int get accountId => 123;
  @override
  bool get isCurrent => true;
  @override
  Future<LotteryJoinDetail> check(int roomId, LiveLottery expected) async =>
      LotteryJoinDetail(roomId: 10, lottery: expected, joined: false);
  @override
  Future<int> submit(LotteryJoinDetail detail, {required bool Function() allowed}) async => 0;
  @override
  Future<LotteryOutcome> outcome(LotteryParticipation record) async =>
      const LotteryOutcome(LotteryParticipationState.won, '明确 UID');
}

void main() {
  final origin = DateTime.utc(2026, 12, 11);
  LotteryParticipation record(int room, {int account = 123, int? alias, DateTime? end,
    LotteryParticipationState state = LotteryParticipationState.joined}) =>
      LotteryParticipation(accountId: account, roomId: room, requestedRoomId: alias,
        lotteryId: room, kind: '天选', prize: '奖池', createdAt: origin, endsAt: end,
        state: state, message: '原证据', confirmedJoined: true);
  test('room index matches full scan across accounts, aliases, expiry and final results', () {
    final rows = List.generate(1000, (i) => record(i + 1, account: i.isEven ? 123 : 456,
        alias: i + 10001, end: i % 3 == 0 ? null : origin.add(Duration(seconds: i)),
        state: i % 5 == 0 ? LotteryParticipationState.won : LotteryParticipationState.joined));
    final session = LotterySession(records: rows, persist: (_) async {});
    for (final time in [origin, origin.add(const Duration(seconds: 500)), origin.add(const Duration(days: 1))]) {
      for (final row in rows) {
        for (final room in [row.roomId, row.requestedRoomId!]) {
          final expected = rows.any((r) => r.accountId == row.accountId && !r.finalResult &&
              (r.roomId == room || r.requestedRoomId == room) && (r.endsAt == null || r.endsAt!.isAfter(time)));
          expect(session.hasRunningInRoom(accountId: row.accountId, roomId: room, at: time), expected);
        }
      }
    }
    expect(session.hasRunningInRoom(accountId: 0, roomId: 1, at: origin), false);
  });
  test('room index follows in-flight final result and save-failure rollback', () async {
    final row = record(10, alias: 9, end: origin.add(const Duration(hours: 1)));
    late LotterySession session;
    var fail = true;
    session = LotterySession(records: [row], persist: (_) async {
      expect(session.hasRunningInRoom(accountId: 123, roomId: 9, at: origin), false);
      if (fail) throw StateError('disk full');
    });
    expect(session.hasRunningInRoom(accountId: 123, roomId: 9, at: origin), true);
    await expectLater(session.refresh(gateway: _Gateway(), record: row, allowed: () => true), throwsStateError);
    expect(session.hasRunningInRoom(accountId: 123, roomId: 9, at: origin), true);
    fail = false;
    await session.refresh(gateway: _Gateway(), record: row, allowed: () => true);
    expect(session.hasRunningInRoom(accountId: 123, roomId: 10, at: origin), false);
  });
  test('new intent invalidates an empty index even when intent persistence fails', () async {
    final session = LotterySession(now: () => origin, persist: (_) async { throw StateError('disk full'); });
    expect(session.hasRunningInRoom(accountId: 123, roomId: 10, at: origin), false);
    final lottery = LiveLottery(id: 20, kind: '天选', prize: '奖池', requirement: '',
        joinSafety: true, endsAt: origin.add(const Duration(minutes: 5)));
    await expectLater(session.join(gateway: _Gateway(), roomId: 9, expected: lottery, allowed: () => true), throwsStateError);
    expect(session.hasRunningInRoom(accountId: 123, roomId: 10, at: origin), true);
    expect(session.hasRunningInRoom(accountId: 123, roomId: 9, at: origin), true);
  });
  test('updated object-format battery examples already use personal hundredths', () {
    for (final amount in [600, '600']) {
      final outcome = redPocketOutcome({'winner_info': [
        {'uid': 123, 'award_name': '电池', 'gift_num': amount},
      ]}, record(10));
      expect(outcome.state, LotteryParticipationState.won);
      expect(outcome.personalPrize, '6 电池');
    }
  });
  test('warning duplicates expire at one minute without extending their TTL', () {
    final warnings = LotteryDiscoveryWarnings();
    expect(warnings.shouldReport('summary:network', origin), true);
    expect(warnings.shouldReport('summary:network', origin.add(const Duration(seconds: 59))), false);
    expect(warnings.shouldReport('summary:network', origin.add(const Duration(minutes: 1))), true);
    expect(warnings.shouldReport('red:network', origin.add(const Duration(minutes: 1))), true);
  });
  test('1000 distinct errors keep at most 32 keys and evict the oldest', () {
    final warnings = LotteryDiscoveryWarnings();
    for (var i = 0; i < 1000; i++) {
      expect(warnings.shouldReport('error$i', origin), true);
      expect(warnings.length <= 32, true);
    }
    expect(warnings.length, 32);
    expect(warnings.shouldReport('error999', origin), false);
    expect(warnings.shouldReport('error0', origin), true);
    expect(warnings.length, 32);
  });
  test('rollback, reset and independent room gates report errors again', () {
    final first = LotteryDiscoveryWarnings();
    final second = LotteryDiscoveryWarnings();
    expect(first.shouldReport('error', origin), true);
    expect(second.shouldReport('error', origin), true);
    expect(first.shouldReport('error', origin.subtract(const Duration(seconds: 1))), true);
    first.reset();
    expect(first.length, 0);
    expect(first.shouldReport('error', origin), true);
  });
  for (final frequency in LotteryRoomFrequency.values) {
    test('result-only query leaves $frequency discovery deadlines untouched', () async {
      var now = origin;
      final source = LotteryDiscoverySource<String>(const Duration(seconds: 10));
      var discoveryReads = 0;
      await source.read(load: () async { discoveryReads++; return 'known'; },
          allowed: () => true, now: () => now);
      final activity = LotteryRoomActivity(idleAfter: Duration.zero);
      activity.observation = LotteryLiveObservation(frequency == LotteryRoomFrequency.offline ? 0 : 1, origin);
      activity.update(now: now, complete: true, running: frequency == LotteryRoomFrequency.normal);
      expect(activity.frequency, frequency);
      final poll = LotteryResultPoll();
      final record = LotteryParticipation(accountId: 123, roomId: 10, lotteryId: 20,
          kind: '天选', prize: '奖池', createdAt: origin, endsAt: origin,
          state: LotteryParticipationState.joined, message: '原证据', confirmedJoined: true);
      now = origin.add(const Duration(seconds: 5));
      var resultReads = 0;
      await poll.run(accountId: 123, records: () => [record], allowed: () => true,
          now: () => now, refresh: (_) async { resultReads++; }, onError: (_, _) {});
      expect(resultReads, 1);
      expect(discoveryReads, 1);
      expect(source.due(now), false);
      expect(source.due(origin.add(const Duration(seconds: 10))), true);
      if (frequency != LotteryRoomFrequency.normal) {
        expect(activity.allowsCheck(origin.add(const Duration(seconds: 239))), false);
        expect(activity.allowsCheck(origin.add(const Duration(seconds: 240))), true);
      }
      expect(activity.frequency, frequency);
    });
  }
}
