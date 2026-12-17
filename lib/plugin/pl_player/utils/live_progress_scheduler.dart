import 'dart:async';

/// Coalesces live playback deadlines behind one reusable timer.
///
/// Deadlines use a monotonic clock. An already armed earlier wake is allowed
/// to fire even when progress pushes a deadline back; it will then arm the
/// next wake. This avoids canceling and allocating a timer on every position
/// event while keeping each deadline's original semantics.
class LiveProgressScheduler {
  LiveProgressScheduler({
    required this.onWake,
    this.stallTimeout = const Duration(seconds: 15),
    this.stableWindow = const Duration(seconds: 10),
    this.progressGap = const Duration(seconds: 2),
    Duration Function()? clock,
  }) : _stallTimeoutMicros = stallTimeout.inMicroseconds,
       _stableWindowMicros = stableWindow.inMicroseconds,
       _progressGapMicros = progressGap.inMicroseconds,
       _clock = clock == null ? (Stopwatch()..start()) : null,
       _clockOverride = clock;

  static const int stallExpired = 1;
  static const int stableExpired = 2;
  static const int gapExpired = 4;

  final void Function(int expired) onWake;
  final Duration stallTimeout;
  final Duration stableWindow;
  final Duration progressGap;
  final Stopwatch? _clock;
  final Duration Function()? _clockOverride;
  final int _stallTimeoutMicros;
  final int _stableWindowMicros;
  final int _progressGapMicros;

  Timer? _timer;
  int? _armedDeadlineMicros;
  int? _stallDeadlineMicros;
  int? _stableDeadlineMicros;
  int? _lastProgressMicros;

  /// Counts actual Timer constructions on the production scheduling path.
  int timerStartCount = 0;

  int get _nowMicros =>
      _clockOverride?.call().inMicroseconds ?? _clock!.elapsedMicroseconds;

  bool get hasTimer => _timer != null;

  void startStallDeadline() {
    _stallDeadlineMicros = _nowMicros + _stallTimeoutMicros;
    _arm();
  }

  /// Records one advancing position and returns deadlines observed before it.
  ///
  /// A progress gap is checked against the monotonic clock here because the
  /// gap does not need its own periodic wake. When the gap has elapsed, the
  /// current progress starts a fresh stability window as its first sample.
  int onProgress() {
    final now = _nowMicros;
    final stable = _stableDeadlineMicros;
    final lastProgress = _lastProgressMicros;
    final gapExpired = stable != null &&
        lastProgress != null &&
        now - lastProgress >= _progressGapMicros;
    _stallDeadlineMicros = now + _stallTimeoutMicros;
    _stableDeadlineMicros =
        stable == null || gapExpired ? now + _stableWindowMicros : stable;
    _lastProgressMicros = now;
    _arm();
    return gapExpired ? LiveProgressScheduler.gapExpired : 0;
  }

  void clearStallDeadline() {
    _stallDeadlineMicros = null;
    _arm();
  }

  void clearStableWindow() {
    _stableDeadlineMicros = null;
    _lastProgressMicros = null;
    _arm();
  }

  void clear() {
    _stallDeadlineMicros = null;
    _stableDeadlineMicros = null;
    _lastProgressMicros = null;
    _arm();
  }

  void _arm() {
    final stall = _stallDeadlineMicros;
    final stable = _stableDeadlineMicros;
    int? next;
    if (stall != null) next = stall;
    if (stable != null && (next == null || stable < next)) next = stable;

    if (next == null) {
      _timer?.cancel();
      _timer = null;
      _armedDeadlineMicros = null;
      return;
    }

    final armedDeadline = _armedDeadlineMicros;
    if (_timer != null && armedDeadline != null && next >= armedDeadline) {
      return;
    }

    _timer?.cancel();
    _armedDeadlineMicros = next;
    timerStartCount++;
    _timer = Timer(
      Duration(microseconds: next - _nowMicros),
      _onTimer,
    );
  }

  void _onTimer() {
    _timer = null;
    _armedDeadlineMicros = null;
    final now = _nowMicros;
    var expired = 0;

    final stall = _stallDeadlineMicros;
    if (stall != null && stall <= now) {
      _stallDeadlineMicros = null;
      expired |= stallExpired;
    }
    final stable = _stableDeadlineMicros;
    if (stable != null && stable <= now) {
      _stableDeadlineMicros = null;
      final lastProgress = _lastProgressMicros;
      if (lastProgress != null &&
          now - lastProgress >= _progressGapMicros) {
        // Do not report the same gap again on the next position event. The
        // next call to onProgress will install the new first sample.
        _lastProgressMicros = null;
        expired |= gapExpired;
      } else {
        expired |= stableExpired;
      }
    }

    if (expired != 0) onWake(expired);
    _arm();
  }
}
