import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/models_new/live/lottery_config.dart';
import 'package:PiliPlus/pages/lottery_assistant/view.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';

// Keep this file in its own test isolate: GStorage.setting is late final.
// One bounded scenario deliberately ends with the original real box closed.
// Keep the binding's HTTP interception, real anonymous Accounts/Request and
// SmartDialog; never initialize signed-in accounts or replace HttpOverrides.
// Context7 quota was exhausted; close/get/put/openBox were checked against the
// locally locked Hive CE 2.23.3 sources. Runtime execution remains pending.
const _boxName = 'lottery_storage_failure_settings';
const _configKey = 'lotteryAssistantConfig';
const _logsError = '日志存储读取失败或数据损坏，已暂停保存，请重新打开页面后重试';
const _diagnosticsError = '请求诊断设置读取失败或数据损坏，已暂停保存，请重新打开页面后重试';
const _recordsError = '记录存储无法恢复，已阻止覆盖和新参与；请保留原数据排查';
const _importError = '配置保存失败，未替换当前配置，请重试';

Widget _host(Widget child) => MaterialApp(
  navigatorObservers: [FlutterSmartDialog.observer],
  builder: FlutterSmartDialog.init(),
  home: child,
);

Finder _switch(String title) => find.widgetWithText(SwitchListTile, title);
Finder _input(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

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

Future<void> _unmount(WidgetTester tester) async {
  // Toast timers must expire before removing the real overlay. No closed-box
  // flush and no unbounded pumpAndSettle, even on an assertion failure.
  await tester.pump(const Duration(seconds: 10));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pumpWidget(_host(const SizedBox.shrink()));
  await tester.pump();
  expect(tester.takeException(), isNull);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'closed real Hive box rejects previewed import then protects all reads on remount',
    (tester) async {
      final directory = await tester.runAsync(
        () => Directory.systemTemp.createTemp('lottery_storage_failure_'),
      );
      expect(directory, isNotNull);
      Box<dynamic>? box;
      StreamSubscription<BoxEvent>? watch;
      final events = <BoxEvent>[];
      try {
        await tester.runAsync(() async {
          Hive.init(directory!.path);
          final opened = await Hive.openBox<dynamic>(_boxName);
          box = opened;
          GStorage.setting = opened; // Exactly one assignment in this isolate.
          await opened.put(SettingBoxKey.retryCount, 0);
          await opened.put(_configKey, 7);
          await opened.put('lotteryAssistantRooms', [
            {'id': '123', 'title': 'legacy sentinel', 'enabled': false, 'notifyLive': false},
          ]);
          await opened.flush();
        });
        final original = box!;
        final sentinel = original.toMap();

        // Start Request while settings are readable. The fingerprint's caught
        // HTTP-400 failure installs buvid3 in this real anonymous cookie jar.
        // Observe that completion signal rather than guessing a fixed delay;
        // do not read Account.buvid (that would require unrelated localCache).
        final anonymous = Accounts.main;
        expect(anonymous, isA<AnonymousAccount>());
        expect(anonymous.mid, 0);
        expect(anonymous.isLogin, isFalse);
        bool fingerprintFinished() =>
            anonymous.cookieJar.domainCookies['bilibili.com']?['/']
                ?.containsKey('buvid3') == true;
        for (var attempt = 0; !fingerprintFinished() && attempt < 100; attempt++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump();
        }
        expect(fingerprintFinished(), isTrue,
          reason: 'Anonymous fingerprint did not finish within bounded warm-up.');
        await tester.pump();
        watch = original.watch().listen(events.add);

        await tester.pumpWidget(_host(const LotteryAssistantPage()));
        await tester.pump();
        expect(find.text('直播抽奖助手'), findsOneWidget);
        await _reveal(tester, find.text(LotteryConfigRecovery.recoveryError));
        expect(find.text(LotteryConfigRecovery.recoveryError), findsOneWidget);
        await _reveal(tester, find.text('监控房间（0）'));
        expect(find.text('监控房间（0）'), findsOneWidget);
        final filter = _switch('只筛选符合免费条件的活动');
        await _reveal(tester, filter);
        expect(tester.widget<SwitchListTile>(filter).value, isFalse);

        final backup = LotteryAssistantConfig(rooms: [], safeOnly: true);
        final input = _input('粘贴配置 JSON');
        await _reveal(tester, input);
        await tester.enterText(input, backup.toJson());
        await _reveal(tester, find.text('解析预览（不会保存）'));
        await tester.tap(find.text('解析预览（不会保存）'));
        await tester.pump();
        await _reveal(tester, find.text('替换当前配置'));
        expect(find.text('注意：该配置将清空房间列表。'), findsOneWidget);
        expect(original.toMap(), equals(sentinel));
        expect(events, isEmpty, reason: 'Preview must not emit storage writes.');

        await tester.runAsync(original.close);
        expect(original.isOpen, isFalse);
        expect(identical(GStorage.setting, original), isTrue);
        expect(() => original.get(_configKey), throwsA(isA<HiveError>()));
        await tester.tap(find.text('替换当前配置'));
        // The closed-box primary write fails before log/record policy writes.
        // Pump a bounded number of turns so owner.run/catch/finally can settle.
        for (var turn = 0; turn < 10; turn++) {
          await tester.pump(const Duration(milliseconds: 30));
        }
        await _reveal(tester, find.text(_importError));
        expect(find.text(_importError), findsOneWidget);
        expect(find.text(LotteryConfigRecovery.recoveryError), findsOneWidget);
        expect(find.text('正在保存配置…'), findsNothing);
        expect(find.text('替换当前配置'), findsOneWidget);
        await _reveal(tester, filter);
        expect(tester.widget<SwitchListTile>(filter).value, isFalse,
          reason: 'Failed import must not apply the previewed safeOnly=true.');
        expect(tester.takeException(), isNull);
        await _unmount(tester);

        // Remount against the SAME closed reference. All keys now throw: this
        // proves whole-box read recovery, not independent per-key failures.
        await tester.pumpWidget(_host(const LotteryAssistantPage()));
        await tester.pump();
        expect(find.text('直播抽奖助手'), findsOneWidget);
        expect(find.text('重新检查并接管'), findsNothing,
          reason: 'Failed import and disposal must release the page lease.');
        expect(tester.widget<IconButton>(find.byTooltip('立即检查')).onPressed, isNull);
        await _reveal(tester, find.text('监控房间（0）'));
        expect(find.text('监控房间（0）'), findsOneWidget);
        for (final message in [LotteryConfigRecovery.recoveryError,
          _recordsError, _logsError, _diagnosticsError]) {
          await _reveal(tester, find.text(message));
          expect(find.text(message), findsOneWidget);
          expect(find.textContaining('Box has already been closed.'), findsNothing);
        }
        await _reveal(tester, find.text('暂无日志'));
        expect(find.text('暂无日志'), findsOneWidget);
        expect(identical(Accounts.main, anonymous), isTrue);
        expect(tester.takeException(), isNull);
        await _unmount(tester);

        // Read back the disk via a new handle only AFTER the page is gone.
        // No writes through this handle, and never reassign GStorage/Pref.
        await tester.runAsync(() async {
          final reader = await Hive.openBox<dynamic>(_boxName);
          try {
            expect(identical(reader, original), isFalse);
            expect(reader.toMap(), equals(sentinel),
              reason: 'Failed import/read recovery must preserve all disk sentinels.');
          } finally {
            await reader.close();
          }
        });
        expect(identical(GStorage.setting, original), isTrue);
        expect(original.isOpen, isFalse);
      } finally {
        try {
          await _unmount(tester);
        } finally {
          await watch?.cancel();
          await tester.runAsync(() async {
            if (box?.isOpen == true) await box!.close();
            await directory!.delete(recursive: true);
          });
        }
      }
    },
  );
}
