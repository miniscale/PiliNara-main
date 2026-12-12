import 'dart:async';
import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_records.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:flutter_test/flutter_test.dart';

final at = DateTime.utc(2026, 12, 11);
LotteryParticipation row(int id) => LotteryParticipation(accountId: 1, roomId: 2,
  lotteryId: id, kind: '天选', prize: 'prize', createdAt: at,
  endsAt: at.add(const Duration(minutes: 1)),
  state: LotteryParticipationState.unknown, message: 'pending');
class Gateway implements LotteryGateway {
  @override int get accountId => 1;
  @override bool get isCurrent => true;
  int submits = 0;
  @override Future<LotteryJoinDetail> check(int roomId, LiveLottery expected) async =>
      LotteryJoinDetail(roomId: roomId, lottery: expected, joined: false);
  @override Future<int> submit(LotteryJoinDetail detail, {required bool Function() allowed}) async {
    submits++; return 0;
  }
  @override Future<LotteryOutcome> outcome(LotteryParticipation record) async =>
      const LotteryOutcome(LotteryParticipationState.joined, 'joined');
}
LiveLottery lottery(int id) => LiveLottery(id: id, kind: '天选', prize: 'prize',
  requirement: '', joinSafety: true, endsAt: at.add(const Duration(minutes: 1)));
void main() {
  test('capacity parsing validates strict integer bounds and constructor rejects bad limits', () {
    expect(LotterySession.parseCapacity(' 20 '), 20);
    expect(LotterySession.parseCapacity('2000'), 2000);
    for (final text in ['', '19', '2001', '1e3', '20.0', '-20', '+20']) {
      expect(() => LotterySession.parseCapacity(text), throwsFormatException);
    }
    expect(() => LotterySession(persist: (_) async {}, capacity: 0), throwsArgumentError);
  });
  test('legacy and snapshot recovery retain all valid rows including history above new capacity', () {
    final source = [for (var i = 1; i <= 45; i++) row(i).toMap()];
    final legacy = LotteryRecordSnapshot.restore([...source, null, {'broken': true}]);
    expect(legacy.capacity, 200);
    expect(legacy.records.length, 45);
    final saved = LotteryRecordSnapshot.encode(20, source);
    final restored = LotteryRecordSnapshot.restore(saved);
    expect(restored.capacity, 20);
    expect(restored.records.map((r) => r.lotteryId), List.generate(45, (i) => i + 1));
    expect(() => restored.records.clear(), throwsUnsupportedError);
    expect(LotteryRecordSnapshot.restore(null).records, isEmpty);
  });
  test('corrupt snapshot metadata never silently converts into an empty writable ledger', () {
    for (final saved in <Object?>[false, 'text', {}, {'version': 2, 'capacity': 200, 'records': []},
      {'version': 1, 'capacity': 0, 'records': []},
      {'version': 1, 'capacity': 200, 'records': null}]) {
      expect(() => LotteryRecordSnapshot.restore(saved), throwsFormatException);
    }
    expect(() => LotteryRecordSnapshot.encode(19, []), throwsFormatException);
  });
  test('capacity save is atomic with all history and only takes effect after success', () async {
    final gate = Completer<void>();
    Map<String, Object>? saved;
    final session = LotterySession(records: [for (var i = 1; i <= 25; i++) row(i)],
      persist: (_) async => fail('legacy writer must not be used'),
      persistSnapshot: (capacity, rows) async {
        saved = LotteryRecordSnapshot.encode(capacity, rows); await gate.future;
      });
    final pending = session.setCapacity(20);
    expect(session.capacity, 200);
    expect(session.busy, isTrue);
    expect(session.records.length, 25);
    await expectLater(session.setCapacity(30), throwsStateError);
    await expectLater(session.clearEnded(), throwsStateError);
    gate.complete(); await pending;
    expect(session.capacity, 20);
    expect(session.busy, isFalse);
    expect(session.records.length, 25);
    expect(LotteryRecordSnapshot.restore(saved).records.length, 25);
    expect(LotteryRecordSnapshot.restore(saved).capacity, 20);
  });
  test('failed capacity save preserves limit and ledger and releases lock for retry', () async {
    var failWrite = true;
    final session = LotterySession(records: [row(1)], persist: (_) async {},
      persistSnapshot: (_, _) async { if (failWrite) throw StateError('disk full'); });
    await expectLater(session.setCapacity(20), throwsStateError);
    expect(session.capacity, 200);
    expect(session.records.single.lotteryId, 1);
    expect(session.busy, isFalse);
    failWrite = false; await session.setCapacity(20);
    expect(session.capacity, 20);
    final legacy = LotterySession(persist: (_) async {});
    await expectLater(legacy.setCapacity(20), throwsStateError);
    expect(legacy.capacity, 200);
  });
  test('full ledger refuses new submit but existing intent stays deduplicated; increasing admits one', () async {
    final gateway = Gateway();
    final snapshots = <Map<String, Object>>[];
    final session = LotterySession(capacity: 20, now: () => at,
      records: [for (var i = 1; i <= 20; i++) row(i)], persist: (_) async {},
      persistSnapshot: (capacity, rows) async { snapshots.add(LotteryRecordSnapshot.encode(capacity, rows)); });
    await expectLater(session.join(gateway: gateway, roomId: 2, expected: lottery(21),
      allowed: () => true), throwsStateError);
    final old = await session.join(gateway: gateway, roomId: 2, expected: lottery(1), allowed: () => true);
    expect(old.state, LotteryParticipationState.unknown);
    expect(gateway.submits, 0);
    expect(snapshots, isEmpty);
    await session.setCapacity(21);
    final joined = await session.join(gateway: gateway, roomId: 2, expected: lottery(21), allowed: () => true);
    expect(joined.state, LotteryParticipationState.joined);
    expect(gateway.submits, 1);
    expect(snapshots.length, 3);
    for (final snapshot in snapshots) { expect(snapshot['capacity'], 21); }
    expect(((snapshots[1]['records'] as List).first as Map)['state'], 'submitting');
    // Recovery deliberately converts an interrupted intent into unknown.
    expect(LotteryRecordSnapshot.restore(snapshots[1]).records.first.state,
      LotteryParticipationState.unknown);
    expect(LotteryRecordSnapshot.restore(snapshots.last).records.first.state,
      LotteryParticipationState.joined);
  });
  test('cleanup uses snapshot writer and cannot reset capacity or discard unresolved intent', () async {
    Map<String, Object>? saved;
    final session = LotterySession(capacity: 31, now: () => at, records: [row(1)],
      persist: (_) async => fail('legacy writer must not be used'),
      persistSnapshot: (capacity, rows) async { saved = LotteryRecordSnapshot.encode(capacity, rows); });
    await session.clearEnded();
    final restored = LotteryRecordSnapshot.restore(saved);
    expect(restored.capacity, 31);
    expect(restored.records.single.state, LotteryParticipationState.unknown);
  });
}
