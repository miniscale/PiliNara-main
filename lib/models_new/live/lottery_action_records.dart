import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';

/// Read-only projection. Filtering cannot change intents or occupied budgets.
class LotteryActionRecordQuery {
  const LotteryActionRecordQuery({required this.accountId, this.query = '', this.action, this.state});
  final int? accountId; // null explicitly means all accounts; invalid means none.
  final String query;
  final LotteryActionKind? action;
  final LotteryActionState? state;
  List<LotteryActionEntry> select(Iterable<LotteryActionEntry> entries) {
    if (accountId != null && accountId! <= 0) return const [];
    final text = query.trim().toLowerCase();
    return List.unmodifiable(entries.where((entry) =>
      (accountId == null || accountId == entry.plan.accountId) &&
      (action == null || action == entry.plan.action) && (state == null || state == entry.state) &&
      (text.isEmpty || format(entry).toLowerCase().contains(text))).toList()
        ..sort((a, b) {
          final byTime = b.createdAt.compareTo(a.createdAt);
          return byTime == 0 ? a.plan.key.compareTo(b.plan.key) : byTime;
        }));
  }
  /// Export always selects the full account scope, independent of UI filters
  /// and pagination. It has no access to authorization or persistence.
  static String exportText(Iterable<LotteryActionEntry> entries, {required int? accountId}) {
    final rows = LotteryActionRecordQuery(accountId: accountId).select(entries);
    final occupied = rows.fold<int>(0, (sum, entry) => sum + entry.plan.gold);
    return [
      '直播抽奖助手 · 关系与投喂动作记录',
      '账号范围：${accountId == null ? '全部账号' : '账号 $accountId'}',
      '共 ${rows.length} 条；按创建时间倒序，包含所选账号全部保留历史，不受搜索、动作/状态筛选或页码限制。',
      '投喂意图占用合计 $occupied（百分之一电池）；不是实际扣费证明或可用余额。',
      '导出仅供核对，不恢复授权、不重发动作，也不释放未确认预算。',
      if (rows.isEmpty) '暂无动作记录',
      for (final entry in rows) format(entry),
    ].join('\n');
  }

  static String actionLabel(LotteryActionKind action) => switch (action) {
    LotteryActionKind.follow => '关注', LotteryActionKind.unfollow => '取关', LotteryActionKind.gift => '投喂',
  };
  static String stateLabel(LotteryActionState state) => switch (state) {
    LotteryActionState.intent => '提交意图', LotteryActionState.confirmed => '已确认',
    LotteryActionState.rejected => '明确拒绝', LotteryActionState.unknown => '待确认',
  };
  static String format(LotteryActionEntry entry) {
    final p = entry.plan;
    return '账号 ${p.accountId} · 房间 ${p.roomId} · ${p.lotteryKind} ${p.lotteryId} · 目标用户 ${p.targetUid}'
      ' · ${actionLabel(p.action)} · ${stateLabel(entry.state)}'
      '${p.action == LotteryActionKind.gift ? ' · 礼物 ${p.giftId} × ${p.quantity} · 单价 ${p.unitGold} · 占用金额 ${p.gold}（百分之一电池）' : ''}'
      ' · 本次编号 ${entry.runId} · 创建 ${entry.createdAt.toUtc().toIso8601String()}'
      ' · 截止 ${p.endsAt.toUtc().toIso8601String()}';
  }
}
