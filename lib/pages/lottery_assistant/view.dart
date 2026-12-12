import 'package:PiliPlus/models_new/live/lottery_discovery.dart';
import 'package:PiliPlus/models_new/live/lottery_activity.dart';
import 'package:PiliPlus/models_new/live/lottery_settings.dart';
import 'package:PiliPlus/models_new/live/lottery_reminder.dart';
import 'package:PiliPlus/models_new/live/lottery_notification_client.dart';
import 'package:PiliPlus/models_new/live/lottery_notification_feedback.dart';
import 'package:PiliPlus/services/lottery_notifications.dart';
import 'package:PiliPlus/models_new/live/lottery_reminder_settings.dart';
import 'dart:async';
import 'dart:math' show Random;
import 'package:PiliPlus/models_new/live/lottery_automation.dart';
import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_action_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_candidate.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_automation.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_executor.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_policy.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_join_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_action_records.dart';
import 'package:PiliPlus/models_new/live/lottery_records.dart';
import 'package:PiliPlus/models_new/live/lottery_diagnostics.dart';
import 'dart:convert' show utf8;

import 'package:PiliPlus/common/widgets/flutter/list_tile.dart';
import 'package:PiliPlus/common/widgets/scaffold/simple_scaffold.dart';
import 'package:PiliPlus/http/live.dart';
import 'package:PiliPlus/http/live_lottery.dart';
import 'package:PiliPlus/models_new/live/live_room_info_h5/data.dart';
import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_eligibility.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:PiliPlus/models_new/live/lottery_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_log_book.dart';
import 'package:PiliPlus/models_new/live/lottery_lifecycle.dart';
import 'package:PiliPlus/models_new/live/lottery_rooms.dart';
import 'package:PiliPlus/models_new/live/lottery_monitor.dart';
import 'package:PiliPlus/models_new/live/lottery_config.dart';
import 'package:PiliPlus/models_new/live/lottery_config_import.dart';
import 'package:PiliPlus/models_new/live/lottery_result_poll.dart';
import 'package:PiliPlus/models_new/live/lottery_owner.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_utils.dart';
import 'package:PiliPlus/utils/utils.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart' hide ListTile;

final _pageCoordinator = LotteryPageCoordinator();
final _notificationDelivery = LotteryReminderDelivery();

const String _configKey = 'lotteryAssistantConfig';
// Legacy keys are read only when no consolidated snapshot exists.
const String _roomsKey = 'lotteryAssistantRooms';
const String _logsKey = 'lotteryAssistantLogs';
const String _diagnosticsKey = 'lotteryAssistantDiagnostics';
const String _safeOnlyKey = 'lotteryAssistantSafeOnly';
const String _participationsKey = 'lotteryAssistantParticipations';
const String _actionLedgerKey = 'lotteryAssistantActionLedger';
const String _followReferencesKey = 'lotteryAssistantFollowReferences';

class _LotteryRoom {
  _LotteryRoom({
    required this.id,
    this.title = '',
    bool enabled = true,
    this.notifyLive = false,
    LotteryDiscoverySettings settings = const LotteryDiscoverySettings(),
  }) : runState = LotteryRoomRunState(enabled: enabled) { configureDiscovery(settings); }

  bool notifyLive;
  final liveReminder = LotteryLiveReminder();
  final LotteryRoomRunState runState;
  bool get enabled => runState.enabled;
  final String id;
  String title;
  String status = '待检查';
  DateTime? lastChecked;
  List<LiveLottery> lotteries = [];
  String? lotteryError;
  late LotteryDiscoverySettings _settings;
  late LotteryDiscoverySource<String> titleSource;
  late LotteryDiscoverySource<List<LiveLottery>> summarySource;
  late LotteryDiscoverySource<List<LiveLottery>> redSource;
  late LotteryDiscoverySource<LotteryLiveObservation> liveSource;
  late LotteryRoomActivity activity;
  final warnings = LotteryDiscoveryWarnings();
  void configureDiscovery(LotteryDiscoverySettings settings) {
    warnings.reset();
    liveReminder.reset();
    _settings = settings;
    titleSource = LotteryDiscoverySource<String>(const Duration(minutes: 5));
    summarySource = LotteryDiscoverySource<List<LiveLottery>>(Duration(seconds: settings.summarySeconds));
    redSource = LotteryDiscoverySource<List<LiveLottery>>(Duration(seconds: settings.redSeconds));
    liveSource = LotteryDiscoverySource<LotteryLiveObservation>(const Duration(minutes: 5));
    activity = LotteryRoomActivity(
      reduceIdle: settings.reduceIdle, reduceOffline: settings.reduceOffline,
      idleAfter: Duration(seconds: settings.idleAfterSeconds),
      idleInterval: Duration(seconds: settings.idleSeconds),
      offlineInterval: Duration(seconds: settings.offlineSeconds),
    );
  }
  void resetDiscovery() {
    titleSource.reset(); summarySource.reset(); redSource.reset();
    liveSource.reset(); activity.reset(); warnings.reset(); liveReminder.reset();
  }
  bool discoveryDue(DateTime now) => activity.allowsCheck(now) &&
      (titleSource.due(now) || summarySource.due(now) || redSource.due(now) || liveSource.due(now));

  Iterable<LiveLottery> visibleLotteries({required bool safeOnly,
      required LotteryEligibilityPreferences preferences}) => lotteries.where(
    (item) => item.visibleWithIdentityFilters(safeOnly: safeOnly, preferences: preferences));

  String summary({bool safeOnly = false,
      LotteryEligibilityPreferences preferences = const LotteryEligibilityPreferences()}) {
    final visible = visibleLotteries(safeOnly: safeOnly, preferences: preferences).toList();
    final lines = <String>['房间号 $id · ${enabled ? status : "已停用"}'];
    final liveStatus = activity.observation?.freshStatus(DateTime.now());
    lines.add(switch (liveStatus) { 1 => '直播状态：直播中', 0 => '直播状态：未开播',
      2 => '直播状态：轮播中', _ => '直播状态：待确认' });
    if (enabled && activity.frequency != LotteryRoomFrequency.normal) {
      lines.add(activity.frequency == LotteryRoomFrequency.offline
          ? '未开播低频复查：${_settings.offlineSeconds} 秒' : '闲置低频复查：${_settings.idleSeconds} 秒');
    }
    if (lastChecked != null) {
      lines.add('最近检查：${lastChecked!.toLocal().toString().substring(0, 16)}');
    }
    if (lotteryError != null) lines.add('活动查询错误：$lotteryError');
    for (final lottery in visible) {
      final state = lottery.expired
          ? '已结束'
          : lottery.endsAt == null
          ? '结束时间待确认'
          : '未结束';
      lines.add('${lottery.kind} · $state：${lottery.prize}（${lottery.requirement}）');
      final safety = lottery.joinSafety == true
          ? '免费字段筛选通过（非官方确认）'
          : lottery.joinSafety == false
          ? '不符合免费条件'
          : '资格未知';
      lines.add('资格判断：$safety · ${lottery.joinSafetyReason ?? "暂无说明"}');
      if (lottery.identityDiagnosticText case final diagnostic?) lines.add(diagnostic);
      if (lottery.endsAt != null) {
        lines.add('结束：${lottery.endsAt!.toLocal().toString().substring(0, 16)}');
      }
    }
    lines.add('展示筛选：显示 ${visible.length} 项，隐藏 ${lotteries.length - visible.length} 项（免费筛选${safeOnly ? "开启" : "关闭"}，并应用身份过滤；仅筛选展示）');
    return lines.join('\n');
  }

}

class LotteryAssistantPage extends StatefulWidget {
  const LotteryAssistantPage({super.key, this.notificationClient});

  /// Optional host dependency, captured once for this State's lifetime.
  /// Omitting it uses the platform client; it grants no business action access.
  final LotteryNotificationClient? notificationClient;

  @override
  State<LotteryAssistantPage> createState() => _LotteryAssistantPageState();
}

class _LotteryAssistantPageState extends State<LotteryAssistantPage>
    with WidgetsBindingObserver {
  final TextEditingController _roomController = TextEditingController();
  final TextEditingController _configController = TextEditingController();
  LotteryAssistantConfig? _pendingConfig;
  List<String> _migrationNotes = const [];
  String? _previewText;
  String? _configError;
  bool _importing = false;
  bool _exportingLogs = false;
  bool _configFileBusy = false;
  final List<_LotteryRoom> _rooms = [];
  late final LotteryLogBook _logBook;
  late final LotteryDiagnostics _diagnostics;
  List<LotteryLogEntry> get _logs => _logBook.entries;
  final _logCapacityInput = TextEditingController();
  String _logQuery = '';
  bool _allRecordAccounts = false;
  String _recordSearch = '';
  String? _recordKind;
  LotteryParticipationState? _recordState;
  int _recordPage = 0;
  bool _recordFileBusy = false;
  bool _recordClearBusy = false;
  final _recordCapacityInput = TextEditingController();
  bool _recordCapacityBusy = false;
  String? _recordStorageError;
  String? _recordCapacityError;
  LotteryLogLevel? _logLevel;
  LotteryLogCategory? _logCategory;
  int _logPage = 0;
  bool _logSettingsBusy = false;
  bool get _logMutationBlocked => _logSettingsBusy || _importing || _configFileBusy;
  String? _logError;
  final List<LotteryParticipation> _participations = [];
  late final LotterySession _session;
  late final LotteryActionLedger _actionLedger;
  late final LotteryFollowReferences _followReferences;
  LotteryActionGrant? _followGrant;
  int _followGeneration = 0;
  bool _ignoreFollow = true;
  bool _ignoreMedal = true;
  bool _ignoreGuard = true;
  bool _ignoreLevel = true;
  LotteryEligibilityPreferences get _identityPreferences => LotteryEligibilityPreferences(
    ignoreMedal: _ignoreMedal, ignoreGuard: _ignoreGuard, ignoreLevel: _ignoreLevel);

  bool _hasIdentityRequirement(LiveLottery lottery) => switch (lottery.identityCondition?.kind) {
    LotteryEligibilityKind.medal || LotteryEligibilityKind.guard || LotteryEligibilityKind.level => true,
    _ => false,
  };
  bool _followPreparing = false;
  String? _followStatus;
  int? _followStatusRevision;
  bool Function()? _followJoinAuthorization;
  int _followJoinGeneration = 0;

  bool get _followJoinAuthorized {
    try { return _followJoinAuthorization?.call() == true; }
    catch (_) { return false; }
  }

  void _stopFollowJoinAuthorization() {
    _followJoinGeneration++;
    _followJoinAuthorization = null;
  }

  void _setFollowJoinAuthorization(bool enabled) {
    _stopFollowJoinAuthorization();
    _followStatus = null;
    _followStatusRevision = null;
    if (!enabled) { setState(() {}); return; }
    if (!_actionAllowed() || _configFileBusy || _ignoreFollow || _session.busy ||
        _followPreparing ||
        _recordStorageError != null || _actionLedger.storageFailed ||
        _followReferences.storageFailed) {
      SmartDialog.showToast('请先登录、关闭忽略关注条件并等待操作结束；参与账本与关注引用须可用');
      setState(() {});
      return;
    }
    final account = Accounts.main;
    final revision = Accounts.mainRevision;
    final lease = _owner;
    final action = _actionGeneration;
    final generation = _followJoinGeneration;
    _followJoinAuthorization = () => mounted && lease != null && identical(lease, _owner) &&
      _foreground && !_importing && !_configFileBusy && !_ignoreFollow &&
      generation == _followJoinGeneration && _lifecycle.allowsAction(action) &&
      identical(account, Accounts.main) && revision == Accounts.mainRevision && account.isLogin;
    setState(() {});
  }

  late var _followQueue = LotteryFollowAutomationQueue(
    chooseDelay: (max) => _autoRandom.nextInt(max + 1));
  LotteryFollowDiscoveryBudget _followDiscovery = LotteryFollowDiscoveryBudget();
  final _followTaskRooms = <String, ({_LotteryRoom room, int generation})>{};
  Timer? _followTimer;
  bool _autoFollow = false;
  bool _followTickRunning = false;

  void _stopAutoFollow() {
    _autoFollow = false;
    _followTimer?.cancel();
    _followTimer = null;
    _followQueue.disarm();
    _followTaskRooms.clear();
  }

  void _setAutoFollow(bool enabled) {
    _stopAutoFollow();
    final grant = _followGrant;
    if (!enabled) { setState(() {}); return; }
    if (!_monitoring || !_actionAllowed() || _configFileBusy || _ignoreFollow ||
        _session.busy || _followPreparing || _followTickRunning ||
        grant?.isCurrent() != true || _recordStorageError != null ||
        _actionLedger.storageFailed || _followReferences.storageFailed) {
      SmartDialog.showToast('请先开启定时检查并允许本次关注，等待操作结束且账本可用');
      setState(() {});
      return;
    }
    // Each automatic run consumes a distinct grant; restarting revokes the
    // previous manual/follow-join permissions and needs deliberate regranting.
    _setFollowAuthorization(true);
    _followQueue.arm(_followGrant!);
    _followDiscovery = LotteryFollowDiscoveryBudget();
    setState(() => _autoFollow = true);
    _followTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      unawaited(_tickAutoFollow());
    });
    unawaited(_tickAutoFollow());
  }

  bool _followRecorded(String key) => _actionLedger.entries.any((entry) => entry.plan.key == key);

  _LotteryRoom? _followTaskRoom(LotteryFollowAutomationTask task) {
    final at = DateTime.now();
    final origin = _followTaskRooms[task.key];
    if (origin == null || !origin.room.runState.allows(origin.generation)) return null;
    for (final room in _rooms) {
      if (!identical(origin.room, room)) continue;
      if (int.tryParse(room.id) == task.requestedRoomId && room.enabled &&
          room.lotteryError == null &&
          room.activity.observation?.roomIdentity?.canonicalFor(task.requestedRoomId, at) == task.plan.roomId &&
          room.lotteries.any((item) => item.kind == task.plan.lotteryKind && item.id == task.plan.lotteryId &&
            item.endsAt != null && item.endsAt!.isAfter(at))) return room;
    }
    return null;
  }

  Future<void> _tickAutoFollow() async {
    if (!_autoFollow || _followTickRunning) return;
    if (!_followQueue.authorized) {
      _stopFollowAuthorization();
      if (mounted) setState(() {});
      return;
    }
    final grant = _followGrant!;
    bool authorizationCurrent() => mounted && _autoFollow && identical(grant, _followGrant) &&
      grant.isCurrent() && _monitoring && _owner != null && _foreground && !_importing &&
      Accounts.main.isLogin && Accounts.main.mid > 0 && !_configFileBusy &&
      !_ignoreFollow && _recordStorageError == null && !_actionLedger.storageFailed &&
      !_followReferences.storageFailed;
    bool allowed() => authorizationCurrent() && !_checking;
    if (!authorizationCurrent()) { _stopFollowAuthorization(); if (mounted) setState(() {}); return; }
    if (_checking || _session.busy || _followPreparing) return;
    _followTickRunning = true;
    try {
      _followQueue.retain((task) => _followTaskRoom(task) != null);
      // Discovery pauses dispatch without revoking the user's run grant.
      await _followQueue.run(now: DateTime.now, allowed: authorizationCurrent,
        busy: () => _checking || _session.busy || _followPreparing,
        actionRecorded: _followRecorded, participated: _automationRecorded,
        dispatch: (task, capturedGrant, current) async {
          final room = _followTaskRoom(task);
          if (room == null || !identical(capturedGrant, grant)) return;
          final lottery = room.lotteries.firstWhere((item) =>
            item.kind == task.plan.lotteryKind && item.id == task.plan.lotteryId);
          await _runFollow(room, lottery, expectedTask: task,
            automationAllowed: () => current() && !_checking && identical(_followTaskRoom(task), room));
        },
        onError: (task, error) => _appendLog('自动关注 ${task.plan.lotteryId} 已停止：$error',
          category: LotteryLogCategory.participation, level: LotteryLogLevel.warning));
      if (!allowed() || _session.busy || _followPreparing ||
          !_followDiscovery.ready(DateTime.now())) return;
      final actionKeys = _actionLedger.entries.map((entry) => entry.plan.key).toSet();
      final participationKeys = _session.records.map((record) => record.key).toSet();
      // One read candidate per tick, five seconds between reservations, and
      // at most 200 reads per run, including failures. Never retry a failed read.
      for (final room in _rooms.where((room) => room.enabled && room.lotteryError == null)) {
        final requested = int.tryParse(room.id);
        final canonical = requested == null ? null :
          room.activity.observation?.roomIdentity?.canonicalFor(requested, DateTime.now());
        if (canonical == null) continue;
        for (final lottery in room.lotteries.take(200)) {
          if (!{'天选', '人气红包'}.contains(lottery.kind) || lottery.joinSafety == true || lottery.endsAt == null ||
              !lottery.endsAt!.isAfter(DateTime.now().add(const Duration(seconds: 3))) ||
              participationKeys.contains('${grant.accountId}:$canonical:${lottery.kind}:${lottery.id}') ||
              actionKeys.contains('${grant.accountId}:$canonical:${lottery.kind}:${lottery.id}:follow')) continue;
          if (!_followDiscovery.reserveCandidate('$canonical:${lottery.kind}:${lottery.id}', lottery, DateTime.now())) continue;
          final roomGeneration = room.runState.generation;
          bool candidateAllowed() => allowed() && _rooms.contains(room) &&
            room.runState.allows(roomGeneration);
          try {
            final transport = LiveLotteryHttp(account: Accounts.main);
            final ({LotteryActionPlan plan, LotteryFollowJoinTarget target}) candidate;
            if (lottery.kind == '天选') {
              candidate = (plan: await LotteryFollowCandidate.loadAnchor(accountId: grant.accountId,
                requestedRoomId: requested!, lotteryId: lottery.id, transport: transport,
                allowed: candidateAllowed, now: DateTime.now), target: LotteryFollowJoinTarget.anchor);
            } else {
              candidate = await LotteryFollowCandidate.loadRedPocket(accountId: grant.accountId,
                requestedRoomId: requested!, lotteryId: lottery.id, transport: transport,
                allowed: candidateAllowed, now: DateTime.now);
            }
            final plan = candidate.plan;
            if (candidateAllowed()) {
              final result = _followQueue.offer(requestedRoomId: requested, plan: plan, target: candidate.target,
                enabled: true, now: DateTime.now(), actionRecorded: _followRecorded,
                participated: _automationRecorded);
              if (result == LotteryFollowQueueOffer.queued || result == LotteryFollowQueueOffer.updated) {
                _followTaskRooms[plan.key] = (room: room, generation: roomGeneration);
              }
            }
          } catch (error) {
            if (candidateAllowed()) _appendLog('${lottery.kind} ${lottery.id} 自动关注候选读取已停止：$error',
              category: LotteryLogCategory.participation, level: LotteryLogLevel.warning);
          }
          return;
        }
      }
    } catch (error) {
      if (allowed() && _schedulerWarnings.shouldReport('follow', DateTime.now())) {
        _appendLog('自动关注调度异常：$error', category: LotteryLogCategory.participation, level: LotteryLogLevel.warning);
      }
    } finally {
      _followTickRunning = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _setIgnoreFollow(bool value) async {
    if (_rejectConfigWriteDuringRecovery()) return;
    if (!mounted || !_foreground || _owner == null || _importing || _configFileBusy ||
        _checking || _session.busy || _followPreparing) return;
    final current = _currentConfig;
    final candidate = LotteryAssistantConfig(rooms: current.rooms,
      safeOnly: current.safeOnly, ignoreFollow: value,
      ignoreMedal: current.ignoreMedal, ignoreGuard: current.ignoreGuard,
      ignoreLevel: current.ignoreLevel, discovery: current.discovery,
      reminders: current.reminders, participation: current.participation,
      logLimit: current.logLimit, smartLogRetention: current.smartLogRetention, recordLimit: current.recordLimit);
    // A preference change revokes in-flight grants even if persistence fails.
    _stopAutomation(reason: '关注过滤保存已开始');
    setState(() => _importing = true);
    try {
      await _owner!.run(() => _configPersistence.save(candidate, afterWrite: () {
        if (mounted) setState(() => _ignoreFollow = value);
      }));
    } catch (error) {
      if (mounted) {
        _appendLog('关注过滤保存失败，保留原设置：$error', category: LotteryLogCategory.settings,
          level: LotteryLogLevel.error);
        if (_foreground) SmartDialog.showToast('关注过滤保存失败，保留原设置');
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _setIdentityPreference(LotteryEligibilityKind kind, bool value) async {
    if (_rejectConfigWriteDuringRecovery()) return;
    if (!mounted || !_foreground || _owner == null || _importing || _configFileBusy ||
        _checking || _session.busy || _followPreparing) return;
    final current = _currentConfig;
    final candidate = LotteryAssistantConfig(rooms: current.rooms,
      safeOnly: current.safeOnly, ignoreFollow: current.ignoreFollow,
      ignoreMedal: kind == LotteryEligibilityKind.medal ? value : current.ignoreMedal,
      ignoreGuard: kind == LotteryEligibilityKind.guard ? value : current.ignoreGuard,
      ignoreLevel: kind == LotteryEligibilityKind.level ? value : current.ignoreLevel,
      discovery: current.discovery, reminders: current.reminders,
      participation: current.participation,
      logLimit: current.logLimit, smartLogRetention: current.smartLogRetention, recordLimit: current.recordLimit);
    // Failed persistence keeps old preferences, but never restores revoked grants.
    _stopAutomation(reason: '身份过滤保存已开始');
    setState(() => _importing = true);
    try {
      await _owner!.run(() => _configPersistence.save(candidate, afterWrite: () {
        if (mounted) setState(() {
          _ignoreMedal = candidate.ignoreMedal;
          _ignoreGuard = candidate.ignoreGuard;
          _ignoreLevel = candidate.ignoreLevel;
        });
      }));
    } catch (error) {
      if (mounted) {
        _appendLog('身份过滤保存失败，保留原设置：$error', category: LotteryLogCategory.settings,
          level: LotteryLogLevel.error);
        if (_foreground) SmartDialog.showToast('身份过滤保存失败，保留原设置；本次许可保持撤销');
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  void _stopFollowAuthorization() {
    _stopAutoFollow();
    _stopFollowJoinAuthorization();
    _followGeneration++;
    _followGrant = null;
    _followStatus = null;
    _followStatusRevision = null;
  }

  void _setFollowAuthorization(bool enabled) {
    _stopFollowAuthorization();
    if (!enabled) { setState(() {}); return; }
    if (!_actionAllowed() || _configFileBusy || _ignoreFollow || _session.busy ||
        _followPreparing || _recordStorageError != null || _actionLedger.storageFailed ||
        _followReferences.storageFailed) {
      setState(() => _followStatus = '请先登录、允许关注条件并等待操作结束；账本与关注引用须可用');
      return;
    }
    final account = Accounts.main;
    final revision = Accounts.mainRevision;
    final generation = _followGeneration;
    final action = _actionGeneration;
    final lease = _owner;
    _followGrant = LotteryActionGrant(accountId: account.mid,
      runId: 'follow_${DateTime.now().microsecondsSinceEpoch}_$generation', follow: true,
      isCurrent: () => mounted && identical(lease, _owner) && lease != null &&
        _foreground && !_importing && !_configFileBusy && !_ignoreFollow &&
        generation == _followGeneration && _lifecycle.allowsAction(action) &&
        identical(account, Accounts.main) && revision == Accounts.mainRevision &&
        account.isLogin);
    setState(() => _followStatus = '账号 ${account.mid} 本次允许关注；可逐项执行或另开自动关注。参与须另开独立许可，停止、后台或配置替换后均需重新允许。');
  }

  Future<void> _runExistingFollowJoin(_LotteryRoom room, LiveLottery lottery) async {
    final lease = _owner;
    final authorization = _followJoinAuthorization;
    final generation = _followJoinGeneration;
    if (lease == null || authorization == null || !_followJoinAuthorized ||
        _ignoreFollow || _followPreparing || _session.busy || !_actionAllowed() ||
        _configFileBusy || _recordStorageError != null || _followReferences.storageFailed ||
        !{'天选', '人气红包'}.contains(lottery.kind) ||
        !room.enabled || !_rooms.contains(room)) return;
    final account = Accounts.main;
    final revision = Accounts.mainRevision;
    final action = _actionGeneration;
    final roomGeneration = room.runState.generation;
    final transport = LiveLotteryHttp(account: account);
    bool allowed() => mounted && identical(lease, _owner) &&
      identical(authorization, _followJoinAuthorization) &&
      generation == _followJoinGeneration && authorization() &&
      _lifecycle.allowsAction(action) && _actionAllowed() && !_configFileBusy &&
      !_ignoreFollow && identical(account, Accounts.main) &&
      revision == Accounts.mainRevision && transport.isCurrent &&
      _rooms.contains(room) && room.runState.allows(roomGeneration);
    if (!allowed()) return;
    setState(() {
      _followPreparing = true;
      _followStatusRevision = revision;
      _followStatus = '正在核验已有关注与独立参与资格…';
    });
    try {
      final record = await lease.run(() async {
        final ({LotteryActionPlan plan, LotteryFollowJoinTarget target}) candidate;
        if (lottery.kind == '天选') {
          candidate = (plan: await LotteryFollowCandidate.loadAnchor(accountId: account.mid,
            requestedRoomId: int.parse(room.id), lotteryId: lottery.id,
            transport: transport, allowed: allowed, now: DateTime.now),
            target: LotteryFollowJoinTarget.anchor);
        } else {
          candidate = await LotteryFollowCandidate.loadRedPocket(accountId: account.mid,
            requestedRoomId: int.parse(room.id), lotteryId: lottery.id,
            transport: transport, allowed: allowed, now: DateTime.now);
        }
        if (!allowed()) throw StateError('本次已有关注参与已取消');
        final plan = candidate.plan;
        final gateway = LotteryFollowJoinGateway(accountId: account.mid, plan: plan,
          target: candidate.target, transport: transport, relations: transport,
          references: _followReferences, isCurrent: () => transport.isCurrent &&
            identical(account, Accounts.main) && revision == Accounts.mainRevision,
          authorized: allowed, now: DateTime.now, ignoreFollow: _ignoreFollow);
        return _session.join(gateway: gateway, roomId: plan.roomId,
          expectedCanonicalRoomId: plan.roomId,
          expected: LiveLottery(id: plan.lotteryId, kind: plan.lotteryKind,
            prize: lottery.prize, requirement: lottery.requirement, endsAt: plan.endsAt),
          allowed: allowed);
      });
      // A late receipt is already persisted by the captured-account session.
      if (allowed()) {
        setState(() => _followStatus = '已有关注参与：${record.stateText}；${record.message}；未执行关注或取关。');
        _appendLog('${lottery.kind} ${lottery.id} 已有关注独立参与：${record.stateText}；${record.message}',
          category: LotteryLogCategory.participation,
          level: record.confirmedJoined ? LotteryLogLevel.success : LotteryLogLevel.warning);
      }
    } catch (error) {
      if (allowed()) setState(() => _followStatus = '已有关注参与已停止：$error；不会自动关注或重发。');
    } finally {
      _followPreparing = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _runFollow(_LotteryRoom room, LiveLottery lottery, {
    LotteryFollowAutomationTask? expectedTask, bool Function()? automationAllowed,
  }) async {
    final grant = _followGrant;
    final lease = _owner;
    if (grant == null || lease == null || _ignoreFollow || _followPreparing ||
        _session.busy || !_actionAllowed() || _configFileBusy ||
        _recordStorageError != null || _actionLedger.storageFailed ||
        _followReferences.storageFailed || !{'天选', '人气红包'}.contains(lottery.kind) ||
        !room.enabled || !_rooms.contains(room)) return;
    final account = Accounts.main;
    final revision = Accounts.mainRevision;
    final generation = _followGeneration;
    final action = _actionGeneration;
    final roomGeneration = room.runState.generation;
    final transport = LiveLotteryHttp(account: account);
    bool allowed() => mounted && identical(lease, _owner) &&
      identical(grant, _followGrant) && generation == _followGeneration &&
      _lifecycle.allowsAction(action) && _actionAllowed() && !_configFileBusy &&
      !_ignoreFollow && identical(account, Accounts.main) &&
      revision == Accounts.mainRevision && transport.isCurrent && grant.isCurrent() &&
      _rooms.contains(room) && room.runState.allows(roomGeneration) &&
      (automationAllowed?.call() ?? true);
    if (!allowed()) return;
    // Capture BEFORE the first asynchronous read. Enabling participation later,
    // or disabling and re-enabling it, cannot authorize this in-flight follow.
    final joinAuthorization = _followJoinAuthorization;
    final joinGeneration = _followJoinGeneration;
    bool joinAllowed() => allowed() && joinAuthorization != null &&
      identical(joinAuthorization, _followJoinAuthorization) &&
      joinGeneration == _followJoinGeneration && joinAuthorization();
    LotteryParticipation? participation;
    Object? participationError;
    setState(() { _followPreparing = true; _followStatus = '正在读取新鲜活动身份与关注目标…'; });
    try {
      final entry = await lease.run(() async {
        final ({LotteryActionPlan plan, LotteryFollowJoinTarget target}) candidate;
        if (lottery.kind == '天选') {
          candidate = (plan: await LotteryFollowCandidate.loadAnchor(accountId: account.mid,
            requestedRoomId: int.parse(room.id), lotteryId: lottery.id,
            transport: transport, allowed: allowed, now: DateTime.now),
            target: LotteryFollowJoinTarget.anchor);
        } else {
          candidate = await LotteryFollowCandidate.loadRedPocket(accountId: account.mid,
            requestedRoomId: int.parse(room.id), lotteryId: lottery.id,
            transport: transport, allowed: allowed, now: DateTime.now);
        }
        final plan = candidate.plan;
        if (!allowed()) throw StateError('本次关注已取消');
        if (expectedTask != null && !expectedTask.matchesFreshPlan(plan, freshTarget: candidate.target)) {
          throw StateError('自动关注候选身份、目标或截止已变化，停止本项且不自动重试');
        }
        final clock = LotteryFollowClock(now: DateTime.now);
        final gateway = LotteryActionGateway(accountId: account.mid,
          transport: transport, isCurrent: () => transport.isCurrent, now: clock.sample);
        final executor = LotteryFollowExecutor(session: _session, actions: _actionLedger,
          references: _followReferences, now: clock.sample);
        final followed = await executor.follow(plan: plan, grant: grant, allowed: allowed,
          checkActivity: (guarded) => switch (candidate.target) {
            LotteryFollowJoinTarget.anchor => gateway.checkAnchorFollow(plan, lotteries: transport,
              allowed: guarded, ignoreFollow: _ignoreFollow),
            LotteryFollowJoinTarget.redPocketAnchor => gateway.checkRedPocketAnchorFollow(plan,
              lotteries: transport, allowed: guarded, ignoreFollow: _ignoreFollow),
            LotteryFollowJoinTarget.redPocketSender => gateway.checkRedPocketSenderFollow(plan,
              lotteries: transport, allowed: guarded, ignoreFollow: _ignoreFollow),
          },
          readRelation: (guarded) => gateway.relation(plan.targetUid, allowed: guarded),
          send: (sendAllowed) => gateway.submit(plan, allowed: sendAllowed));
        // executeAction has released the shared session lock. Follow success is
        // only a trigger for independent verification, never eligibility proof.
        if (followed.state == LotteryActionState.confirmed && joinAllowed()) {
          try {
            final confirmed = followed.plan;
            if (confirmed.accountId != plan.accountId || confirmed.roomId != plan.roomId ||
                confirmed.lotteryId != plan.lotteryId || confirmed.lotteryKind != plan.lotteryKind ||
                confirmed.targetUid != plan.targetUid || !confirmed.endsAt.isAtSameMomentAs(plan.endsAt)) {
              throw StateError('确认关注的原计划与新鲜候选不一致，停止参与');
            }
            final joinGateway = LotteryFollowJoinGateway(accountId: account.mid,
              plan: confirmed, target: candidate.target,
              transport: transport, relations: transport, references: _followReferences,
              isCurrent: () => transport.isCurrent && identical(account, Accounts.main) &&
                revision == Accounts.mainRevision,
              authorized: joinAllowed, now: DateTime.now, ignoreFollow: _ignoreFollow);
            participation = await _session.join(gateway: joinGateway,
              roomId: confirmed.roomId, expectedCanonicalRoomId: confirmed.roomId,
              expected: LiveLottery(id: confirmed.lotteryId, kind: confirmed.lotteryKind,
                prize: lottery.prize, requirement: lottery.requirement, endsAt: confirmed.endsAt),
              allowed: joinAllowed);
          } catch (error) {
            // Keep the independently persisted follow receipt even if join fails.
            participationError = error;
          }
        }
        return followed;
      });
      // Drain durable responses for the captured account, but hide late feedback.
      if (allowed()) {
        final joinMessage = participation != null
            ? '参与：${participation!.stateText}；${participation!.message}'
            : participationError != null
                ? '后续参与已停止：$participationError；不会自动重发。'
                : '本次未执行后续参与；须在执行关注前另行允许参与。';
        setState(() => _followStatus = switch (entry.state) {
          LotteryActionState.confirmed => '关注已确认；$joinMessage 不会自动取关。',
          LotteryActionState.rejected => '关注请求被明确拒绝，不会参与或自动重发。',
          _ => '关注结果待确认；保留动作意图，不会参与或自动重发。',
        });
        if (entry.state == LotteryActionState.confirmed &&
            (participation != null || participationError != null)) {
          _appendLog('${entry.plan.lotteryKind} ${entry.plan.lotteryId} 关注确认后的独立参与：$joinMessage',
            category: LotteryLogCategory.participation,
            level: participation?.confirmedJoined == true ? LotteryLogLevel.success : LotteryLogLevel.warning);
        }
      }
    } catch (error) {
      if (allowed()) setState(() => _followStatus = '关注已停止：$error');
    } finally {
      if (mounted) setState(() {
        _followPreparing = false;
        _participations..clear()..addAll(_session.records);
      });
    }
  }
  bool _allActionAccounts = false;
  String _actionSearch = '';
  LotteryActionKind? _actionKind;
  LotteryActionState? _actionState;
  int _actionPage = 0;
  bool _actionExportBusy = false;
  LotteryPageLease? _owner;
  late final LotteryConfigRecovery _configRecovery;
  late final LotteryConfigPersistence _configPersistence;
  int? _discoveryAccountRevision;
  var _discoveryThrottle = LotteryDiscoveryThrottle();
  LotteryDiscoverySettings _discovery = const LotteryDiscoverySettings();
  final _discoveryInputs = {
    for (final entry in LotteryDiscoverySettings.numericFields.entries)
      entry.key: TextEditingController(text: '${entry.value.initial}'),
  };
  bool _draftReduceIdle = true;
  bool _draftReduceOffline = true;
  String? _settingsError;

  void _syncDiscoveryForm([LotteryDiscoverySettings? draft]) {
    final policy = draft ?? _discovery;
    final values = policy.toMap();
    for (final entry in _discoveryInputs.entries) { entry.value.text = '${values[entry.key]}'; }
    _draftReduceIdle = policy.reduceIdle;
    _draftReduceOffline = policy.reduceOffline;
    _settingsError = null;
  }

  void _useDiscovery(LotteryDiscoverySettings policy) {
    _discovery = policy;
    _discoveryThrottle = LotteryDiscoveryThrottle(gap: Duration(milliseconds: policy.readGapMs));
    for (final room in _rooms) { room.configureDiscovery(policy); }
    _syncDiscoveryForm();
  }

  Future<void> _saveDiscovery() async {
    if (_rejectConfigWriteDuringRecovery()) return;
    if (!mounted || !_foreground || _importing || _configFileBusy || _owner == null) return;
    if (_checking || _session.busy) {
      SmartDialog.showToast('请等待当前检查或参与操作结束后再保存');
      return;
    }
    final LotteryDiscoverySettings policy;
    try {
      policy = LotteryDiscoverySettings.fromInput({
        for (final entry in _discoveryInputs.entries) entry.key: entry.value.text,
      }, reduceIdle: _draftReduceIdle, reduceOffline: _draftReduceOffline);
    } on FormatException catch (error) {
      setState(() => _settingsError = error.message);
      return;
    }
    final candidate = LotteryAssistantConfig(rooms: _currentConfig.rooms,
        safeOnly: _safeOnly, ignoreFollow: _ignoreFollow,
      ignoreMedal: _ignoreMedal, ignoreGuard: _ignoreGuard, ignoreLevel: _ignoreLevel, discovery: policy, reminders: _reminders, participation: _participationSettings,
      logLimit: _currentConfig.logLimit, smartLogRetention: _currentConfig.smartLogRetention, recordLimit: _currentConfig.recordLimit);
    setState(() => _importing = true);
    try {
      await _owner!.run(() => _configPersistence.save(candidate, afterWrite: () {
        if (!mounted) return;
        _lifecycle.invalidateRefresh();
        setState(() => _useDiscovery(policy));
      }));
      if (mounted) {
        _appendLog('发现调度设置已保存并应用', category: LotteryLogCategory.settings, level: LotteryLogLevel.success);
        if (_foreground) SmartDialog.showToast('检查设置已保存');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _settingsError = '设置保存失败，原运行设置保留，可重试');
        _appendLog('检查设置保存失败：$error', category: LotteryLogCategory.settings, level: LotteryLogLevel.error);
      }
    } finally {
      if (mounted) {
        setState(() => _importing = false);
        if (_foreground && _monitoring) unawaited(_refreshRooms());
      }
    }
  }
  LotteryReminderSettings _reminders = const LotteryReminderSettings();
  bool _notificationsEnabled = false;
  bool _notificationBusy = false;
  final _notificationFeedback = LotteryNotificationFeedback();
  late final _notificationClient = widget.notificationClient ?? LotteryNotifications.client;
  int _notificationGeneration = 0;

  Future<void> _setNotifications(bool enabled) async {
    if (!enabled) {
      setState(() { _notificationsEnabled = false; _notificationGeneration++; });
      return;
    }
    if (_notificationBusy || !_notificationAllowed()) return;
    final generation = ++_notificationGeneration;
    final accountRevision = Accounts.mainRevision;
    final action = _actionGeneration;
    bool allowed() => mounted && _owner != null && _foreground &&
        generation == _notificationGeneration && accountRevision == Accounts.mainRevision &&
        _lifecycle.allowsAction(action);
    setState(() { _notificationBusy = true; _notificationFeedback.clearForAuthorization(); });
    try {
      final status = await _notificationClient.authorize(allowed: allowed);
      if (!allowed()) return;
      setState(() {
        _notificationsEnabled = status == LotteryNotificationStatus.ready;
        for (final room in _rooms) { room.liveReminder.reset(); }
        _notificationFeedback.permissionError = switch (status) {
          LotteryNotificationStatus.ready => null,
          LotteryNotificationStatus.denied => '通知未获允许，请检查系统权限和抽奖助手通知渠道',
          LotteryNotificationStatus.unsupported => '当前平台尚未接入系统通知',
        };
      });
    } catch (_) {
      if (allowed()) setState(() => _notificationFeedback.permissionError = '通知平台不可用，未开启系统提醒');
    } finally {
      if (mounted) setState(() => _notificationBusy = false);
    }
  }

  Future<void> _notifyWinner(LotteryParticipation previous,
      LotteryParticipation updated, bool Function() operationAllowed) async {
    if (previous.state == LotteryParticipationState.won) return;
    final reminder = LotteryReminder.won(updated);
    if (reminder != null) await _sendReminder(LotteryReminderEvent.won, reminder, operationAllowed);
  }

  Future<void> _sendReminder(LotteryReminderEvent event, LotteryReminder reminder,
      bool Function() operationAllowed) async {
    final owner = _owner;
    if (owner == null || !_notificationsEnabled || !_reminders.allows(event)) return;
    final generation = _notificationGeneration;
    final action = _actionGeneration;
    final accountRevision = Accounts.mainRevision;
    bool allowed() => _notificationAllowed() && _notificationsEnabled &&
        _reminders.allows(event) && generation == _notificationGeneration &&
        accountRevision == Accounts.mainRevision && _lifecycle.allowsAction(action) && operationAllowed();
    if (!allowed()) return;
    int? feedbackAttempt;
    try {
      await owner.run(() => _notificationDelivery.deliver(reminder,
        allowed: allowed, now: DateTime.now,
        send: (message) async {
          final attempt = feedbackAttempt = _notificationFeedback.beginSend();
          final accepted = await _notificationClient.send(message, allowed: allowed);
          if (_notificationFeedback.completeSend(attempt, allowed: allowed(),
              error: accepted ? null : '系统未接受提醒，请检查通知权限或渠道开关')) {
            setState(() {});
          }
          return accepted;
        }));
    } catch (_) {
      final attempt = feedbackAttempt;
      if (attempt != null && _notificationFeedback.completeSend(attempt, allowed: allowed(),
          error: '系统提醒发送失败或结果待确认，业务记录保留')) {
        setState(() {});
      }
    }
  }

  Future<void> _saveReminderPreferences(LotteryReminderSettings preferences,
      {_LotteryRoom? room, bool? notifyLive}) async {
    if (_rejectConfigWriteDuringRecovery()) return;
    if (!_notificationAllowed() || _checking || _session.busy ||
        (room != null && (!_rooms.contains(room) || notifyLive == null))) return;
    final candidate = LotteryAssistantConfig(
      rooms: _rooms.map((item) => LotteryRoomConfig(id: item.id, title: item.title,
        enabled: item.enabled, notifyLive: identical(room, item) ? notifyLive! : item.notifyLive)),
      safeOnly: _safeOnly, ignoreFollow: _ignoreFollow,
      ignoreMedal: _ignoreMedal, ignoreGuard: _ignoreGuard, ignoreLevel: _ignoreLevel, discovery: _discovery, reminders: preferences, participation: _participationSettings,
      logLimit: _currentConfig.logLimit, smartLogRetention: _currentConfig.smartLogRetention, recordLimit: _currentConfig.recordLimit);
    setState(() => _importing = true);
    try {
      await _owner!.run(() => _configPersistence.save(candidate, afterWrite: () {
        if (!mounted) return;
        setState(() {
          _reminders = preferences;
          if (room != null) room.notifyLive = notifyLive!;
          _notificationGeneration++;
          for (final item in _rooms) { item.liveReminder.reset(); }
          _notificationFeedback.clearForPreferences();
        });
      }));
    } catch (_) {
      if (mounted) setState(() => _notificationFeedback.preferenceError = '提醒偏好保存失败，原设置保留，可重试');
    } finally {
      if (mounted) {
        setState(() => _importing = false);
        if (_foreground && _monitoring) unawaited(_refreshRooms());
      }
    }
  }

  final _autoRandom = Random();
  late var _automation = LotteryAutomationQueue(chooseDelay: (max) => _autoRandom.nextInt(max + 1));
  LotteryParticipationSettings _participationSettings = const LotteryParticipationSettings();
  final _participationInputs = {
    for (final entry in LotteryParticipationSettings.numericFields.entries)
      entry.key: TextEditingController(text: '${entry.value.initial}'),
  };
  String? _participationSettingsError;

  void _useParticipationSettings(LotteryParticipationSettings policy) {
    _stopFollowAuthorization();
    _followQueue = LotteryFollowAutomationQueue(chooseDelay: (max) => _autoRandom.nextInt(max + 1),
      randomSeconds: policy.randomSeconds, urgentSeconds: policy.urgentSeconds);
    _participationSettings = policy;
    _automation.disarm();
    _automation = LotteryAutomationQueue(chooseDelay: (max) => _autoRandom.nextInt(max + 1),
      randomSeconds: policy.randomSeconds, urgentSeconds: policy.urgentSeconds);
    final values = policy.toMap();
    for (final entry in _participationInputs.entries) { entry.value.text = '${values[entry.key]}'; }
    _participationSettingsError = null;
  }

  Future<void> _saveParticipationSettings() async {
    if (_rejectConfigWriteDuringRecovery()) return;
    if (!mounted || !_foreground || _owner == null || _importing || _configFileBusy || _checking || _session.busy) return;
    final LotteryParticipationSettings policy;
    try {
      policy = LotteryParticipationSettings.fromInput({
        for (final entry in _participationInputs.entries) entry.key: entry.value.text,
      });
    } on FormatException catch (error) {
      setState(() => _participationSettingsError = error.message);
      return;
    }
    final candidate = LotteryAssistantConfig(rooms: _currentConfig.rooms,
      safeOnly: _safeOnly, ignoreFollow: _ignoreFollow,
      ignoreMedal: _ignoreMedal, ignoreGuard: _ignoreGuard, ignoreLevel: _ignoreLevel, discovery: _discovery, reminders: _reminders, participation: policy,
      logLimit: _currentConfig.logLimit, smartLogRetention: _currentConfig.smartLogRetention, recordLimit: _currentConfig.recordLimit);
    _stopAutomation(reason: '参与时间设置保存已开始');
    setState(() => _importing = true);
    try {
      await _owner!.run(() => _configPersistence.save(candidate, afterWrite: () {
        if (mounted) setState(() => _useParticipationSettings(policy));
      }));
      if (mounted) _appendLog('参与时间设置已保存；自动参与须重新本次授权',
        category: LotteryLogCategory.settings, level: LotteryLogLevel.success);
    } catch (_) {
      if (mounted) setState(() => _participationSettingsError = '保存失败，保留原参数；自动参与保持关闭，可重试');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Timer? _automationTimer;
  int _automationGeneration = 0;
  bool _autoAnchor = false;
  bool _autoRed = false;

  void _stopAutomation({String? reason}) {
    _stopFollowAuthorization();
    final wasEnabled = _autoAnchor || _autoRed;
    _automationGeneration++;
    _automation.disarm();
    _automationTimer?.cancel();
    _automationTimer = null;
    if (mounted) setState(() { _autoAnchor = false; _autoRed = false; });
    if (wasEnabled && reason != null) _appendLog('自动参与授权已停止：$reason',
      category: LotteryLogCategory.participation, level: LotteryLogLevel.warning);
  }

  void _setAutoParticipation(String kind, bool enabled) {
    if (enabled && (!_actionAllowed() || !_monitoring || _configFileBusy ||
        _recordStorageError != null || _session.busy)) {
      SmartDialog.showToast('请先登录、开启定时检查并等待当前操作结束；记录存储必须可用');
      return;
    }
    final active = _automation.authorized;
    final anchor = kind == '天选' ? enabled : active && _autoAnchor;
    final red = kind == '人气红包' ? enabled : active && _autoRed;
    if (!anchor && !red) { _stopAutomation(reason: '本次开关已关闭'); return; }
    final account = Accounts.main.mid;
    final revision = Accounts.mainRevision;
    final action = _actionGeneration;
    final lease = _owner;
    _automationGeneration++;
    _automation.arm(LotteryAutomationGrant(accountId: account, anchor: anchor, redPocket: red,
      isCurrent: () => mounted && identical(lease, _owner) && lease != null && _foreground &&
        _monitoring && _lifecycle.allowsAction(action) && revision == Accounts.mainRevision &&
        account == Accounts.main.mid));
    setState(() { _autoAnchor = anchor; _autoRed = red; });
    _automationTimer ??= Timer.periodic(const Duration(seconds: 1), (_) { unawaited(_tickAutomation()); });
    _appendLog('账号 $account 本次授权自动免费参与：${anchor ? "天选 " : ""}${red ? "人气红包" : ""}；不保证中奖，停止或离开前台后需重新授权',
      category: LotteryLogCategory.participation, level: LotteryLogLevel.warning);
    unawaited(_tickAutomation());
  }

  bool _automationRecorded(String key) => _session.records.any((record) => record.key == key);

  _LotteryRoom? _automationRoom(LotteryAutomationTask task) {
    final now = DateTime.now();
    for (final room in _rooms) {
      if (int.tryParse(room.id) != task.requestedRoomId || !room.enabled || room.lotteryError != null ||
          room.activity.observation?.roomIdentity?.canonicalFor(task.requestedRoomId, now) != task.roomId) continue;
      if (room.lotteries.any((item) => item.id == task.lottery.id && item.kind == task.lottery.kind &&
          item.joinSafety == true && item.endsAt != null && item.endsAt!.isAfter(now))) return room;
    }
    return null;
  }

  Future<void> _tickAutomation() async {
    if (!_autoAnchor && !_autoRed) return;
    if (!_automation.authorized) { _stopAutomation(reason: '账号或页面代次已变化'); return; }
    if (!_actionAllowed() || _session.busy || _recordStorageError != null || _configFileBusy) return;
    final generation = _automationGeneration;
    final revision = Accounts.mainRevision;
    final action = _actionGeneration;
    try {
      _automation.retain((task) => _automationRoom(task) != null);
      final now = DateTime.now();
      for (final room in _rooms) {
        final identity = room.activity.observation?.roomIdentity;
        if (!room.enabled || room.lotteryError != null || identity == null) continue;
        for (final item in room.lotteries) {
          _automation.offer(requestedRoomId: int.parse(room.id), identity: identity, lottery: item,
            enabled: room.enabled, now: now, recorded: _automationRecorded);
        }
      }
      await _automation.run(now: DateTime.now, allowed: () => _actionAllowed() && _monitoring &&
          _recordStorageError == null && !_configFileBusy,
        busy: () => _session.busy, recorded: _automationRecorded,
        join: (task, allowed) async {
          final room = _automationRoom(task);
          if (room == null) return;
          await _runJoin(room, task.lottery,
            automationAllowed: () => allowed() && identical(_automationRoom(task), room),
            expectedCanonicalRoomId: task.roomId);
        },
        onError: (task, error) => _appendLog('自动参与 ${task.lottery.kind} ${task.lottery.id} 已停止：$error',
          category: LotteryLogCategory.participation, level: LotteryLogLevel.warning));
      if (mounted) setState(() {});
    } catch (error) {
      if (mounted && _actionAllowed() && _monitoring && _automation.authorized &&
          generation == _automationGeneration && revision == Accounts.mainRevision &&
          _lifecycle.allowsAction(action) &&
          _schedulerWarnings.shouldReport('participation', DateTime.now())) {
        _appendLog('自动参与调度异常：$error', category: LotteryLogCategory.participation, level: LotteryLogLevel.warning);
      }
    }
  }

  Timer? _timer;
  Timer? _resultTimer;
  final _resultPoll = LotteryResultPoll();
  final _schedulerWarnings = LotteryDiscoveryWarnings();
  bool _pollResults = false;
  int _resultGeneration = 0;
  bool _monitoring = false;
  bool _safeOnly = false;
  bool _checking = false;
  final _lifecycle = LotteryPageLifecycle();
  int get _refreshGeneration => _lifecycle.refreshGeneration;
  int get _actionGeneration => _lifecycle.actionGeneration;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _owner = _pageCoordinator.acquire();
    if (_owner != null) _loadSavedData();
  }

  bool get _foreground => _lifecycle.foreground;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycle.setForeground(state == AppLifecycleState.resumed);
    if (!_foreground) for (final room in _rooms) { room.liveReminder.reset(); }
    if (!_foreground) {
      _stopAutomation(reason: '应用进入后台');
      _timer?.cancel();
      _timer = null;
    } else if (_monitoring) {
      _refreshRooms();
      _timer ??= Timer.periodic(const Duration(seconds: 1), (_) {
        _refreshRooms();
      });
    }
    _resultGeneration++;
    _resultTimer?.cancel();
    _resultTimer = null;
    if (_foreground && _pollResults) _startResultTimer();
    if (mounted) setState(() {});
  }

  void _loadSavedData() {
    Object? savedActions;
    try { savedActions = GStorage.setting.get(_actionLedgerKey); }
    catch (_) { savedActions = const <String, Object>{}; }
    _actionLedger = LotteryActionLedger(saved: savedActions,
      write: (snapshot) => GStorage.setting.put(_actionLedgerKey, snapshot));
    Object? savedReferences;
    try { savedReferences = GStorage.setting.get(_followReferencesKey); }
    catch (_) { savedReferences = const <String, Object>{}; }
    _followReferences = LotteryFollowReferences(saved: savedReferences,
      write: (snapshot) => GStorage.setting.put(_followReferencesKey, snapshot));
    _stopFollowAuthorization();
    _recordStorageError = null;
    LotteryRecordSnapshot snapshot;
    try {
      snapshot = LotteryRecordSnapshot.restore(GStorage.setting.get(_participationsKey));
    } catch (_) {
      _recordStorageError = '记录存储无法恢复，已阻止覆盖和新参与；请保留原数据排查';
      snapshot = LotteryRecordSnapshot(records: []);
    }
    _session = LotterySession(
      persist: _saveParticipations,
      records: snapshot.records, capacity: snapshot.capacity,
      persistSnapshot: _saveRecordSnapshot,
    );
    _recordCapacityInput.text = '${_session.capacity}';
    _participations
      ..clear()
      ..addAll(_session.records);
    _configRecovery = LotteryConfigRecovery(
      readConfig: () => GStorage.setting.get(_configKey),
      readRooms: () => GStorage.setting.get(_roomsKey),
      readSafeOnly: () => GStorage.setting.get(_safeOnlyKey),
    );
    _configPersistence = LotteryConfigPersistence(
      recovery: _configRecovery,
      write: (config) => GStorage.setting.put(_configKey, config),
    );
    final config = _configRecovery.config;
    _rooms.addAll(config.rooms.map((room) => _LotteryRoom(
      id: room.id, title: room.title, enabled: room.enabled, notifyLive: room.notifyLive,
    )));
    _reminders = config.reminders;
    _safeOnly = config.safeOnly;
    _ignoreFollow = config.ignoreFollow;
    _ignoreMedal = config.ignoreMedal;
    _ignoreGuard = config.ignoreGuard;
    _ignoreLevel = config.ignoreLevel;
    _useDiscovery(config.discovery);
    _useParticipationSettings(config.participation);
    _logBook = LotteryLogBook(read: () => GStorage.setting.get(_logsKey),
        write: (snapshot) => GStorage.setting.put(_logsKey, snapshot));
    _logCapacityInput.text = '${_logBook.capacity}';
    _diagnostics = LotteryDiagnostics(read: () => GStorage.setting.get(_diagnosticsKey),
        write: (snapshot) => GStorage.setting.put(_diagnosticsKey, snapshot));
  }

  Future<void> _saveParticipations(
    List<Map<String, Object?>> records,
  ) async {
    await _saveRecordSnapshot(_session.capacity, records);
  }

  Future<void> _saveRecordSnapshot(int capacity, List<Map<String, Object?>> records) async {
    if (_recordStorageError != null) throw StateError(_recordStorageError!);
    await GStorage.setting.put(_participationsKey, LotteryRecordSnapshot.encode(capacity, records));
    if (mounted) {
      setState(() {
        _participations
          ..clear()
          ..addAll(_session.records);
      });
    }
  }

  LotteryAssistantConfig get _currentConfig => LotteryAssistantConfig(
    rooms: _rooms.map((room) => LotteryRoomConfig(
      id: room.id, title: room.title, enabled: room.enabled, notifyLive: room.notifyLive,
    )),
    safeOnly: _safeOnly,
    ignoreFollow: _ignoreFollow,
    ignoreMedal: _ignoreMedal,
    ignoreGuard: _ignoreGuard,
    ignoreLevel: _ignoreLevel,
    discovery: _discovery,
    reminders: _reminders,
    participation: _participationSettings,
    // The log snapshot owns effective policy; never replay stale config values
    // at startup or export fallback defaults from a protected log recovery.
    logLimit: _logBook.storageError == null ? _logBook.capacity : null,
    smartLogRetention: _logBook.storageError == null ? _logBook.smartRetention : null,
    recordLimit: _recordStorageError == null ? _session.capacity : null,
  );

  bool _rejectConfigWriteDuringRecovery() {
    if (!_configRecovery.blockWrites) return false;
    if (mounted && _foreground) {
      SmartDialog.showToast('当前为恢复默认展示，普通保存已停止。请重开页面重新读取，或预览有效备份后确认替换原配置。');
    }
    return true;
  }

  Future<void> _saveConfig(String label) async {
    if (_configRecovery.blockWrites) return;
    try {
      await _owner!.run(() => _configPersistence.save(_currentConfig));
    } catch (error) {
      if (mounted) {
        _appendLog('$label保存失败，当前页面修改仍保留：$error', category: LotteryLogCategory.settings, level: LotteryLogLevel.error);
        if (_foreground) SmartDialog.showToast('$label保存失败，当前页面修改仍保留');
      }
    }
  }

  Future<void> _saveRooms() => _saveConfig('房间列表');

  Future<void> _copyConfig() async {
    if (!mounted || !_foreground || _importing || _configFileBusy || _configRecovery.blockWrites) return;
    try {
      final snapshot = _currentConfig;
      await Utils.copyText(snapshot.toJson(), needToast: false);
      if (mounted && _foreground) {
        SmartDialog.showToast('已复制配置备份（${snapshot.rooms.length} 个房间）');
      }
    } on FormatException catch (error) {
      if (mounted && _foreground) SmartDialog.showToast(error.message);
    } catch (_) {
      if (mounted && _foreground) SmartDialog.showToast('配置复制失败，请重试');
    }
  }

  Future<void> _exportConfigFile() async {
    if (!mounted || !_foreground || _importing || _configFileBusy || _configRecovery.blockWrites) return;
    setState(() => _configFileBusy = true);
    try {
      final bytes = utf8.encode(_currentConfig.toJson());
      final result = await StorageUtils.saveBytes(
        name: 'pilinara_lottery_config_${DateTime.now().millisecondsSinceEpoch}.json',
        bytes: bytes,
      );
      if (mounted && _foreground) {
        SmartDialog.showToast(result == StorageSaveResult.saved
            ? '配置备份已保存' : '已取消配置导出');
      }
    } on FormatException catch (error) {
      if (mounted && _foreground) SmartDialog.showToast(error.message);
    } catch (_) {
      if (mounted && _foreground) SmartDialog.showToast('配置文件导出失败，请重试');
    } finally {
      if (mounted) setState(() => _configFileBusy = false);
    }
  }

  Future<void> _loadConfigFile() async {
    if (!mounted || !_foreground || _importing || _configFileBusy) return;
    setState(() => _configFileBusy = true);
    try {
      final selected = await FilePicker.pickFile(
        type: .custom, allowedExtensions: const ['json', 'txt'],
      );
      if (!mounted || !_foreground) return;
      if (selected == null) {
        SmartDialog.showToast('已取消配置文件选择');
        return;
      }
      final file = selected.xFile;
      if (await file.length() > LotteryAssistantConfig.maxFileBytes) {
        throw const FormatException('配置文件过大');
      }
      if (!mounted || !_foreground) return;
      final text = await LotteryAssistantConfig.readUtf8(
        file.openRead(),
      );
      final preview = LotteryConfigImport.fromJson(text);
      if (!mounted || !_foreground) return;
      setState(() {
        _configController.text = text;
        _pendingConfig = preview.config;
        _migrationNotes = preview.notes;
        _previewText = text;
        _configError = null;
      });
      SmartDialog.showToast('文件已校验，请检查预览后确认替换');
    } on FormatException catch (error) {
      if (mounted && _foreground) SmartDialog.showToast('配置文件无效：${error.message}');
    } catch (_) {
      if (mounted && _foreground) SmartDialog.showToast('配置文件读取失败，请重试');
    } finally {
      if (mounted) setState(() => _configFileBusy = false);
    }
  }

  void _previewConfiguration() {
    if (!mounted || !_foreground || _importing || _configFileBusy) return;
    try {
      final text = _configController.text;
      final preview = LotteryConfigImport.fromJson(text);
      setState(() {
        _pendingConfig = preview.config;
        _migrationNotes = preview.notes;
        _previewText = text;
        _configError = null;
      });
    } on FormatException catch (error) {
      setState(() {
        _pendingConfig = null;
        _previewText = null;
        _migrationNotes = const [];
        _configError = '配置未通过校验：${error.message}';
      });
    }
  }

  Future<void> _applyConfiguration() async {
    if (!mounted || !_foreground || _importing || _configFileBusy || _logSettingsBusy || _recordCapacityBusy || _owner == null) return;
    final candidate = _pendingConfig;
    if (candidate == null || _previewText != _configController.text) {
      SmartDialog.showToast('请先重新解析预览');
      return;
    }
    if (_checking || _session.busy) {
      SmartDialog.showToast('请等待当前检查或参与操作结束后再导入');
      return;
    }
    _stopAutomation(reason: '配置替换已开始');
    final replacements = candidate.rooms.map((room) => _LotteryRoom(
      id: room.id, title: room.title, enabled: room.enabled, notifyLive: room.notifyLive, settings: candidate.discovery,
    )).toList();
    setState(() {
      _importing = true;
      _logError = null;
      _recordCapacityError = null;
      // An import attempt permanently cancels sends captured before it.
      _notificationGeneration++;
      _notificationFeedback.invalidateSending();
    });
    try {
      var logPolicyApplied = true;
      var recordPolicyApplied = true;
      await _owner!.run(() async {
        await _configPersistence.save(candidate, replaceUnrecoverable: true, afterWrite: () {
        if (!mounted) return;
        _lifecycle.invalidateRefresh();
        _timer?.cancel();
        _timer = null;
        setState(() {
          _monitoring = false;
          _rooms
            ..clear()
            ..addAll(replacements);
          _safeOnly = candidate.safeOnly;
          _ignoreFollow = candidate.ignoreFollow;
          _ignoreMedal = candidate.ignoreMedal;
          _ignoreGuard = candidate.ignoreGuard;
          _ignoreLevel = candidate.ignoreLevel;
          _reminders = candidate.reminders;
          _notificationsEnabled = false;
          _notificationGeneration++;
          _useDiscovery(candidate.discovery);
          _useParticipationSettings(candidate.participation);
          _pendingConfig = null;
          _migrationNotes = const [];
          _previewText = null;
          _configError = null;
        });
        });
        // Keep the accepted operation in the page lease until all stores settle,
        // even if this widget is disposed while the config write is pending.
        try {
          await _logBook.setRetention(capacity: candidate.logLimit,
            smartRetention: candidate.smartLogRetention);
        } catch (_) {
          logPolicyApplied = false;
        }
        if (candidate.recordLimit != null) {
          try {
            // The ledger snapshot owns capacity; a smaller limit never trims history.
            if (_recordStorageError != null) throw StateError("记录存储恢复保护");
            await _session.setCapacity(candidate.recordLimit!);
          } catch (_) {
            recordPolicyApplied = false;
          }
        }
      });
      if (mounted) {
        setState(() {
          _logCapacityInput.text = '${_logBook.capacity}';
          _logPage = 0;
          _recordCapacityInput.text = '${_session.capacity}';
          if (!logPolicyApplied) {
            _configError = '配置已导入，日志策略保存失败，原日志策略和历史保留；重开页面沿用日志快照，请重新预览导入以重试';
            _logError = _configError;
          }
          if (!recordPolicyApplied) {
            _recordCapacityError = "配置已导入，记录容量未应用；原容量与全部历史保留，重开沿用账本快照，可重新预览导入重试";
            _configError = [_configError, _recordCapacityError].whereType<String>().join("；");
          }
        });
        if (logPolicyApplied && recordPolicyApplied) {
          _appendLog('已导入配置：${candidate.rooms.length} 个房间，定时检查已停止', category: LotteryLogCategory.settings, level: LotteryLogLevel.success);
        }
        if (_foreground) SmartDialog.showToast(logPolicyApplied && recordPolicyApplied
          ? '配置已导入，定时检查已停止'
          : '配置已导入，部分存储偏好未应用；请查看对应错误说明');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _configError = '配置保存失败，未替换当前配置，请重试');
        _appendLog('配置导入保存失败：$error', category: LotteryLogCategory.settings, level: LotteryLogLevel.error);
        if (_foreground) SmartDialog.showToast('配置保存失败，未替换当前配置');
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }


  Future<bool> _changeLogs(Future<void> Function() operation) async {
    if (!mounted || _owner == null) return false;
    try {
      await _owner!.run(operation);
      if (mounted) setState(() {});
      return true;
    } catch (error) {
      // Reporting must not recursively append to the failing store.
      if (mounted) setState(() => _logError = error is FormatException
          ? error.message : '日志保存失败，保留当前记录，可重试');
      return false;
    }
  }

  Future<void> _setDiagnostic(String field, bool value) async {
    if (!mounted || !_foreground || _logMutationBlocked || _owner == null) return;
    final candidate = _diagnostics.settings.withField(field, value);
    setState(() { _logSettingsBusy = true; _logError = null; });
    try {
      await _owner!.run(() => _diagnostics.save(candidate));
    } catch (_) {
      if (mounted) setState(() => _logError = '诊断设置保存失败，保留原设置');
    } finally {
      if (mounted) setState(() => _logSettingsBusy = false);
    }
  }

  bool _diagnosticAllowed() => mounted && _owner != null && _foreground && !_importing && !_configFileBusy;

  void _diagnosticLog(String text, String? key) => _appendLog(text,
      category: LotteryLogCategory.diagnostic, mergeKey: key);

  Future<void> _setSmartLogRetention(bool value) async {
    if (!mounted || !_foreground || _logMutationBlocked) return;
    setState(() { _logSettingsBusy = true; _logError = null; });
    await _changeLogs(() => _logBook.setSmartRetention(value));
    if (mounted) setState(() { _logSettingsBusy = false; _logPage = 0; });
  }

  Future<void> _saveLogCapacity() async {
    if (!mounted || !_foreground || _logMutationBlocked) return;
    final int capacity;
    try {
      capacity = LotteryLogBook.parseCapacity(_logCapacityInput.text);
    } on FormatException catch (error) {
      setState(() => _logError = error.message);
      return;
    }
    setState(() { _logSettingsBusy = true; _logError = null; });
    final saved = await _changeLogs(() => _logBook.setCapacity(capacity));
    if (mounted) setState(() {
      _logSettingsBusy = false;
      if (saved) { _logCapacityInput.text = '${_logBook.capacity}'; _logPage = 0; }
    });
  }

  Future<void> _clearLogs() async {
    if (!mounted || !_foreground || _logMutationBlocked) return;
    setState(() { _logSettingsBusy = true; _logError = null; });
    final cleared = await _changeLogs(_logBook.clear);
    if (mounted) setState(() {
      _logSettingsBusy = false;
      if (cleared) _logPage = 0;
    });
  }

  Future<void> _copyLogs() async {
    if (!mounted || !_foreground) return;
    final snapshot = _logs;
    final text = _logBook.exportText();
    if (snapshot.isEmpty) {
      SmartDialog.showToast('暂无可复制的日志');
      return;
    }
    try {
      await Utils.copyText(text, needToast: false);
      if (mounted && _foreground) {
        SmartDialog.showToast('已复制全部 ${snapshot.length} 条已保留日志');
      }
    } catch (_) {
      if (mounted && _foreground) {
        SmartDialog.showToast('日志复制失败，请重试');
      }
    }
  }

  Future<void> _exportLogs() async {
    if (!mounted || !_foreground || _exportingLogs || _logs.isEmpty) return;
    final snapshot = _logs;
    final text = _logBook.exportText();
    final bytes = utf8.encode(text);
    final name = 'pilinara_lottery_logs_${DateTime.now().millisecondsSinceEpoch}.txt';
    setState(() => _exportingLogs = true);
    try {
      final result = await StorageUtils.saveBytes(name: name, bytes: bytes);
      if (mounted && _foreground) {
        SmartDialog.showToast(result == StorageSaveResult.saved
            ? '已导出全部 ${snapshot.length} 条已保留日志'
            : '已取消日志导出');
      }
    } catch (_) {
      if (mounted && _foreground) SmartDialog.showToast('日志导出失败，请重试');
    } finally {
      if (mounted) setState(() => _exportingLogs = false);
    }
  }

  void _appendLog(String message, {
    LotteryLogLevel level = LotteryLogLevel.info,
    LotteryLogCategory category = LotteryLogCategory.system,
    String? mergeKey,
    LotteryRequestContext? requestContext,
  }) {
    if (!mounted || _owner == null) return;
    final timestamp = DateTime.now().toLocal().toString().substring(0, 19);
    final text = requestContext?.attach(message, important: level != LotteryLogLevel.info) ?? message;
    final entry = LotteryLogEntry('$timestamp  $text', level: level, category: category, mergeKey: mergeKey);
    unawaited(_changeLogs(() => _logBook.append(entry)));
  }

  Future<void> _addRoom() async {
    if (_rejectConfigWriteDuringRecovery()) return;
    if (_importing) return;
    final roomId = LotteryRoomConfig.parseInput(_roomController.text);
    if (roomId == null) {
      SmartDialog.showToast('请输入有效房间号或 live.bilibili.com 直播地址');
      return;
    }
    if (_rooms.any((room) => room.id == roomId)) {
      SmartDialog.showToast('这个直播间已添加');
      return;
    }
    if (_rooms.length >= LotteryAssistantConfig.maxRooms) {
      SmartDialog.showToast('最多支持 ${LotteryAssistantConfig.maxRooms} 个房间，请先移除部分房间');
      return;
    }
    setState(() {
      _rooms.insert(0, _LotteryRoom(id: roomId, settings: _discovery));
      _roomController.clear();
    });
    await _saveRooms();
    _appendLog('已添加直播间 $roomId', category: LotteryLogCategory.room);
  }

  Future<void> _removeRoom(_LotteryRoom room) async {
    if (_rejectConfigWriteDuringRecovery()) return;
    if (_importing) return;
    setState(() => _rooms.remove(room));
    await _saveRooms();
    _appendLog('已移除直播间 ${room.id}', category: LotteryLogCategory.room);
  }

  Future<void> _setRoomEnabled(_LotteryRoom room, bool enabled) async {
    if (_rejectConfigWriteDuringRecovery()) return;
    if (_importing || !_rooms.contains(room) || room.enabled == enabled) return;
    setState(() {
      room.runState.setEnabled(enabled);
      room.resetDiscovery();
      room.status = '待检查';
      room.lotteries = [];
      room.lotteryError = null;
      room.lastChecked = null;
    });
    await _saveRooms();
    _appendLog('房间 ${room.id} 已${enabled ? "启用" : "停用"}', category: LotteryLogCategory.room);
  }

  Future<void> _setSafeOnly(bool enabled) async {
    if (_rejectConfigWriteDuringRecovery()) return;
    if (_importing) return;
    setState(() => _safeOnly = enabled);
    await _saveConfig('免费筛选设置');
  }

  bool _notificationAllowed() => _owner != null && mounted && _foreground && !_importing && !_configFileBusy;

  bool _actionAllowed() => _owner != null && mounted && _foreground && !_checking && !_importing &&
      Accounts.main.isLogin && Accounts.main.mid > 0;

  LotteryParticipation? _participationFor(_LotteryRoom room, LiveLottery lottery) {
    final accountId = Accounts.main.mid;
    final roomId = int.tryParse(room.id);
    if (roomId == null) return null;
    for (final record in _participations) {
      if (record.matchesActivity(accountId: accountId, roomId: roomId,
          canonicalRoomId: room.activity.observation?.roomIdentity?.canonicalFor(roomId, DateTime.now()),
          lottery: lottery)) {
        return record;
      }
    }
    return null;
  }

  bool _canJoin(LiveLottery lottery) =>
      (lottery.kind == '天选' || lottery.kind == '人气红包') &&
      lottery.joinSafety == true && lottery.endsAt != null &&
      lottery.endsAt!.isAfter(DateTime.now());

  LotteryRequestContext _requestContext({bool Function()? allowed}) {
    final action = _actionGeneration;
    final refresh = _refreshGeneration;
    final notices = _notificationGeneration;
    final account = Accounts.mainRevision;
    return _diagnostics.context(allowed: () => _diagnosticAllowed() &&
        _lifecycle.allowsAction(action) && refresh == _refreshGeneration &&
        notices == _notificationGeneration && account == Accounts.mainRevision &&
        (allowed?.call() ?? true));
  }

  LotteryServiceGateway? _gateway({LotteryRequestKind readKind = LotteryRequestKind.result,
      LotteryRequestContext? requestContext}) {
    if (!_actionAllowed()) return null;
    final account = Accounts.main;
    final action = _actionGeneration;
    final refresh = _refreshGeneration;
    final notices = _notificationGeneration;
    final transport = LiveLotteryHttp(account: account, diagnostics: _diagnostics, readKind: readKind,
        diagnosticAllowed: () => _diagnosticAllowed() && _lifecycle.allowsAction(action) &&
            refresh == _refreshGeneration && notices == _notificationGeneration,
        onDiagnostic: (text, key) {
          requestContext?.add(text);
          _diagnosticLog(text, key);
        });
    return LotteryServiceGateway(
      accountId: account.mid,
      transport: transport,
      isCurrent: () => transport.isCurrent,
    );
  }

  Future<void> _runJoin(_LotteryRoom room, LiveLottery lottery, {
    bool Function()? automationAllowed, int? expectedCanonicalRoomId,
  }) async {
    if (automationAllowed?.call() == false) return;
    if (_recordStorageError != null) { SmartDialog.showToast(_recordStorageError!); return; }
    if (!room.enabled || !_rooms.contains(room)) return;
    final roomGeneration = room.runState.generation;
    final context = _requestContext(allowed: () =>
        _rooms.contains(room) && room.runState.allows(roomGeneration) && (automationAllowed?.call() ?? true));
    final gateway = _gateway(readKind: LotteryRequestKind.participation, requestContext: context);
    if (gateway == null) {
      SmartDialog.showToast('请保持页面前台并先登录');
      return;
    }
    final recorded = _session.records.map((item) => item.key).toSet();
    final generation = _actionGeneration;
    bool allowed() => _lifecycle.allowsAction(generation) &&
        _rooms.contains(room) && room.runState.allows(roomGeneration) && _actionAllowed() &&
        (automationAllowed?.call() ?? true);
    try {
      final record = await _owner!.run(() => _session.join(
        gateway: gateway,
        roomId: int.tryParse(room.id) ?? 0,
        expected: lottery,
        expectedCanonicalRoomId: expectedCanonicalRoomId,
        allowed: allowed,
      ));
      if (mounted) setState(() {});
      _appendLog('房间 ${room.id}【${lottery.kind} ${lottery.id}】${record.stateText}：${record.message}', category: LotteryLogCategory.participation, level: record.confirmedJoined ? LotteryLogLevel.success : LotteryLogLevel.warning, requestContext: context);
      if (!recorded.contains(record.key) && allowed() && gateway.isCurrent) {
        final joined = record.confirmedJoined;
        unawaited(_sendReminder(joined ? LotteryReminderEvent.joined : LotteryReminderEvent.failed,
          LotteryReminder(key: '${joined ? "joined" : "failed"}:${record.key}',
            title: joined ? '已确认参与${record.kind}' : '参与状态待确认',
            body: '房间 ${record.roomId} · ${joined ? "已参与不代表中奖" : "请在助手内核对，不会自动重发"}'),
          () => allowed() && gateway.isCurrent));
      }
      if (allowed() && gateway.isCurrent) SmartDialog.showToast(record.stateText);
    } catch (error) {
      if (allowed() && gateway.isCurrent) unawaited(_sendReminder(LotteryReminderEvent.failed,
        LotteryReminder(key: 'failed:${gateway.accountId}:${room.id}:${lottery.kind}:${lottery.id}',
          title: '参与操作未完成', body: '房间 ${room.id} · 请在助手内核对参与状态'), () => allowed() && gateway.isCurrent));
      _appendLog('参与 ${lottery.kind} ${lottery.id} 已停止：$error', category: LotteryLogCategory.participation, level: LotteryLogLevel.warning, requestContext: context);
      if (allowed() && gateway.isCurrent) SmartDialog.showToast('$error');
    }
  }

  void _setResultPolling(bool enabled) {
    if (_importing) return;
    setState(() {
      _pollResults = enabled;
      _resultGeneration++;
    });
    _resultTimer?.cancel();
    _resultTimer = null;
    if (enabled && _foreground) _startResultTimer();
    _appendLog(enabled ? '已开启前台结果补查（仅查询）' : '已停止自动结果补查');
  }

  void _startResultTimer() {
    unawaited(_pollSavedResults());
    _resultTimer ??= Timer.periodic(const Duration(seconds: 15), (_) {
      unawaited(_pollSavedResults());
    });
  }

  Future<void> _pollSavedResults() async {
    if (!_pollResults || !_actionAllowed() || _session.busy || _resultPoll.running) return;
    final gateway = _gateway();
    if (gateway == null) return;
    final contexts = <String, LotteryRequestContext>{};
    final generation = _resultGeneration;
    final action = _actionGeneration;
    bool allowed() => mounted && _pollResults && generation == _resultGeneration &&
        _lifecycle.allowsAction(action) && _actionAllowed() && gateway.isCurrent;
    try {
      await _resultPoll.run(
        accountId: gateway.accountId,
        records: () => _session.records,
        allowed: allowed,
        refresh: (record) async {
          if (_session.busy || !allowed()) return;
          final context = _requestContext(allowed: allowed);
          contexts[record.key] = context;
          final queryGateway = _gateway(requestContext: context);
          if (queryGateway == null) return;
          final pending = _owner!.run(() => _session.refresh(gateway: queryGateway, record: record, allowed: allowed));
          setState(() {});
          final updated = await pending;
          if (allowed()) unawaited(_notifyWinner(record, updated, allowed));
          if (allowed()) _appendLog('自动补查 ${updated.kind} ${updated.lotteryId}：${updated.stateText}', category: LotteryLogCategory.result, level: updated.state == LotteryParticipationState.won ? LotteryLogLevel.won : LotteryLogLevel.info, requestContext: context);
        },
        onError: (record, error) => _appendLog('自动补查 ${record.lotteryId} 失败，保留原记录：$error', category: LotteryLogCategory.result, level: LotteryLogLevel.error, requestContext: contexts[record.key]),
      );
    } catch (error) {
      if (allowed() && _schedulerWarnings.shouldReport('results', DateTime.now())) {
        _appendLog('结果补查调度异常，保留原记录：$error', category: LotteryLogCategory.result, level: LotteryLogLevel.warning);
      }
    } finally {
      if (mounted) setState(() {
        _participations..clear()..addAll(_session.records);
      });
    }
  }

  Future<void> _refreshParticipation(LotteryParticipation record) async {
    final context = _requestContext();
    final gateway = _gateway(requestContext: context);
    if (gateway == null) {
      SmartDialog.showToast('请保持页面前台并先登录');
      return;
    }
    final generation = _actionGeneration;
    bool allowed() => _lifecycle.allowsAction(generation) && _actionAllowed();
    try {
      final previous = _session.records.firstWhere((item) => item.key == record.key, orElse: () => record);
      final updated = await _owner!.run(() => _session.refresh(
        gateway: gateway,
        record: record,
        allowed: allowed,
      ));
      if (mounted) setState(() {});
      _appendLog('结果 ${updated.kind} ${updated.lotteryId}：${updated.stateText}', category: LotteryLogCategory.result, level: updated.state == LotteryParticipationState.won ? LotteryLogLevel.won : LotteryLogLevel.info, requestContext: context);
      if (allowed() && gateway.isCurrent) unawaited(_notifyWinner(previous, updated, () => allowed() && gateway.isCurrent));
      if (allowed()) SmartDialog.showToast(updated.stateText);
    } catch (error) {
      _appendLog('刷新结果 ${record.kind} ${record.lotteryId} 失败：$error', category: LotteryLogCategory.result, level: LotteryLogLevel.error, requestContext: context);
      if (mounted) SmartDialog.showToast('$error');
    }
  }

  Future<void> _refreshPersonalPrize(LotteryParticipation record) async {
    if (_session.busy) return;
    final context = _requestContext();
    final gateway = _gateway(requestContext: context);
    if (gateway == null) {
      SmartDialog.showToast('请保持页面前台并先登录');
      return;
    }
    final generation = _actionGeneration;
    bool allowed() => _lifecycle.allowsAction(generation) && _actionAllowed();
    try {
      final pending = _owner!.run(() => _session.refreshPersonalPrize(
        gateway: gateway, record: record, allowed: allowed,
      ));
      setState(() {});
      final updated = await pending;
      if (!allowed()) return;
      final changed = updated.personalPrize != record.personalPrize;
      final message = changed
          ? '个人明细已更新：${updated.personalPrize}'
          : '本次未取得新的个人明细，保留原记录';
      _appendLog('补查 ${record.kind} ${record.lotteryId}：$message', category: LotteryLogCategory.result);
      SmartDialog.showToast(message);
    } catch (error) {
      if (allowed()) {
        _appendLog('补查个人明细 ${record.lotteryId} 失败，保留原记录：$error', category: LotteryLogCategory.result, level: LotteryLogLevel.error, requestContext: context);
        SmartDialog.showToast('个人明细补查失败，保留原记录：$error');
      }
    } finally {
      if (mounted) {
        setState(() {
          _participations..clear()..addAll(_session.records);
        });
      }
    }
  }

  Future<void> _saveRecordCapacity() async {
    if (!mounted || !_foreground || _owner == null || _importing ||
        _session.busy || _recordCapacityBusy || _recordStorageError != null) return;
    final int capacity;
    try { capacity = LotterySession.parseCapacity(_recordCapacityInput.text); }
    on FormatException catch (error) {
      setState(() => _recordCapacityError = error.message);
      return;
    }
    setState(() { _recordCapacityBusy = true; _recordCapacityError = null; });
    try {
      await _owner!.run(() => _session.setCapacity(capacity));
    } catch (_) {
      if (mounted) setState(() => _recordCapacityError = '记录容量保存失败，原容量与历史保留');
    } finally {
      if (mounted) setState(() => _recordCapacityBusy = false);
    }
  }

  LotteryRecordQuery get _recordSelection => LotteryRecordQuery(
      accountId: _allRecordAccounts ? null : Accounts.main.mid,
      query: _recordSearch, kind: _recordKind, state: _recordState);

  Future<void> _exportRecords({required bool file}) async {
    if (!mounted || !_foreground || _owner == null || _recordFileBusy) return;
    final selection = _recordSelection;
    final snapshot = LotteryRecordQuery(accountId: selection.accountId).select(_session.records);
    if (snapshot.isEmpty) { SmartDialog.showToast('所选账号范围暂无记录'); return; }
    final text = selection.exportAll(snapshot);
    final scope = selection.accountId == null ? '全部账号' : '账号 ${selection.accountId}';
    setState(() => _recordFileBusy = true);
    try {
      if (file) {
        final result = await StorageUtils.saveBytes(
          name: 'pilinara_lottery_records_${DateTime.now().millisecondsSinceEpoch}.txt',
          bytes: utf8.encode(text));
        if (mounted && _foreground) SmartDialog.showToast(result == StorageSaveResult.saved
            ? '已导出$scope的 ${snapshot.length} 条记录快照' : '已取消记录导出');
      } else {
        await Utils.copyText(text, needToast: false);
        if (mounted && _foreground) SmartDialog.showToast('已复制$scope的 ${snapshot.length} 条记录快照');
      }
    } catch (_) {
      if (mounted && _foreground) SmartDialog.showToast('记录${file ? '导出' : '复制'}失败，请重试');
    } finally {
      if (mounted) setState(() => _recordFileBusy = false);
    }
  }

  Future<void> _clearEndedParticipations() async {
    if (!mounted || !_foreground || _owner == null || _recordClearBusy || _importing) return;
    final scope = _recordSelection.accountId;
    if (scope != null && scope <= 0) return;
    final accountRevision = Accounts.mainRevision;
    final action = _actionGeneration;
    setState(() => _recordClearBusy = true);
    try {
      await _owner!.run(() {
        if (!mounted || !_foreground || !_lifecycle.allowsAction(action) ||
            accountRevision != Accounts.mainRevision) throw StateError('账号或页面已变化，未清理记录');
        return _session.clearEnded(accountId: scope);
      });
      if (mounted) setState(() {});
      _appendLog('已清理${scope == null ? '全部账号' : '账号 $scope'}已结束的最终结果，未确认记录保留', category: LotteryLogCategory.result);
    } catch (error) {
      if (mounted && _foreground) SmartDialog.showToast('$error');
    } finally {
      if (mounted) setState(() => _recordClearBusy = false);
    }
  }

  Future<void> _exportActions({bool copy = false}) async {
    if (!mounted || !_foreground || _owner == null || _importing || _configFileBusy || _actionExportBusy) return;
    // Freeze the clicked account scope and the entire retained snapshot before
    // clipboard/file awaits; later account switches cannot change this export.
    final accountId = _allActionAccounts ? null : Accounts.main.mid;
    final rows = LotteryActionRecordQuery(accountId: accountId).select(_actionLedger.entries);
    if (rows.isEmpty) { SmartDialog.showToast('所选账号暂无动作记录'); return; }
    final text = LotteryActionRecordQuery.exportText(rows, accountId: accountId);
    final scope = accountId == null ? '全部账号' : '账号 $accountId';
    setState(() => _actionExportBusy = true);
    try {
      if (copy) {
        await Utils.copyText(text, needToast: false);
        if (mounted && _foreground) SmartDialog.showToast('已复制$scope全部 ${rows.length} 条动作记录');
      } else {
        final name = 'pilinara_lottery_actions_${accountId ?? 'all'}_${DateTime.now().millisecondsSinceEpoch}.txt';
        final result = await StorageUtils.saveBytes(name: name, bytes: utf8.encode(text));
        if (mounted && _foreground) SmartDialog.showToast(result == StorageSaveResult.saved
            ? '已导出$scope全部 ${rows.length} 条动作记录' : '已取消动作记录导出');
      }
    } catch (_) {
      if (mounted && _foreground) SmartDialog.showToast(copy ? '动作记录复制失败，请重试' : '动作记录导出失败，请重试');
    } finally {
      if (mounted) setState(() => _actionExportBusy = false);
    }
  }

  void _setMonitoring(bool enabled) {
    if (_importing) return;
    if (enabled && _rooms.isEmpty) {
      SmartDialog.showToast('请先添加直播间');
      return;
    }
    if (!enabled) _stopAutomation(reason: '已停止定时检查');
    setState(() => _monitoring = enabled);
    for (final room in _rooms) { room.liveReminder.reset(); }
    _timer?.cancel();
    _timer = null;
    if (enabled) {
      _lifecycle.invalidateRefresh();
      _appendLog('开始定时检查（天选概览 ${_discovery.summarySeconds} 秒、红包列表 ${_discovery.redSeconds} 秒，自动读取间隔 ${_discovery.readGapMs} 毫秒；后台暂停）');
      if (_foreground) {
        _refreshRooms();
        _timer = Timer.periodic(const Duration(seconds: 1), (_) {
          _refreshRooms();
        });
      }
    } else {
      _lifecycle.invalidateRefresh();
      _appendLog('已停止定时检查');
    }
  }

  Future<void> _refreshRooms({bool manual = false}) async {
    if (_checking || _importing || _followTickRunning || _followPreparing || _session.busy ||
        _rooms.isEmpty || !mounted || !_foreground || (!_monitoring && !manual)) return;
    if (_discoveryAccountRevision != Accounts.mainRevision) {
      _discoveryAccountRevision = Accounts.mainRevision;
      for (final room in _rooms) { room.resetDiscovery(); }
    }
    final accountRevision = Accounts.mainRevision;
    if (!manual && !_rooms.any((room) => room.enabled && room.discoveryDue(DateTime.now()))) return;
    final generation = _refreshGeneration;
    bool isCurrent() => mounted && accountRevision == Accounts.mainRevision &&
        _lifecycle.allowsRefresh(generation) &&
        (manual || _monitoring);
    setState(() => _checking = true);
    var titlesChanged = false;
    try {
      final batch = [
        for (final room in _rooms)
          (room: room, generation: room.runState.generation),
      ];
      for (final entry in batch) {
        final room = entry.room;
        bool roomAllowed() => _rooms.contains(room) &&
            room.runState.allows(entry.generation);
        if (!isCurrent()) return;
        if (!roomAllowed() || (!manual && !room.discoveryDue(DateTime.now()))) continue;
        bool allowed() => isCurrent() && roomAllowed();
        // A low-frequency recheck refreshes all evidence, including live status.
        final force = manual || room.activity.frequency != LotteryRoomFrequency.normal;
        Future<T> read<T extends Object>(LotteryDiscoverySource<T> source,
            Future<T> Function() query, {required String operation}) {
          final notices = _notificationGeneration;
          Future<T> traced() => _diagnostics.run(LotteryRequestKind.discovery, operation, query,
              allowed: () => allowed() && _diagnosticAllowed() && notices == _notificationGeneration,
              emit: _diagnosticLog,
              accountId: Accounts.main.mid, roomId: int.parse(room.id));
          return source.read(
          load: () => manual ? traced() : _discoveryThrottle.read(traced, allowed),
          allowed: allowed, now: DateTime.now, force: force,
        );
        }
        LotteryLiveObservation? liveObservation;
        String? liveError;
        try {
          liveObservation = await read(room.liveSource, () async {
            final data = await LiveLotteryHttp(account: Accounts.main).roomInit(int.parse(room.id));
            return LotteryLiveObservation.parse(data, DateTime.now(), requestedRoomId: int.parse(room.id));
          }, operation: 'LiveStatus');
        } catch (error) {
          liveError = '直播状态：$error';
        }
        if (!allowed()) continue;
        final snapshot = await LotteryRoomRefresh.load(
          allowed: allowed,
          roomTitle: () => read(room.titleSource, () async {
            final result = await LiveHttp.liveRoomInfoH5(roomId: room.id);
            if (!result.isSuccess) throw StateError(result.toString());
            final RoomInfoH5Data data = result.data;
            final title = data.roomInfo?.title ?? '';
            if (title.length > LotteryAssistantConfig.maxTitleLength) {
              throw const FormatException('房间标题过长，保留原标题');
            }
            return title;
          }, operation: 'RoomTitle'),
          summary: () => read(room.summarySource, () async {
            final result = await LiveHttp.liveLotteryInfo(roomId: room.id);
            if (!result.isSuccess) throw StateError(result.toString());
            return LiveLottery.parseSummary(result.data);
          }, operation: 'LotterySummary'),
          redPockets: () => read(room.redSource, () async {
            final result = await LiveHttp.liveRedPocketActiveList(roomId: room.id);
            if (!result.isSuccess) throw StateError(result.toString());
            return LiveLottery.parseRedPocketList(result.data);
          }, operation: 'RedPocketList'),
        );
        if (!isCurrent()) return;
        if (snapshot == null || !roomAllowed()) continue;
        final errors = [...snapshot.errors, if (liveError != null) liveError];
        final now = snapshot.checkedAt;
        final running = snapshot.lotteries.any((item) => item.endsAt == null || item.endsAt!.isAfter(now)) ||
            _session.hasRunningInRoom(accountId: Accounts.main.mid, roomId: int.parse(room.id), at: now,
              canonicalRoomId: liveObservation?.roomIdentity?.canonicalFor(int.parse(room.id), now));
        room.activity
          ..observation = liveObservation
          ..update(now: now, complete: errors.isEmpty, running: running);
        if (snapshot.title != null && snapshot.title != room.title) titlesChanged = true;
        room
          ..title = snapshot.title ?? room.title
          ..lotteries = snapshot.lotteries
          ..lotteryError = errors.isEmpty ? null : errors.join('；')
          ..status = liveError == null ? snapshot.status : '直播状态待确认；${snapshot.status}'
          ..lastChecked = snapshot.checkedAt;
        final liveReminder = room.liveReminder.observe(accountRevision: accountRevision,
          roomId: int.parse(room.id), observation: liveObservation, now: now,
          selected: _notificationsEnabled && _reminders.live && room.notifyLive && room.enabled);
        if (liveReminder != null) unawaited(_sendReminder(LotteryReminderEvent.live, liveReminder, allowed));
        if (_notificationsEnabled) for (final item in snapshot.lotteries) {
          final reminder = LotteryReminder.found(item, accountId: Accounts.main.mid,
            roomId: int.parse(room.id), now: now,
            hasParticipation: _participationFor(room, item) != null);
          if (reminder == null) continue;
          final event = item.kind == '天选' ? LotteryReminderEvent.foundAnchor : LotteryReminderEvent.foundRed;
          unawaited(_sendReminder(event, reminder, allowed));
        }
        // Suppress repeated warnings only; status, scheduling and source errors
        // above are always updated, even when their log line is suppressed.
        if (errors.isEmpty || room.warnings.shouldReport(errors.join('；'), now)) {
          _appendLog('房间 ${room.id} ${room.title} ${room.status}${errors.isEmpty ? '' : '：${errors.join('；')}'}', category: LotteryLogCategory.discovery, level: errors.isEmpty ? LotteryLogLevel.info : LotteryLogLevel.warning);
        }
        setState(() {});
      }
    } catch (error) {
      if (isCurrent() && _schedulerWarnings.shouldReport('discovery', DateTime.now())) {
        _appendLog('活动发现调度异常：$error', category: LotteryLogCategory.discovery, level: LotteryLogLevel.warning);
      }
    } finally {
      // Keep already accepted title updates even if a later room was cancelled.
      if (titlesChanged && mounted && _owner != null && !_configRecovery.blockWrites) await _saveRooms();
      if (mounted) {
        setState(() => _checking = false);
        if (_foreground && _monitoring && generation != _refreshGeneration) {
          unawaited(_refreshRooms());
        }
      }
    }
  }

  @override
  void dispose() {
    _stopFollowAuthorization();
    _automation.disarm();
    _automationTimer?.cancel();
    _lifecycle.dispose();
    _owner?.release();
    _owner = null;
    _resultGeneration++;
    _resultTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _roomController.dispose();
    _configController.dispose();
    _logCapacityInput.dispose();
    _recordCapacityInput.dispose();
    for (final controller in _participationInputs.values) { controller.dispose(); }
    for (final controller in _discoveryInputs.values) { controller.dispose(); }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_owner == null) {
      return SimpleScaffold(
        appBar: AppBar(title: const Text('直播抽奖助手')),
        body: Center(child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('另一个助手页面正在使用账本，或仍有操作保存中。请先关闭原助手页面，再点击重新检查。'),
            const SizedBox(height: 16),
            FilledButton(onPressed: () {
              final lease = _pageCoordinator.acquire();
              if (lease == null) {
                SmartDialog.showToast('原页面或其保存操作尚未结束，请稍后重试');
                return;
              }
              setState(() {
                _owner = lease;
                _loadSavedData();
              });
            }, child: const Text('重新检查并接管')),
          ]),
        )),
      );
    }
    final actionScope = LotteryActionRecordQuery(accountId: _allActionAccounts ? null : Accounts.main.mid).select(_actionLedger.entries);
    final actionRecords = LotteryActionRecordQuery(accountId: _allActionAccounts ? null : Accounts.main.mid,
      query: _actionSearch, action: _actionKind, state: _actionState).select(actionScope);
    final actionPages = (actionRecords.length + 19) ~/ 20;
    final actionPage = _actionPage.clamp(0, actionPages == 0 ? 0 : actionPages - 1);
    final occupiedGold = actionScope.fold<int>(0, (total, entry) => total + entry.plan.gold);
    final theme = Theme.of(context);
    final bottom = MediaQuery.viewPaddingOf(context).bottom;
    final recordSelection = _recordSelection;
    final scopeRecords = LotteryRecordQuery(accountId: recordSelection.accountId).select(_session.records);
    final filteredRecords = recordSelection.select(scopeRecords);
    final recordPages = (filteredRecords.length + 19) ~/ 20;
    final recordPage = _recordPage.clamp(0, recordPages == 0 ? 0 : recordPages - 1);
    final filteredLogs = _logBook.filter(query: _logQuery, level: _logLevel, category: _logCategory);
    final logPages = (filteredLogs.length + 19) ~/ 20;
    final logPage = _logPage.clamp(0, logPages == 0 ? 0 : logPages - 1);
    return SimpleScaffold(
      appBar: AppBar(
        title: const Text('直播抽奖助手'),
        actions: [
          IconButton(
            tooltip: '立即检查',
            onPressed: _checking || _importing || _rooms.isEmpty
                ? null
                : () => _refreshRooms(manual: true),
            icon: const Icon(Icons.refresh),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 12, 16, bottom + 32),
        children: [
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  value: _monitoring,
                  onChanged: _importing ? null : _setMonitoring,
                  title: const Text('活动监控 · 定时检查抽奖活动'),
                  subtitle: Text(
                    !_monitoring
                        ? '当前已停止'
                        : !_foreground
                        ? '应用处于后台，检查已暂停'
                        : '天选概览 ${_discovery.summarySeconds} 秒、红包列表 ${_discovery.redSeconds} 秒；自动读取节流与失败退避',
                  ),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  value: _safeOnly,
                  onChanged: _importing ? null : _setSafeOnly,
                  title: const Text('只筛选符合免费条件的活动'),
                  subtitle: const Text('仅筛选展示；自动参与由下方本次授权开关控制'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(child: Column(children: [
            const Padding(padding: EdgeInsets.all(16), child: Text('活动筛选', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
                SwitchListTile(
                  value: _ignoreFollow,
                  onChanged: _importing || _configFileBusy || _checking || _session.busy || _followPreparing ? null : _setIgnoreFollow,
                  title: const Text('忽略需要关注的活动'),
                  subtitle: const Text('默认忽略；关闭此过滤不会授权关注，也不改变免费展示筛选或参与资格。保存成功后应用并随配置备份；本次执行许可不会保存。'),
                ),
                SwitchListTile(
                  value: _ignoreMedal,
                  onChanged: _importing || _configFileBusy || _checking || _session.busy || _followPreparing
                    ? null : (value) => _setIdentityPreference(LotteryEligibilityKind.medal, value),
                  title: const Text('忽略需要勋章的活动'),
                  subtitle: const Text('默认忽略；关闭仅允许展示，身份条件仍未核验，不开放参与或关注操作。保存开始撤销本次许可，成功后应用。'),
                ),
                SwitchListTile(
                  value: _ignoreGuard,
                  onChanged: _importing || _configFileBusy || _checking || _session.busy || _followPreparing
                    ? null : (value) => _setIdentityPreference(LotteryEligibilityKind.guard, value),
                  title: const Text('忽略需要大航海的活动'),
                  subtitle: const Text('默认忽略；关闭仅允许展示，身份条件仍未核验，不开放参与或关注操作。保存开始撤销本次许可，成功后应用。'),
                ),
                SwitchListTile(
                  value: _ignoreLevel,
                  onChanged: _importing || _configFileBusy || _checking || _session.busy || _followPreparing
                    ? null : (value) => _setIdentityPreference(LotteryEligibilityKind.level, value),
                  title: const Text('忽略需要等级的活动'),
                  subtitle: const Text('默认忽略；关闭仅允许展示，身份条件仍未核验，等级数值不代表资格。保存开始撤销本次许可，成功后应用。'),
                ),
            ])),
          const SizedBox(height: 12),
          Card(child: Column(children: [
            const Padding(padding: EdgeInsets.all(16), child: Text('本次执行授权', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
                SwitchListTile(
                  value: _followGrant?.isCurrent() == true,
                  onChanged: _importing ? null : _setFollowAuthorization,
                  title: const Text('本次允许关注（天选/红包）'),
                  subtitle: const Text('关注会改变账号关系；天选关注主播，红包按新鲜字段关注主播或发送者。可逐项执行，或另开天选/红包自动关注。参与由下方独立许可控制，不会自动取关或投喂。切换账号、后台、停止检查或导入后须重新允许。'),
                ),
                SwitchListTile(
                  value: _autoFollow && _followQueue.authorized,
                  onChanged: _importing ? null : _setAutoFollow,
                  title: const Text('本次授权自动关注（天选/红包）'),
                  subtitle: const Text('默认关闭、不保存。须先允许本次关注并开启定时检查；开启将撤销旧的后续参与许可。只关注明确要求关注且其余条件满足的天选主播或红包主播/发送者；参与须随后另开独立许可，不会自动取关或投喂。'),
                ),
                if (_autoFollow && _followQueue.authorized) Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text('当前账号 ${Accounts.main.mid} · 自动关注排队 ${_followQueue.pending.length}/${_followQueue.capacity} · 发现 ${_followDiscovery.attempts}/${_followDiscovery.limit} · 派发 ${_followQueue.attempts}/${_followQueue.maxAttempts}；读取至少间隔 5 秒，首次随机等待 0–${_followQueue.randomSeconds} 秒，剩余 ${_followQueue.urgentSeconds} 秒临期优先。失败或未知不自动重试。\n${_followQueue.pending.take(20).map((task) => "房间 ${task.plan.roomId} · ${task.plan.lotteryKind} ${task.plan.lotteryId} · ${task.target == LotteryFollowJoinTarget.redPocketSender ? "发送者" : "主播"} ${task.plan.targetUid} · 计划 ${task.scheduledAt.toLocal()}").join("\n")}'),
                ),
                SwitchListTile(
                  value: _followJoinAuthorized,
                  onChanged: _importing ? null : _setFollowJoinAuthorization,
                  title: const Text('关注满足后本次允许参与（天选/红包）'),
                  subtitle: const Text('默认关闭、不保存。已有关注可逐项核验参与，无需允许新增关注；未关注时此入口不补关注。另行允许的手动或自动关注须明确确认后重新核验才能参与；参与不保证中奖。在途开启或重开不补授权，停止、后台、切换账号或导入后须重新允许。'),
                ),
                if (_followPreparing) const Padding(padding: EdgeInsets.all(12),
                  child: Text('正在核验关注资格或处理独立参与；关闭对应许可可取消后续发送，已发送请求仍会保存结果。')),
                if (_followReferences.storageFailed) const Padding(padding: EdgeInsets.all(12),
                  child: Text('关注引用无法恢复或保存，已阻止新关注及关注资格参与；请保留原数据排查。')),
                if (_followStatus != null &&
                    (_followStatusRevision == null || _followStatusRevision == Accounts.mainRevision) &&
                    (_followJoinAuthorized || _followGrant == null || _followGrant!.isCurrent()))
                  Padding(padding: const EdgeInsets.all(12), child: Text(_followStatus!)),
                const Divider(height: 1),
                SwitchListTile(
                  value: _autoAnchor && _automation.authorized,
                  onChanged: _importing ? null : (value) => _setAutoParticipation('天选', value),
                  title: const Text('本次授权自动免费参与天选'),
                  subtitle: const Text('会提交参与请求，不保证中奖；切换账号、后台或停止后需重新开启'),
                ),
                SwitchListTile(
                  value: _autoRed && _automation.authorized,
                  onChanged: _importing ? null : (value) => _setAutoParticipation('人气红包', value),
                  title: const Text('本次授权自动免费参与人气红包'),
                  subtitle: const Text('仅限严格免费资格；此入口不执行关注、取关或投喂'),
                ),
                Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Text(_automation.authorized
                    ? '当前账号 ${Accounts.main.mid} · 排队 ${_automation.pending.length} 项 · 本次尝试 ${_automation.attempts}/${_automation.maxAttempts}；首次随机等待 0–${_automation.randomSeconds} 秒，剩余 ${_automation.urgentSeconds} 秒临期优先。失败或未知不会自动重发。'
                    : '自动参与默认关闭；运行授权不写入配置备份，导入与恢复前台均不会自动开启。')),
                if (_automation.authorized && _automation.pending.isNotEmpty)
                  Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('自动参与队列（上限 ${_automation.capacity} 项，显示前 20 项）'),
                      for (final task in _automation.pending.take(20))
                        Text('房间 ${task.requestedRoomId} → ${task.roomId} · ${task.lottery.kind} ${task.lottery.id} · 计划 ${task.scheduledAt.toLocal().toString().substring(0, 19)}'),
                    ])),
            ])),
          const SizedBox(height: 12),
          Card(child: Column(children: [
            const Padding(padding: EdgeInsets.all(16), child: Text('房间管理', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _roomController,
                          enabled: !_importing,
                          onSubmitted: (_) => _addRoom(),
                          decoration: const InputDecoration(
                            labelText: '房间号或直播地址',
                            hintText: '房间号 / live.bilibili.com/房间号',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      FilledButton.icon(
                        onPressed: _importing ? null : _addRoom,
                        icon: const Icon(Icons.add),
                        label: const Text('添加'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('关系与投喂动作记录', style: theme.textTheme.titleMedium),
              Text(_actionLedger.storageFailed
                ? '动作记录无法恢复或保存，已阻止新关注、取关和投喂；请保留原数据排查。'
                : '保留 ${_actionLedger.entries.length}/${LotteryActionLedger.capacity} 条独立动作记录。明确仅关注天选/红包可在本次允许后逐项关注，或另开本次自动关注；取关和投喂尚未接线。'),
              Wrap(spacing: 8, children: [
                TextButton(onPressed: _actionExportBusy || _importing || _configFileBusy || !_foreground || actionScope.isEmpty
                    ? null : () => _exportActions(copy: true), child: const Text('复制所选账号全部动作')),
                TextButton(onPressed: _actionExportBusy || _importing || _configFileBusy || !_foreground || actionScope.isEmpty
                    ? null : () => _exportActions(), child: Text(_actionExportBusy ? '正在处理动作记录…' : '导出所选账号全部动作 TXT')),
              ]),
              const Text('复制与导出包含所选账号全部保留历史，不受下方搜索、动作/状态筛选或页码限制。'),
              SwitchListTile(value: _allActionAccounts,
                onChanged: _actionExportBusy ? null : (value) => setState(() { _allActionAccounts = value; _actionPage = 0; }),
                title: const Text('查看全部账号动作'), subtitle: const Text('默认仅当前账号；查看历史不会恢复授权或重发动作。')),
              TextField(onChanged: (value) => setState(() { _actionSearch = value; _actionPage = 0; }),
                decoration: const InputDecoration(labelText: '搜索动作（账号/房间/主播/活动/礼物/本次编号）')),
              Wrap(spacing: 4, children: [
                TextButton(onPressed: () => setState(() { _actionKind = null; _actionPage = 0; }),
                  child: Text(_actionKind == null ? '✓ 全部动作' : '全部动作')),
                for (final kind in LotteryActionKind.values)
                  TextButton(onPressed: () => setState(() { _actionKind = kind; _actionPage = 0; }),
                    child: Text('${_actionKind == kind ? '✓ ' : ''}${LotteryActionRecordQuery.actionLabel(kind)}')),
              ]),
              Wrap(spacing: 4, children: [
                TextButton(onPressed: () => setState(() { _actionState = null; _actionPage = 0; }),
                  child: Text(_actionState == null ? '✓ 全部状态' : '全部状态')),
                for (final state in LotteryActionState.values)
                  TextButton(onPressed: () => setState(() { _actionState = state; _actionPage = 0; }),
                    child: Text('${_actionState == state ? '✓ ' : ''}${LotteryActionRecordQuery.stateLabel(state)}')),
              ]),
              Text('所选账号 ${actionScope.length} 条，匹配 ${actionRecords.length} 条；每页 20 条，按创建时间倒序。'),
              Text('所选账号全部历史投喂占用金额 $occupiedGold（百分之一电池）。此为意图占用合计，不是实际扣费证明或可用余额；搜索与筛选不会释放预算。'),
              if (actionRecords.isEmpty) const Text('没有匹配的动作记录'),
              for (final entry in actionRecords.skip(actionPage * 20).take(20))
                Padding(padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(LotteryActionRecordQuery.format(entry))),
              if (actionPages > 1) Row(children: [
                TextButton(onPressed: actionPage == 0 ? null : () => setState(() => _actionPage = actionPage - 1), child: const Text('上一页')),
                Text('${actionPage + 1}/$actionPages'),
                TextButton(onPressed: actionPage + 1 >= actionPages ? null : () => setState(() => _actionPage = actionPage + 1), child: const Text('下一页')),
              ]),
            ]),
          )),
          const SizedBox(height: 12),
          Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('参与时间设置', style: theme.textTheme.titleMedium),
              const Text('仅保存时间参数，不授权提交。保存会停止本次自动参与；0 表示不随机等待，临期仍须通过资格和身份检查。'),
              for (final entry in LotteryParticipationSettings.numericFields.entries)
                Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: TextField(
                  controller: _participationInputs[entry.key], enabled: !_importing && !_configFileBusy,
                  decoration: InputDecoration(labelText: entry.value.label,
                    hintText: '${entry.value.min}–${entry.value.max}，默认 ${entry.value.initial}',
                    border: const OutlineInputBorder(), isDense: true),
                )),
              if (_participationSettingsError != null) Text(_participationSettingsError!),
              FilledButton(onPressed: _importing || _configFileBusy || _checking || _session.busy ? null : _saveParticipationSettings,
                child: const Text('保存参与时间设置并停止本次授权')),
            ]),
          )),
          const SizedBox(height: 12),
          Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('检查与省电设置', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              const Text('仅控制前台活动发现。实际检查完成时间受房间数、网络和读取间隔影响；结果补查独立，手动立即检查可强制刷新。修改后点击保存才生效。'),
              for (final entry in LotteryDiscoverySettings.numericFields.entries)
                Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: TextField(
                  controller: _discoveryInputs[entry.key], enabled: !_importing && !_configFileBusy,
                  decoration: InputDecoration(labelText: entry.value.label,
                    hintText: '${entry.value.min}–${entry.value.max}，默认 ${entry.value.initial}',
                    border: const OutlineInputBorder(), isDense: true),
                )),
              SwitchListTile(value: _draftReduceIdle, title: const Text('无活动房间降频'),
                onChanged: _importing || _configFileBusy ? null : (value) => setState(() => _draftReduceIdle = value)),
              SwitchListTile(value: _draftReduceOffline, title: const Text('未开播房间降频'),
                subtitle: const Text('状态确认且无进行中活动时生效'),
                onChanged: _importing || _configFileBusy ? null : (value) => setState(() => _draftReduceOffline = value)),
              if (_settingsError != null) Text(_settingsError!),
              FilledButton(onPressed: _importing || _configFileBusy || _checking || _session.busy ? null : _saveDiscovery,
                child: const Text('保存检查设置')),
              TextButton(onPressed: _importing || _configFileBusy ? null : () => setState(() => _syncDiscoveryForm()),
                child: const Text('撤销未保存的修改')),
              TextButton(onPressed: _importing || _configFileBusy ? null : () => setState(() => _syncDiscoveryForm(const LotteryDiscoverySettings())),
                child: const Text('填入默认值（保存后生效）')),
            ]),
          )),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('配置备份与导入', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  const Text('版本 8 备份包含房间、启停、开播选择、事件偏好、免费展示筛选、关注及勋章/大航海/等级过滤、检查和参与时间设置，以及日志保留偏好和记录准入容量。兼容版本 1–7；导入停止定时检查并撤销本次执行及系统提醒许可，保留参与记录，不自动申请权限。显式调小日志容量可能清理本机日志历史，未指定的日志偏好保持本机设置。'),
                  const SizedBox(height: 8),
                  TextButton.icon(
                    onPressed: _importing || _configFileBusy || _configRecovery.blockWrites ? null : _copyConfig,
                    icon: const Icon(Icons.copy_outlined),
                    label: const Text('复制当前配置备份'),
                  ),
                  TextButton.icon(
                    onPressed: _importing || _configFileBusy || _configRecovery.blockWrites ? null : _exportConfigFile,
                    icon: const Icon(Icons.download_outlined),
                    label: const Text('保存配置 JSON 文件'),
                  ),
                  TextButton.icon(
                    onPressed: _importing || _configFileBusy ? null : _loadConfigFile,
                    icon: const Icon(Icons.upload_outlined),
                    label: Text(_configFileBusy ? '正在处理配置文件…' : '选择文件并预览'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _configController,
                    enabled: !_importing && !_configFileBusy,
                    minLines: 3,
                    maxLines: 6,
                    onChanged: (_) => setState(() {
                      _pendingConfig = null;
                      _migrationNotes = const [];
                      _previewText = null;
                      _configError = null;
                    }),
                    decoration: const InputDecoration(
                      labelText: '粘贴配置 JSON',
                      hintText: '支持本助手版本 1–7 或原脚本 bili-lottery-config 版本 1',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: _importing || _configFileBusy ? null : _previewConfiguration,
                    child: const Text('解析预览（不会保存）'),
                  ),
                  if (_configRecovery.storageError != null) ...[
                    Text(_configRecovery.storageError!),
                    const Text('当前为恢复默认展示，普通保存已停止。请先保留原数据；重新读取需重开页面，或解析预览有效备份后确认替换原配置。'),
                  ],
                  if (_configError != null) Text(_configError!),
                  if (_pendingConfig case final candidate?) ...[
                    const Divider(),
                    for (final note in _migrationNotes)
                      Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(note)),
                    Text('将替换当前 ${_rooms.length} 个房间：导入 ${candidate.rooms.length} 个，其中启用 ${candidate.rooms.where((room) => room.enabled).length} 个、选择开播提醒 ${candidate.rooms.where((room) => room.notifyLive).length} 个；免费展示筛选${candidate.safeOnly ? "开启" : "关闭"}；忽略关注条件${candidate.ignoreFollow ? "开启" : "关闭"}（不授权执行）。'),
                    Text('身份过滤：忽略勋章${candidate.ignoreMedal ? "开启" : "关闭"}、大航海${candidate.ignoreGuard ? "开启" : "关闭"}、等级${candidate.ignoreLevel ? "开启" : "关闭"}；关闭仅允许展示，身份资格仍未核验，不授权参与。'),
                    Text('事件偏好：${LotteryReminderEvent.values.where(candidate.reminders.allows).map((event) => LotteryReminderSettings.labels[event]).join("、")}；不会开启系统发送。'),
                    Text('检查设置：天选 ${candidate.discovery.summarySeconds} 秒，红包 ${candidate.discovery.redSeconds} 秒，读取间隔 ${candidate.discovery.readGapMs} 毫秒；闲置降频${candidate.discovery.reduceIdle ? "开启" : "关闭"}（无活动 ${candidate.discovery.idleAfterSeconds} 秒后，每 ${candidate.discovery.idleSeconds} 秒复查），未开播降频${candidate.discovery.reduceOffline ? "开启" : "关闭"}（${candidate.discovery.offlineSeconds} 秒）。'),
                    Text('参与时间：随机窗口 ${candidate.participation.randomSeconds} 秒，临期 ${candidate.participation.urgentSeconds} 秒；不会开启自动参与。'),
                    Text('日志保留：容量${candidate.logLimit == null ? "未指定，保持本机" : "${candidate.logLimit} 条"}；重要日志优先${candidate.smartLogRetention == null ? "未指定，保持本机" : candidate.smartLogRetention! ? "开启" : "关闭"}。'),
                    const Text('日志按本应用重要日志优先策略处理，业务上下文随整条事件保留，不完整复刻原脚本的跨条请求关联。每页仍为 20 条，总正文预算仍生效；缩容可能删除历史，调大无法恢复。'),
                    Text('记录容量：${candidate.recordLimit == null ? "未指定，保持本机" : "${candidate.recordLimit} 条"}；只限制新增记录，不删除任何历史或防重凭据，满额后阻止新增参与。'),
                    const Text('先保存房间与偏好，再分别保存日志策略和记录容量；任一步失败不会回滚其他已成功存储。重开页面以各自日志/账本快照为准，可重新预览导入重试。'),
                    if (candidate.rooms.isEmpty)
                      const Text('注意：该配置将清空房间列表。'),
                    for (final room in candidate.rooms.take(8))
                      Text('${room.id} · ${room.enabled ? "启用" : "停用"} · ${room.title}'),
                    if (candidate.rooms.length > 8)
                      Text('另有 ${candidate.rooms.length - 8} 个房间，完整列表见上方 JSON。'),
                    const SizedBox(height: 8),
                    FilledButton(
                      onPressed: _importing || _configFileBusy || _checking || _session.busy || _logSettingsBusy || _recordCapacityBusy
                          ? null : _applyConfiguration,
                      child: Text(_importing ? '正在保存配置…' : '替换当前配置'),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text('监控房间（${_rooms.length}）', style: theme.textTheme.titleMedium),
                ),
                if (_checking) ...[
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  Text('检查中', style: theme.textTheme.bodySmall),
                ],
              ],
            ),
          ),
          if (_rooms.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    Icon(
                      Icons.live_tv_outlined,
                      size: 32,
                      color: theme.colorScheme.outline,
                    ),
                    const SizedBox(height: 8),
                    const Text('还没有添加直播间'),
                    const SizedBox(height: 4),
                    Text(
                      '添加房间后可定时查看其公开信息。',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            )
          else
            ..._rooms.map((room) {
              final visible = room.visibleLotteries(
                safeOnly: _safeOnly, preferences: _identityPreferences);
              return Card(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ListTile(
                      leading: const Icon(Icons.live_tv_outlined),
                      title: Text(room.title.isEmpty ? '直播间 ${room.id}' : room.title),
                      subtitle: Text(room.summary(safeOnly: _safeOnly, preferences: _identityPreferences)),
                      isThreeLine: true,
                      trailing: IconButton(
                        tooltip: '移除房间',
                        onPressed: _importing ? null : () => _removeRoom(room),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ),
                    SwitchListTile(
                      value: room.enabled,
                      onChanged: _importing ? null : (enabled) => _setRoomEnabled(room, enabled),
                      title: const Text('启用此房间'),
                      subtitle: const Text('停用后暂停活动查询和新参与，已有记录仍可查询结果'),
                    ),
                    SwitchListTile(value: room.notifyLive, title: const Text('开播提醒'),
                      subtitle: const Text('同时启用此房间、开播事件偏好和本次页面系统提醒后生效'),
                      onChanged: _importing || _checking || _session.busy || _configFileBusy ? null :
                        (value) => _saveReminderPreferences(_reminders, room: room, notifyLive: value)),
                    for (final lottery in visible) ...[
                      const Divider(height: 1),
                      ListTile(
                        title: Text('${lottery.kind} · ${lottery.prize}'),
                        subtitle: Text(
                          '${lottery.joinSafety == true ? "免费字段筛选通过（非官方确认）" : lottery.joinSafety == false ? "不符合免费筛选" : "资格未知"} · ${lottery.joinSafetyReason ?? "暂无说明"}',
                        ),
                        trailing: _participationFor(room, lottery) != null
                            ? Text(_participationFor(room, lottery)!.stateText)
                            : FilledButton.tonal(
                                onPressed: !_importing && room.enabled && _canJoin(lottery) && !_session.busy
                                    ? () => _runJoin(room, lottery)
                                    : null,
                                child: const Text('手动参加'),
                              ),
                      ),
                      if (lottery.identityDiagnosticText case final diagnostic?)
                        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          child: Text(diagnostic)),
                      if ({'天选', '人气红包'}.contains(lottery.kind) && lottery.joinSafety != true &&
                          !_hasIdentityRequirement(lottery))
                        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          child: Align(alignment: Alignment.centerLeft,
                            child: TextButton(
                              onPressed: !_ignoreFollow && _followJoinAuthorized &&
                                  !_followPreparing && !_session.busy && _actionAllowed() &&
                                  !_configFileBusy && room.enabled && !_followReferences.storageFailed &&
                                  _recordStorageError == null && _participationFor(room, lottery) == null &&
                                  lottery.endsAt != null && !lottery.expired
                                  ? () => _runExistingFollowJoin(room, lottery) : null,
                              child: const Text('核验已有关注并参与（不新增关注）'),
                            ))),
                      if ({'天选', '人气红包'}.contains(lottery.kind) && lottery.joinSafety != true &&
                          !_hasIdentityRequirement(lottery))
                        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          child: Align(alignment: Alignment.centerLeft,
                            child: TextButton(
                              onPressed: !_ignoreFollow && _followGrant?.isCurrent() == true &&
                                  !_followPreparing && !_session.busy && _actionAllowed() &&
                                  !_configFileBusy && room.enabled && !_actionLedger.storageFailed &&
                                  !_followReferences.storageFailed && _recordStorageError == null &&
                                  lottery.endsAt != null && !lottery.expired
                                  ? () => _runFollow(room, lottery) : null,
                              child: Text(_followJoinAuthorized
                                ? '执行关注并核验参与（仅限明确仅关注条件）'
                                : '执行关注（不参与，仅限明确仅关注条件）'),
                            ))),
                    ],
                  ],
                ),
              );
            }),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Row(
              children: [
                Expanded(child: Text('参与与结果（${scopeRecords.length}）', style: theme.textTheme.titleMedium)),
                TextButton(
                  onPressed: _recordClearBusy || _importing || _session.busy ||
                      !scopeRecords.any((item) => item.finalResult) ? null : _clearEndedParticipations,
                  child: Text(_recordClearBusy ? '清理中…' : '清理已结束结果'),
                ),
              ],
            ),
          ),
          Card(child: Column(children: [
            SwitchListTile(value: _notificationsEnabled,
              onChanged: _notificationBusy || _importing ? null : _setNotifications,
              title: const Text('本次页面系统提醒'),
              subtitle: Text(_notificationBusy ? '正在检查通知权限…' :
                '本次手动授权；仅前台发送，关闭页面停止。当前接入 Android；系统允许不代表必定展示。事件偏好与房间选择可保存，导入不会开启发送。')),
            for (final event in LotteryReminderEvent.values)
              SwitchListTile(value: _reminders.allows(event),
                title: Text(LotteryReminderSettings.labels[event]!),
                onChanged: _importing || _checking || _session.busy || _configFileBusy ? null :
                  (value) => _saveReminderPreferences(_reminders.withEvent(event, value))),
            const Padding(padding: EdgeInsets.all(12), child: Text('偏好保存成功后生效；中奖仅使用本人所得且不补发旧中奖。开播须在房间卡片选择，并在本次运行内先观察未开播再观察开播；延迟取决于检查周期。')),
            for (final error in [_notificationFeedback.permissionError,
                _notificationFeedback.preferenceError, _notificationFeedback.sendError])
              if (error != null) Padding(padding: const EdgeInsets.all(12), child: Text(error)),
          ])),
          Card(child: SwitchListTile(
            value: _pollResults,
            onChanged: _importing ? null : _setResultPolling,
            title: const Text('自动补查已保存结果（仅查询）'),
            subtitle: const Text('本次页面手动开启；后台暂停，关闭页面停止。仅查当前账号一天内已结束的待确认记录，每批最多 3 条、每条最多 6 次，失败递增间隔；不会重新参与。'),
          )),
          Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SwitchListTile(value: _allRecordAccounts,
              onChanged: (value) => setState(() { _allRecordAccounts = value; _recordPage = 0; }),
              title: const Text('查看全部账号记录'),
              subtitle: const Text('默认仅当前账号；复制、导出与清理作用于此账号范围全部记录，不受下方搜索或页码影响。清理仅删除已结束的最终结果，保留未确认提交意图。')),
            TextField(onChanged: (value) => setState(() { _recordSearch = value; _recordPage = 0; }),
              decoration: const InputDecoration(labelText: '搜索记录（房间/输入别名/活动/奖品/状态/说明）')),
            Wrap(spacing: 4, children: [
              TextButton(onPressed: () => setState(() { _recordKind = null; _recordPage = 0; }),
                child: Text(_recordKind == null ? '✓ 全部类型' : '全部类型')),
              for (final kind in const ['天选', '人气红包'])
                TextButton(onPressed: () => setState(() { _recordKind = kind; _recordPage = 0; }),
                  child: Text('${_recordKind == kind ? '✓ ' : ''}$kind')),
            ]),
            Wrap(spacing: 4, children: [
              TextButton(onPressed: () => setState(() { _recordState = null; _recordPage = 0; }),
                child: Text(_recordState == null ? '✓ 全部状态' : '全部状态')),
              for (final state in LotteryParticipationState.values)
                TextButton(onPressed: () => setState(() { _recordState = state; _recordPage = 0; }),
                  child: Text('${_recordState == state ? '✓ ' : ''}${switch (state) {
                    LotteryParticipationState.submitting => '提交意图', LotteryParticipationState.unknown => '待确认',
                    LotteryParticipationState.joined => '待开奖', LotteryParticipationState.won => '中奖',
                    LotteryParticipationState.notWon => '未中奖'}}')),
            ]),
            Text('所选账号范围 ${scopeRecords.length} 条，匹配 ${filteredRecords.length} 条；每页 20 条。'),
            Text('全部账号共 ${_session.records.length}/${_session.capacity} 条；容量仅限制新记录，不裁剪历史或未确认意图。超过容量时需清理已结束结果或提高容量。'),
            TextField(controller: _recordCapacityInput,
              enabled: !_importing && !_configFileBusy && !_recordCapacityBusy && !_session.busy && _recordStorageError == null,
              decoration: const InputDecoration(labelText: '参与记录准入容量（20–2000 条，包含于配置备份）')),
            TextButton(onPressed: _importing || _configFileBusy || _recordCapacityBusy || _session.busy || _recordStorageError != null
                ? null : _saveRecordCapacity, child: Text(_recordCapacityBusy ? '保存中…' : '保存记录容量（不删除历史）')),
            if (_recordStorageError != null) Text(_recordStorageError!),
            if (_recordCapacityError != null) Text(_recordCapacityError!),
            Wrap(spacing: 8, children: [
              TextButton(onPressed: _recordFileBusy || scopeRecords.isEmpty ? null : () => _exportRecords(file: false),
                child: const Text('复制所选账号全部记录')),
              TextButton(onPressed: _recordFileBusy || scopeRecords.isEmpty ? null : () => _exportRecords(file: true),
                child: Text(_recordFileBusy ? '处理中…' : '导出所选账号全部记录 TXT')),
            ]),
            if (recordPages > 1) Row(children: [
              TextButton(onPressed: recordPage == 0 ? null : () => setState(() => _recordPage = recordPage - 1),
                child: const Text('上一页')),
              Text('${recordPage + 1}/$recordPages'),
              TextButton(onPressed: recordPage + 1 >= recordPages ? null : () => setState(() => _recordPage = recordPage + 1),
                child: const Text('下一页')),
            ]),
          ]))),
          if (filteredRecords.isEmpty)
            const Card(child: Padding(padding: EdgeInsets.all(16), child: Text('所选账号范围没有匹配记录；搜索不删除账本，也不会重新参与。')))
          else
            ...filteredRecords.skip(recordPage * 20).take(20).map((record) => Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${record.kind} · 奖池：${record.prize}',
                            style: theme.textTheme.titleMedium),
                          const SizedBox(height: 4),
                          Text('账号 ${record.accountId} · 房间 ${record.roomId} · 活动 ${record.lotteryId} · ${record.stateText}'),
                          Text('记录时间：${record.createdAt.toLocal()}${record.requestedRoomId == null ? '' : ' · 输入房间 ${record.requestedRoomId}'}'),
                          Text(record.message),
                          if (record.resultProof != null) Text('结果证据：${record.resultProof!.description}'),
                          if (record.state == LotteryParticipationState.won) ...[
                            const SizedBox(height: 4),
                            Text('个人所得：${record.personalPrize ?? "待确认，请查看官方记录"}'),
                            if (record.canQueryPersonalPrize) TextButton.icon(
                              onPressed: _importing || _checking || _session.busy
                                  || record.accountId != Accounts.main.mid ? null : () => _refreshPersonalPrize(record),
                              icon: const Icon(Icons.refresh),
                              label: const Text('补查个人明细（仅查询）'),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (!record.finalResult) IconButton(
                      tooltip: '查询参与和开奖状态',
                      onPressed: _importing || _session.busy || record.accountId != Accounts.main.mid ? null : () => _refreshParticipation(record),
                      icon: const Icon(Icons.refresh),
                    ),
                  ],
                ),
              ),
            )),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text('运行日志', style: theme.textTheme.titleMedium),
                ),
                IconButton(
                  tooltip: _exportingLogs ? '日志导出中' : '导出全部已保留日志为 TXT',
                  onPressed: _exportingLogs || _logs.isEmpty ? null : _exportLogs,
                  icon: const Icon(Icons.download_outlined),
                ),
                IconButton(
                  tooltip: '复制全部已保留日志（不受筛选或页码限制）',
                  onPressed: _logs.isEmpty ? null : _copyLogs,
                  icon: const Icon(Icons.copy_outlined),
                ),
                TextButton.icon(
                  onPressed: _logs.isEmpty || _logMutationBlocked ? null : _clearLogs,
                  icon: const Icon(Icons.delete_sweep_outlined),
                  label: const Text('清空'),
                ),
              ],
            ),
          ),
          Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(onChanged: (value) => setState(() { _logQuery = value; _logPage = 0; }),
                decoration: const InputDecoration(labelText: '搜索全部保留日志', hintText: '房间号、活动编号或关键字')),
              const SizedBox(height: 8),
              Wrap(spacing: 4, children: [
                TextButton(onPressed: () => setState(() { _logLevel = null; _logPage = 0; }),
                  child: Text(_logLevel == null ? '✓ 全部级别' : '全部级别')),
                for (final level in LotteryLogLevel.values)
                  TextButton(onPressed: () => setState(() { _logLevel = level; _logPage = 0; }),
                    child: Text('${_logLevel == level ? "✓ " : ""}${level.label}')),
              ]),
              Wrap(spacing: 4, children: [
                TextButton(onPressed: () => setState(() { _logCategory = null; _logPage = 0; }),
                  child: Text(_logCategory == null ? '✓ 全部类别' : '全部类别')),
                for (final category in LotteryLogCategory.values)
                  TextButton(onPressed: () => setState(() { _logCategory = category; _logPage = 0; }),
                    child: Text('${_logCategory == category ? "✓ " : ""}${category.label}')),
              ]),
              Text('保留 ${_logs.length}/${_logBook.capacity} 条，匹配 ${filteredLogs.length} 条。筛选只影响显示；复制、导出和清空作用于全部保留内容。'),
              TextField(controller: _logCapacityInput, enabled: !_logMutationBlocked,
                decoration: const InputDecoration(labelText: '日志保留容量（20–2000 条）',
                  helperText: '保存成功才裁剪旧日志；容量与优先策略包含在配置备份中，导入缺字段时保留本机值。')),
              SwitchListTile(
                value: _logBook.smartRetention,
                onChanged: _logMutationBlocked ? null : _setSmartLogRetention,
                title: const Text('优先保留重要日志'),
                subtitle: const Text('达到容量或正文预算时，优先保留成功、警告、错误和中奖，再保留较新的常规日志；同级较旧内容仍会淘汰。设置包含在配置备份中，保存失败保留原设置。'),
              ),
              const Text('请求诊断仅在请求完成后成组记录所选阶段和结构摘要，不记录正文、凭据或签名。关闭不影响请求/参与；账号切换、后台或设置变化丢弃旧在途诊断。选项仅本机保存。'),
              for (final option in LotteryDiagnosticSettings.labels.entries)
                SwitchListTile(value: _diagnostics.settings.toMap()[option.key]!,
                  title: Text(option.value), onChanged: _logMutationBlocked ? null :
                    (value) => _setDiagnostic(option.key, value)),
              TextButton(onPressed: _logMutationBlocked ? null : _saveLogCapacity,
                child: Text(_logSettingsBusy ? '保存中…' : '保存容量并裁剪')),
              if (_logBook.storageError != null) Text(_logBook.storageError!),
              if (_diagnostics.storageError != null) Text(_diagnostics.storageError!),
              if (_logError != null) Text(_logError!),
              const SizedBox(height: 8),
              if (filteredLogs.isEmpty) Text(_logs.isEmpty ? '暂无日志' : '没有匹配的日志'),
              for (final log in filteredLogs.skip(logPage * 20).take(20))
                Padding(padding: const EdgeInsets.only(bottom: 8),
                  child: Text('[${log.level.label}·${log.category.label}] ${log.displayText}', style: theme.textTheme.bodySmall)),
              if (logPages > 0) Wrap(spacing: 8, children: [
                TextButton(onPressed: logPage == 0 ? null : () => setState(() => _logPage = logPage - 1),
                  child: const Text('上一页')),
                Text('${logPage + 1}/$logPages 页，每页 20 条'),
                TextButton(onPressed: logPage + 1 >= logPages ? null : () => setState(() => _logPage = logPage + 1),
                  child: const Text('下一页')),
              ]),
            ],
          ))),
          const SizedBox(height: 12),
          Text(
            '本页在应用前台时监控天选和红包活动，默认不发送自动操作。自动免费参与须单独开启本次许可；天选和红包关注可逐项手动执行，或另开本次自动关注。已有关注参与及关注后的后续参与均须独立许可，后续许可须在实际执行关注前开启；关系确认后还会重新核验资格。活动信息不代表参与资格，参与不保证中奖；不会自动取关或投喂。停止、后台、导入或关闭页面撤销本次许可，恢复前台不自动开启。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
        ],
      ),
    );
  }
}
