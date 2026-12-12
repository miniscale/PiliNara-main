import 'package:PiliPlus/models_new/live/lottery_log.dart';

enum LotteryLogLevel {
  info('常规'), success('成功'), warning('警告'), error('错误'), won('中奖');
  const LotteryLogLevel(this.label);
  final String label;
}
enum LotteryLogCategory {
  system('运行'), room('房间'), discovery('发现'), participation('参与'),
  result('开奖核对'), settings('设置'), diagnostic('请求诊断'), legacy('历史文本');
  const LotteryLogCategory(this.label);
  final String label;
}

/// Structured business logs; historical text remains intact and unclassified.
class LotteryLogEntry {
  const LotteryLogEntry(this.text, {this.level = LotteryLogLevel.info,
    this.category = LotteryLogCategory.system, this.mergeKey, this.repeats = 1});
  final String text;
  final LotteryLogLevel level;
  final LotteryLogCategory category;
  final String? mergeKey;
  final int repeats;
  String get displayText => repeats > 1 ? '$text [重复 $repeats 次]' : text;

  Map<String, Object> toMap() => {'text': text, 'level': level.name, 'category': category.name,
    if (mergeKey != null) 'mergeKey': mergeKey!, if (repeats > 1) 'repeats': repeats};

  static LotteryLogEntry? restore(Object? value) {
    if (value is String) return LotteryLogEntry(value, category: LotteryLogCategory.legacy);
    if (value is! Map || value['text'] is! String ||
        value.keys.any((key) => !const {'text', 'level', 'category', 'mergeKey', 'repeats'}.contains(key)) ||
        value.containsKey('repeats') && value['repeats'] == null) return null;
    final levels = LotteryLogLevel.values.where((e) => e.name == value['level']);
    final categories = LotteryLogCategory.values.where((e) => e.name == value['category']);
    if (levels.isEmpty || categories.isEmpty) return null;
    final key = value['mergeKey'];
    final repeats = value['repeats'] ?? 1;
    if (key != null && (key is! String || key.isEmpty || key.length > 256) ||
        repeats is! int || repeats < 1 || repeats > 1000000 ||
        repeats > 1 && key == null) return null;
    return LotteryLogEntry(value['text'] as String, level: levels.single,
        category: categories.single, mergeKey: key as String?, repeats: repeats);
  }

  bool matches(String query, LotteryLogLevel? level, LotteryLogCategory? category) =>
      (level == null || this.level == level) && (category == null || this.category == category) &&
      displayText.toLowerCase().contains(query.trim().toLowerCase());
}

/// One queue owns mutations AND writes. Events accepted during a capacity save
/// run afterwards and cannot restore an obsolete capacity or resurrect old logs.
class LotteryLogBook {
  /// When supplied, [read] takes precedence over [saved], including null reads.
  LotteryLogBook({Object? saved, Object? Function()? read, required this.write}) {
    try {
      _restore(read == null ? saved : read());
    } catch (_) {
      // Never expose storage exception text, which may contain private data.
      _storageError = _recoveryError;
    }
  }

  void _restore(Object? saved) {
    if (saved == null) return;
    Object? rows = saved;
    if (saved is Map && validCapacity(saved['capacity']) &&
        (saved['version'] == 1 || saved['version'] == 2 && saved['smartRetention'] is bool) &&
        saved.keys.every((key) => const {'version', 'capacity', 'smartRetention', 'entries'}.contains(key)) &&
        (!saved.containsKey('smartRetention') || saved['smartRetention'] is bool)) {
      _capacity = saved['capacity'] as int;
      _smartRetention = saved['version'] == 2 && saved['smartRetention'] == true;
      rows = saved['entries'];
    } else if (saved is List) {
      // Historical order is preserved until the user explicitly changes policy.
      _smartRetention = false;
    } else {
      _storageError = _recoveryError;
      return;
    }
    if (rows is! List) {
      _storageError = _recoveryError;
      return;
    }
    final restored = <LotteryLogEntry>[];
    for (final row in rows) {
      try {
        final entry = LotteryLogEntry.restore(row);
        if (entry == null) {
          _storageError = _recoveryError;
        } else {
          restored.add(entry);
        }
      } catch (_) {
        _storageError = _recoveryError;
      }
    }
    _entries = _bounded(restored, _capacity);
  }

  static const _recoveryError = '日志存储读取失败或数据损坏，已暂停保存，请重新打开页面后重试';
  String? _storageError;
  String? get storageError => _storageError;

  Future<void> _persist(Map<String, Object> snapshot) async {
    if (_storageError != null) throw StateError(_recoveryError);
    await write(snapshot);
  }
  static const defaultCapacity = 300;
  static const textBudget = 2097152;
  static bool validCapacity(Object? value) => value is int && value >= 20 && value <= 2000;
  static int parseCapacity(String input) {
    final trimmed = input.trim();
    final value = RegExp(r'^[0-9]+$').hasMatch(trimmed) ? int.tryParse(trimmed) : null;
    if (!validCapacity(value)) throw const FormatException('日志容量须为 20–2000 的整数');
    return value!;
  }

  final Future<void> Function(Map<String, Object> snapshot) write;
  final _queue = LotteryWriteQueue();
  int _capacity = defaultCapacity;
  bool _smartRetention = true;
  List<LotteryLogEntry> _entries = [];
  int get capacity => _capacity;
  bool get smartRetention => _smartRetention;
  List<LotteryLogEntry> get entries => List.unmodifiable(_entries);

  static bool _important(LotteryLogEntry entry) =>
      entry.level != LotteryLogLevel.info && entry.category != LotteryLogCategory.legacy;

  List<LotteryLogEntry> _bounded(Iterable<LotteryLogEntry> entries, int capacity,
      {bool? smartRetention}) {
    final source = entries.toList();
    final smart = smartRetention ?? _smartRetention;
    final selected = <int>{};
    var size = 0;
    // Select newest important events first, then fill with newest ordinary logs.
    // Emit in original order so searches and exports retain their chronology.
    for (final important in smart ? [true, false] : [false]) {
      for (var index = 0; index < source.length; index++) {
        final entry = source[index];
        if (smart && _important(entry) != important) continue;
        if (selected.length == capacity) break;
        if (size + entry.displayText.length > textBudget) break;
        selected.add(index);
        size += entry.displayText.length;
      }
    }
    return [for (var i = 0; i < source.length; i++) if (selected.contains(i)) source[i]];
  }

  Map<String, Object> _snapshot(List<LotteryLogEntry> rows, int capacity,
      {bool? smartRetention}) => {
    'version': 2, 'capacity': capacity, 'smartRetention': smartRetention ?? _smartRetention,
    'entries': [for (final entry in rows) entry.toMap()],
  };

  /// Apply an imported partial policy as one ordered snapshot. Missing fields
  /// resolve inside the queue, so they preserve the latest accepted local edit.
  /// No-op imports do not touch storage, including protected recovery snapshots.
  Future<void> setRetention({int? capacity, bool? smartRetention}) {
    if (capacity != null && !validCapacity(capacity)) {
      throw const FormatException('日志容量须为 20–2000 的整数');
    }
    return _queue.run(() async {
      if (capacity == null && smartRetention == null) return;
      if (_storageError != null) throw StateError(_recoveryError);
      final nextCapacity = capacity ?? _capacity;
      final nextSmart = smartRetention ?? _smartRetention;
      if (nextCapacity == _capacity && nextSmart == _smartRetention) return;
      final rows = _bounded(_entries, nextCapacity, smartRetention: nextSmart);
      await _persist(_snapshot(rows, nextCapacity, smartRetention: nextSmart));
      _capacity = nextCapacity;
      _smartRetention = nextSmart;
      _entries = rows;
    });
  }

  Future<void> setSmartRetention(bool value) => _queue.run(() async {
    final rows = _bounded(_entries, _capacity, smartRetention: value);
    await _persist(_snapshot(rows, _capacity, smartRetention: value));
    _smartRetention = value;
    _entries = rows;
  });

  Future<void> append(LotteryLogEntry entry) => _queue.run(() async {
    if (entry.displayText.length > textBudget || entry.repeats < 1 || entry.repeats > 1000000 ||
        entry.mergeKey != null && (entry.mergeKey!.isEmpty || entry.mergeKey!.length > 256) ||
        entry.repeats > 1 && entry.mergeKey == null) {
      throw const FormatException('单条日志超过保留预算，原日志未修改');
    }
    // Failed event writes remain visible and are retried in the next snapshot.
    final previous = _entries.isEmpty ? null : _entries.first;
    final merge = entry.category == LotteryLogCategory.diagnostic &&
        entry.level == LotteryLogLevel.info && entry.mergeKey != null &&
        previous?.mergeKey == entry.mergeKey && previous?.level == entry.level &&
        previous?.category == entry.category && previous!.repeats + entry.repeats <= 1000000;
    final combined = merge ? LotteryLogEntry(entry.text, level: entry.level,
        category: entry.category, mergeKey: entry.mergeKey,
        repeats: previous.repeats + entry.repeats) : entry;
    // The repetition suffix also consumes the hard text budget. If it cannot
    // fit, retain the ordinary newest group instead of dropping both groups.
    final coalesce = merge && combined.displayText.length <= textBudget;
    final newest = coalesce ? combined : entry;
    _entries = _bounded([newest, ..._entries.skip(coalesce ? 1 : 0)], _capacity);
    await _persist(_snapshot(_entries, _capacity));
  });

  Future<void> setCapacity(int value) {
    if (!validCapacity(value)) throw const FormatException('日志容量须为 20–2000 的整数');
    return _queue.run(() async {
      final rows = _bounded(_entries, value);
      await _persist(_snapshot(rows, value));
      _capacity = value;
      _entries = rows;
    });
  }

  Future<void> clear() => _queue.run(() async {
    await _persist(_snapshot([], _capacity));
    _entries = [];
  });

  List<LotteryLogEntry> filter({String query = '', LotteryLogLevel? level,
    LotteryLogCategory? category}) =>
      _entries.where((entry) => entry.matches(query, level, category)).toList();

  String exportText() => _entries.map((e) => e.category == LotteryLogCategory.legacy
      ? e.displayText : '[${e.level.name}][${e.category.name}] ${e.displayText}').join('\n');
}
