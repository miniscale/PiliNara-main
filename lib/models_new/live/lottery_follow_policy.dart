import 'lottery_action_ledger.dart';

/// Only the requested account/target can establish a relation observation.
/// Attribute and mtime alone cannot prove that another client never changed a
/// relationship. Automatic cleanup additionally requires an explicit continuity
/// guard supplied by the runtime; unsupported continuity remains manual only.
class LotteryRelationObservation {
  const LotteryRelationObservation._(this.accountId, this.targetUid,
    this.attribute, this.observedAt, this.changedAt);
  final int accountId, targetUid, attribute;
  final DateTime observedAt;
  final int? changedAt;
  bool get following => attribute == 1 || attribute == 2 || attribute == 6;
  bool get canFollow => attribute == 0;
  static LotteryRelationObservation? parse(Map data, {required int accountId,
    required int targetUid, required DateTime at}) {
    int? number(Object? value) => value is int ? value :
      value is String && RegExp(r'^\d+$').hasMatch(value) ? int.tryParse(value) : null;
    if (accountId <= 0 || targetUid <= 0 || accountId > 9007199254740991 || targetUid > 9007199254740991) return null;
    final attr = number(data['attribute']);
    if (![0, 1, 2, 6, 128].contains(attr)) return null;
    for (final key in ['mid', 'fid']) {
      if (data.containsKey(key) && number(data[key]) != targetUid) return null;
    }
    final changed = number(data['mtime']);
    if (data.containsKey('mtime') && (changed == null || changed < 0 || changed > 9007199254740991)) return null;
    return LotteryRelationObservation._(accountId, targetUid, attr!, at, changed);
  }
  bool fresh(DateTime at) => !at.isBefore(observedAt) && at.difference(observedAt) < const Duration(seconds: 30);
}

class LotteryFollowReference {
  LotteryFollowReference({required this.accountId, required this.roomId,
    required this.lotteryId, required this.kind, required this.targetUid, required this.endsAt}) {
    if ([accountId, roomId, lotteryId, targetUid].any((id) => id <= 0 || id > 9007199254740991) ||
        !{'天选', '人气红包'}.contains(kind) || (endsAt != null && endsAt!.millisecondsSinceEpoch <= 0)) {
      throw ArgumentError('关注引用身份或时间无效');
    }
  }
  final int accountId, roomId, lotteryId, targetUid;
  final String kind;
  final DateTime? endsAt;
  String get key => '$accountId:$roomId:$kind:$lotteryId';
  Map<String, Object?> toMap() => {'accountId': accountId, 'roomId': roomId,
    'lotteryId': lotteryId, 'kind': kind, 'targetUid': targetUid,
    'endsAt': endsAt?.millisecondsSinceEpoch};
}

/// A separately persisted, bounded reference set. Tracking never grants cleanup
/// permission and is required before using a followed target for another draw.
/// Unknown deadlines and later extensions are conservative: ordinary refreshes
/// cannot shorten or silently remove them. Storage failure disables cleanup.
class LotteryFollowReferences {
  LotteryFollowReferences({required this.write, Object? saved}) {
    if (saved == null) return;
    try {
      if (saved is! Map || saved.length != 2 || saved['version'] is! int ||
          saved['version'] != 1 || saved['references'] is! List) throw const FormatException('关注引用快照无效');
      final rows = saved['references'] as List;
      if (rows.length > capacity) throw const FormatException('关注引用超限');
      final result = <String, LotteryFollowReference>{};
      const fields = {'accountId', 'roomId', 'lotteryId', 'kind', 'targetUid', 'endsAt'};
      for (final row in rows) {
        if (row is! Map || row.length != fields.length || !fields.every(row.containsKey)) throw const FormatException('关注引用损坏');
        final end = row['endsAt'];
        if (end != null && end is! int) throw const FormatException('关注截止时间损坏');
        final ref = LotteryFollowReference(accountId: row['accountId'] as int,
          roomId: row['roomId'] as int, lotteryId: row['lotteryId'] as int,
          kind: row['kind'] as String, targetUid: row['targetUid'] as int,
          endsAt: end == null ? null : DateTime.fromMillisecondsSinceEpoch(end as int));
        if (result.containsKey(ref.key)) throw const FormatException('关注引用重复');
        result[ref.key] = ref;
      }
      _references.addAll(result);
    } catch (_) { _storageFailed = true; }
  }
  static const capacity = 2000;
  final Future<void> Function(Map<String, Object> snapshot) write;
  final _references = <String, LotteryFollowReference>{};
  bool _storageFailed = false, _busy = false;
  bool get storageFailed => _storageFailed;
  bool get busy => _busy;
  List<LotteryFollowReference> get entries => List.unmodifiable(_references.values);
  Map<String, Object> snapshot() => {'version': 1,
    'references': [for (final ref in _references.values) ref.toMap()]};
  Future<void> track(LotteryFollowReference reference) async {
    if (_storageFailed || _busy) throw StateError('关注引用存储不可用或正在保存');
    final previous = _references[reference.key];
    if (previous != null && previous.targetUid != reference.targetUid) {
      _storageFailed = true;
      throw StateError('同一活动的关注目标冲突，已停止自动清理');
    }
    if (previous == null && _references.length >= capacity) throw StateError('关注引用已满');
    final next = previous == null ? reference : LotteryFollowReference(
      accountId: previous.accountId, roomId: previous.roomId, lotteryId: previous.lotteryId,
      kind: previous.kind, targetUid: previous.targetUid,
      endsAt: previous.endsAt == null || reference.endsAt == null ? null :
        previous.endsAt!.isAfter(reference.endsAt!) ? previous.endsAt : reference.endsAt);
    if (previous != null && previous.endsAt == next.endsAt) return;
    _references[next.key] = next;
    _busy = true;
    try { await write(snapshot()); }
    catch (_) { _storageFailed = true; rethrow; }
    finally { _busy = false; }
  }
}

/// Immutable evidence; does not grant permission or send a relationship request.
class LotteryFollowOwnership {
  LotteryFollowOwnership._(this.follow, this.after);
  final LotteryActionEntry follow;
  final LotteryRelationObservation after;
  static LotteryFollowOwnership? establish({required LotteryActionEntry entry,
    required LotteryRelationObservation before, required LotteryRelationObservation after}) {
    final plan = entry.plan;
    if (plan.action != LotteryActionKind.follow || entry.state != LotteryActionState.confirmed ||
        !entry.cleanupAllowed || !before.canFollow || !after.following ||
        before.accountId != plan.accountId || after.accountId != plan.accountId ||
        before.targetUid != plan.targetUid || after.targetUid != plan.targetUid ||
        before.observedAt.isAfter(entry.createdAt) || after.observedAt.isBefore(entry.createdAt) ||
        !before.fresh(entry.createdAt) || after.observedAt.difference(entry.createdAt) >= const Duration(seconds: 30)) return null;
    return LotteryFollowOwnership._(entry, after);
  }

  /// No caller may use a relation timestamp as an external-change guarantee.
  /// If the adapter cannot establish continuity, this returns false by default.
  bool canUnfollow({required LotteryActionGrant grant,
    required LotteryRelationObservation current, required LotteryFollowReferences references,
    required LotteryActionLedger actions, required DateTime now,
    bool continuityVerified = false}) {
    final plan = follow.plan;
    if (!continuityVerified || references.storageFailed || references.busy || actions.storageFailed || actions.busy ||
        !actions.entries.any((entry) => entry.plan.key == plan.key && entry.runId == follow.runId &&
          entry.plan.targetUid == plan.targetUid && entry.createdAt.isAtSameMomentAs(follow.createdAt) &&
          entry.plan.endsAt.isAtSameMomentAs(plan.endsAt) && entry.plan.giftId == plan.giftId &&
          entry.plan.quantity == plan.quantity && entry.plan.unitGold == plan.unitGold &&
          entry.state == LotteryActionState.confirmed && entry.cleanupAllowed) ||
        grant.accountId != plan.accountId || grant.runId != follow.runId ||
        !grant.unfollow || !current.fresh(now) || !current.following ||
        current.accountId != plan.accountId || current.targetUid != plan.targetUid ||
        current.observedAt.isBefore(after.observedAt) || current.attribute != after.attribute ||
        after.changedAt == null || after.changedAt! <= 0 ||
        current.changedAt != after.changedAt || now.isBefore(follow.createdAt) ||
        now.isBefore(plan.endsAt.add(const Duration(seconds: 5)))) return false;
    final relevant = references.entries.where((ref) => ref.accountId == plan.accountId && ref.targetUid == plan.targetUid).toList();
    final ownKey = '${plan.accountId}:${plan.roomId}:${plan.lotteryKind}:${plan.lotteryId}';
    if (!relevant.any((ref) => ref.key == ownKey)) return false;
    if (relevant.any((ref) => ref.endsAt == null || now.isBefore(ref.endsAt!.add(const Duration(seconds: 5))))) return false;
    // Any later relationship change, or ANY unfollow intent, relinquishes this
    // ownership. Unknown writes cannot be made safe by merely reading followed.
    if (actions.entries.any((entry) => entry.plan.accountId == plan.accountId && entry.plan.targetUid == plan.targetUid &&
        entry.plan.action != LotteryActionKind.gift && (entry.plan.action == LotteryActionKind.unfollow ||
        (entry.plan.key != plan.key && !entry.createdAt.isBefore(follow.createdAt))))) return false;
    final cleanup = LotteryActionPlan(accountId: plan.accountId, roomId: plan.roomId,
      lotteryId: plan.lotteryId, lotteryKind: plan.lotteryKind, targetUid: plan.targetUid,
      action: LotteryActionKind.unfollow, endsAt: plan.endsAt);
    return grant.permits(cleanup);
  }
}
