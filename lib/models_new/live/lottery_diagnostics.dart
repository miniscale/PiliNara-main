import 'package:PiliPlus/models_new/live/lottery_log.dart';

enum LotteryRequestKind { discovery, result, participation }

/// Local preferences. No request bodies, headers, URLs or error strings are
/// accepted by the diagnostic formatter; account credentials cannot reach it.
class LotteryDiagnosticSettings {
  const LotteryDiagnosticSettings({this.enabled = false, this.discovery = true,
    this.result = true, this.participation = true, this.start = true,
    this.end = true, this.summary = true, this.merge = true});
  final bool enabled, discovery, result, participation, start, end, summary, merge;
  Map<String, bool> toMap() => {'enabled': enabled, 'discovery': discovery,
    'result': result, 'participation': participation, 'start': start, 'end': end,
    'summary': summary, 'merge': merge};
  static const labels = {'enabled': '启用请求诊断', 'discovery': '记录活动发现查询',
    'result': '记录开奖核对查询', 'participation': '记录参与提交',
    'start': '记录请求开始', 'end': '记录请求完成',
    'summary': '附加响应结构摘要', 'merge': '合并相邻重复诊断'};
  bool allows(LotteryRequestKind kind) => enabled && toMap()[kind.name]!;
  factory LotteryDiagnosticSettings.fromMap(Object? value) {
    const defaults = LotteryDiagnosticSettings();
    if (value is! Map || value.length != defaults.toMap().length ||
        value.keys.any((key) => !defaults.toMap().containsKey(key)) ||
        value.values.any((item) => item is! bool)) {
      throw const FormatException('请求诊断设置无效');
    }
    return LotteryDiagnosticSettings(enabled: value['enabled'] as bool,
      discovery: value['discovery'] as bool, result: value['result'] as bool,
      participation: value['participation'] as bool, start: value['start'] as bool,
      end: value['end'] as bool, summary: value['summary'] as bool, merge: value['merge'] as bool);
  }
  LotteryDiagnosticSettings withField(String field, bool value) =>
      LotteryDiagnosticSettings.fromMap({...toMap(), field: value});
}

class LotteryDiagnostics {
  /// When supplied, [read] takes precedence over [saved], including null reads.
  LotteryDiagnostics({Object? saved, Object? Function()? read, required this.write}) {
    try {
      final value = read == null ? saved : read();
      if (value != null) _settings = LotteryDiagnosticSettings.fromMap(value);
    } catch (_) {
      // Disabled defaults and a fixed message protect both storage and secrets.
      _storageError = _recoveryError;
    }
  }
  static const _recoveryError = '请求诊断设置读取失败或数据损坏，已暂停保存，请重新打开页面后重试';
  String? _storageError;
  String? get storageError => _storageError;

  Future<void> _persist(Map<String, bool> snapshot) async {
    if (_storageError != null) throw StateError(_recoveryError);
    await write(snapshot);
  }
  final Future<void> Function(Map<String, bool>) write;
  final _queue = LotteryWriteQueue();
  LotteryDiagnosticSettings _settings = const LotteryDiagnosticSettings();
  LotteryDiagnosticSettings get settings => _settings;
  int _generation = 0;
  Future<void> save(LotteryDiagnosticSettings candidate) => _queue.run(() async {
    await _persist(candidate.toMap());
    _settings = candidate;
    _generation++;
  });

  LotteryRequestContext context({required bool Function() allowed}) {
    final generation = _generation;
    return LotteryRequestContext(allowed: () => generation == _generation &&
        _settings.enabled && allowed());
  }

  /// Groups selected start/completion details into one bounded record after the
  /// operation settles; never delays a request on log persistence or retries it.
  Future<T> run<T>(LotteryRequestKind kind, String operation,
      Future<T> Function() request, {
      required bool Function() allowed,
      required void Function(String text, String? mergeKey) emit,
      DateTime Function()? now,
      int? accountId, int? roomId, int? lotteryId, int? page,
  }) async {
    final policy = _settings;
    final generation = _generation;
    final trace = policy.allows(kind) && (policy.start || policy.end) &&
        RegExp(r'^[a-zA-Z][a-zA-Z0-9_]{0,39}$').hasMatch(operation);
    final clock = now ?? DateTime.now;
    DateTime? began;
    if (trace) {
      try { began = clock(); } catch (_) { /* Ignore diagnostic clock failures. */ }
    }
    var success = false;
    String? summary;
    try {
      final value = await request();
      success = true;
      if (trace && policy.summary) {
        try { summary = _shape(value); } catch (_) { /* Omit unavailable shape. */ }
      }
      return value;
    } finally {
      try {
        if (trace && began != null && generation == _generation && allowed()) {
          final elapsed = clock().difference(began).inMilliseconds.clamp(0, 86400000);
          final outcome = success ? '完成' : '失败（结果以业务记录为准）';
          final identity = [if (accountId != null && accountId > 0) '账号 $accountId',
            if (roomId != null && roomId > 0) '房间 $roomId',
            if (lotteryId != null && lotteryId > 0) '活动 $lotteryId',
            if (page != null && page > 0) '页 $page'].join(' · ');
          final text = '${kind.name}/$operation${identity.isEmpty ? '' : ' · $identity'}'
              '${policy.start ? ' · 开始' : ''}'
              '${policy.end ? ' → $outcome · ${elapsed}ms' : ''}'
              '${policy.end && summary != null ? ' · $summary' : ''}';
          emit(text, policy.merge ? '${kind.name}:$operation:$accountId:$roomId:$lotteryId:$page:$success:${summary ?? ''}:${policy.start}:${policy.end}' : null);
        }
      } catch (_) { /* Diagnostic callbacks never change business outcomes. */ }
    }
  }

  static String _shape(Object? value) => switch (value) {
    Map() => '响应对象（${value.length} 项）',
    List() => '响应列表（${value.length} 项）',
    String() => '响应文本（${value.length} 字符）',
    num() => '响应数值', bool() => '响应布尔值',
    null => '空响应', _ => '已解析响应',
  };
}

/// Owned by one business operation, never shared across accounts or retries.
/// Only already-sanitized diagnostic formatter output belongs here.
class LotteryRequestContext {
  LotteryRequestContext({bool Function()? allowed}) : _allowed = allowed;
  final bool Function()? _allowed;
  bool get _active {
    try { return _allowed?.call() ?? true; } catch (_) { return false; }
  }
  static const maxEntries = 16;
  static const maxCharacters = 16384;
  final List<String> _lines = [];
  int _size = 0;
  bool _omitted = false;

  void add(String text) {
    if (!_active) return;
    if (_lines.length >= maxEntries || _size + text.length > maxCharacters) {
      _omitted = true;
      return;
    }
    _lines.add(text);
    _size += text.length;
  }

  String attach(String business, {required bool important}) {
    if (!important || !_active || (_lines.isEmpty && !_omitted)) return business;
    return '$business\n关联请求（本次操作）：\n${_lines.join('\n')}'
        '${_omitted ? '\n[上下文超过保留上限，部分未保留]' : ''}';
  }
}
