import 'dart:convert';
import 'package:PiliPlus/models_new/live/lottery_reminder_settings.dart';

import 'package:PiliPlus/models_new/live/lottery_log.dart';
import 'package:PiliPlus/models_new/live/lottery_rooms.dart';
import 'package:PiliPlus/models_new/live/lottery_settings.dart';

/// Portable settings only. Participation evidence and account data never belong
/// in this format. Parse the entire document before replacing any settings.
class LotteryAssistantConfig {
  LotteryAssistantConfig({
    required Iterable<LotteryRoomConfig> rooms,
    required this.safeOnly,
    this.ignoreFollow = true,
    this.ignoreMedal = true,
    this.ignoreGuard = true,
    this.ignoreLevel = true,
    this.discovery = const LotteryDiscoverySettings(),
    this.reminders = const LotteryReminderSettings(),
    this.participation = const LotteryParticipationSettings(),
    this.logLimit,
    this.smartLogRetention,
    this.recordLimit,
  }) : rooms = List.unmodifiable(rooms);

  static const format = 'pili-lottery-assistant';
  static const version = 8;
  static const maxRooms = 1000;
  // 1000 titles of 500 code units may need six JSON bytes per code unit
  // (control-character escapes), plus room fields and pretty-print overhead.
  // One bounded UTF-8 budget covers pasted text, files (including BOM), export.
  static const maxTextBytes = 4 * 1024 * 1024;
  static const maxFileBytes = maxTextBytes;
  // Legacy name retained as a code-unit fast-reject bound. The authoritative
  // document budget is maxTextBytes, checked against the UTF-8 encoding below.
  static const maxTextLength = maxTextBytes;

  static String checkedText(String text) {
    // Reject obviously oversized input before allocating its encoded bytes.
    if (text.length > maxTextLength || utf8.encode(text).length > maxTextBytes) {
      throw const FormatException('配置文本过大（最多 $maxTextBytes UTF-8 字节）');
    }
    if (text.startsWith('\uFEFF\uFEFF')) {
      throw const FormatException('配置含重复 BOM');
    }
    return text.startsWith('\uFEFF') ? text.substring(1) : text;
  }

  static Future<String> readUtf8(Stream<List<int>> source) async {
    final bytes = <int>[];
    await for (final chunk in source) {
      if (chunk.length > maxFileBytes - bytes.length) {
        throw const FormatException('配置文件过大（最多 $maxFileBytes UTF-8 字节）');
      }
      bytes.addAll(chunk);
    }
    // utf8.decode consumes one leading BOM; any remaining BOM is a duplicate.
    // Reject it here so repeated text/file normalization cannot consume more.
    final text = utf8.decode(bytes);
    if (text.startsWith('\uFEFF')) {
      throw const FormatException('配置含重复 BOM');
    }
    return checkedText(text);
  }
  static const maxTitleLength = 500;

  final List<LotteryRoomConfig> rooms;
  final bool safeOnly;
  final bool ignoreFollow;
  final bool ignoreMedal;
  final bool ignoreGuard;
  final bool ignoreLevel;
  final LotteryDiscoverySettings discovery;
  final LotteryReminderSettings reminders;
  final LotteryParticipationSettings participation;

  /// Portable import preferences only; the separate log snapshot is authoritative.
  /// Missing values (including v1–v6 backups) leave the current log policy alone.
  final int? logLimit;
  final bool? smartLogRetention;

  /// Native admission capacity preference; the record snapshot is authoritative.
  /// Missing values (including v1–v7 backups) preserve the local capacity.
  /// This never authorizes trimming pending history or deduplication evidence.
  final int? recordLimit;

  factory LotteryAssistantConfig.fromJson(String text) {
    return LotteryAssistantConfig.fromMap(jsonDecode(checkedText(text)));
  }

  static Map _header(Object? value) {
    if (value is! Map) {
      throw const FormatException('配置结构无效或含不支持的字段');
    }
    if (value['format'] != format || value['version'] is! int ||
        ((value['version'] as int) < 1 || (value['version'] as int) > version)) {
      throw const FormatException('不支持的配置格式或版本');
    }
    final keys = {'format', 'version', 'rooms', 'safeOnly',
      if (value['version'] != 1) 'discovery',
      if ((value['version'] as int) >= 3) 'reminders',
      if ((value['version'] as int) >= 4) 'participation',
      if ((value['version'] as int) >= 5) 'ignoreFollow',
      if ((value['version'] as int) >= 6) ...{'ignoreMedal', 'ignoreGuard', 'ignoreLevel'},
      if ((value['version'] as int) >= 7) ...{'logLimit', 'smartLogRetention'},
      if ((value['version'] as int) >= 8) 'recordLimit'};
    if (!_onlyKeys(value, keys)) {
      throw const FormatException('配置含不支持的字段');
    }
    if (value['version'] != 1) LotteryDiscoverySettings.fromMap(value['discovery']);
    if ((value['version'] as int) >= 3) LotteryReminderSettings.fromMap(value['reminders']);
    if ((value['version'] as int) >= 4) LotteryParticipationSettings.fromMap(value['participation']);
    if ((value['version'] as int) >= 5 && value['ignoreFollow'] is! bool) {
      throw const FormatException('关注过滤值无效');
    }
    if ((value['version'] as int) >= 6) {
      for (final key in ['ignoreMedal', 'ignoreGuard', 'ignoreLevel']) {
        if (value[key] is! bool) throw FormatException('身份过滤值 $key 无效');
      }
    }
    if (value.containsKey('logLimit') &&
        (value['logLimit'] is! int || (value['logLimit'] as int) < 20 || (value['logLimit'] as int) > 2000)) {
      throw const FormatException('日志容量须为 20–2000 的整数');
    }
    if (value.containsKey('smartLogRetention') && value['smartLogRetention'] is! bool) {
      throw const FormatException('重要日志优先偏好无效');
    }
    if (value.containsKey('recordLimit')) {
      if (value['recordLimit'] is! int) {
        throw const FormatException('记录容量须为 20–2000 的整数');
      }
      _checkedRecordLimit(value['recordLimit'] as int);
    }
    if (value['safeOnly'] is! bool || value['rooms'] is! List) {
      throw const FormatException('配置筛选值或房间列表无效');
    }
    return value;
  }

  factory LotteryAssistantConfig.fromMap(Object? value) {
    final map = _header(value);
    final rows = map['rooms'] as List;
    if (rows.length > maxRooms) {
      throw const FormatException('配置最多支持 $maxRooms 个房间');
    }
    final rooms = <LotteryRoomConfig>[];
    final seen = <String>{};
    for (final row in rows) {
      if (row is! Map || !_onlyKeys(row, {'id', 'title', 'enabled', if ((map['version'] as int) >= 3) 'notifyLive'})) {
        throw const FormatException('房间配置无效或含不支持的字段');
      }
      final id = LotteryRoomConfig.parseId(row['id']);
      final title = row['title'];
      final enabled = row['enabled'];
      if (row.containsKey('notifyLive') && row['notifyLive'] is! bool) {
        throw const FormatException('房间开播提醒选择无效');
      }
      if (title is String && title.length > maxTitleLength) {
        throw const FormatException('房间标题最多支持 $maxTitleLength 个 UTF-16 代码单元；整份拒绝，不截断');
      }
      if (id == null || title is! String || enabled is! bool) {
        throw const FormatException('房间编号、标题或启停值无效');
      }
      // Validate even duplicate rows; a malformed tail must not partially import.
      if (seen.add(id)) {
        rooms.add(LotteryRoomConfig(id: id, title: title, enabled: enabled, notifyLive: row['notifyLive'] == true));
      }
    }
    return LotteryAssistantConfig(rooms: rooms, safeOnly: map['safeOnly'] as bool, ignoreFollow: _ignoreFollow(map),
      ignoreMedal: _identityPreference(map, 'ignoreMedal'),
      ignoreGuard: _identityPreference(map, 'ignoreGuard'),
      ignoreLevel: _identityPreference(map, 'ignoreLevel'),
      logLimit: map['logLimit'] as int?,
      smartLogRetention: map['smartLogRetention'] as bool?,
      recordLimit: map['recordLimit'] as int?,
      discovery: _discovery(map), reminders: _reminders(map), participation: _participation(map));
  }

  /// Local recovery keeps legacy capacity and tolerates individual corrupt rows.
  /// External import deliberately uses the stricter [fromMap] instead.
  factory LotteryAssistantConfig.fromSaved(Object? value) {
    final map = _header(value);
    return LotteryAssistantConfig(
      rooms: LotteryRoomConfig.restore(map['rooms'], allowReminders: (map['version'] as int) >= 3),
      safeOnly: map['safeOnly'] as bool, ignoreFollow: _ignoreFollow(map),
      ignoreMedal: _identityPreference(map, 'ignoreMedal'),
      ignoreGuard: _identityPreference(map, 'ignoreGuard'),
      ignoreLevel: _identityPreference(map, 'ignoreLevel'),
      logLimit: map['logLimit'] as int?,
      smartLogRetention: map['smartLogRetention'] as bool?,
      recordLimit: map['recordLimit'] as int?,
      discovery: _discovery(map),
      reminders: _reminders(map), participation: _participation(map),
    );
  }

  static LotteryDiscoverySettings _discovery(Map value) => value['version'] == 1
      ? const LotteryDiscoverySettings() : LotteryDiscoverySettings.fromMap(value['discovery']);

  static LotteryReminderSettings _reminders(Map value) => (value['version'] as int) >= 3
      ? LotteryReminderSettings.fromMap(value['reminders']) : const LotteryReminderSettings();

  static bool _ignoreFollow(Map value) => (value['version'] as int) >= 5 ? value['ignoreFollow'] as bool : true;

  static bool _identityPreference(Map value, String key) =>
      (value['version'] as int) >= 6 ? value[key] as bool : true;

  static LotteryParticipationSettings _participation(Map value) => (value['version'] as int) >= 4
      ? LotteryParticipationSettings.fromMap(value['participation']) : const LotteryParticipationSettings();

  static bool _onlyKeys(Map value, Set<String> keys) =>
      value.keys.every((key) => key is String && keys.contains(key));

  static int _checkedLogLimit(int value) {
    if (value < 20 || value > 2000) {
      throw const FormatException('日志容量须为 20–2000 的整数');
    }
    return value;
  }

  static int _checkedRecordLimit(int value) {
    if (value < 20 || value > 2000) {
      throw const FormatException('记录容量须为 20–2000 的整数');
    }
    return value;
  }

  Map<String, Object> toMap() => {
    'format': format, 'version': version, 'safeOnly': safeOnly,
    'discovery': LotteryDiscoverySettings.fromMap(discovery.toMap()).toMap(),
    'reminders': reminders.toMap(),
    'participation': LotteryParticipationSettings.fromMap(participation.toMap()).toMap(),
    'ignoreFollow': ignoreFollow,
    'ignoreMedal': ignoreMedal,
    'ignoreGuard': ignoreGuard,
    'ignoreLevel': ignoreLevel,
    if (logLimit != null) 'logLimit': _checkedLogLimit(logLimit!),
    if (smartLogRetention != null) 'smartLogRetention': smartLogRetention!,
    if (recordLimit != null) 'recordLimit': _checkedRecordLimit(recordLimit!),
    'rooms': [for (final room in rooms) {
      'id': room.id, 'title': room.title, 'enabled': room.enabled, 'notifyLive': room.notifyLive,
    }],
  };

  String toJson() {
    // Do not export a document that this version could not import itself.
    final validated = LotteryAssistantConfig.fromMap(toMap());
    final text = const JsonEncoder.withIndent('  ').convert(validated.toMap());
    return checkedText(text);
  }
}

/// Reads local settings without exposing storage/parse failures to the page.
/// A failed primary read must never be mistaken for an absent primary value.
class LotteryConfigRecovery {
  LotteryConfigRecovery({
    required Object? Function() readConfig,
    required Object? Function() readRooms,
    required Object? Function() readSafeOnly,
  }) {
    try {
      final saved = readConfig();
      if (saved != null) {
        final config = LotteryAssistantConfig.fromSaved(saved);
        _checkRooms((saved as Map)['rooms']);
        _config = config;
      } else {
        final rooms = readRooms();
        final safeOnly = readSafeOnly();
        _checkRooms(rooms);
        if (safeOnly != null && safeOnly is! bool) {
          throw const FormatException('旧配置筛选值无效');
        }
        _config = LotteryAssistantConfig(
          rooms: LotteryRoomConfig.restore(rooms), safeOnly: safeOnly == true,
        );
      }
    } catch (_) {
      _storageError = recoveryError;
    }
  }

  // Keep historical missing optional fields, duplicate/canonical ids and large
  // titles/lists, but never permit a subsequent save to erase malformed rows.
  static void _checkRooms(Object? value) {
    if (value == null) return; // An absent legacy list is normal.
    if (value is! List) throw const FormatException('保存的房间列表无效');
    for (final row in value) {
      if (row is! Map || LotteryRoomConfig.parseId(row['id']) == null ||
          row.containsKey('title') && row['title'] is! String ||
          row.containsKey('enabled') && row['enabled'] is! bool ||
          row.containsKey('notifyLive') && row['notifyLive'] is! bool) {
        throw const FormatException('保存的房间行无效');
      }
    }
  }

  static const recoveryError = '配置存储读取失败或数据损坏，已暂停保存；请重新打开页面重试，或预览并确认导入备份替换原配置';
  LotteryAssistantConfig _config = LotteryAssistantConfig(rooms: [], safeOnly: false);
  LotteryAssistantConfig get config => _config;
  String? _storageError;
  String? get storageError => _storageError;
  bool get blockWrites => _storageError != null;

  void _replaced(LotteryAssistantConfig config) {
    _config = config;
    _storageError = null;
  }
}

/// Both ordinary edits and imports write a single ordered settings snapshot.
/// Import callers replace their in-memory state only in [afterWrite].
class LotteryConfigPersistence {
  LotteryConfigPersistence({required this.write, this.recovery});

  final Future<void> Function(Map<String, Object> snapshot) write;
  final LotteryConfigRecovery? recovery;
  final _queue = LotteryWriteQueue();

  Future<void> save(LotteryAssistantConfig config, {
    void Function()? afterWrite,
    bool replaceUnrecoverable = false,
  }) {
    final snapshot = config.toMap();
    // Capture the gate at submission too: an ordinary edit queued behind a
    // confirmed replacement must not overwrite it with the fallback defaults.
    final blockedAtSubmission = recovery?.blockWrites == true;
    return _queue.run(() async {
      if (!replaceUnrecoverable &&
          (blockedAtSubmission || recovery?.blockWrites == true)) {
        throw StateError(LotteryConfigRecovery.recoveryError);
      }
      await write(snapshot);
      if (replaceUnrecoverable) recovery?._replaced(config);
      afterWrite?.call();
    });
  }
}
