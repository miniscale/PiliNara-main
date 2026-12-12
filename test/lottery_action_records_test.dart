import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_action_records.dart';
import 'package:flutter_test/flutter_test.dart';

LotteryActionEntry entry({int account = 123, int id = 1, int time = 1,
  String lotteryKind = '天选', int targetUid = 42,
  LotteryActionKind action = LotteryActionKind.gift, LotteryActionState state = LotteryActionState.unknown}) =>
  LotteryActionEntry(plan: LotteryActionPlan(accountId: account, roomId: 200,
    lotteryId: id, lotteryKind: lotteryKind, targetUid: targetUid, action: action,
    endsAt: DateTime.utc(2026, 12, 12), giftId: action == LotteryActionKind.gift ? 7 : 0,
    quantity: action == LotteryActionKind.gift ? 2 : 0, unitGold: action == LotteryActionKind.gift ? 50 : 0),
    runId: 'run_$id', createdAt: DateTime.utc(2026, 12, 11, 0, 0, time), state: state);

void main() {
  test('account isolation defaults to no records for invalid identities; all accounts is explicit', () {
    final rows = [entry(), entry(account: 456)];
    expect(const LotteryActionRecordQuery(accountId: 123).select(rows), [rows.first]);
    for (final account in [0, -1]) {
      expect(LotteryActionRecordQuery(accountId: account).select(rows), isEmpty);
    }
    expect(const LotteryActionRecordQuery(accountId: null).select(rows).length, 2);
  });
  test('red pocket anchor and sender histories expose target UID without guessing a role', () {
    // The historical plan has no role field: these UIDs may be an anchor or sender.
    final anchor = entry(id: 10, lotteryKind: '人气红包', targetUid: 42,
      action: LotteryActionKind.follow);
    final sender = entry(id: 11, lotteryKind: '人气红包', targetUid: 84,
      action: LotteryActionKind.follow);
    for (final row in [anchor, sender, entry()]) {
      final text = LotteryActionRecordQuery.format(row);
      expect(text, contains('目标用户 ${row.plan.targetUid}'));
      expect(text, isNot(contains('主播 ')));
      expect(text, isNot(contains('发送者 ')));
    }
  });
  test('target search and export preserve restored history and occupied budget', () {
    final records = [
      entry(id: 10, lotteryKind: '人气红包', targetUid: 42, action: LotteryActionKind.follow),
      entry(id: 11, lotteryKind: '人气红包', targetUid: 84, action: LotteryActionKind.follow),
      entry(id: 12, lotteryKind: '人气红包', targetUid: 84, action: LotteryActionKind.unfollow),
      entry(id: 13, account: 456, lotteryKind: '人气红包', targetUid: 84, action: LotteryActionKind.follow),
      entry(),
    ];
    final ledger = LotteryActionLedger(write: (_) async => fail('record projection must not write'),
      saved: {'version': 1, 'entries': records.map((e) => e.toMap()).toList()});
    expect(ledger.storageFailed, isFalse);
    final before = ledger.snapshot();
    final rows = ledger.entries;
    expect(const LotteryActionRecordQuery(accountId: 123, query: '目标用户 42').select(rows),
      [rows[0], rows[4]]);
    expect(const LotteryActionRecordQuery(accountId: 123, query: '  目标用户 84  ',
      action: LotteryActionKind.follow, state: LotteryActionState.unknown).select(rows), [rows[1]]);
    for (final role in ['主播 84', '发送者 84']) {
      expect(LotteryActionRecordQuery(accountId: 123, query: role).select(rows), isEmpty);
    }
    final text = LotteryActionRecordQuery.exportText(rows, accountId: 123);
    expect(text, contains('共 4 条'));
    expect(text, contains('目标用户 42'));
    expect(text, contains('目标用户 84'));
    expect(text, isNot(contains('主播 ')));
    expect(text, isNot(contains('发送者 ')));
    expect(text, isNot(contains('账号 456')));
    for (final row in rows.where((row) => row.plan.accountId == 123)) {
      expect(text, contains(LotteryActionRecordQuery.format(row)));
    }
    expect(text, contains('占用合计 100'));
    expect(ledger.spentGold(123, 'run_1'), 100);
    expect(ledger.snapshot(), before);
  });
  test('combined filters and search include run gift target and Chinese state', () {
    final rows = [entry(), entry(id: 2, action: LotteryActionKind.follow),
      entry(id: 3, state: LotteryActionState.confirmed)];
    for (final query in ['run_1', '礼物 7', '目标用户 42', '待确认']) {
      expect(LotteryActionRecordQuery(accountId: 123, query: query,
        action: LotteryActionKind.gift, state: LotteryActionState.unknown).select(rows), [rows.first]);
    }
    expect(const LotteryActionRecordQuery(accountId: 123, query: '不匹配').select(rows), isEmpty);
  });
  test('newest first deterministic tie order without mutating ledger or dropping entries after 20', () {
    final rows = [for (var i = 1; i <= 45; i++) entry(id: i, time: i)];
    final selected = const LotteryActionRecordQuery(accountId: 123).select(rows);
    expect(selected.first.plan.lotteryId, 45); expect(selected.length, 45);
    expect(selected.skip(40).length, 5); expect(rows.first.plan.lotteryId, 1);
    expect(() => selected.clear(), throwsUnsupportedError);
    final ties = [entry(id: 3), entry(id: 2)];
    expect(const LotteryActionRecordQuery(accountId: 123).select(ties).first.plan.lotteryId, 2);
  });
  test('format exposes only intent evidence and never labels occupied money as actual charge', () {
    for (final state in LotteryActionState.values) {
      final text = LotteryActionRecordQuery.format(entry(state: state));
      expect(text, contains('占用金额 100')); expect(text, contains('单价 50'));
      expect(text, isNot(contains('扣费成功'))); expect(text, contains('账号 123'));
      expect(text, contains('截止')); expect(text, contains(LotteryActionRecordQuery.stateLabel(state)));
    }
    expect(LotteryActionRecordQuery.format(entry(action: LotteryActionKind.follow)), isNot(contains('占用金额')));
  });
  test('export includes full account history beyond a visible page in newest-first order', () {
    final rows = [for (var i = 1; i <= 45; i++) entry(id: i, time: i), entry(account: 456, id: 99)];
    final text = LotteryActionRecordQuery.exportText(rows, accountId: 123);
    expect(text, contains('账号范围：账号 123')); expect(text, contains('共 45 条'));
    expect(text, contains('占用合计 4500'));
    for (var i = 1; i <= 45; i++) { expect(text, contains('天选 $i ·')); }
    expect(text.indexOf('天选 45 ·'), lessThan(text.indexOf('天选 1 ·')));
    expect(text, isNot(contains('账号 456')));
    expect(text, contains('不受搜索、动作/状态筛选或页码限制'));
  });
  test('all-account export is explicit and preserves every action and state', () {
    final rows = [
      for (final state in LotteryActionState.values)
        entry(account: 123 + state.index, id: 1 + state.index, state: state),
      entry(id: 20, action: LotteryActionKind.follow), entry(id: 21, action: LotteryActionKind.unfollow),
    ];
    final text = LotteryActionRecordQuery.exportText(rows, accountId: null);
    expect(text, contains('账号范围：全部账号')); expect(text, contains('共 6 条'));
    expect(text, contains('占用合计 400'));
    for (final row in rows) { expect(text, contains(LotteryActionRecordQuery.format(row))); }
    expect(text, contains('不是实际扣费证明或可用余额'));
    expect(text, contains('不恢复授权、不重发动作，也不释放未确认预算'));
    expect(text, isNot(contains('扣费成功')));
  });
  test('invalid or empty export scope never falls back to all accounts', () {
    for (final account in [0, -1]) {
      final text = LotteryActionRecordQuery.exportText([entry()], accountId: account);
      expect(text, contains('共 0 条')); expect(text, contains('暂无动作记录'));
      expect(text, isNot(contains('账号 123')));
    }
    expect(LotteryActionRecordQuery.exportText([], accountId: null), contains('共 0 条'));
  });
  test('export text is a stable snapshot after source mutation and has deterministic ties', () {
    final rows = [entry(id: 3), entry(id: 2)];
    final text = LotteryActionRecordQuery.exportText(rows, accountId: 123);
    rows.clear();
    expect(text, contains('共 2 条'));
    expect(text.indexOf('天选 2 ·'), lessThan(text.indexOf('天选 3 ·')));
    expect(text.split('\n').length, 7);
  });
  test('read-only filtering cannot release unknown budget or serialize display state', () {
    final records = [entry(), entry(account: 456, id: 2)];
    final ledger = LotteryActionLedger(write: (_) async => fail('read-only query must not write'),
      saved: {'version': 1, 'entries': records.map((e) => e.toMap()).toList()});
    final before = ledger.snapshot();
    const LotteryActionRecordQuery(accountId: 123, query: 'no match').select(ledger.entries);
    LotteryActionRecordQuery.exportText(ledger.entries, accountId: 123);
    LotteryActionRecordQuery.exportText(ledger.entries, accountId: null);
    expect(ledger.spentGold(123, 'run_1'), 100);
    expect(ledger.snapshot(), before);
  });
}
