import 'package:PiliPlus/models_new/live/lottery_activity.dart';
import 'package:PiliPlus/models_new/live/lottery_discovery.dart';
import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_monitor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final epoch = DateTime.utc(2026, 12, 11);
  DateTime at(int seconds) => epoch.add(Duration(seconds: seconds));
  LotteryLiveObservation status(Object value, [int seconds = 0]) =>
      LotteryLiveObservation.parse({'live_status': value}, at(seconds));

  test('room_init accepts only explicit known status, never missing or invalid', () {
    for (final raw in [0, 1, 2, '0', '1', '2', 1.0]) {
      expect(status(raw).status, int.parse(raw.toString().split('.').first));
    }
    for (final raw in [null, true, false, '', ' 1', '1.0', -1, 3, 0.5, {}, []]) {
      expect(() => LotteryLiveObservation.parse({'live_status': raw}, epoch), throwsFormatException);
    }
    expect(() => LotteryLiveObservation.parse({}, epoch), throwsFormatException);
  });
  test('status freshness uses actual observation time and handles clock rollback', () {
    final sample = status(1);
    expect(sample.freshStatus(at(0)), 1);
    expect(sample.freshStatus(at(299)), 1);
    expect(sample.freshStatus(at(300)), isNull);
    expect(sample.freshStatus(at(-1)), isNull);
  });
  test('unknown initial status is not offline, known offline and rotating are', () {
    final room = LotteryRoomActivity();
    room.update(now: epoch, complete: true, running: false);
    expect(room.frequency, LotteryRoomFrequency.normal);
    for (final value in [0, 2]) {
      room.reset();
      room.observation = status(value);
      room.update(now: epoch, complete: true, running: false);
      expect(room.frequency, LotteryRoomFrequency.offline);
      expect(room.allowsCheck(at(239)), false);
      expect(room.allowsCheck(at(240)), true);
    }
  });
  test('ongoing or unknown-end activity and pending participation override offline', () {
    final room = LotteryRoomActivity()..observation = status(0);
    room.update(now: epoch, complete: true, running: true);
    expect(room.frequency, LotteryRoomFrequency.normal);
    expect(room.allowsCheck(at(1)), true);
    room.update(now: at(1), complete: true, running: false);
    expect(room.frequency, LotteryRoomFrequency.offline);
    room.update(now: at(2), complete: true, running: true);
    expect(room.frequency, LotteryRoomFrequency.normal);
  });
  test('partial or failed queries cannot establish offline or retain quiet interval', () {
    final room = LotteryRoomActivity()..observation = status(0);
    room.update(now: epoch, complete: false, running: false);
    expect(room.frequency, LotteryRoomFrequency.normal);
    room.observation = status(1);
    room.update(now: epoch, complete: true, running: false);
    room.update(now: at(590), complete: false, running: false);
    room.update(now: at(600), complete: true, running: false);
    expect(room.frequency, LotteryRoomFrequency.normal);
    room.update(now: at(1200), complete: true, running: false);
    expect(room.frequency, LotteryRoomFrequency.idle);
  });
  test('idle threshold and recheck boundaries are exact, activity resets quiet time', () {
    final room = LotteryRoomActivity()..observation = status(1);
    room.update(now: epoch, complete: true, running: false);
    room.update(now: at(599), complete: true, running: false);
    expect(room.frequency, LotteryRoomFrequency.normal);
    room.update(now: at(600), complete: true, running: false);
    expect(room.frequency, LotteryRoomFrequency.idle);
    expect(room.allowsCheck(at(839)), false);
    expect(room.allowsCheck(at(840)), true);
    room.update(now: at(840), complete: true, running: true);
    room.update(now: at(850), complete: true, running: false);
    room.update(now: at(1449), complete: true, running: false);
    expect(room.frequency, LotteryRoomFrequency.normal);
    room.update(now: at(1450), complete: true, running: false);
    expect(room.frequency, LotteryRoomFrequency.idle);
  });
  test('expired offline observation cannot establish new offline schedule', () {
    final room = LotteryRoomActivity()..observation = status(0);
    room.update(now: at(300), complete: true, running: false);
    expect(room.frequency, LotteryRoomFrequency.normal);
    room.observation = null; // failed status query, never a synthetic zero
    room.update(now: at(310), complete: false, running: false);
    expect(room.frequency, LotteryRoomFrequency.normal);
  });
  test('rollback and generation reset clear prior quiet and live evidence', () {
    final room = LotteryRoomActivity()..observation = status(0);
    room.update(now: at(10), complete: true, running: false);
    expect(room.allowsCheck(at(9)), true);
    room.update(now: at(9), complete: true, running: false);
    expect(room.frequency, LotteryRoomFrequency.normal);
    expect(room.observation, isNull);
    room.observation = status(2, 10);
    room.update(now: at(10), complete: true, running: false);
    room.reset(); // account or room generation change
    expect(room.frequency, LotteryRoomFrequency.normal);
    expect(room.observation, isNull);
    expect(room.allowsCheck(at(11)), true);
    room.update(now: at(609), complete: true, running: false);
    expect(room.frequency, LotteryRoomFrequency.normal);
  });
  test('offline and idle controls and intervals remain independent', () {
    final room = LotteryRoomActivity(reduceOffline: false, idleAfter: const Duration(seconds: 60),
        idleInterval: const Duration(seconds: 30))..observation = status(0);
    room.update(now: epoch, complete: true, running: false);
    expect(room.frequency, LotteryRoomFrequency.normal);
    room.update(now: at(60), complete: true, running: false);
    expect(room.frequency, LotteryRoomFrequency.idle);
    expect(room.allowsCheck(at(89)), false);
    expect(room.allowsCheck(at(90)), true);
    final offline = LotteryRoomActivity(reduceIdle: false, offlineInterval: const Duration(seconds: 50))
        ..observation = status(2);
    offline.update(now: epoch, complete: true, running: false);
    expect(offline.allowsCheck(at(49)), false);
    expect(offline.allowsCheck(at(50)), true);
    offline.reset();
    offline.update(now: epoch, complete: true, running: false);
    offline.update(now: at(9999), complete: true, running: false);
    expect(offline.frequency, LotteryRoomFrequency.normal);
  });
  test('low-frequency recheck forces cached evidence and returns to normal on activity', () async {
    var now = epoch;
    final live = LotteryDiscoverySource<LotteryLiveObservation>(const Duration(minutes: 5));
    final summary = LotteryDiscoverySource<List<LiveLottery>>(const Duration(seconds: 10));
    final red = LotteryDiscoverySource<List<LiveLottery>>(const Duration(seconds: 60));
    final room = LotteryRoomActivity();
    var statusCalls = 0;
    var activityCalls = 0;
    Future<void> refresh({bool manual = false}) async {
      if (!manual && !room.allowsCheck(now)) return;
      final force = manual || room.frequency != LotteryRoomFrequency.normal;
      room.observation = await live.read(load: () async {
        statusCalls++;
        return status(0, now.difference(epoch).inSeconds);
      }, allowed: () => true, now: () => now, force: force);
      final snapshot = await LotteryRoomRefresh.load(allowed: () => true, roomTitle: () async => '',
        summary: () => summary.read(load: () async {
          activityCalls++;
          return now == at(240) ? [LiveLottery(id: 1, kind: '天选', prize: '', requirement: '',
              joinSafety: true, endsAt: at(500))] : [];
        }, allowed: () => true, now: () => now, force: force),
        redPockets: () => red.read(load: () async => [], allowed: () => true,
            now: () => now, force: force), now: () => now);
      room.update(now: now, complete: snapshot!.errors.isEmpty,
          running: snapshot.lotteries.any((item) => item.endsAt == null || item.endsAt!.isAfter(now)));
    }
    await refresh();
    expect(room.frequency, LotteryRoomFrequency.offline);
    now = at(100);
    await refresh();
    expect(statusCalls, 1);
    expect(activityCalls, 1);
    now = at(240);
    await refresh();
    expect(statusCalls, 2); // forced before the five-minute live cache expires
    expect(room.frequency, LotteryRoomFrequency.normal);
    now = at(241);
    await refresh(manual: true);
    expect(statusCalls, 3);
  });
}
