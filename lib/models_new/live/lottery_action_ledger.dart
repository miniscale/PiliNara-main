/// Independent durable intents for follow, unfollow and paid gifts. No network
/// or account APIs live here. Use LotterySession.executeAction for the shared gate;
/// the caller must hold the SAME session write gate
/// used by participation, and provide freshly verified plans and cancellation.
enum LotteryActionKind { follow, unfollow, gift }
enum LotteryActionState { intent, confirmed, rejected, unknown }

class LotteryActionPlan {
  const LotteryActionPlan({required this.accountId, required this.roomId,
    required this.lotteryId, required this.lotteryKind, required this.targetUid,
    required this.action, required this.endsAt, this.giftId = 0,
    this.quantity = 0, this.unitGold = 0});
  final int accountId, roomId, lotteryId, targetUid;
  final String lotteryKind;
  final LotteryActionKind action;
  final DateTime endsAt;
  final int giftId, quantity, unitGold;
  int get gold => quantity * unitGold;
  // Changing a target, price or gift may never create a second paid intent.
  String get key => '$accountId:$roomId:$lotteryKind:$lotteryId:${action.name}';
  void validate() {
    for (final id in [accountId, roomId, lotteryId, targetUid]) {
      if (id < 1 || id > 9007199254740991) throw ArgumentError('动作身份无效');
    }
    if (!{'天选', '人气红包'}.contains(lotteryKind) || endsAt.millisecondsSinceEpoch <= 0) {
      throw ArgumentError('动作活动无效');
    }
    if (action == LotteryActionKind.gift) {
      if (lotteryKind != '天选' || giftId <= 0 || giftId > 9007199254740991 ||
          quantity < 1 || quantity > 1000 || unitGold < 1 || unitGold > 1000 || gold > 1000) {
        throw ArgumentError('礼物价格或数量无效');
      }
    } else if (giftId != 0 || quantity != 0 || unitGold != 0) {
      throw ArgumentError('关系动作不能携带扣费参数');
    }
  }
  Map<String, Object> toMap() => {
    'accountId': accountId, 'roomId': roomId, 'lotteryId': lotteryId,
    'lotteryKind': lotteryKind, 'targetUid': targetUid, 'action': action.name,
    'endsAt': endsAt.millisecondsSinceEpoch,
    'giftId': giftId, 'quantity': quantity, 'unitGold': unitGold,
  };
}

/// Explicit, nonserialized run permission. Creating this object is not a UI
/// authorization by itself. A restored intent never restores this permission.
class LotteryActionGrant {
  LotteryActionGrant({required this.accountId, required this.runId,
    required this.isCurrent, this.follow = false, this.unfollow = false,
    this.giftLimitGold = 0, this.totalGold = 0});
  final int accountId;
  final String runId;
  final bool Function() isCurrent;
  final bool follow, unfollow;
  final int giftLimitGold, totalGold;
  bool permits(LotteryActionPlan plan) {
    try {
      if (accountId <= 0 || accountId != plan.accountId || runId.isEmpty ||
          runId.length > 100 || !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(runId) ||
          giftLimitGold < 0 || giftLimitGold > 1000 || totalGold < 0 || totalGold > 100000 || !isCurrent()) return false;
      return switch (plan.action) {
        LotteryActionKind.follow => follow,
        LotteryActionKind.unfollow => unfollow,
        LotteryActionKind.gift => giftLimitGold > 0 && totalGold > 0 && plan.gold <= giftLimitGold,
      };
    } catch (_) { return false; }
  }
}

class LotteryActionEntry {
  const LotteryActionEntry({required this.plan, required this.runId,
    required this.createdAt, required this.state, this.cleanupAllowed = false});
  final LotteryActionPlan plan;
  final String runId;
  final DateTime createdAt;
  final LotteryActionState state;
  /// True only if cleanup was opted in BEFORE this follow intent was created.
  final bool cleanupAllowed;
  LotteryActionEntry withState(LotteryActionState value) => LotteryActionEntry(
    plan: plan, runId: runId, createdAt: createdAt, state: value, cleanupAllowed: cleanupAllowed);
  Map<String, Object> toMap() => {...plan.toMap(), 'runId': runId,
    'createdAt': createdAt.millisecondsSinceEpoch, 'state': state.name,
    'cleanupAllowed': cleanupAllowed};
}

class LotteryActionLedger {
  LotteryActionLedger({required this.write, Object? saved, DateTime Function()? now})
      : now = now ?? DateTime.now {
    if (saved == null) return;
    try { _restore(saved); }
    catch (_) { _storageFailed = true; }
  }
  static const capacity = 2000;
  final Future<void> Function(Map<String, Object> snapshot) write;
  final DateTime Function() now;
  final _entries = <String, LotteryActionEntry>{};
  bool _busy = false, _storageFailed = false;
  bool get busy => _busy;
  bool get storageFailed => _storageFailed;
  List<LotteryActionEntry> get entries => List.unmodifiable(_entries.values);
  int spentGold(int accountId, String runId) => _entries.values
      .where((entry) => entry.plan.accountId == accountId && entry.runId == runId)
      .fold(0, (total, entry) => total + entry.plan.gold);
  Map<String, Object> snapshot() => {'version': 1,
    'entries': [for (final entry in _entries.values) entry.toMap()]};

  void _restore(Object saved) {
    if (saved is! Map || saved.length != 2 || saved['version'] is! int ||
        saved['version'] != 1 || saved['entries'] is! List) throw const FormatException('动作账本损坏');
    final rows = saved['entries'] as List;
    if (rows.length > capacity) throw const FormatException('动作账本超限');
    final restored = <String, LotteryActionEntry>{};
    const fields = {'accountId', 'roomId', 'lotteryId', 'lotteryKind', 'targetUid',
      'action', 'endsAt', 'giftId', 'quantity', 'unitGold', 'runId', 'createdAt', 'state'};
    for (final row in rows) {
      if (row is! Map || (row.length != fields.length && row.length != fields.length + 1) ||
          !fields.every(row.containsKey) || row.keys.any((key) => !fields.contains(key) && key != 'cleanupAllowed') ||
          (row.containsKey('cleanupAllowed') && row['cleanupAllowed'] is! bool)) {
        throw const FormatException('动作记录损坏');
      }
      for (final field in ['accountId', 'roomId', 'lotteryId', 'targetUid', 'endsAt',
        'giftId', 'quantity', 'unitGold', 'createdAt']) {
        if (row[field] is! int) throw const FormatException('动作数值无效');
      }
      final action = LotteryActionKind.values.byName(row['action'] as String);
      final state = LotteryActionState.values.byName(row['state'] as String);
      final run = row['runId'];
      if (run is! String || run.isEmpty || run.length > 100 ||
          !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(run) || (row['createdAt'] as int) <= 0) {
        throw const FormatException('动作运行身份无效');
      }
      final plan = LotteryActionPlan(accountId: row['accountId'] as int,
        roomId: row['roomId'] as int, lotteryId: row['lotteryId'] as int,
        lotteryKind: row['lotteryKind'] as String, targetUid: row['targetUid'] as int,
        action: action, endsAt: DateTime.fromMillisecondsSinceEpoch(row['endsAt'] as int),
        giftId: row['giftId'] as int, quantity: row['quantity'] as int, unitGold: row['unitGold'] as int);
      plan.validate();
      if (restored.containsKey(plan.key)) throw const FormatException('动作记录重复');
      restored[plan.key] = LotteryActionEntry(plan: plan, runId: run,
        createdAt: DateTime.fromMillisecondsSinceEpoch(row['createdAt'] as int),
        state: state == LotteryActionState.intent ? LotteryActionState.unknown : state,
        cleanupAllowed: action == LotteryActionKind.follow && row['cleanupAllowed'] == true);
    }
    _entries.addAll(restored);
  }

  Future<void> _save() async {
    try { await write(snapshot()); }
    catch (_) { _storageFailed = true; rethrow; }
  }

  Future<LotteryActionEntry> execute({required LotteryActionPlan plan,
    required LotteryActionGrant grant, required bool Function() allowed,
    required Future<LotteryActionState> Function(bool Function() allowed) send}) async {
    if (_busy) throw StateError('另一个动作正在进行');
    if (_storageFailed) throw StateError('动作存储不可用，已停止新写入');
    plan.validate();
    bool current() {
      try {
        final at = now();
        return grant.permits(plan) && allowed() && (plan.action == LotteryActionKind.unfollow
          ? !at.isBefore(plan.endsAt.add(const Duration(seconds: 5)))
          : plan.endsAt.isAfter(at.add(const Duration(seconds: 3))));
      } catch (_) { return false; }
    }
    if (!current()) throw StateError('动作未授权、已取消或不在有效时间');
    final existing = _entries[plan.key];
    if (existing != null) return existing;
    if (plan.action != LotteryActionKind.gift && _entries.values.any((entry) =>
        entry.plan.accountId == plan.accountId && entry.plan.targetUid == plan.targetUid &&
        entry.plan.action != LotteryActionKind.gift &&
        (entry.state == LotteryActionState.intent || entry.state == LotteryActionState.unknown))) {
      throw StateError('此目标存在未确认关系动作，禁止再次修改关系');
    }
    if (_entries.length >= capacity) throw StateError('动作账本已满，不能删除未确认意图以继续');
    if (plan.action == LotteryActionKind.gift &&
        spentGold(plan.accountId, grant.runId) + plan.gold > grant.totalGold) {
      throw StateError('本次投喂累计额度不足');
    }
    _busy = true;
    try {
      var entry = LotteryActionEntry(plan: plan, runId: grant.runId,
        createdAt: now(), state: LotteryActionState.intent,
        cleanupAllowed: plan.action == LotteryActionKind.follow && grant.unfollow);
      _entries[plan.key] = entry;
      await _save(); // Retain the in-memory guard and budget on write failure.
      var state = LotteryActionState.unknown;
      if (current()) {
        try {
          final received = await send(current);
          if (received != LotteryActionState.intent) state = received;
        } catch (_) { /* Delivery may have happened: never automatically retry. */ }
      }
      entry = entry.withState(state);
      _entries[plan.key] = entry;
      await _save(); // Drain under original identity even after cancellation.
      return entry;
    } finally { _busy = false; }
  }
}
