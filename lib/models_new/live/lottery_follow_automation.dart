import 'lottery.dart';
import 'lottery_eligibility.dart';
import 'lottery_action_ledger.dart';
import 'lottery_follow_join_gateway.dart';

/// A scheduling hint only. Dispatch MUST reload the candidate and call the
/// strict follow executor under the same LotterySession used by participation.
/// The saved plan is never fresh qualification or permission to send a POST.
class LotteryFollowAutomationTask {
  const LotteryFollowAutomationTask({required this.requestedRoomId,
    required this.plan, required this.scheduledAt, this.target = LotteryFollowJoinTarget.anchor});
  final int requestedRoomId;
  final LotteryActionPlan plan;
  final LotteryFollowJoinTarget target;
  bool get supportedTarget => target == LotteryFollowJoinTarget.anchor
    ? plan.lotteryKind == '天选' : plan.lotteryKind == '人气红包';
  final DateTime scheduledAt;
  /// Discovery is only a hint. A different target or deadline requires a new
  /// deliberate run, never silently replacing the queued operation at dispatch.
  bool matchesFreshPlan(LotteryActionPlan fresh, {
    LotteryFollowJoinTarget freshTarget = LotteryFollowJoinTarget.anchor,
  }) {
    try { plan.validate(); fresh.validate(); }
    catch (_) { return false; }
    return plan.action == LotteryActionKind.follow && supportedTarget && freshTarget == target &&
      fresh.action == plan.action && fresh.accountId == plan.accountId &&
      fresh.roomId == plan.roomId && fresh.lotteryId == plan.lotteryId &&
      fresh.lotteryKind == plan.lotteryKind && fresh.targetUid == plan.targetUid &&
      fresh.endsAt.isAtSameMomentAs(plan.endsAt);
  }
  String get key => plan.key;
  String get participationKey =>
    '${plan.accountId}:${plan.roomId}:${plan.lotteryKind}:${plan.lotteryId}';
}

/// Per-run read budget. Reservations happen before I/O; failed reads are not
/// retried automatically. A backward clock cannot bypass the cooldown.
class LotteryFollowDiscoveryBudget {
  LotteryFollowDiscoveryBudget({this.limit = 200,
    this.interval = const Duration(seconds: 5)}) {
    if (limit < 1 || limit > 1000 || interval < const Duration(seconds: 1)) {
      throw ArgumentError('关注发现预算无效');
    }
  }
  final int limit;
  final Duration interval;
  final _seen = <String>{};
  DateTime? _last;
  int get attempts => _seen.length;
  bool ready(DateTime now) => _seen.length < limit &&
    (_last == null || now.difference(_last!) >= interval);
  /// Skip explicit unsupported identity requirements before consuming read budget.
  /// Unknown/absent conditions remain candidates for the existing strict reload;
  /// admission here never establishes eligibility or permission to follow.
  bool reserveCandidate(String key, LiveLottery lottery, DateTime now) {
    switch (lottery.identityCondition?.kind) {
      case LotteryEligibilityKind.medal:
      case LotteryEligibilityKind.guard:
      case LotteryEligibilityKind.level:
        return false;
      default:
        return reserve(key, now);
    }
  }

  bool reserve(String key, DateTime now) {
    if (key.isEmpty || key.length > 200 || _seen.contains(key) || !ready(now)) {
      return false;
    }
    _seen.add(key);
    _last = now;
    return true;
  }
}

enum LotteryFollowQueueOffer { queued, updated, disabled, unsafe, recorded, remembered, full }

/// Bounded, single-run, explicitly targeted follow scheduling. No transport, timers,
/// persistence or joins live here. Supply the shared session.busy callback.
class LotteryFollowAutomationQueue {
  LotteryFollowAutomationQueue({required this.chooseDelay, this.randomSeconds = 60,
    this.urgentSeconds = 30, this.capacity = 200, this.maxAttempts = 200}) {
    if (randomSeconds < 0 || randomSeconds > 3600 || urgentSeconds < 5 || urgentSeconds > 120 ||
        capacity < 1 || capacity > 1000 || maxAttempts < 1 || maxAttempts > 2000) {
      throw ArgumentError('关注队列参数无效');
    }
  }
  final int Function(int maxSeconds) chooseDelay;
  final int randomSeconds, urgentSeconds, capacity, maxAttempts;
  final _usedGrants = Expando<bool>();
  LotteryActionGrant? _grant;
  int _generation = 0, _attempts = 0;
  bool _running = false;
  final _tasks = <String, LotteryFollowAutomationTask>{};
  final _remembered = <String>{};
  bool get running => _running;
  int get attempts => _attempts;
  List<LotteryFollowAutomationTask> get pending => List.unmodifiable(_tasks.values);

  bool _valid(LotteryActionGrant grant) {
    try {
      return grant.follow && grant.accountId > 0 && grant.accountId <= 9007199254740991 &&
        grant.runId.isNotEmpty && grant.runId.length <= 100 &&
        RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(grant.runId) &&
        grant.giftLimitGold >= 0 && grant.giftLimitGold <= 1000 &&
        grant.totalGold >= 0 && grant.totalGold <= 100000 && grant.isCurrent();
    } catch (_) { return false; }
  }

  /// Revocation is latched when observed. Returning to the foreground or the
  /// same account cannot revive this grant; a deliberate new grant is needed.
  bool get authorized {
    final grant = _grant;
    if (grant == null) return false;
    if (_valid(grant)) return true;
    disarm();
    return false;
  }

  void arm(LotteryActionGrant grant) {
    if (_usedGrants[grant] == true) {
      throw StateError('关注授权已使用，须明确授予新的本次授权');
    }
    _usedGrants[grant] = true;
    if (!_valid(grant)) {
      throw StateError('关注授权无效，须明确授予新的本次授权');
    }
    _generation++;
    _grant = grant;
    _tasks.clear(); _remembered.clear(); _attempts = 0;
    // Never release _running here: an older dispatcher must first drain.
  }

  void disarm() {
    _generation++;
    _grant = null;
    _tasks.clear(); _remembered.clear(); _attempts = 0;
  }

  static String _participationKey(LotteryActionPlan plan) =>
    '${plan.accountId}:${plan.roomId}:${plan.lotteryKind}:${plan.lotteryId}';

  LotteryFollowQueueOffer offer({required int requestedRoomId,
    required LotteryActionPlan plan, required bool enabled, required DateTime now,
    required bool Function(String key) actionRecorded,
    required bool Function(String key) participated, DateTime? publishedAt,
    LotteryFollowJoinTarget target = LotteryFollowJoinTarget.anchor}) {
    void withdraw() => _tasks.remove(plan.key);
    if (!authorized || !enabled) { withdraw(); return LotteryFollowQueueOffer.disabled; }
    final grant = _grant!;
    try { plan.validate(); }
    catch (_) { withdraw(); return LotteryFollowQueueOffer.unsafe; }
    if (requestedRoomId <= 0 || requestedRoomId > 9007199254740991 ||
        plan.action != LotteryActionKind.follow ||
        (target == LotteryFollowJoinTarget.anchor ? plan.lotteryKind != '天选' : plan.lotteryKind != '人气红包') ||
        !grant.permits(plan) || !plan.endsAt.isAfter(now.add(const Duration(seconds: 3)))) {
      withdraw(); return LotteryFollowQueueOffer.unsafe;
    }
    if (actionRecorded(plan.key) || participated(_participationKey(plan))) {
      withdraw(); return LotteryFollowQueueOffer.recorded;
    }
    final previous = _tasks[plan.key];
    if (previous != null && (previous.plan.targetUid != plan.targetUid || previous.target != target)) {
      withdraw(); return LotteryFollowQueueOffer.unsafe;
    }
    if (previous == null && _remembered.contains(plan.key)) return LotteryFollowQueueOffer.remembered;
    if (previous == null && (_tasks.length >= capacity ||
        _remembered.length >= capacity + maxAttempts)) return LotteryFollowQueueOffer.full;
    DateTime due;
    if (previous != null) {
      due = previous.scheduledAt;
    } else {
      final delay = chooseDelay(randomSeconds);
      if (delay < 0 || delay > randomSeconds) throw StateError('关注随机等待超出有效范围');
      final origin = publishedAt != null && !publishedAt.isAfter(now) ? publishedAt : now;
      due = origin.add(Duration(seconds: delay));
    }
    _tasks[plan.key] = LotteryFollowAutomationTask(requestedRoomId: requestedRoomId,
      plan: plan, scheduledAt: due, target: target);
    _remembered.add(plan.key);
    return previous == null ? LotteryFollowQueueOffer.queued : LotteryFollowQueueOffer.updated;
  }

  /// Removing a candidate never erases its run's no-retry memory.
  void retain(bool Function(LotteryFollowAutomationTask) keep) =>
    _tasks.removeWhere((_, task) => !keep(task));

  /// At most one dispatch per tick. The callback MUST reload the candidate,
  /// compare the same canonical activity, target UID and target type, and repeat
  /// strict target-specific preflight through LotteryFollowExecutor with the
  /// captured grant and supplied allowed.
  Future<void> run({required DateTime Function() now, required bool Function() allowed,
    required bool Function() busy, required bool Function(String key) actionRecorded,
    required bool Function(String key) participated,
    required Future<void> Function(LotteryFollowAutomationTask task,
      LotteryActionGrant grant, bool Function() allowed) dispatch,
    required void Function(LotteryFollowAutomationTask task, Object error) onError}) async {
    final generation = _generation;
    final grant = _grant;
    bool current() {
      if (generation != _generation || !identical(grant, _grant) || grant == null) return false;
      var external = false;
      try { external = allowed(); } catch (_) { /* Invalid callback revokes. */ }
      if (!external || !authorized) {
        if (generation == _generation) disarm();
        return false;
      }
      return true;
    }
    if (_running || !current() || busy() || _attempts >= maxAttempts) return;
    _running = true;
    try {
      final at = now();
      _tasks.removeWhere((key, task) => actionRecorded(key) || participated(task.participationKey) ||
        !task.plan.endsAt.isAfter(at.add(const Duration(seconds: 3))));
      bool urgent(LotteryFollowAutomationTask task) =>
        !task.plan.endsAt.isAfter(at.add(Duration(seconds: urgentSeconds)));
      final ready = _tasks.values.where((task) => urgent(task) || !task.scheduledAt.isAfter(at)).toList();
      ready.sort((a, b) {
        final au = urgent(a), bu = urgent(b);
        if (au != bu) return au ? -1 : 1;
        final time = (au ? a.plan.endsAt : a.scheduledAt)
          .compareTo(bu ? b.plan.endsAt : b.scheduledAt);
        return time != 0 ? time : a.key.compareTo(b.key);
      });
      if (ready.isEmpty || !current() || busy()) return;
      final task = ready.first;
      if (grant == null || !grant.permits(task.plan)) { disarm(); return; }
      _tasks.remove(task.key);
      _attempts++;
      try { await dispatch(task, grant, current); }
      catch (error) { if (current()) onError(task, error); }
    } finally { _running = false; }
  }
}
