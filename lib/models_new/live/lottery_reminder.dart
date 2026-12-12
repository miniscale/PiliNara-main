import 'lottery.dart';
import 'lottery_activity.dart';
import 'lottery_session.dart';

/// Evidence-only reminder content. Producing one never submits participation.
class LotteryReminder {
  const LotteryReminder({required this.key, required this.title, required this.body});
  final String key;
  final String title;
  final String body;

  /// Suppress all recorded intents, including uncertain participation. Discovery
  /// alone cannot establish eligibility or authorize joining.
  static LotteryReminder? found(LiveLottery lottery, {required int accountId,
      required int roomId, required DateTime now, required bool hasParticipation}) {
    if (accountId <= 0 || roomId <= 0 || lottery.id <= 0 || hasParticipation ||
        (lottery.kind != '天选' && lottery.kind != '人气红包') ||
        (lottery.endsAt != null && !lottery.endsAt!.isAfter(now))) return null;
    return LotteryReminder(key: 'found:$accountId:$roomId:${lottery.kind}:${lottery.id}',
        title: '发现${lottery.kind}（尚未参与）', body: '房间 $roomId · ${lottery.prize}');
  }

  /// Call only after the winning record has been durably saved. Pool text must
  /// never fill in a missing personal award or quantity.
  static LotteryReminder? won(LotteryParticipation record) {
    if (record.state != LotteryParticipationState.won) return null;
    return LotteryReminder(key: 'won:${record.key}', title: '${record.kind}中奖',
        body: '房间 ${record.roomId} · ${record.personalPrize ?? "奖品待确认"}');
  }
}

/// One foreground room/account observation stream. Do not restore this state
/// from disk. The page must reset on account changes, background and disable.
class LotteryLiveReminder {
  LotteryLiveObservation? _previous;
  (int, int)? _stream;

  void reset() {
    _previous = null;
    _stream = null;
  }

  LotteryReminder? observe({required int accountRevision, required int roomId,
      required LotteryLiveObservation? observation, required DateTime now,
      required bool selected}) {
    if (!selected || roomId <= 0) {
      reset();
      return null;
    }
    final stream = (accountRevision, roomId);
    if (_stream != stream) reset();
    _stream = stream;
    final status = observation?.freshStatus(now);
    if (status == null || (status != 0 && status != 1 && status != 2)) {
      reset();
      return null;
    }
    final previous = _previous;
    // A cached observation is not another live transition. Reversed clocks or
    // out-of-order observations establish a new baseline without alerting.
    if (previous != null && !observation!.observedAt.isAfter(previous.observedAt)) {
      if (observation.observedAt.isBefore(previous.observedAt)) _previous = null;
      return null;
    }
    _previous = observation;
    if (previous == null || previous.status == 1 || status != 1) return null;
    return LotteryReminder(key: 'live:$accountRevision:$roomId:${observation!.observedAt.microsecondsSinceEpoch}',
        title: '所选主播已开播', body: '房间 $roomId 已观测到开播');
  }
}

/// Bounded receipt book with in-flight reservations. The sender owns permission
/// checks; false means not accepted and permits a later explicit retry.
class LotteryReminderDelivery {
  static const maxReceipts = 512;
  static const maxPending = 16;
  static const ttl = Duration(days: 1);
  final Map<String, DateTime> _sent = {};
  final Set<String> _pending = {};
  int get receiptCount => _sent.length;

  Future<bool> deliver(LotteryReminder reminder, {
    required bool Function() allowed,
    required DateTime Function() now,
    required Future<bool> Function(LotteryReminder) send,
  }) async {
    final at = now();
    _sent.removeWhere((_, sentAt) => at.isBefore(sentAt) || at.difference(sentAt) >= ttl);
    if (!allowed() || _sent.containsKey(reminder.key) ||
        _pending.length >= maxPending || !_pending.add(reminder.key)) return false;
    try {
      // Recheck immediately before dispatch. Accepted delivery cannot be undone
      // by a lifecycle change that happens after the platform send starts.
      if (!allowed() || !await send(reminder)) return false;
      if (_sent.length >= maxReceipts) _sent.remove(_sent.keys.first);
      _sent[reminder.key] = now();
      return true;
    } finally {
      _pending.remove(reminder.key);
    }
  }
}
