/// Request-bound evidence sources. Never infer a loss from missing history.
enum LotteryProofSource { anchorCheck, redPocketWinners, anchorHistory }

/// Versioned per-account summary, not a copy of other users' winner profiles.
/// Each complete proof comes from one response; partial lists are never unioned.
class LotteryResultProof {
  const LotteryResultProof._({required this.accountId, required this.roomId,
    required this.lotteryId, required this.kind, required this.source,
    required this.observedAt, required this.rows, required this.uniqueWinners,
    required this.expectedWinners, required this.includesAccount, required this.complete});
  static const version = 1;
  static const maxWinners = 5000;
  final int accountId;
  final int roomId;
  final int lotteryId;
  final String kind;
  final LotteryProofSource source;
  final DateTime observedAt;
  final int rows;
  final int uniqueWinners;
  final int? expectedWinners;
  final bool includesAccount;
  final bool complete;

  static int? _positive(Object? value) {
    if (value is int) return value > 0 && value <= 9007199254740991 ? value : null;
    if (value is String && RegExp(r'^[0-9]+$').hasMatch(value)) return _positive(int.tryParse(value));
    return null;
  }

  bool matches({required int accountId, required int roomId, required int lotteryId,
    required String kind}) => this.accountId == accountId && this.roomId == roomId &&
      this.lotteryId == lotteryId && this.kind == kind;

  bool usableAt(DateTime at) => !at.isBefore(observedAt) &&
    at.difference(observedAt) <= const Duration(days: 1);

  /// Caller has already validated each winner identity. Explicit response IDs
  /// still must agree with the dedicated request. A false/malformed marker vetoes
  /// completeness; absence can be replaced only by this source/count contract.
  static LotteryResultProof? capture({required int accountId, required int roomId,
    required int lotteryId, required String kind, required LotteryProofSource source,
    required Map payload, required int rows, required Set<int> winners,
    required bool validRows, required DateTime at}) {
    if (_positive(accountId) == null || _positive(roomId) == null || _positive(lotteryId) == null ||
        kind != (source == LotteryProofSource.redPocketWinners ? '人气红包' : '天选') ||
        (source == LotteryProofSource.anchorHistory &&
          (rows != 1 || winners.length != 1 || !winners.contains(accountId))) ||
        rows < 0 || rows > maxWinners || winners.length > rows ||
        winners.any((uid) => _positive(uid) == null)) return null;
    for (final key in const ['id', 'lot_id', 'lottery_id', 'lotteryId']) {
      if (payload.containsKey(key) && _positive(payload[key]) != lotteryId) return null;
    }
    for (final key in const ['room_id', 'roomid', 'real_room_id']) {
      if (payload.containsKey(key) && _positive(payload[key]) != roomId) return null;
    }
    var markerAllowed = true;
    for (final key in const ['proof_complete', 'proofComplete']) {
      if (payload.containsKey(key) && payload[key] != true) markerAllowed = false;
    }
    final fields = source == LotteryProofSource.anchorCheck
        ? const ['total_num', 'award_num'] : source == LotteryProofSource.redPocketWinners
          ? const ['award_num'] : const <String>[];
    int? expected;
    var countsValid = true;
    for (final key in fields) {
      if (!payload.containsKey(key)) continue;
      final value = _positive(payload[key]);
      if (value == null || (expected != null && expected != value)) countsValid = false;
      expected = value ?? expected;
    }
    // Anchor Check also carries current activities: only lot_status=2 establishes
    // that this is an award response. Dedicated RedPocketGetWinners reports the
    // actual award_num; total_num is pool capacity and is deliberately ignored.
    final explicitComplete = payload['proof_complete'] == true || payload['proofComplete'] == true;
    final drawn = source == LotteryProofSource.redPocketWinners || explicitComplete ||
      (payload['lot_status'] is int && payload['lot_status'] == 2) || payload['lot_status'] == '2';
    return LotteryResultProof._(accountId: accountId, roomId: roomId, lotteryId: lotteryId,
      kind: kind, source: source, observedAt: at, rows: rows, uniqueWinners: winners.length,
      expectedWinners: expected, includesAccount: winners.contains(accountId),
      complete: source != LotteryProofSource.anchorHistory && markerAllowed && drawn && countsValid && validRows && expected != null &&
        rows == expected && winners.length == expected);
  }

  Map<String, Object?> toMap() => {'version': version, 'accountId': accountId,
    'roomId': roomId, 'lotteryId': lotteryId, 'kind': kind, 'source': source.name,
    'observedAt': observedAt.toUtc().toIso8601String(), 'rows': rows,
    'uniqueWinners': uniqueWinners, 'expectedWinners': expectedWinners,
    'includesAccount': includesAccount, 'complete': complete};

  static LotteryResultProof? restore(Object? value, {required int accountId,
    required int roomId, required int lotteryId, required String kind}) {
    if (_positive(accountId) == null || _positive(roomId) == null || _positive(lotteryId) == null ||
        value is! Map || value['version'] is! int || value['version'] != version || value['accountId'] != accountId ||
        value['roomId'] != roomId || value['lotteryId'] != lotteryId || value['kind'] != kind) return null;
    final sources = LotteryProofSource.values.where((source) => source.name == value['source']);
    if (sources.isEmpty || kind != (sources.first == LotteryProofSource.redPocketWinners ? '人气红包' : '天选')) return null;
    final at = value['observedAt'] is String ? DateTime.tryParse(value['observedAt'] as String) : null;
    final rows = value['rows'];
    final unique = value['uniqueWinners'];
    final expected = value['expectedWinners'];
    if (at == null || rows is! int || rows < 0 || rows > maxWinners ||
        unique is! int || unique < 0 || unique > rows ||
        (expected != null && (expected is! int || _positive(expected) == null)) ||
        (sources.first == LotteryProofSource.anchorHistory &&
          (value['complete'] != false || value['includesAccount'] != true || rows != 1 || unique != 1)) ||
        value['includesAccount'] is! bool || value['complete'] is! bool ||
        (value['includesAccount'] == true && unique == 0) ||
        (value['complete'] == true && (expected == null || expected != rows || unique != rows))) return null;
    return LotteryResultProof._(accountId: accountId, roomId: roomId, lotteryId: lotteryId,
      kind: kind, source: sources.first, observedAt: at, rows: rows, uniqueWinners: unique,
      expectedWinners: expected as int?, includesAccount: value['includesAccount'] as bool,
      complete: value['complete'] as bool);
  }

  String get description => source == LotteryProofSource.anchorHistory
    ? '个人中奖历史 · 本账号中奖行已核验 · ${observedAt.toLocal().toIso8601String()}'
    : '${source == LotteryProofSource.anchorCheck ? '天选详情' : '红包中奖名单'}'
    ' · ${complete ? '名单完整性已核验' : '仅有部分证据'}'
    ' · 名单 $uniqueWinners/${expectedWinners ?? '?'}'
    ' · ${observedAt.toLocal().toIso8601String()}';
}
