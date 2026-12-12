import 'lottery.dart';
import 'lottery_action_ledger.dart';
import 'lottery_follow_join_gateway.dart';
import 'lottery_proof.dart';

/// Persisted before a participation POST. Uncertain writes must never be replayed.
enum LotteryParticipationState { submitting, unknown, joined, won, notWon }

class LotteryParticipation {
  const LotteryParticipation({
    required this.accountId,
    required this.roomId,
    required this.lotteryId,
    required this.kind,
    required this.prize,
    required this.createdAt,
    required this.state,
    required this.message,
    this.endsAt,
    this.requestedRoomId,
    this.personalPrize,
    this.resultProof,
    this.confirmedJoined = false,
  });

  final int accountId;
  final int roomId;
  /// Input room alias used for this participation; roomId is canonical.
  final int? requestedRoomId;
  final int lotteryId;
  final String kind;
  final String prize;
  /// Explicit personal award from this account's winner row, never the pool.
  final String? personalPrize;
  final LotteryResultProof? resultProof;
  final DateTime createdAt;
  final DateTime? endsAt;
  final LotteryParticipationState state;
  final String message;
  final bool confirmedJoined;

  String get key => '$accountId:$roomId:$kind:$lotteryId';

  bool matchesActivity({required int accountId, required int roomId,
    required LiveLottery lottery, int? canonicalRoomId}) => this.accountId == accountId &&
      (canonicalRoomId != null ? this.roomId == canonicalRoomId :
        (this.roomId == roomId || requestedRoomId == roomId)) &&
      kind == lottery.kind && lotteryId == lottery.id;
  bool get finalResult => state == LotteryParticipationState.won ||
      state == LotteryParticipationState.notWon;
  bool get canQueryPersonalPrize => state == LotteryParticipationState.won &&
      (kind == '人气红包' || kind == '天选') && (personalPrize == null ||
        (kind == '人气红包' && personalPrize!.endsWith('（数量待确认）')));

  String get stateText => switch (state) {
    LotteryParticipationState.submitting => '已记录提交意图',
    LotteryParticipationState.unknown => '参与状态待确认',
    LotteryParticipationState.joined => '已参与，待开奖',
    LotteryParticipationState.won => '已中奖',
    LotteryParticipationState.notWon => '未中奖',
  };

  LotteryParticipation update({
    required LotteryParticipationState state,
    required String message,
    bool? confirmedJoined,
    String? personalPrize,
    LotteryResultProof? resultProof,
  }) => LotteryParticipation(
    accountId: accountId, roomId: roomId, lotteryId: lotteryId,
    kind: kind, prize: prize, createdAt: createdAt, endsAt: endsAt,
    requestedRoomId: requestedRoomId,
    resultProof: resultProof?.matches(accountId: accountId, roomId: roomId,
      lotteryId: lotteryId, kind: kind) == true ? resultProof : this.resultProof,
    state: state, message: message,
    personalPrize: state == LotteryParticipationState.won
        ? (personalPrize ?? this.personalPrize) : null,
    confirmedJoined: confirmedJoined ?? this.confirmedJoined,
  );

  Map<String, Object?> toMap() => {
    'accountId': accountId, 'roomId': roomId, 'lotteryId': lotteryId,
    if (requestedRoomId != null) 'requestedRoomId': requestedRoomId,
    if (state == LotteryParticipationState.won && personalPrize != null)
      'personalPrize': personalPrize,
    if (resultProof != null) 'resultProof': resultProof!.toMap(),
    'kind': kind, 'prize': prize, 'createdAt': createdAt.toIso8601String(),
    'endsAt': endsAt?.toIso8601String(), 'state': state.name,
    'message': message, 'confirmedJoined': confirmedJoined,
  };

  factory LotteryParticipation.fromMap(Map data) {
    final accountId = positiveInteger(data['accountId']);
    final roomId = positiveInteger(data['roomId']);
    final lotteryId = positiveInteger(data['lotteryId']);
    final requestedRoomId = positiveInteger(data['requestedRoomId']);
    if (data['requestedRoomId'] != null && requestedRoomId == null) {
      throw const FormatException('参与记录房间别名损坏');
    }
    final created = DateTime.tryParse('${data['createdAt']}');
    final kind = data['kind'];
    final states = LotteryParticipationState.values.where(
      (value) => value.name == data['state'],
    );
    if (accountId == null || roomId == null || lotteryId == null ||
        created == null || (kind != '天选' && kind != '人气红包') || states.isEmpty) {
      throw const FormatException('参与记录损坏，不能安全恢复');
    }
    final savedState = states.first;
    final interrupted = savedState == LotteryParticipationState.submitting;
    return LotteryParticipation(
      accountId: accountId, roomId: roomId, lotteryId: lotteryId,
      requestedRoomId: requestedRoomId,
      kind: kind as String,
      prize: data['prize'] is String ? data['prize'] as String : '',
      personalPrize: savedState == LotteryParticipationState.won &&
          data['personalPrize'] is String &&
          (data['personalPrize'] as String).trim().isNotEmpty &&
          (data['personalPrize'] as String).length <= 500
          ? data['personalPrize'] as String : null,
      resultProof: LotteryResultProof.restore(data['resultProof'], accountId: accountId,
        roomId: roomId, lotteryId: lotteryId, kind: kind),
      createdAt: created,
      endsAt: DateTime.tryParse('${data['endsAt']}'),
      state: interrupted ? LotteryParticipationState.unknown : savedState,
      message: interrupted ? '上次提交被中断；先查询确认，不会自动重发' :
          data['message'] is String ? data['message'] as String : '状态待确认',
      confirmedJoined: data['confirmedJoined'] == true,
    );
  }
}

int? positiveInteger(Object? value) {
  if (value is int) return value > 0 && value <= 9007199254740991 ? value : null;
  if (value is String && RegExp(r'^\d+$').hasMatch(value)) {
    return positiveInteger(int.tryParse(value));
  }
  return null;
}

class LotteryJoinDetail {
  const LotteryJoinDetail({
    required this.roomId, required this.lottery,
    required this.joined, this.anchorUid,
  });
  final int roomId;
  final LiveLottery lottery;
  /// Null means the detail response did not explicitly establish join status.
  final bool? joined;
  final int? anchorUid;

  /// Live read lease for service-issued details. Plain const fixtures and other
  /// gateways retain their existing qualification contract.
  bool get evidenceCurrent => true;
}

class LotteryOutcome {
  const LotteryOutcome(
    this.state,
    this.message, {
    this.confirmedJoined = false,
    this.personalPrize,
    this.resultProof,
  });
  final String? personalPrize;
  final LotteryResultProof? resultProof;
  final LotteryParticipationState state;
  final String message;
  final bool confirmedJoined;
}

abstract interface class LotteryGateway {
  int get accountId;
  bool get isCurrent;
  Future<LotteryJoinDetail> check(int roomId, LiveLottery expected);
  Future<int> submit(
    LotteryJoinDetail detail, {
    required bool Function() allowed,
  });
  Future<LotteryOutcome> outcome(LotteryParticipation record);
}

/// Evidence from ONE combined participation request. Join success alone does
/// not prove the charge; the transport must supply separate charge evidence.
class LotteryPaidReceipt {
  const LotteryPaidReceipt({this.joinCode, this.chargeConfirmed = false});
  final int? joinCode;
  final bool chargeConfirmed;
}

/// No timers or network here: UI opt-in and lifecycle cancellation are explicit.
class LotterySession {
  LotterySession({
    required this.persist,
    Iterable<LotteryParticipation> records = const [],
    DateTime Function()? now,
    int capacity = 200,
    this.persistSnapshot,
  }) : _records = List.of(records), now = now ?? DateTime.now, _capacity = capacity {
    if (!validCapacity(capacity)) throw ArgumentError.value(capacity, 'capacity');
  }

  final Future<void> Function(int capacity, List<Map<String, Object?>> records)? persistSnapshot;
  int _capacity;
  int get capacity => _capacity;
  static bool validCapacity(Object? value) => value is int && value >= 20 && value <= 2000;
  static int parseCapacity(String input) {
    final text = input.trim();
    final value = RegExp(r'^[0-9]+$').hasMatch(text) ? int.tryParse(text) : null;
    if (!validCapacity(value)) throw const FormatException('记录容量须为 20–2000 的整数');
    return value!;
  }

  /// Admission limit only: lowering it never erases durable deduplication intent.
  Future<void> setCapacity(int value) async {
    if (!validCapacity(value)) throw ArgumentError.value(value, 'capacity');
    if (_busy) throw StateError('操作进行中，暂不能更改容量');
    final write = persistSnapshot;
    if (write == null) throw StateError('当前存储不支持保存容量');
    _busy = true;
    try {
      await write(value, _records.map((item) => item.toMap()).toList());
      _capacity = value;
    } finally {
      _busy = false;
    }
  }

  final Future<void> Function(List<Map<String, Object?>> records) persist;
  final DateTime Function() now;
  final List<LotteryParticipation> _records;
  bool _busy = false;
  bool get busy => _busy;
  List<LotteryParticipation> get records => List.unmodifiable(_records);

  Map<(int, int), List<LotteryParticipation>>? _roomRecords;

  /// Lazy index of the current ledger. Expiry stays a query-time check; cached
  /// records cannot keep a finished activity running as wall time advances.
  bool hasRunningInRoom({required int accountId, required int roomId, required DateTime at,
      int? canonicalRoomId}) {
    if (accountId <= 0 || roomId <= 0) return false;
    var index = _roomRecords;
    if (index == null) {
      index = <(int, int), List<LotteryParticipation>>{};
      for (final record in _records) {
        if (record.finalResult) continue;
        (index[(record.accountId, record.roomId)] ??= []).add(record);
        final alias = record.requestedRoomId;
        if (alias != null && alias > 0 && alias != record.roomId) {
          (index[(record.accountId, alias)] ??= []).add(record);
        }
      }
      _roomRecords = index;
    }
    return index[(accountId, canonicalRoomId ?? roomId)]?.any((item) =>
        (canonicalRoomId == null || item.roomId == canonicalRoomId) &&
        (item.endsAt == null || item.endsAt!.isAfter(at))) ?? false;
  }


  void _guard(LotteryGateway gateway, bool Function() allowed) {
    if (!allowed()) throw StateError('操作已取消或应用不在前台');
    if (!gateway.isCurrent || gateway.accountId <= 0) {
      throw StateError('参与账号已变化，请重新操作');
    }
  }

  Future<void> _save() {
    _roomRecords = null;
    final rows = _records.map((item) => item.toMap()).toList();
    return persistSnapshot?.call(_capacity, rows) ?? persist(rows);
  }

  Future<void> _replace(LotteryParticipation record) async {
    final index = _records.indexWhere((item) => item.key == record.key);
    if (index < 0) {
      _records.insert(0, record);
    } else {
      _records[index] = record;
    }
    await _save();
  }

  /// The independent action ledger shares participation/result/capacity busy
  /// state; holding a page lease alone is insufficient to serialize writes.
  Future<LotteryActionEntry> executeAction({required LotteryActionLedger ledger,
    required LotteryActionPlan plan, required LotteryActionGrant grant,
    required bool Function() allowed,
    Future<void> Function()? prepare,
    required Future<LotteryActionState> Function(bool Function() allowed) send}) async {
    if (_busy) throw StateError('另一个抽奖操作正在进行');
    _busy = true;
    try {
      if (prepare != null) await prepare();
      return await ledger.execute(plan: plan, grant: grant, allowed: allowed, send: send);
    } finally { _busy = false; }
  }

  /// Model-only combined paid submission. The adapter must verify room,
  /// eligibility, quote, currency and wallet in prepare, then expose freshness
  /// through ready (also checked by the transport after asynchronous signing).
  /// Two independent stores are deliberately NOT treated as a transaction:
  /// action intent is saved first; any partial write remains a replay barrier.
  Future<LotteryActionEntry> executePaidJoin({
    required LotteryActionLedger ledger,
    required LotteryActionPlan plan,
    required LotteryActionGrant grant,
    required bool Function() allowed,
    required bool Function() ready,
    required Future<LotteryJoinDetail> Function() prepare,
    required Future<LotteryPaidReceipt> Function(bool Function() allowed) send,
  }) async {
    if (_busy) throw StateError('另一个抽奖操作正在进行');
    plan.validate();
    if (plan.action != LotteryActionKind.gift) throw ArgumentError('必须为付费参与计划');
    final key = '${plan.accountId}:${plan.roomId}:${plan.lotteryKind}:${plan.lotteryId}';
    bool current() {
      try {
        return allowed() && ready() && grant.permits(plan) &&
            plan.endsAt.isAfter(now().add(const Duration(seconds: 3)));
      } catch (_) { return false; }
    }
    _busy = true;
    try {
      if (!current()) throw StateError('付费参与未授权或证据已过期');
      if (_records.any((record) => record.key == key)) {
        throw StateError('已有参与意图，禁止付费重发');
      }
      if (_records.length >= _capacity) throw StateError('参与记录已满');
      final detail = await prepare();
      if (!current() || detail.roomId != plan.roomId ||
          detail.anchorUid != plan.targetUid || detail.joined != false ||
          detail.lottery.id != plan.lotteryId || detail.lottery.kind != plan.lotteryKind ||
          detail.lottery.endsAt?.isAtSameMomentAs(plan.endsAt) != true) {
        throw StateError('付费活动身份或资格已变化');
      }
      Object? participationSaveError;
      final result = await ledger.execute(plan: plan, grant: grant, allowed: current,
        send: (actionAllowed) async {
          var record = LotteryParticipation(accountId: plan.accountId,
            roomId: plan.roomId, lotteryId: plan.lotteryId, kind: plan.lotteryKind,
            prize: detail.lottery.prize, createdAt: now(), endsAt: plan.endsAt,
            state: LotteryParticipationState.submitting,
            message: '付费联合提交意图；中断后只查询，不自动重发');
          try { await _replace(record); }
          catch (error) { participationSaveError = error; rethrow; }
          bool canSend() => current() && actionAllowed();
          var receipt = const LotteryPaidReceipt();
          if (canSend()) {
            try { receipt = await send(canSend); }
            catch (_) { /* One delivery only; retain both replay barriers. */ }
          }
          record = record.update(
            state: receipt.joinCode == 0 ? LotteryParticipationState.joined : LotteryParticipationState.unknown,
            confirmedJoined: receipt.joinCode == 0,
            message: receipt.joinCode == 0 ? '联合参与返回成功；扣费按独立证据记录' : '联合提交状态未知；只查询，不重发');
          try { await _replace(record); }
          catch (error) { participationSaveError = error; rethrow; }
          return receipt.chargeConfirmed ? LotteryActionState.confirmed : LotteryActionState.unknown;
        });
      // The action ledger deliberately absorbs send failures, but storage errors
      // must remain visible to the caller even when its own final save succeeds.
      if (participationSaveError != null) throw StateError('参与记录保存失败；已保留双账本防重保护');
      return result;
    } finally { _busy = false; }
  }

  Future<LotteryParticipation> join({
    required LotteryGateway gateway,
    required int roomId,
    required LiveLottery expected,
    required bool Function() allowed,
    int? expectedCanonicalRoomId,
  }) async {
    if (_busy) throw StateError('另一个抽奖操作正在进行');
    if (roomId <= 0 || expected.id <= 0 ||
        (expected.kind != '天选' && expected.kind != '人气红包')) {
      throw StateError('活动或房间无效');
    }
    _busy = true;
    try {
      _guard(gateway, allowed);
      final detail = await gateway.check(roomId, expected);
      _guard(gateway, allowed);
      final fresh = detail.lottery;
      if (expectedCanonicalRoomId != null && detail.roomId != expectedCanonicalRoomId) {
        throw StateError('房间真实身份已变化，未创建参与意图');
      }
      if (fresh.id != expected.id || fresh.kind != expected.kind || detail.roomId <= 0) {
        throw StateError('活动已变化，请刷新后重新选择');
      }
      final key = '${gateway.accountId}:${detail.roomId}:${fresh.kind}:${fresh.id}';
      final existing = _records.where((item) => item.key == key);
      if (existing.isNotEmpty) return existing.first;
      if (_records.length >= _capacity) throw StateError('参与记录已达 $_capacity 条，请先清理已结束的记录或提高容量');
      if (detail.joined == null) {
        throw StateError('详情接口没有明确给出是否已参与，停止提交');
      }
      // Follow qualification is issued independently; never rewrite free classification.
      bool qualified() => detail.evidenceCurrent && (detail is LotteryFollowJoinDetail
          ? detail.qualificationCurrentFor(gateway.accountId)
          : fresh.joinSafety == true);
      if (detail.joined == false && (!qualified() || fresh.endsAt == null ||
          !fresh.endsAt!.isAfter(now().add(const Duration(seconds: 3))))) {
        throw StateError(!qualified()
            ? (fresh.joinSafetyReason ?? '免费资格未确认，停止参与')
            : '结束时间未知或活动即将结束，停止参与');
      }
      var record = LotteryParticipation(
        accountId: gateway.accountId, roomId: detail.roomId,
        requestedRoomId: roomId,
        lotteryId: fresh.id, kind: fresh.kind, prize: fresh.prize,
        createdAt: now(), endsAt: fresh.endsAt,
        state: detail.joined == true ? LotteryParticipationState.joined :
            LotteryParticipationState.submitting,
        message: detail.joined == true ? '详情接口确认已参与，没有重复提交' :
            '已记录提交意图；中断后只查询，不自动重发',
        confirmedJoined: detail.joined == true,
      );
      // A failed intent write prevents any POST. Keep it in memory as a guard.
      await _replace(record);
      if (detail.joined == true) return record;
      _guard(gateway, allowed);
      if (!qualified()) throw StateError('保存记录期间参与资格已失效，未发送请求');
      if (!fresh.endsAt!.isAfter(now().add(const Duration(seconds: 3)))) {
        throw StateError('保存记录期间活动已结束，未发送请求');
      }
      try {
        final code = await gateway.submit(detail, allowed: () =>
            allowed() && gateway.isCurrent && qualified() &&
            fresh.endsAt!.isAfter(now().add(const Duration(seconds: 3))));
        record = record.update(
          state: code == 0 ? LotteryParticipationState.joined : LotteryParticipationState.unknown,
          message: code == 0 ? '参与接口返回成功，等待开奖（不代表中奖）' :
              '参与接口提示已参与，需查询确认；不会重复提交',
          confirmedJoined: code == 0,
        );
      } catch (_) {
        record = record.update(
          state: LotteryParticipationState.unknown,
          message: '提交未得到明确确认；可能已送达，只能查询确认，不会重发',
        );
      }
      // Persist the response even if the page was closed or account switched.
      await _replace(record);
      return record;
    } finally {
      _busy = false;
    }
  }

  Future<LotteryParticipation> refresh({
    required LotteryGateway gateway,
    required LotteryParticipation record,
    required bool Function() allowed,
  }) async {
    if (_busy) throw StateError('另一个抽奖操作正在进行');
    if (record.accountId != gateway.accountId) throw StateError('请切换到记录所属账号');
    // Callbacks may retain an older snapshot after a previous refresh. Use the
    // ledger entry so stale UI state cannot erase a win or confirmed join.
    final current = _records.where((item) => item.key == record.key);
    if (current.isNotEmpty) record = current.first;
    if (record.finalResult) return record;
    _busy = true;
    try {
      _guard(gateway, allowed);
      final result = await gateway.outcome(record);
      _guard(gateway, allowed);
      final updated = record.update(
        state: result.state, message: result.message,
        personalPrize: result.personalPrize, resultProof: result.resultProof,
        confirmedJoined: record.confirmedJoined || result.confirmedJoined ||
            result.state == LotteryParticipationState.won,
      );
      final before = List<LotteryParticipation>.of(_records);
      try {
        await _replace(updated);
      } catch (_) {
        _records..clear()..addAll(before);
        _roomRecords = null;
        rethrow;
      }
      return updated;
    } finally {
      _busy = false;
    }
  }

  /// Read-only refinement of an existing win; never replaces its result proof.
  Future<LotteryParticipation> refreshPersonalPrize({
    required LotteryGateway gateway,
    required LotteryParticipation record,
    required bool Function() allowed,
  }) async {
    if (_busy) throw StateError('另一个抽奖操作正在进行');
    _guard(gateway, allowed);
    if (record.accountId != gateway.accountId) throw StateError('请切换到记录所属账号');
    final index = _records.indexWhere((item) => item.key == record.key);
    if (index < 0) throw StateError('参与记录已移除，请刷新页面');
    record = _records[index];
    if (!record.canQueryPersonalPrize) return record;
    _busy = true;
    try {
      final result = await gateway.outcome(record);
      _guard(gateway, allowed);
      final prize = result.personalPrize;
      if (result.state != LotteryParticipationState.won || prize == null ||
          prize.trim().isEmpty || prize.length > 500 || prize == record.personalPrize ||
          (record.personalPrize != null && prize.endsWith('（数量待确认）'))) {
        return record;
      }
      final updated = record.update(state: record.state, message: record.message,
        personalPrize: prize);
      try {
        await _replace(updated);
      } catch (_) {
        // Refinement is optional: retain the old in-memory evidence on failure.
        _records[index] = record;
        _roomRecords = null;
        rethrow;
      }
      return updated;
    } finally {
      _busy = false;
    }
  }

  Future<void> clearEnded({int? accountId}) async {
    if (accountId != null && accountId <= 0) throw ArgumentError.value(accountId, 'accountId');
    if (_busy) throw StateError('操作进行中，暂不能清理记录');
    _busy = true;
    // Never drop pending/uncertain intents: they are the durable dedup ledger.
    final before = List<LotteryParticipation>.of(_records);
    _records.removeWhere((record) => (accountId == null || record.accountId == accountId) &&
        record.finalResult && record.endsAt != null && !record.endsAt!.isAfter(now()));
    try {
      await _save();
    } catch (_) {
      _records..clear()..addAll(before);
        _roomRecords = null;
      rethrow;
    } finally {
      _busy = false;
    }
  }
}

bool _proofMarkerAllowsCompleteness(Map data) {
  var explicit = false;
  for (final key in const ['proof_complete', 'proofComplete']) {
    if (!data.containsKey(key)) continue;
    if (data[key] != true) return false;
    explicit = true;
  }
  return explicit;
}

// Every identity alias present in one winner row must be valid and agree.
// A conflicting row can prove neither a win nor a complete negative list.
int? _winnerIdentity(Map row, List<String> keys) {
  int? result;
  for (final key in keys) {
    if (!row.containsKey(key)) continue;
    final uid = positiveInteger(row[key]);
    if (uid == null || (result != null && uid != result)) return null;
    result = uid;
  }
  return result;
}

int? _redPocketWinnerIdentity(Object? row) {
  if (row is Map) {
    final direct = _winnerIdentity(row, const ['uid', 'user_id']);
    if (!row.containsKey('uinfo')) return direct;
    final user = row['uinfo'];
    final nested = user is Map ? _winnerIdentity(user, const ['uid']) : null;
    if (nested == null) return null;
    if (row.containsKey('uid') || row.containsKey('user_id')) {
      if (direct != nested) return null;
    }
    return nested;
  }
  if (row is List && row.isNotEmpty) {
    final user = row.length > 8 ? row[8] : null;
    // Preserve the tuple's nested-user precedence; first is only a fallback.
    return user is Map ? _winnerIdentity(user, const ['uid']) : positiveInteger(row.first);
  }
  return null;
}

/// Only a complete, explicit winner count can prove a negative result.
LotteryOutcome anchorOutcome(
  Map data,
  LotteryParticipation record, {
  DateTime Function()? now,
  LotteryProofSource? source,
}) {
  final raw = data['award_users'];
  if (raw is! List || raw.length > LotteryResultProof.maxWinners) {
    return const LotteryOutcome(LotteryParticipationState.unknown, '中奖名单结构未知，结果待确认');
  }
  final uids = <int>{};
  var complete = true;
  for (final row in raw) {
    final uid = row is Map
        ? _winnerIdentity(row, const ['uid', 'mid', 'user_id'])
        : null;
    if (uid == null || !uids.add(uid)) complete = false;
  }
  final at = (now ?? DateTime.now)();
  final resultProof = source == null ? null : LotteryResultProof.capture(
    accountId: record.accountId, roomId: record.roomId, lotteryId: record.lotteryId,
    kind: record.kind, source: source, payload: data, rows: raw.length,
    winners: uids, validRows: complete, at: at);
  if (source != null && resultProof == null) return const LotteryOutcome(
    LotteryParticipationState.unknown, '结果身份无法核验，结果待确认');
  if (uids.contains(record.accountId)) return LotteryOutcome(LotteryParticipationState.won,
    '中奖名单明确包含本账号，请在官方页面核对领取要求', resultProof: resultProof);
  final expected = positiveInteger(data['total_num'] ?? data['award_num']);
  final end = record.endsAt;
  final ended = end != null && !end.isAfter(at);
  final proofComplete = source == null ? _proofMarkerAllowsCompleteness(data) :
      resultProof?.complete == true;
  if (record.confirmedJoined && ended && proofComplete && complete &&
      expected != null && uids.length == expected && raw.length == expected) {
    return LotteryOutcome(LotteryParticipationState.notWon, '已确认参与且活动结束，完整中奖名单中没有本账号', resultProof: resultProof);
  }
  return LotteryOutcome(
    record.confirmedJoined ? LotteryParticipationState.joined : LotteryParticipationState.unknown,
    '已查询中奖名单，但完整性或参与状态未确认', resultProof: resultProof,
  );
}

LotteryOutcome redPocketOutcome(Map data, LotteryParticipation record, {Map? context,
    LotteryProofSource? source, DateTime Function()? now}) {
  final raw = data['winner_info'] ?? data['winner_list'] ?? data['winners'];
  if (raw is! List || raw.length > LotteryResultProof.maxWinners) {
    return const LotteryOutcome(LotteryParticipationState.unknown, '中奖名单结构未知，结果待确认');
  }
  final uids = <int>{};
  final prizes = <String?>{};
  bool complete = true;
  for (final row in raw) {
    final uid = _redPocketWinnerIdentity(row);
    if (uid == null || !uids.add(uid)) complete = false;
    if (uid == record.accountId) {
      prizes.add(_redPocketPersonalPrize(row, data, context));
    }
  }
  final at = (now ?? DateTime.now)();
  final resultProof = source == null ? null : LotteryResultProof.capture(
    accountId: record.accountId, roomId: record.roomId, lotteryId: record.lotteryId,
    kind: record.kind, source: source, payload: data, rows: raw.length,
    winners: uids, validRows: complete, at: at);
  if (source != null && resultProof == null) return const LotteryOutcome(
    LotteryParticipationState.unknown, '结果身份无法核验，结果待确认');
  if (uids.contains(record.accountId)) {
    // Duplicate rows must agree before displaying a personal amount.
    return LotteryOutcome(LotteryParticipationState.won,
      '中奖名单明确包含本账号，请在官方页面核对领取要求',
      personalPrize: prizes.length == 1 ? prizes.single : null, resultProof: resultProof);
  }
  final expected = positiveInteger(data['award_num']);
  final proofComplete = source == null ? _proofMarkerAllowsCompleteness(data) :
      resultProof?.complete == true;
  if (record.confirmedJoined && record.endsAt != null &&
      !record.endsAt!.isAfter(at) && proofComplete && complete && expected != null &&
      raw.length == expected && uids.length == expected) {
    return LotteryOutcome(LotteryParticipationState.notWon, '已确认参与且活动结束，完整中奖名单中没有本账号', resultProof: resultProof);
  }
  return LotteryOutcome(
    record.confirmedJoined ? LotteryParticipationState.joined : LotteryParticipationState.unknown,
    '已结束，名单完整性或参与状态尚未确认；不能判定未中奖', resultProof: resultProof,
  );
}

// Conflicting aliases make the award unknown, without invalidating a valid UID.
String? _awardName(Map row) {
  final names = <String>{};
  for (final key in const ['award_name', 'awardName', 'gift_name', 'giftName', 'prize_name', 'prizeName']) {
    if (!row.containsKey(key)) continue;
    final value = row[key];
    if (value is! String || value.trim().isEmpty || value.length > 300) return null;
    names.add(value.trim());
  }
  return names.length == 1 ? names.single : null;
}

int? _awardCount(Map row) {
  int? result;
  for (final key in const ['gift_num', 'num', 'count']) {
    if (!row.containsKey(key)) continue;
    final count = positiveInteger(row[key]);
    if (count == null || (result != null && result != count)) return null;
    result = count;
  }
  return result;
}

String? _redPocketPersonalPrize(Object? row, Map data, Map? context) {
  final tuple = row is List;
  final object = row is Map ? row : const {};
  final nested = object['award'];
  if (object.containsKey('award') && nested is! Map) return null;
  final award = nested is Map ? nested : const {};
  int? giftId;
  for (final rawId in [
    if (tuple && row.length > 3) row[3],
    if (object.containsKey('gift_id')) object['gift_id'],
    if (object.containsKey('giftId')) object['giftId'],
  ]) {
    final id = (rawId is int && rawId == 0) || rawId == '0'
        ? 0 : positiveInteger(rawId);
    if (id == null || (giftId != null && giftId != id)) return null;
    giftId = id;
  }
  final awards = data['awards'];
  final mapped = giftId != null && awards is Map
      ? (awards['$giftId'] ?? awards[giftId]) : null;
  final nameParts = <String>{};
  for (final source in [object, award, if (mapped is Map) mapped]) {
    final hasName = const ['award_name', 'awardName', 'gift_name', 'giftName', 'prize_name', 'prizeName']
        .any(source.containsKey);
    if (!hasName) continue;
    final name = _awardName(source);
    if (name == null) return null;
    nameParts.add(name);
  }
  if (nameParts.length > 1) return null;
  var name = nameParts.isEmpty ? null : nameParts.single;
  // A zero gift ID alone is ambiguous: require an explicit name or type.
  final typedIntimacy = positiveInteger(data['rp_type']) == 4 ||
      (context != null && positiveInteger(context['rp_type']) == 4);
  if (typedIntimacy && data.containsKey('rp_type') &&
      context != null && context.containsKey('rp_type') &&
      positiveInteger(data['rp_type']) != positiveInteger(context['rp_type'])) return null;
  if (typedIntimacy && name != null &&
      name != '亲密度' && name != '亲密度红包') return null;
  final intimacy = name == '亲密度' || name == '亲密度红包' || typedIntimacy;
  if (intimacy) name = '亲密度';
  if (name == null) return null;
  int? count;
  if (tuple) {
    if ((giftId == 0 || giftId == '0') && row.length > 5 &&
        (intimacy || name == '电池' || name == '电池红包')) {
      count = positiveInteger(row[5]);
    }
  } else {
    final own = _awardCount(object);
    final inner = _awardCount(award);
    final ownHasCount = const ['gift_num', 'num', 'count'].any(object.containsKey);
    final innerHasCount = const ['gift_num', 'num', 'count'].any(award.containsKey);
    if ((ownHasCount && own == null) || (innerHasCount && inner == null) ||
        (own != null && inner != null && own != inner)) return '$name（数量待确认）';
    count = own ?? inner;
  }
  if (count == null) return '$name（数量待确认）';
  if (name == '电池' || name == '电池红包') {
    // Integer arithmetic keeps hundredths exact, including large safe integers.
    final whole = count ~/ 100;
    final fraction = (count % 100).toString().padLeft(2, '0').replaceFirst(RegExp(r'0+$'), '');
    return '${fraction.isEmpty ? '$whole' : '$whole.$fraction'} 电池';
  }
  return intimacy ? '$count 亲密度' : '$name ×$count';
}
