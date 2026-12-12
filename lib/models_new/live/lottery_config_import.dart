import 'dart:convert';

import 'package:PiliPlus/models_new/live/lottery_config.dart';
import 'package:PiliPlus/models_new/live/lottery_reminder_settings.dart';
import 'package:PiliPlus/models_new/live/lottery_rooms.dart';
import 'package:PiliPlus/models_new/live/lottery_settings.dart';

/// An external preview, never a runtime authorization or a local recovery format.
class LotteryConfigImport {
  LotteryConfigImport._(this.config, Iterable<String> notes)
      : notes = List.unmodifiable(notes);

  final LotteryAssistantConfig config;
  final List<String> notes;

  factory LotteryConfigImport.fromJson(String text) {
    final document = jsonDecode(LotteryAssistantConfig.checkedText(text));
    if (document is Map && document['schema'] == 'bili-lottery-config') {
      return LotteryConfigImport._fromScript(document);
    }
    final config = LotteryAssistantConfig.fromMap(document);
    // Validate the normalized backup before exposing either kind of preview.
    return LotteryConfigImport._(LotteryAssistantConfig.fromJson(config.toJson()), const []);
  }

  // Names and units from HBuilder export schema v1 (checked through script 4.0.0).
  static const _numbers = {
    'giftBatteryLimit', 'randomJoinMinutes', 'urgentJoinSeconds',
    'idleRoomMinutes', 'idlePollSeconds', 'dormantPollSeconds', 'redPollSeconds',
    'pollInterval', 'readRequestGapMs', 'helpDelayMs', 'logMinLevel',
    'logDetailLimit', 'logLimit', 'recordLimit', 'endedLimit',
  };
  static const _booleans = {
    'autoJoinAnchor', 'autoJoinRedPocket', 'redEligibility', 'onlyCurrentRoom',
    'autoCloseLotteryPanel', 'autoFollow', 'autoUnfollowAfterLottery',
    'notifyBrowser', 'notifyOnlyFail', 'notifyJoined', 'notifyAward',
    'notifyFailed', 'notifyBlocked', 'notifyGiftSkipped', 'notifyFoundRed',
    'notifyFoundAnchor', 'notifyLive', 'idleRoomEnabled',
    'logEventFound', 'logEventJoin', 'logEventSkip', 'logEventRoom',
    'logRequestStart', 'logRequestEnd', 'logNetworkPoll', 'logNetworkResult',
    'logNetworkWrite', 'logResponseSummary', 'logDetailLimitEnabled',
    'logMergeRepeats', 'smartLogRetention', 'saveMemoryMode', 'enablePageSignals',
    'backgroundSleep', 'skipAwardResult', 'singleTabMode', 'autoSingleTabMode',
    'logLevelRun', 'logLevelReq', 'logLevelQueue', 'logLevelWs', 'logLevelResp',
    'ignoreGift', 'ignoreFollow', 'ignoreMedal', 'ignoreGuard', 'ignoreLevel',
    'tryUnknownRed', 'panelVisible', 'ignoreDormantRoom',
  };
  static const _mapped = {
    'rooms', 'ignoreFollow', 'ignoreMedal', 'ignoreGuard', 'ignoreLevel', 'randomJoinMinutes', 'urgentJoinSeconds', 'pollInterval', 'redPollSeconds', 'readRequestGapMs',
    'idleRoomEnabled', 'idleRoomMinutes', 'idlePollSeconds',
    'ignoreDormantRoom', 'dormantPollSeconds', 'notifyOnlyFail', 'notifyJoined',
    'notifyAward', 'notifyFailed', 'notifyFoundRed', 'notifyFoundAnchor', 'notifyLive',
    'logLimit', 'smartLogRetention',
  };

  factory LotteryConfigImport._fromScript(Map document) {
    if (document['version'] is! int || document['version'] != 1 ||
        document.keys.any((key) => !{'schema', 'version', 'exportedAt', 'config'}.contains(key))) {
      throw const FormatException('不支持的原脚本配置版本或字段');
    }
    if (document.containsKey('exportedAt') && !_finite(document['exportedAt'])) {
      throw const FormatException('原脚本导出时间无效');
    }
    final raw = document['config'];
    if (raw is! Map || raw.keys.any((key) => !_numbers.contains(key) &&
        !_booleans.contains(key) && !{'rooms', 'coordinationMode', 'floating', 'sectionOrder'}.contains(key))) {
      throw const FormatException('原脚本配置含不支持或敏感的字段');
    }
    for (final key in raw.keys) {
      if (_booleans.contains(key) && raw[key] is! bool ||
          _numbers.contains(key) && !_finite(raw[key])) {
        throw FormatException('原脚本字段 $key 类型无效');
      }
    }
    if (raw.containsKey('coordinationMode') &&
        !{'distributed', 'leader'}.contains(raw['coordinationMode']) ||
        raw.containsKey('floating') && raw['floating'] is! Map ||
        raw.containsKey('sectionOrder') && (raw['sectionOrder'] is! List ||
            (raw['sectionOrder'] as List).any((item) => item is! String))) {
      throw const FormatException('原脚本界面或协调设置无效');
    }
    final rows = raw['rooms'];
    if (rows is! List || rows.length > LotteryAssistantConfig.maxRooms) {
      throw const FormatException('原脚本房间列表无效（最多 ${LotteryAssistantConfig.maxRooms} 行）');
    }
    final rooms = <LotteryRoomConfig>[];
    final seen = <String>{};
    for (final row in rows) {
      if (row is! Map || row.keys.any((key) =>
          !{'roomId', 'name', 'anchorUid', 'enabled', 'notifyLive', 'addedAt'}.contains(key))) {
        throw const FormatException('原脚本房间含不支持的字段');
      }
      final number = row['roomId'];
      if (!_finite(number) || (number as num) <= 0 || number > 9007199254740991 ||
          number != number.roundToDouble()) {
        throw const FormatException('原脚本房间编号须为正安全整数');
      }
      final id = number.toInt().toString();
      final name = row['name'] ?? '';
      if (name is String && name.length > LotteryAssistantConfig.maxTitleLength) {
        throw const FormatException('原脚本房间标题最多支持 ${LotteryAssistantConfig.maxTitleLength} 个 UTF-16 代码单元；整份拒绝，不截断');
      }
      if (name is! String ||
          row.containsKey('enabled') && row['enabled'] is! bool ||
          row.containsKey('notifyLive') && row['notifyLive'] is! bool ||
          row.containsKey('anchorUid') && !_finite(row['anchorUid']) ||
          row.containsKey('addedAt') && !_finite(row['addedAt'])) {
        throw const FormatException('原脚本房间标题、启停或提醒值无效');
      }
      if (!seen.add(id)) throw const FormatException('原脚本房间号重复');
      rooms.add(LotteryRoomConfig(id: id, title: name,
          enabled: row['enabled'] != false, notifyLive: row['notifyLive'] == true));
    }
    final notes = <String>[
      '原脚本配置迁移：仅转换房间、启停、开播选择、检查周期、参与时间参数、关注及勋章/大航海/等级过滤和六类事件偏好及显式日志保留设置。免费展示筛选设为开启，自动参与须另行本次授权。',
      '不会迁移账号、参与记录、日志或自动参与/关注/取关/投喂授权；不恢复浏览器通知权限。保存后停止监控并关闭本次系统提醒。',
    ];
    int numeric(String source, String target, {bool minutes = false}) {
      final rule = LotteryDiscoverySettings.numericFields[target]!;
      if (!raw.containsKey(source)) return rule.initial;
      final value = (raw[source] as num) * (minutes ? 60 : 1);
      final converted = value.clamp(rule.min, rule.max).ceil();
      if (converted != value) notes.add('$source 已调整为 $converted（目标支持 ${rule.min}–${rule.max} 的整数）。');
      return converted;
    }
    final legacyMinutes = raw.containsKey('idleRoomMinutes') && !raw.containsKey('dormantPollSeconds');
    if (legacyMinutes) notes.add('旧版 idleRoomMinutes 按分钟转为秒，再按 60–600 秒范围校验调整。');
    bool flag(String key, bool initial) => raw[key] as bool? ?? initial;
    final onlyFail = flag('notifyOnlyFail', false);
    int participationNumber(String source, String target, {bool minutes = false}) {
      final rule = LotteryParticipationSettings.numericFields[target]!;
      if (!raw.containsKey(source)) return rule.initial;
      final value = (raw[source] as num) * (minutes ? 60 : 1);
      final converted = value.clamp(rule.min, rule.max).ceil();
      if (converted != value) notes.add('$source 已调整为 $converted（目标支持 ${rule.min}–${rule.max} 的整数）。');
      return converted;
    }
    if (raw.containsKey('randomJoinMinutes')) notes.add('randomJoinMinutes 按原存储单位分钟乘 60 转为秒；只迁移时间参数，不开启自动参与。');
    notes.add('关注过滤只控制是否继续核验；关闭过滤不会授权关注或参与，缺少该字段时默认忽略。');
    notes.add('勋章/大航海/等级过滤仅迁移显式布尔偏好，缺省均忽略；关闭过滤只允许显示或继续核验，不会授权身份资格或参与。');
    int? logLimit;
    if (raw.containsKey('logLimit')) {
      final source = raw['logLimit'] as num;
      // Script uses Number(value) || 300, then clamps. Its trim loop removes
      // entries while length > limit, so a fractional limit retains floor(limit).
      logLimit = (source == 0 ? 300 : source).clamp(20, 2000).floor();
      if (logLimit != source) notes.add('logLimit 按原脚本零值回退 300、范围 20–2000 和实际保留条数向下取整规则调整为 $logLimit。');
    }
    if (raw.containsKey('logLimit') || raw.containsKey('smartLogRetention')) {
      notes.add('仅迁移显式日志容量与重要日志优先偏好，缺失项保留本机当前设置；不会导入历史日志。重要日志优先使用本助手现有策略，不迁移原脚本请求/响应关联组保留机制。调小容量可能清理本机日志，调大不能恢复；日志策略单独保存，失败时配置可能已导入而日志策略未应用。');
    }
    final config = LotteryAssistantConfig(rooms: rooms, safeOnly: true, ignoreFollow: flag('ignoreFollow', true),
      logLimit: logLimit,
      smartLogRetention: raw['smartLogRetention'] as bool?,
      ignoreMedal: flag('ignoreMedal', true),
      ignoreGuard: flag('ignoreGuard', true),
      ignoreLevel: flag('ignoreLevel', true),
      participation: LotteryParticipationSettings(
        randomSeconds: participationNumber('randomJoinMinutes', 'randomSeconds', minutes: true),
        urgentSeconds: participationNumber('urgentJoinSeconds', 'urgentSeconds')),
      discovery: LotteryDiscoverySettings(
        summarySeconds: numeric('pollInterval', 'summarySeconds'),
        redSeconds: numeric('redPollSeconds', 'redSeconds'),
        readGapMs: numeric('readRequestGapMs', 'readGapMs'),
        reduceIdle: flag('idleRoomEnabled', true),
        idleAfterSeconds: numeric('idleRoomMinutes', 'idleAfterSeconds', minutes: legacyMinutes),
        idleSeconds: numeric('idlePollSeconds', 'idleSeconds'),
        reduceOffline: flag('ignoreDormantRoom', true),
        offlineSeconds: numeric('dormantPollSeconds', 'offlineSeconds'),
      ),
      reminders: LotteryReminderSettings(joined: flag('notifyJoined', !onlyFail),
        won: flag('notifyAward', !onlyFail), failed: flag('notifyFailed', true),
        foundRed: flag('notifyFoundRed', true), foundAnchor: flag('notifyFoundAnchor', false),
        live: flag('notifyLive', true)),
    );
    if (raw.containsKey('recordLimit')) {
      notes.add('recordLimit 未迁移：原脚本按容量裁剪并删除旧参与历史；本助手的记录容量是新增参与的准入上限，满后阻止新参与，调小不会删除历史、未决记录或防重凭据。两者语义不同，保留本机当前记录容量；不会导入原脚本参与记录。');
    }
    if (raw.containsKey('tryUnknownRed')) {
      notes.add('tryUnknownRed 是原脚本兼容保留字段，不再影响原脚本参与判断；本助手不迁移该字段，也不会据此开放未知红包参与。');
    }
    if (raw.containsKey('redEligibility')) {
      notes.add('redEligibility 控制原脚本的红包类型与资格过滤；关闭时允许未知条件继续参与的行为未迁移。本助手保留免费展示筛选，参与仍须严格核验并另行本次授权。');
    }
    final ignored = raw.keys.where((key) => !_mapped.contains(key)).cast<String>().toList()..sort();
    if (ignored.isNotEmpty) notes.add('本次未迁移的原脚本字段：${ignored.join('、')}。');
    // Ensure the candidate is itself a recoverable native backup.
    return LotteryConfigImport._(LotteryAssistantConfig.fromJson(config.toJson()), notes);
  }

  static bool _finite(Object? value) => value is num && value.isFinite;
}
