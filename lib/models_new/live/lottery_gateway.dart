import 'lottery.dart';
import 'lottery_proof.dart';
import 'lottery_payload.dart';
import 'lottery_session.dart';

/// Transport boundary shared by the real HTTP client and offline fixtures.
abstract interface class LotteryTransport {
  Future<Map<String, dynamic>> roomInit(int roomId);
  Future<Map<String, dynamic>> anchorCheck(int roomId);
  Future<Object> redPocketInfo(int roomId, int lotId);
  Future<Map<String, dynamic>> redPocketWinners(int lotId);
  Future<Map<String, dynamic>> anchorAwardRecord({int page = 1});
  Future<int> joinAnchor(int roomId, int lotteryId, {required bool Function() allowed});
  Future<int> drawRedPocket(int roomId, int lotteryId, int anchorUid,
      {required bool Function() allowed});
}

bool? _flag(Object? value) {
  if (value is bool) return value;
  if (value == 1 || value == '1' || value == 'true') return true;
  if (value == 0 || value == '0' || value == 'false') return false;
  return null;
}

bool? _joinedStatus(Map data, String kind) {
  bool? result;
  // The source protocol confirms anchor status=2 / red user_status=1.
  // Other status codes alone do not establish non-participation.
  final statusKey = kind == '天选' ? 'status' : 'user_status';
  if (data.containsKey(statusKey)) {
    final code = positiveInteger(data[statusKey]);
    if (code != (kind == '天选' ? 2 : 1)) return null;
    result = true;
  }
  for (final key in const ['joined', 'is_join', 'is_joined', 'has_joined', 'join_status']) {
    if (!data.containsKey(key)) continue;
    final value = _flag(data[key]);
    if (value == null || (result != null && result != value)) return null;
    result = value;
  }
  return result;
}

int? _identity(Map data, List<String> keys) {
  int? result;
  for (final key in keys) {
    if (!data.containsKey(key)) continue;
    final value = positiveInteger(data[key]);
    if (value == null || (result != null && result != value)) return null;
    result = value;
  }
  return result;
}

/// Private, identity-bound evidence; never add mutable state to const details.
class _FreeJoinLease {
  _FreeJoinLease({required this.accountId, required this.roomId,
    required this.lotteryId, required this.kind, required this.anchorUid,
    required this.roomStarted, required this.lastObserved});

  final int accountId, roomId, lotteryId;
  final String kind;
  final int? anchorUid;
  final DateTime roomStarted;
  DateTime lastObserved;
  bool revoked = false;
}

/// Exposes read evidence freshness to the session without changing fixtures.
final class _FreeJoinDetail extends LotteryJoinDetail {
  _FreeJoinDetail({required super.roomId, required super.lottery,
    required super.joined, required super.anchorUid,
    required bool Function() evidenceCurrent}) : _evidenceCurrent = evidenceCurrent;

  final bool Function() _evidenceCurrent;
  @override
  bool get evidenceCurrent => _evidenceCurrent();
}

class LotteryServiceGateway implements LotteryGateway {
  LotteryServiceGateway({required this.accountId, required this.transport,
    required bool Function() isCurrent, DateTime Function()? now})
      : _isCurrent = isCurrent, now = now ?? DateTime.now;

  final DateTime Function() now;
  @override
  final int accountId;
  final LotteryTransport transport;
  final bool Function() _isCurrent;
  // Instance ownership prevents another gateway (even for the same account)
  // from accepting copied or caller-constructed details.
  final _freeJoinLeases = Expando<_FreeJoinLease>();

  bool _leaseCurrent(LotteryJoinDetail detail, bool Function() allowed) {
    final lease = _freeJoinLeases[detail];
    if (lease == null || lease.revoked) return false;
    try {
      final at = now();
      if (at.isBefore(lease.lastObserved)) {
        lease.revoked = true;
        return false;
      }
      // Publish before callbacks: session qualification may re-enter this lease.
      lease.lastObserved = at;
      final valid = at.difference(lease.roomStarted) < const Duration(seconds: 30) &&
          lease.accountId == accountId && accountId > 0 &&
          lease.roomId == detail.roomId && lease.lotteryId == detail.lottery.id &&
          lease.kind == detail.lottery.kind && lease.anchorUid == detail.anchorUid &&
          isCurrent && allowed() && !lease.revoked;
      // Every observer shares this latch: restored clocks or permission cannot
      // revive a failure seen by submit or asynchronous transport signing.
      if (!valid) lease.revoked = true;
      return valid;
    } catch (_) {
      lease.revoked = true;
      return false;
    }
  }

  @override
  bool get isCurrent => _isCurrent();

  void _guard() {
    if (!isCurrent || accountId <= 0) throw StateError('参与账号已变化，请重新操作');
  }

  @override
  Future<LotteryJoinDetail> check(int roomId, LiveLottery expected) async {
    _guard();
    if (roomId <= 0 || expected.id <= 0 ||
        (expected.kind != '天选' && expected.kind != '人气红包')) {
      throw StateError('活动或房间无效');
    }
    final roomStarted = now();
    final room = await transport.roomInit(roomId);
    _guard();
    final actual = _identity(room, const ['room_id', 'roomid', 'real_room_id']);
    if (actual == null) throw StateError('房间接口未返回有效的真实房间号');
    final detailStarted = now();
    if (detailStarted.isBefore(roomStarted) ||
        detailStarted.difference(roomStarted) >= const Duration(seconds: 30)) {
      throw StateError('房间预检响应已过期或时钟回退');
    }
    final Object raw = expected.kind == '天选'
        ? await transport.anchorCheck(actual)
        : await transport.redPocketInfo(actual, expected.id);
    _guard();
    final completed = now();
    if (completed.isBefore(detailStarted) ||
        completed.difference(roomStarted) >= const Duration(seconds: 30)) {
      throw StateError('房间或活动预检响应已过期或时钟回退');
    }
    final map = lotteryPayloadWithId(raw, expected.id);
    if (map == null) throw StateError('活动详情缺少对应活动 ID，请刷新后重试');
    // Relative countdowns and server-time deltas start at the request, not receipt.
    // Account for both reads when deciding whether the room evidence is usable.
    final lottery = expected.kind == '天选'
        ? LiveLottery.anchor(map, now: detailStarted) : LiveLottery.redPocket(map, now: detailStarted);
    if (lottery.kind != expected.kind) throw StateError('活动类型已变化');
    // Host identity comes from room_init, never from an ambiguous detail uid
    // (which may identify the viewer or red-pocket sender).
    late final LotteryJoinDetail detail;
    detail = _FreeJoinDetail(roomId: actual, lottery: lottery,
      joined: _joinedStatus(map, expected.kind),
      anchorUid: _identity(room, const ['uid', 'ruid', 'anchor_uid']),
      evidenceCurrent: () => _leaseCurrent(detail, () => true));
    _freeJoinLeases[detail] = _FreeJoinLease(accountId: accountId,
      roomId: actual, lotteryId: lottery.id, kind: lottery.kind,
      anchorUid: detail.anchorUid, roomStarted: roomStarted,
      lastObserved: completed);
    return detail;
  }

  @override
  Future<int> submit(LotteryJoinDetail detail, {required bool Function() allowed}) async {
    bool current() => _leaseCurrent(detail, allowed);
    if (!current()) throw StateError('参与预检证据非本网关签发、已撤销或已过期');
    if (detail.lottery.kind == '天选') {
      return transport.joinAnchor(detail.roomId, detail.lottery.id, allowed: current);
    }
    if (detail.lottery.kind != '人气红包' || detail.anchorUid == null) {
      _freeJoinLeases[detail]!.revoked = true;
      throw StateError('活动类型或主播身份未知，已停止发送请求');
    }
    return transport.drawRedPocket(detail.roomId, detail.lottery.id,
      detail.anchorUid!, allowed: current);
  }

  Future<LotteryOutcome?> _anchorHistoryOutcome(LotteryParticipation record) async {
    _guard();
    final room = await transport.roomInit(record.roomId);
    _guard();
    if (_identity(room, const ['room_id', 'roomid', 'real_room_id']) != record.roomId) {
      return null;
    }
    final host = _identity(room, const ['uid', 'ruid', 'anchor_uid']);
    for (var page = 1; page <= 3; page++) {
      _guard();
      final data = await transport.anchorAwardRecord(page: page);
      _guard();
      final rows = data['list'];
      final rawCount = data['page_count'];
      final pageCount = rawCount == 0 || rawCount == '0' ? 0 : positiveInteger(rawCount);
      if (rows is! List || pageCount == null || rows.length > 1000) {
        throw const FormatException('天选中奖历史结构未知');
      }
      for (final row in rows.whereType<Map>()) {
        if (positiveInteger(row['id']) != record.lotteryId ||
            positiveInteger(row['uid']) != accountId) continue;
        // A room or host identity must tie history to this record. The list
        // belongs to this account, but activity IDs alone are not room proof.
        final roomKeys = const ['room_id', 'roomid'];
        final hostKeys = const ['anchor_uid', 'ruid'];
        final hasRoom = roomKeys.any(row.containsKey);
        final hasHost = hostKeys.any(row.containsKey);
        if (hasRoom && _identity(row, roomKeys) != record.roomId) continue;
        if (hasHost && (host == null || _identity(row, hostKeys) != host)) continue;
        if (hasRoom || hasHost) {
          // AwardRecord provides a per-user name, but no verified quantity.
          final name = row['award_name'];
          return LotteryOutcome(LotteryParticipationState.won,
            '天选中奖历史明确包含本账号及对应活动，请在官方页面核对领取要求',
            confirmedJoined: true,
            resultProof: LotteryResultProof.capture(accountId: record.accountId,
              roomId: record.roomId, lotteryId: record.lotteryId, kind: record.kind,
              source: LotteryProofSource.anchorHistory, payload: row, rows: 1,
              winners: {record.accountId}, validRows: true, at: DateTime.now()),
            personalPrize: name is String && name.trim().isNotEmpty && name.length <= 300
                ? '${name.trim()}（数量待确认）' : null);
        }
      }
      if (page >= pageCount) break;
    }
    return null;
  }

  @override
  Future<LotteryOutcome> outcome(LotteryParticipation record) async {
    _guard();
    if (record.accountId != accountId) throw StateError('请切换到记录所属账号');
    if (record.kind != '天选' && record.kind != '人气红包') {
      throw StateError('未知活动类型');
    }
    Map<String, dynamic>? detail;
    bool? joined;
    try {
      final Object raw = record.kind == '天选'
          ? await transport.anchorCheck(record.roomId)
          : await transport.redPocketInfo(record.roomId, record.lotteryId);
      _guard();
      detail = lotteryPayloadWithId(raw, record.lotteryId);
      joined = detail == null ? null : _joinedStatus(detail, record.kind);
    } catch (_) {
      // Red-pocket winners can still prove a positive result independently.
      detail = null;
    }
    _guard();
    final effective = joined == true ? record.update(state: record.state,
      message: record.message, confirmedJoined: true) : record;
    LotteryOutcome result;
    if (record.kind == '人气红包') {
      try {
        final raw = await transport.redPocketWinners(record.lotteryId);
        _guard();
        final winners = redPocketWinnersForRequest(raw, record.lotteryId);
        result = winners == null
            ? const LotteryOutcome(LotteryParticipationState.unknown, '中奖名单缺少对应活动 ID，结果待确认')
            : redPocketOutcome(winners, effective, context: detail, source: LotteryProofSource.redPocketWinners);
      } catch (_) {
        result = const LotteryOutcome(LotteryParticipationState.unknown, '中奖名单查询失败，结果待确认');
      }
    } else {
      result = detail == null
          ? const LotteryOutcome(LotteryParticipationState.unknown, '天选详情不可用，结果待确认')
          : anchorOutcome(detail, effective, source: LotteryProofSource.anchorCheck);
      if (result.state == LotteryParticipationState.unknown ||
          result.state == LotteryParticipationState.joined ||
          (record.state == LotteryParticipationState.won && record.personalPrize == null)) {
        try {
          final history = await _anchorHistoryOutcome(record);
          if (history != null) result = history;
        } catch (_) {
          // Missing history is never evidence of losing. Preserve any detail
          // result and participation proof; account changes are rethrown below.
        }
      }
    }
    _guard();
    final confirmed = effective.confirmedJoined || result.confirmedJoined;
    final pending = confirmed && result.state == LotteryParticipationState.unknown;
    return LotteryOutcome(pending ? LotteryParticipationState.joined : result.state,
      pending ? '已确认参与；开奖结果仍待确认' : result.message,
      confirmedJoined: confirmed, personalPrize: result.personalPrize, resultProof: result.resultProof);
  }
}
