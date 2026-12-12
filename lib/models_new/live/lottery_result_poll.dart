import 'package:PiliPlus/models_new/live/lottery_session.dart';

/// Foreground result reads only. The page owns opt-in, account and cancellation.
class LotteryResultPoll {
  static const maxAttempts = 6;
  static const batchSize = 3;
  static const maxAge = Duration(days: 1);
  final _attempts = <String, (int, DateTime)>{};
  DateTime? _lastAt;
  bool _running = false;
  bool get running => _running;

  Future<void> run({
    required int accountId,
    required Iterable<LotteryParticipation> Function() records,
    required bool Function() allowed,
    required Future<void> Function(LotteryParticipation) refresh,
    required void Function(LotteryParticipation, Object) onError,
    DateTime Function()? now,
  }) async {
    if (_running || accountId <= 0 || !allowed()) return;
    _running = true;
    final clock = now ?? DateTime.now;
    try {
      final snapshot = records().toList();
      final keys = snapshot.map((item) => item.key).toSet();
      _attempts.removeWhere((key, _) => !keys.contains(key));
      var used = 0;
      for (final record in snapshot) {
        if (!allowed() || used >= batchSize) break;
        final time = clock();
        // Keep the consumed budget, but never wait on a previous time axis.
        if (_lastAt != null && time.isBefore(_lastAt!)) {
          for (final key in _attempts.keys.toList()) {
            final count = _attempts[key]!.$1;
            _attempts[key] = (count, time.add(Duration(minutes: 1 << (count - 1))));
          }
        }
        _lastAt = time;
        final end = record.endsAt;
        if (record.accountId != accountId || record.finalResult || end == null ||
            end.isAfter(time) || end.isBefore(time.subtract(maxAge))) continue;
        final previous = _attempts[record.key];
        final count = previous?.$1 ?? 0;
        if (count >= maxAttempts || (previous != null && time.isBefore(previous.$2))) continue;
        // Reserve before awaiting so failures and re-entrant ticks remain bounded.
        _attempts[record.key] = (count + 1, time.add(Duration(minutes: 1 << count)));
        used++;
        try {
          await refresh(record);
        } catch (error) {
          if (allowed()) onError(record, error);
        }
      }
    } finally {
      _running = false;
    }
  }
}
