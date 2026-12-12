import 'package:PiliPlus/models_new/live/lottery_rooms.dart';

/// A real room_init observation; errors and missing fields never mean offline.
class LotteryLiveObservation {
  const LotteryLiveObservation(this.status, this.observedAt, {this.roomIdentity});
  final int status;
  final DateTime observedAt;
  final LotteryRoomResolution? roomIdentity;

  factory LotteryLiveObservation.parse(Map<String, dynamic> data, DateTime at, {int? requestedRoomId}) {
    final raw = data['live_status'];
    final int status;
    if (raw == 0 || raw == '0') {
      status = 0;
    } else if (raw == 1 || raw == '1') {
      status = 1;
    } else if (raw == 2 || raw == '2') {
      status = 2;
    } else {
      throw const FormatException('直播状态响应缺少有效的开播状态');
    }
    return LotteryLiveObservation(status, at, roomIdentity: requestedRoomId == null ? null :
      LotteryRoomResolution.fromRoomInit(data, requestedRoomId, at));
  }

  int? freshStatus(DateTime now) => now.isBefore(observedAt) ||
      now.difference(observedAt) >= const Duration(minutes: 5) ? null : status;
}

enum LotteryRoomFrequency { normal, idle, offline }

/// Transient per-room state. Never restored from an assumed offline baseline.
/// Result queries are scheduled elsewhere and do not consult this gate.
class LotteryRoomActivity {
  LotteryRoomActivity({
    this.idleAfter = const Duration(seconds: 600),
    this.idleInterval = const Duration(seconds: 240),
    this.offlineInterval = const Duration(seconds: 240),
    this.reduceIdle = true,
    this.reduceOffline = true,
  });

  final Duration idleAfter;
  final Duration idleInterval;
  final Duration offlineInterval;
  final bool reduceIdle;
  final bool reduceOffline;
  LotteryLiveObservation? observation;
  DateTime? _quietSince;
  DateTime? _nextAt;
  DateTime? _lastAt;
  LotteryRoomFrequency frequency = LotteryRoomFrequency.normal;

  void reset() {
    observation = null;
    _quietSince = null;
    _nextAt = null;
    _lastAt = null;
    frequency = LotteryRoomFrequency.normal;
  }

  bool allowsCheck(DateTime now) => _nextAt == null ||
      (_lastAt != null && now.isBefore(_lastAt!)) || !now.isBefore(_nextAt!);

  void update({required DateTime now, required bool complete, required bool running}) {
    if (_lastAt != null && now.isBefore(_lastAt!)) {
      _quietSince = null;
      observation = null;
    }
    _lastAt = now;
    _nextAt = null;
    frequency = LotteryRoomFrequency.normal;
    if (!complete || running) {
      _quietSince = null;
      return;
    }
    _quietSince ??= now;
    final status = observation?.freshStatus(now);
    if (reduceOffline && status != null && status != 1) {
      frequency = LotteryRoomFrequency.offline;
      _nextAt = now.add(offlineInterval);
      _quietSince = null;
    } else if (reduceIdle && now.difference(_quietSince!) >= idleAfter) {
      frequency = LotteryRoomFrequency.idle;
      _nextAt = now.add(idleInterval);
    }
  }
}
