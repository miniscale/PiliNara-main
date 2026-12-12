import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/models_new/live/lottery_config.dart';
import 'package:PiliPlus/models_new/live/lottery_notification_client.dart';
import 'package:PiliPlus/pages/lottery_assistant/view.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

// Run this file in its own Flutter test isolate: GStorage.setting is late final.
// Keep the real page, anonymous account, Hive disk box and SmartDialog overlay.
// The test binding blocks the anonymous fingerprint HTTP request; do not install
// a real HttpClient override, call app main, or initialize signed-in accounts.
// Context7 was quota-blocked; fixture APIs were checked against local sources.
const _configKey = 'lotteryAssistantConfig';
const _legacyRoomsKey = 'lotteryAssistantRooms';
const _logsKey = 'lotteryAssistantLogs';
const _diagnosticsKey = 'lotteryAssistantDiagnostics';
const _logRecovery = '日志存储读取失败或数据损坏，已暂停保存，请重新打开页面后重试';
const _diagnosticRecovery = '请求诊断设置读取失败或数据损坏，已暂停保存，请重新打开页面后重试';
const _pollingTitle = '自动补查已保存结果（仅查询）';
const _pollingStarted = '已开启前台结果补查（仅查询）';
const _leaseBlocked = '另一个助手页面正在使用账本，或仍有操作保存中。请先关闭原助手页面，再点击重新检查。';
const _guardToast =
    '当前为恢复默认展示，普通保存已停止。请重开页面重新读取，或预览有效备份后确认替换原配置。';

Widget _host(Widget child) => MaterialApp(
  navigatorObservers: [FlutterSmartDialog.observer],
  builder: FlutterSmartDialog.init(),
  home: child,
);

Finder _switch(String title) => find.widgetWithText(SwitchListTile, title);
Finder _input(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

// The page uses a lazy ListView. Reset its outer scrollable before seeking so
// targets above the current viewport are also reachable, without private State.
Future<void> _reveal(WidgetTester tester, Finder target) async {
  final outer = find.descendant(
    of: find.byType(ListView).first,
    matching: find.byType(Scrollable),
  ).first;
  tester.state<ScrollableState>(outer).position.jumpTo(0);
  await tester.pump();
  await tester.scrollUntilVisible(target, 400, scrollable: outer, maxScrolls: 80);
  await tester.pump();
}

Future<void> _flushStorage(WidgetTester tester, Box<dynamic> box) async {
  // Start/continue page Futures in the test zone, including toast timers. Yield
  // real time only for disk IO, then pump the fake-zone continuations. Awaiting
  // a fake-zone write inside runAsync can otherwise deadlock its microtasks.
  for (var pass = 0; pass < 2; pass++) {
    var complete = false;
    Object? failure;
    unawaited(box.flush().then<void>(
      (_) { complete = true; },
      onError: (Object error) { failure = error; complete = true; },
    ));
    for (var attempt = 0; !complete && attempt < 100; attempt++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(complete, isTrue, reason: 'Real Hive flush exceeded bounded IO wait.');
    if (failure != null) throw failure!;
    await tester.pump();
  }
}

Future<void> _tapAndFlush(
  WidgetTester tester,
  Box<dynamic> box,
  Finder target,
) async {
  await _reveal(tester, target);
  await tester.tap(target);
  await _flushStorage(tester, box);
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _unmount(WidgetTester tester, Box<dynamic> box) async {
  // Bound the real toast's lifetime before removing its overlay. No
  // pumpAndSettle: a forgotten periodic timer must not keep this helper alive.
  await _flushStorage(tester, box);
  await tester.pump(const Duration(seconds: 10));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pumpWidget(_host(const SizedBox.shrink()));
  await tester.pump();
  expect(tester.takeException(), isNull);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late Box<dynamic> box;
  late Account anonymous;
  late StreamSubscription<BoxEvent> watch;
  final events = <BoxEvent>[];

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('lottery_widget_');
    Hive.init(directory.path);
    box = await Hive.openBox<dynamic>('lottery_widget_settings');
    GStorage.setting = box; // The only assignment in this entire test isolate.
    await box.put(SettingBoxKey.retryCount, 0);
    anonymous = Accounts.main;
    expect(anonymous, isA<AnonymousAccount>());
    expect(anonymous.mid, 0);
    expect(anonymous.isLogin, isFalse);
  });

  setUp(() async {
    await box.clear();
    await box.put(SettingBoxKey.retryCount, 0);
    events.clear();
    watch = box.watch().listen(events.add);
    expect(identical(Accounts.main, anonymous), isTrue);
  });

  tearDown(() async {
    await watch.cancel();
  });

  tearDownAll(() async {
    await box.close();
    await directory.delete(recursive: true);
  });

  for (final boundary in ['background', 'dispose']) {
    testWidgets('pending notification authorization cannot survive $boundary', (tester) async {
      final status = Completer<Object?>();
      var calls = 0;
      final client = LotteryNotificationClient(supported: true,
        invoke: (method, _) {
          expect(method, 'lotteryNotificationStatus');
          calls++;
          return status.future;
        }, requestPermission: () async => fail('ready must not request permission'));
      try {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpWidget(_host(LotteryAssistantPage(notificationClient: client)));
        await tester.pump();
        final toggle = _switch('本次页面系统提醒');
        await _reveal(tester, toggle);
        await tester.tap(toggle);
        await tester.pump();
        expect(calls, 1);
        expect(tester.widget<SwitchListTile>(toggle).value, false);
        expect(find.text('正在检查通知权限…'), findsOneWidget);
        if (boundary == 'dispose') {
          await tester.pumpWidget(_host(const SizedBox.shrink()));
          await tester.pump();
        } else {
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await tester.pump();
        }
        status.complete('ready');
        await tester.pump();
        await tester.pump();
        if (boundary == 'dispose') {
          await tester.pumpWidget(_host(LotteryAssistantPage(notificationClient: client)));
          await tester.pump();
        }
        await _reveal(tester, toggle);
        expect(tester.widget<SwitchListTile>(toggle).value, false);
        expect(find.text('正在检查通知权限…'), findsNothing);
        expect(calls, 1, reason: 'Remount/resume must not authorize implicitly.');
        expect(events, isEmpty);
        expect(tester.takeException(), isNull);
      } finally {
        if (!status.isCompleted) status.complete('ready');
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _unmount(tester, box);
      }
    });
  }

  for (final lateError in [false, true]) {
    testWidgets('configuration import invalidates pending notification ${lateError ? "error" : "ready"}', (tester) async {
      final status = Completer<Object?>();
      var calls = 0;
      final client = LotteryNotificationClient(supported: true,
        invoke: (method, _) {
          expect(method, 'lotteryNotificationStatus');
          calls++;
          return status.future;
        }, requestPermission: () async => fail('import must not request permission'));
      final backup = LotteryAssistantConfig(rooms: [], safeOnly: true);
      try {
        await tester.pumpWidget(_host(LotteryAssistantPage(notificationClient: client)));
        await tester.pump();
        final toggle = _switch('本次页面系统提醒');
        await _reveal(tester, toggle);
        await tester.tap(toggle);
        await tester.pump();
        expect(calls, 1);
        expect(find.text('正在检查通知权限…'), findsOneWidget);
        final input = _input('粘贴配置 JSON');
        await _reveal(tester, input);
        await tester.enterText(input, backup.toJson());
        await _reveal(tester, find.text('解析预览（不会保存）'));
        await tester.tap(find.text('解析预览（不会保存）'));
        await tester.pump();
        expect(events, isEmpty, reason: 'Preview does not save or revoke by itself.');
        await _tapAndFlush(tester, box, find.text('替换当前配置'));
        expect(box.get(_configKey), backup.toMap(), reason: 'Use a completed real import, not only preview.');
        final committed = box.toMap();
        events.clear();
        if (lateError) {
          status.completeError(StateError('late status failure'));
        } else {
          status.complete('ready');
        }
        await tester.pump();
        await tester.pump();
        await _reveal(tester, toggle);
        expect(tester.widget<SwitchListTile>(toggle).value, false);
        expect(find.text('正在检查通知权限…'), findsNothing);
        expect(find.text('通知平台不可用，未开启系统提醒'), findsNothing);
        expect(calls, 1);
        expect(box.toMap(), committed);
        expect(events, isEmpty, reason: 'Late authorization cannot persist a new grant.');
        expect(tester.takeException(), isNull);
      } finally {
        if (!status.isCompleted) status.complete('ready');
        await tester.pump();
        await _unmount(tester, box);
      }
    });
  }

  testWidgets('notification transport failure is shown and explicit retry clears it', (tester) async {
    var calls = 0;
    final client = LotteryNotificationClient(supported: true,
      invoke: (method, _) async {
        expect(method, 'lotteryNotificationStatus');
        if (++calls == 1) throw StateError('offline');
        return 'ready';
      }, requestPermission: () async => fail('ready must not request permission'));
    try {
      await tester.pumpWidget(_host(LotteryAssistantPage(notificationClient: client)));
      await tester.pump();
      final toggle = _switch('本次页面系统提醒');
      await _reveal(tester, toggle);
      await tester.tap(toggle);
      await tester.pump();
      await tester.pump();
      expect(tester.widget<SwitchListTile>(toggle).value, false);
      await _reveal(tester, find.text('通知平台不可用，未开启系统提醒'));
      expect(find.text('通知平台不可用，未开启系统提醒'), findsOneWidget);
      await _reveal(tester, toggle);
      await tester.tap(toggle);
      await tester.pump();
      await tester.pump();
      expect(tester.widget<SwitchListTile>(toggle).value, true);
      expect(find.text('通知平台不可用，未开启系统提醒'), findsNothing);
      expect(calls, 2);
      expect(events, isEmpty);
      expect(tester.takeException(), isNull);
    } finally {
      await _unmount(tester, box);
    }
  });

  testWidgets('real empty page is inert and releases its lease on unmount', (
    tester,
  ) async {
    try {
      await tester.pumpWidget(_host(const LotteryAssistantPage()));
      await tester.pump();
      expect(find.text('直播抽奖助手'), findsOneWidget);
      expect(tester.widget<IconButton>(find.byTooltip('立即检查')).onPressed, isNull);
      await _reveal(tester, find.text('监控房间（0）'));
      expect(find.text('监控房间（0）'), findsOneWidget);
      await _reveal(tester, find.text('解析预览（不会保存）'));
      expect(find.text(LotteryConfigRecovery.recoveryError), findsNothing);
      expect(box.containsKey(_configKey), isFalse);
      expect(events, isEmpty);
      expect(tester.takeException(), isNull);
      await _unmount(tester, box);

      await tester.pumpWidget(_host(const LotteryAssistantPage()));
      await tester.pump();
      expect(find.text('重新检查并接管'), findsNothing);
      expect(find.byTooltip('立即检查'), findsOneWidget);
      expect(identical(Accounts.main, anonymous), isTrue);
    } finally {
      await _unmount(tester, box);
    }
  });

  testWidgets('bad config blocks ordinary saves without falling back to legacy', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await box.put(_configKey, 7);
      await box.put(_legacyRoomsKey, [
        {'id': '123', 'title': 'legacy sentinel', 'enabled': true, 'notifyLive': false},
      ]);
    });
    events.clear();
    try {
      await tester.pumpWidget(_host(const LotteryAssistantPage()));
      await tester.pump();
      await _reveal(tester, find.text(LotteryConfigRecovery.recoveryError));
      expect(find.text(LotteryConfigRecovery.recoveryError), findsOneWidget);
      await _reveal(tester, find.text('监控房间（0）'));
      expect(find.text('监控房间（0）'), findsOneWidget);
      expect(tester.widget<IconButton>(find.byTooltip('立即检查')).onPressed, isNull);

      final filter = _switch('只筛选符合免费条件的活动');
      await _tapAndFlush(tester, box, filter);
      expect(tester.widget<SwitchListTile>(filter).value, isFalse);
      expect(find.text(_guardToast), findsOneWidget);
      expect(box.get(_configKey), 7);
      expect(box.containsKey(_logsKey), isFalse);
      expect(events, isEmpty, reason: 'Rejected save must emit no Hive writes.');
      expect(tester.takeException(), isNull);
    } finally {
      await _unmount(tester, box);
    }
  });

  testWidgets('bad logs retain memory events and reject clear, capacity and retention writes', (
    tester,
  ) async {
    await tester.runAsync(() => box.put(_logsKey, 7));
    events.clear();
    try {
      await tester.pumpWidget(_host(const LotteryAssistantPage()));
      await tester.pump();
      await _reveal(tester, find.text(_logRecovery));
      expect(find.text(_logRecovery), findsOneWidget);
      expect(find.text(_diagnosticRecovery), findsNothing);
      expect(find.text(LotteryConfigRecovery.recoveryError), findsNothing);

      // This anonymous, empty-ledger toggle starts a real Timer but returns at
      // the account gate before creating a business gateway or HTTP request.
      await _tapAndFlush(tester, box, _switch(_pollingTitle));
      await _reveal(tester, find.textContaining(_pollingStarted));
      expect(find.textContaining(_pollingStarted), findsOneWidget);
      expect(find.text('保留 1/300 条，匹配 1 条。筛选只影响显示；复制、导出和清空作用于全部保留内容。'), findsOneWidget);
      expect(box.get(_logsKey), 7);
      expect(events, isEmpty);

      final clear = find.widgetWithText(TextButton, '清空');
      await _reveal(tester, clear);
      expect(tester.widget<TextButton>(clear).onPressed, isNotNull);
      await _tapAndFlush(tester, box, clear);
      expect(find.text('日志保存失败，保留当前记录，可重试'), findsOneWidget);
      await _reveal(tester, find.textContaining(_pollingStarted));
      expect(find.textContaining(_pollingStarted), findsOneWidget);

      final capacity = _input('日志保留容量（20–2000 条）');
      await _reveal(tester, capacity);
      await tester.enterText(capacity, '20');
      await _tapAndFlush(tester, box, find.text('保存容量并裁剪'));
      await _reveal(tester, capacity);
      expect(tester.widget<TextField>(capacity).controller!.text, '20');
      expect(find.text('保留 1/300 条，匹配 1 条。筛选只影响显示；复制、导出和清空作用于全部保留内容。'), findsOneWidget);
      final retention = _switch('优先保留重要日志');
      await _tapAndFlush(tester, box, retention);
      expect(tester.widget<SwitchListTile>(retention).value, isTrue);
      await _reveal(tester, find.text(_logRecovery));
      expect(find.text(_logRecovery), findsOneWidget);
      expect(box.get(_logsKey), 7);
      expect(box.containsKey(_configKey), isFalse);
      expect(box.containsKey(_diagnosticsKey), isFalse);
      expect(events, isEmpty, reason: 'Even rejected log mutations must emit no Hive writes.');
      expect(tester.takeException(), isNull);
    } finally {
      await _unmount(tester, box);
    }
  });

  testWidgets('bad diagnostics keep disabled defaults and reject saving without writes', (
    tester,
  ) async {
    await tester.runAsync(() => box.put(_diagnosticsKey, 7));
    events.clear();
    try {
      await tester.pumpWidget(_host(const LotteryAssistantPage()));
      await tester.pump();
      await _reveal(tester, find.text(_diagnosticRecovery));
      expect(find.text(_diagnosticRecovery), findsOneWidget);
      expect(find.text(_logRecovery), findsNothing);
      expect(find.text(LotteryConfigRecovery.recoveryError), findsNothing);
      final diagnostic = _switch('启用请求诊断');
      await _tapAndFlush(tester, box, diagnostic);
      expect(tester.widget<SwitchListTile>(diagnostic).value, isFalse);
      await _reveal(tester, find.text('诊断设置保存失败，保留原设置'));
      expect(find.text('诊断设置保存失败，保留原设置'), findsOneWidget);
      expect(find.text(_diagnosticRecovery), findsOneWidget);
      expect(find.text('保存中…'), findsNothing);
      expect(box.get(_diagnosticsKey), 7);
      expect(box.containsKey(_logsKey), isFalse);
      expect(box.containsKey(_configKey), isFalse);
      expect(events, isEmpty, reason: 'Rejected diagnostic settings must not write any key.');
      expect(tester.takeException(), isNull);
    } finally {
      await _unmount(tester, box);
    }
  });

  testWidgets('anonymous result Timer survives foreground transitions and stops on dispose', (
    tester,
  ) async {
    try {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(_host(const LotteryAssistantPage()));
      await tester.pump();
      await _tapAndFlush(tester, box, _switch(_pollingTitle));
      expect(tester.widget<SwitchListTile>(_switch(_pollingTitle)).value, isTrue);
      expect(events.where((event) => event.key == _logsKey), hasLength(1));
      final logSnapshot = box.get(_logsKey);
      events.clear();
      await tester.pump(const Duration(seconds: 31));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 31));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 31));
      expect(tester.widget<SwitchListTile>(_switch(_pollingTitle)).value, isTrue);
      expect(box.get(_logsKey), equals(logSnapshot));
      expect(events, isEmpty, reason: 'Anonymous timer ticks must not persist results or logs.');
      expect(identical(Accounts.main, anonymous), isTrue);
      expect(tester.takeException(), isNull);
      await _unmount(tester, box);
      // Advance beyond two periods after disposal. Flutter test's pending-Timer
      // invariant also checks that the periodic callback was actually cancelled.
      await tester.pump(const Duration(seconds: 31));
      expect(events, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(_host(const LotteryAssistantPage()));
      await tester.pump();
      await _reveal(tester, _switch(_pollingTitle));
      expect(tester.widget<SwitchListTile>(_switch(_pollingTitle)).value, isFalse);
      expect(find.text('重新检查并接管'), findsNothing);
    } finally {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _unmount(tester, box);
    }
  });

  testWidgets('second real page cannot steal a lease and takes over after owner disposal', (
    tester,
  ) async {
    const firstKey = ValueKey('lottery-owner');
    const secondKey = ValueKey('lottery-contender');
    Widget pages({required bool first}) => _host(Column(children: [
      if (first) const Expanded(
        key: ValueKey('lottery-owner-slot'),
        child: LotteryAssistantPage(key: firstKey),
      ),
      const Expanded(
        key: ValueKey('lottery-contender-slot'),
        child: LotteryAssistantPage(key: secondKey),
      ),
    ]));
    try {
      await tester.pumpWidget(pages(first: true));
      await tester.pump();
      final contender = find.byKey(secondKey);
      final takeover = find.descendant(of: contender, matching: find.text('重新检查并接管'));
      final contenderState = tester.state(contender);
      expect(find.text(_leaseBlocked), findsOneWidget);
      expect(find.byTooltip('立即检查'), findsOneWidget);
      await tester.tap(takeover);
      await _flushStorage(tester, box);
      expect(find.text('原页面或其保存操作尚未结束，请稍后重试'), findsOneWidget);
      expect(find.text(_leaseBlocked), findsOneWidget);
      expect(events, isEmpty);
      // Let the real toast finish, then remove only the owner. The contender's
      // keyed element/state must survive; rebuilding it would bypass takeover.
      await tester.pump(const Duration(seconds: 10));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpWidget(pages(first: false));
      await tester.pump();
      expect(identical(tester.state(contender), contenderState), isTrue);
      expect(find.text(_leaseBlocked), findsOneWidget);
      await tester.tap(takeover);
      await _flushStorage(tester, box);
      expect(identical(tester.state(contender), contenderState), isTrue);
      expect(find.text(_leaseBlocked), findsNothing);
      expect(find.text('重新检查并接管'), findsNothing);
      expect(find.byTooltip('立即检查'), findsOneWidget);
      expect(events, isEmpty);
      await _unmount(tester, box);
      await tester.pumpWidget(_host(const LotteryAssistantPage()));
      await tester.pump();
      expect(find.text('重新检查并接管'), findsNothing);
      expect(find.byTooltip('立即检查'), findsOneWidget);
      expect(identical(Accounts.main, anonymous), isTrue);
      expect(tester.takeException(), isNull);
    } finally {
      await _unmount(tester, box);
    }
  });

  testWidgets('valid backup previews without writing and explicitly unlocks saves', (
    tester,
  ) async {
    final backup = LotteryAssistantConfig(rooms: [], safeOnly: true);
    await tester.runAsync(() => box.put(_configKey, 7));
    events.clear();
    try {
      await tester.pumpWidget(_host(const LotteryAssistantPage()));
      await tester.pump();
      final input = _input('粘贴配置 JSON');
      await _reveal(tester, input);
      await tester.enterText(input, backup.toJson());
      await _tapAndFlush(tester, box, find.text('解析预览（不会保存）'));
      expect(box.get(_configKey), 7);
      expect(events, isEmpty);
      expect(find.text(LotteryConfigRecovery.recoveryError), findsOneWidget);
      await _reveal(tester, find.text('替换当前配置'));
      expect(find.text('注意：该配置将清空房间列表。'), findsOneWidget);

      await _tapAndFlush(tester, box, find.text('替换当前配置'));
      expect(LotteryAssistantConfig.fromSaved(box.get(_configKey)).safeOnly, isTrue);
      expect(events.where((event) => event.key == _configKey), hasLength(1));
      await _reveal(tester, find.text('解析预览（不会保存）'));
      expect(find.text(LotteryConfigRecovery.recoveryError), findsNothing);
      expect(find.text('替换当前配置'), findsNothing);
      expect(find.text('正在保存配置…'), findsNothing);

      // A normal public toggle must now persist, proving the recovery gate
      // actually opened rather than only hiding the warning text.
      final filter = _switch('只筛选符合免费条件的活动');
      await _tapAndFlush(tester, box, filter);
      expect(tester.widget<SwitchListTile>(filter).value, isFalse);
      expect(LotteryAssistantConfig.fromSaved(box.get(_configKey)).safeOnly, isFalse);
      expect(events.where((event) => event.key == _configKey), hasLength(2));
      expect(identical(Accounts.main, anonymous), isTrue);
      expect(tester.takeException(), isNull);
    } finally {
      await _unmount(tester, box);
    }
  });
}
