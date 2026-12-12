/// Independent discovery clocks. A cached failure remains a failure until a
/// successful retry; an unqueried source cannot establish an empty activity list.
class LotteryDiscoverySource<T extends Object> {
  LotteryDiscoverySource(this.interval);

  final Duration interval;
  DateTime? _nextAt;
  DateTime? _lastAt;
  T? _value;
  Object? _error;
  int _failures = 0;
  int _generation = 0;

  void reset() {
    _generation++;
    _nextAt = null;
    _lastAt = null;
    _value = null;
    _error = null;
    _failures = 0;
  }

  bool due(DateTime now) => _nextAt == null ||
      (_lastAt != null && now.isBefore(_lastAt!)) || !now.isBefore(_nextAt!);

  Future<T> read({
    required Future<T> Function() load,
    required bool Function() allowed,
    required DateTime Function() now,
    bool force = false,
  }) async {
    if (!allowed()) throw StateError('查询已取消');
    final generation = _generation;
    if (!force && !due(now())) {
      if (_error != null) throw _error!;
      return _value!;
    }
    try {
      final result = await load();
      if (!allowed() || generation != _generation) throw StateError('查询已取消');
      _lastAt = now();
      _nextAt = _lastAt!.add(interval);
      _value = result;
      _error = null;
      _failures = 0;
      return result;
    } catch (error) {
      if (allowed() && generation == _generation) {
        if (_failures < 4) _failures++;
        var delayMs = interval.inMilliseconds * (1 << _failures);
        if (delayMs > 300000) delayMs = 300000;
        if (delayMs < interval.inMilliseconds) delayMs = interval.inMilliseconds;
        _lastAt = now();
        _nextAt = _lastAt!.add(Duration(milliseconds: delayMs));
        _error = error;
      }
      rethrow;
    }
  }
}

/// Per-room warning suppression only; never suppresses UI errors or retries.
class LotteryDiscoveryWarnings {
  static const ttl = Duration(minutes: 1);
  static const maxKeys = 32;
  final _reported = <String, DateTime>{};
  int get length => _reported.length;
  void reset() => _reported.clear();

  bool shouldReport(String key, DateTime now) {
    _reported.removeWhere((_, at) => now.isBefore(at) || now.difference(at) >= ttl);
    if (_reported.containsKey(key)) return false;
    if (_reported.length >= maxKeys) _reported.remove(_reported.keys.first);
    _reported[key] = now;
    return true;
  }
}

/// Shared by one foreground discovery loop, not by participation or result reads.
/// Recheck cancellation after every asynchronous wait and before network dispatch.
class LotteryDiscoveryThrottle {
  LotteryDiscoveryThrottle({
    this.gap = const Duration(milliseconds: 1500),
    DateTime Function()? now,
    Future<void> Function(Duration)? wait,
  }) : _now = now ?? DateTime.now,
       _wait = wait ?? Future<void>.delayed;

  final Duration gap;
  final DateTime Function() _now;
  final Future<void> Function(Duration) _wait;
  DateTime? _lastStart;

  Future<T> read<T>(Future<T> Function() operation, bool Function() allowed) async {
    if (!allowed()) throw StateError('查询已取消');
    final previous = _lastStart;
    final time = _now();
    if (previous != null && !time.isBefore(previous)) {
      final remaining = gap - time.difference(previous);
      if (remaining > Duration.zero) await _wait(remaining);
    }
    if (!allowed()) throw StateError('查询已取消');
    _lastStart = _now();
    return operation();
  }
}
