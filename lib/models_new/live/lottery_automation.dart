import 'lottery.dart';
import 'lottery_rooms.dart';

/// A run grant is deliberately not serializable or imported from settings.
class LotteryAutomationGrant {
  LotteryAutomationGrant({required this.accountId, required this.anchor,
    required this.redPocket, required this.isCurrent});
  final int accountId;
  final bool anchor;
  final bool redPocket;
  /// Captures account revision, page lease and foreground/action generation.
  final bool Function() isCurrent;
  bool get valid {
    try { return accountId > 0 && (anchor || redPocket) && isCurrent(); }
    catch (_) { return false; }
  }
  bool permits(String kind) => valid &&
    (kind == '天选' && anchor || kind == '人气红包' && redPocket);
}

class LotteryAutomationTask {
  const LotteryAutomationTask({required this.key, required this.accountId,
    required this.requestedRoomId, required this.roomId, required this.lottery,
    required this.scheduledAt});
  final String key;
  final int accountId;
  final int requestedRoomId;
  final int roomId;
  final LiveLottery lottery;
  final DateTime scheduledAt;
}

enum LotteryQueueOffer { queued, updated, disabled, unsafe, recorded, remembered, full }

/// Bounded single-run free-participation queue. The dispatcher MUST call the
/// durable LotterySession.join; this queue itself never authorizes an HTTP POST.
class LotteryAutomationQueue {
  LotteryAutomationQueue({required this.chooseDelay, this.randomSeconds = 60,
    this.urgentSeconds = 30, this.capacity = 200, this.maxAttempts = 200}) {
    if (randomSeconds < 0 || randomSeconds > 3600 || urgentSeconds < 5 || urgentSeconds > 120 ||
        capacity < 1 || capacity > 1000 || maxAttempts < 1 || maxAttempts > 2000) {
      throw ArgumentError('自动参与队列参数无效');
    }
  }
  final int Function(int maxSeconds) chooseDelay;
  final int randomSeconds;
  final int urgentSeconds;
  final int capacity;
  final int maxAttempts;
  static final _usedGrants = Expando<bool>();
  LotteryAutomationGrant? _grant;
  int _generation = 0;
  bool _running = false;
  int _attempts = 0;
  final _tasks = <String, LotteryAutomationTask>{};
  final _remembered = <String>{};
  /// Once observed, grant loss is permanent for this run. Sampling may itself
  /// reenter the queue, so an old grant must never revoke its replacement.
  bool get authorized {
    final grant = _grant;
    if (grant == null) return false;
    final generation = _generation;
    final valid = grant.valid;
    if (generation != _generation || !identical(grant, _grant)) return false;
    if (!valid) { disarm(); return false; }
    return true;
  }

  bool _current(int generation, LotteryAutomationGrant? grant) =>
    generation == _generation && identical(grant, _grant) && authorized &&
    generation == _generation && identical(grant, _grant);
  bool get running => _running;
  int get attempts => _attempts;
  List<LotteryAutomationTask> get pending => List.unmodifiable(_tasks.values);

  /// Only a deliberate UI action may create a new grant/run. Never call on
  /// resume, discovery refresh, imported settings or a failed operation.
  void arm(LotteryAutomationGrant grant) {
    if (_usedGrants[grant] == true) throw StateError('本次自动参与授权已使用');
    // Even an invalid first arm consumes the object across all queues.
    _usedGrants[grant] = true;
    final generation = _generation;
    if (!grant.valid || generation != _generation) throw StateError('本次自动参与授权无效');
    _generation++;
    _grant = grant;
    _tasks.clear(); _remembered.clear(); _attempts = 0;
    // _running stays set until an already accepted dispatcher has drained.
  }

  void disarm() {
    _generation++;
    _grant = null;
    _tasks.clear(); _remembered.clear(); _attempts = 0;
  }

  LotteryQueueOffer offer({required int requestedRoomId,
    required LotteryRoomResolution identity, required LiveLottery lottery,
    required bool enabled, required DateTime now,
    required bool Function(String key) recorded, DateTime? publishedAt}) {
    final generation = _generation;
    final grant = _grant;
    bool sameRun() => generation == _generation && identical(grant, _grant);
    bool current() => _current(generation, grant);
    void withdraw() {
      if (!sameRun()) return;
      _tasks.removeWhere((_, task) => task.requestedRoomId == requestedRoomId &&
        task.lottery.kind == lottery.kind && task.lottery.id == lottery.id);
    }
    if (grant == null || !current() || !enabled ||
        !(lottery.kind == '天选' && grant.anchor || lottery.kind == '人气红包' && grant.redPocket)) {
      withdraw(); return LotteryQueueOffer.disabled;
    }
    final room = identity.canonicalFor(requestedRoomId, now);
    final end = lottery.endsAt;
    if (room == null || lottery.id <= 0 || lottery.joinSafety != true || end == null ||
        !end.isAfter(now.add(const Duration(seconds: 3)))) {
      withdraw(); return LotteryQueueOffer.unsafe;
    }
    _tasks.removeWhere((_, task) => task.requestedRoomId == requestedRoomId && task.roomId != room);
    final key = '${grant.accountId}:$room:${lottery.kind}:${lottery.id}';
    final alreadyRecorded = recorded(key);
    if (!current()) return LotteryQueueOffer.disabled;
    if (alreadyRecorded) { _tasks.remove(key); return LotteryQueueOffer.recorded; }
    final previous = _tasks[key];
    if (previous == null && _remembered.contains(key)) return LotteryQueueOffer.remembered;
    if (previous == null && (_tasks.length >= capacity ||
        _remembered.length >= capacity + maxAttempts)) return LotteryQueueOffer.full;
    DateTime due;
    if (previous != null) {
      due = previous.scheduledAt;
    } else {
      final delay = chooseDelay(randomSeconds);
      if (!current()) return LotteryQueueOffer.disabled;
      if (delay < 0 || delay > randomSeconds) throw StateError('随机等待超出有效范围');
      final origin = publishedAt != null && !publishedAt.isAfter(now) ? publishedAt : now;
      due = origin.add(Duration(seconds: delay));
    }
    if (!current()) return LotteryQueueOffer.disabled;
    _tasks[key] = LotteryAutomationTask(key: key, accountId: grant.accountId,
      requestedRoomId: requestedRoomId, roomId: room, lottery: lottery, scheduledAt: due);
    _remembered.add(key);
    return previous == null ? LotteryQueueOffer.queued : LotteryQueueOffer.updated;
  }

  /// Call when a room is stopped/removed or a fresh discovery removes an event.
  /// Kept identities prevent automatic retries in the same run.
  void retain(bool Function(LotteryAutomationTask) keep) =>
    _tasks.removeWhere((_, task) => !keep(task));

  /// Dispatch at most one item per tick. Reserve before await; all failures are
  /// remembered and the durable session remains the final submission gate.
  Future<void> run({required DateTime Function() now, required bool Function() allowed,
    required bool Function() busy, required bool Function(String key) recorded,
    required Future<void> Function(LotteryAutomationTask task, bool Function() allowed) join,
    required void Function(LotteryAutomationTask task, Object error) onError}) async {
    final generation = _generation;
    final grant = _grant;
    bool current() {
      if (!_current(generation, grant)) return false;
      var permitted = false;
      try { permitted = allowed(); } catch (_) { /* Temporary pause only. */ }
      return _current(generation, grant) && permitted;
    }
    if (_running || !current() || busy() || !current() || _running || _attempts >= maxAttempts) return;
    _running = true;
    try {
      final at = now();
      if (!current()) return;
      // Callbacks may replace the run. Never mutate its replacement's map while
      // pruning tasks captured by this dispatcher.
      for (final task in _tasks.values.toList()) {
        final alreadyRecorded = recorded(task.key);
        if (!current()) return;
        if (alreadyRecorded || task.lottery.endsAt == null ||
            !task.lottery.endsAt!.isAfter(at.add(const Duration(seconds: 3)))) {
          _tasks.remove(task.key);
        }
      }
      bool urgent(LotteryAutomationTask task) =>
        !task.lottery.endsAt!.isAfter(at.add(Duration(seconds: urgentSeconds)));
      final ready = _tasks.values.where((task) => urgent(task) || !task.scheduledAt.isAfter(at)).toList();
      ready.sort((a, b) {
        final au = urgent(a), bu = urgent(b);
        if (au != bu) return au ? -1 : 1;
        final time = (au ? a.lottery.endsAt! : a.scheduledAt)
          .compareTo(bu ? b.lottery.endsAt! : b.scheduledAt);
        return time != 0 ? time : a.key.compareTo(b.key);
      });
      if (ready.isEmpty || !current() || busy() || !current()) return;
      final task = ready.first;
      _tasks.remove(task.key);
      _attempts++;
      try { await join(task, current); }
      catch (error) { if (current()) onError(task, error); }
    } finally { _running = false; }
  }
}
