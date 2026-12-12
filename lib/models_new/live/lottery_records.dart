import 'package:PiliPlus/models_new/live/lottery_session.dart';

/// Atomic local ledger snapshot. A smaller limit never trims restored history.
class LotteryRecordSnapshot {
  LotteryRecordSnapshot({this.capacity = 200, required Iterable<LotteryParticipation> records})
      : records = List.unmodifiable(records) {
    if (!LotterySession.validCapacity(capacity)) throw const FormatException('记录容量无效');
  }
  final int capacity;
  final List<LotteryParticipation> records;
  static Map<String, Object> encode(int capacity, List<Map<String, Object?>> records) {
    if (!LotterySession.validCapacity(capacity)) throw const FormatException('记录容量无效');
    return {'version': 1, 'capacity': capacity, 'records': records};
  }
  factory LotteryRecordSnapshot.restore(Object? saved) {
    var capacity = 200;
    Object? rows = saved;
    if (saved is Map) {
      if (saved['version'] != 1 || !LotterySession.validCapacity(saved['capacity']) ||
          saved['records'] is! List) throw const FormatException('记录快照无效，原存储保留');
      capacity = saved['capacity'] as int;
      rows = saved['records'];
    }
    if (rows != null && rows is! List) throw const FormatException('记录数据无效，原存储保留');
    final records = <LotteryParticipation>[];
    if (rows is List) for (final row in rows) {
      if (row is! Map) continue;
      try { records.add(LotteryParticipation.fromMap(row)); } catch (_) { /* Legacy per-row recovery. */ }
    }
    return LotteryRecordSnapshot(capacity: capacity, records: records);
  }
}

/// Read-only view; never edits the deduplication ledger or invents result proof.
class LotteryRecordQuery {
  const LotteryRecordQuery({required this.accountId, this.query = '', this.kind,
    this.state});
  /// null explicitly selects all accounts; non-positive selects none.
  final int? accountId;
  final String query;
  final String? kind;
  final LotteryParticipationState? state;

  List<LotteryParticipation> select(Iterable<LotteryParticipation> records) {
    if (accountId != null && accountId! <= 0) return const [];
    final search = query.trim().toLowerCase();
    return List.unmodifiable(records.where((record) =>
      (accountId == null || record.accountId == accountId) &&
      (kind == null || record.kind == kind) &&
      (state == null || record.state == state) &&
      (search.isEmpty || format(record).toLowerCase().contains(search))));
  }

  /// Text export intentionally excludes protocol payloads, tokens and signatures.
  /// Each value is flattened so remote text cannot forge an extra record line.
  static String format(LotteryParticipation record) {
    String line(Object? value) => '$value'.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ');
    return '[${record.createdAt.toUtc().toIso8601String()}] '
        '账号 ${record.accountId} · 房间 ${record.roomId}'
        '${record.requestedRoomId == null ? '' : '（输入 ${record.requestedRoomId}）'}'
        ' · ${line(record.kind)} · 活动 ${record.lotteryId} · ${record.stateText}'
        ' · 参与确认：${record.confirmedJoined ? '已确认' : '待确认'}'
        ' · 奖池：${line(record.prize)}'
        '${record.state == LotteryParticipationState.won ? ' · 个人所得：${line(record.personalPrize ?? '待确认，请查看官方记录')}' : ''}'
        ' · 截止：${record.endsAt?.toUtc().toIso8601String() ?? '未知'}'
        '${record.resultProof == null ? '' : ' · 结果证据：${line(record.resultProof!.description)}'}'
        ' · ${line(record.message)}';
  }

  /// Export all records in the chosen account scope, independent of UI filters
  /// and pagination, matching the original script's full-copy behavior.
  String exportAll(Iterable<LotteryParticipation> records) =>
      LotteryRecordQuery(accountId: accountId).select(records).map(format).join('\n');
}
