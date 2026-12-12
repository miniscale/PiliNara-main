import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/models_new/live/lottery_config.dart';
import 'package:PiliPlus/models_new/live/lottery_records.dart';
import 'package:PiliPlus/pages/lottery_assistant/view.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';

// Separate test isolate: assign GStorage.setting exactly once. Only put is
// fault-injected; successful operations use the actual on-disk Hive backend.
// Local Hive CE 2.23.3 box.dart + box_base.dart are the API evidence (Context7
// was quota-blocked in the preceding work). No SDK/native hook replacement.
const _config = 'lotteryAssistantConfig';
const _logs = 'lotteryAssistantLogs';
const _records = 'lotteryAssistantParticipations';
const _keys = [_config, _logs, _records];
const _logError = '配置已导入，日志策略保存失败，原日志策略和历史保留；重开页面沿用日志快照，请重新预览导入以重试';
const _recordError = '配置已导入，记录容量未应用；原容量与全部历史保留，重开沿用账本快照，可重新预览导入重试';
const _primaryError = '配置保存失败，未替换当前配置，请重试';
const _logInput = '日志保留容量（20–2000 条）';
const _recordInput = '参与记录准入容量（20–2000 条，包含于配置备份）';

// Complete forwarding implementation, deliberately no noSuchMethod/mock data.
class _KeyFaultBox implements Box<dynamic> {
  _KeyFaultBox(this.backend);
  final Box<dynamic> backend;
  final failures = <String>{};
  final gates = <String, Completer<void>>{};
  final attempts = <String>[];
  final settled = <String>[];

  @override
  Future<void> put(dynamic key, dynamic value) async {
    attempts.add('$key');
    try {
      final gate = gates[key];
      if (gate != null) await gate.future;
      if (failures.contains(key)) throw StateError('injected key write failure');
      await backend.put(key, value);
    } finally {
      settled.add('$key');
    }
  }

  void releaseAll() {
    for (final gate in gates.values) {
      if (!gate.isCompleted) gate.complete();
    }
  }

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) => backend.get(key, defaultValue: defaultValue);
  @override
  dynamic getAt(int index) => backend.getAt(index);
  @override
  Map<dynamic, dynamic> toMap() => backend.toMap();
  @override
  Iterable<dynamic> get values => backend.values;
  @override
  Iterable<dynamic> valuesBetween({dynamic startKey, dynamic endKey}) => backend.valuesBetween(startKey: startKey, endKey: endKey);
  @override
  String get name => backend.name;
  @override
  bool get isOpen => backend.isOpen;
  @override
  String? get path => backend.path;
  @override
  bool get lazy => backend.lazy;
  @override
  Iterable<dynamic> get keys => backend.keys;
  @override
  int get length => backend.length;
  @override
  bool get isEmpty => backend.isEmpty;
  @override
  bool get isNotEmpty => backend.isNotEmpty;
  @override
  dynamic keyAt(int index) => backend.keyAt(index);
  @override
  Stream<BoxEvent> watch({dynamic key}) => backend.watch(key: key);
  @override
  bool containsKey(dynamic key) => backend.containsKey(key);
  @override
  Future<void> putAt(int index, dynamic value) => backend.putAt(index, value);
  @override
  Future<void> putAll(Map<dynamic, dynamic> entries) => backend.putAll(entries);
  @override
  Future<int> add(dynamic value) => backend.add(value);
  @override
  Future<Iterable<int>> addAll(Iterable<dynamic> values) => backend.addAll(values);
  @override
  Future<void> delete(dynamic key) => backend.delete(key);
  @override
  Future<void> deleteAt(int index) => backend.deleteAt(index);
  @override
  Future<void> deleteAll(Iterable<dynamic> keys) => backend.deleteAll(keys);
  @override
  Future<void> compact() => backend.compact();
  @override
  Future<int> clear() => backend.clear();
  @override
  Future<void> close() => backend.close();
  @override
  Future<void> deleteFromDisk() => backend.deleteFromDisk();
  @override
  Future<void> flush() => backend.flush();
}

Widget _host(Widget child) => MaterialApp(
  navigatorObservers: [FlutterSmartDialog.observer],
  builder: FlutterSmartDialog.init(),
  home: child,
);
Finder _input(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);
Finder get _safeOnly => find.widgetWithText(SwitchListTile, '只筛选符合免费条件的活动');
Future<void> _reveal(WidgetTester tester, Finder target) async {
  target = target.first;
  final outer = find.descendant(of: find.byType(ListView).first, matching: find.byType(Scrollable)).first;
  tester.state<ScrollableState>(outer).position.jumpTo(0);
  await tester.pump();
  await tester.scrollUntilVisible(target, 400, scrollable: outer, maxScrolls: 80);
  await tester.pump();
}

// Keep fake-zone continuations pumping while real Hive IO progresses. A flush
// alone does not prove the page operation finished; callers await UI/attempts.
Future<void> _until(WidgetTester tester, bool Function() condition) async {
  for (var attempt = 0; !condition() && attempt < 100; attempt++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue, reason: 'Bounded page/real-Hive wait expired');
}
Future<void> _flush(WidgetTester tester, Box<dynamic> box) async {
  var done = false;
  Object? error;
  unawaited(box.flush().then<void>((_) { done = true; }, onError: (Object e) { error = e; done = true; }));
  await _until(tester, () => done);
  if (error != null) throw error!;
}
Future<void> _remove(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 10));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pumpWidget(_host(const SizedBox.shrink()));
  await tester.pump();
  expect(tester.takeException(), isNull);
}
Future<void> _preview(WidgetTester tester, LotteryAssistantConfig candidate) async {
  // Observe the real anonymous Request fingerprint's caught HTTP-400 completion.
  // Never change HttpOverrides or consult Account.buvid/localCache.
  await _until(tester, () => Accounts.main.cookieJar.domainCookies['bilibili.com']?['/']?.containsKey('buvid3') == true);
  final input = _input('粘贴配置 JSON');
  await _reveal(tester, input);
  await tester.enterText(input, candidate.toJson());
  await _reveal(tester, find.text('解析预览（不会保存）'));
  await tester.tap(find.text('解析预览（不会保存）'));
  await tester.pump();
  await _reveal(tester, find.text('替换当前配置'));
}
Future<void> _policyUi(WidgetTester tester, {required bool safe, required int logs, required int records}) async {
  await _reveal(tester, _safeOnly);
  expect(tester.widget<SwitchListTile>(_safeOnly).value, safe);
  for (final entry in {_logInput: logs, _recordInput: records}.entries) {
    final input = _input(entry.key);
    await _reveal(tester, input);
    expect(tester.widget<TextField>(input).controller!.text, '${entry.value}');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late Box<dynamic> real;
  late _KeyFaultBox box;
  final events = <BoxEvent>[];
  StreamSubscription<BoxEvent>? watch;
  final original = LotteryAssistantConfig(rooms: [], safeOnly: false, logLimit: 300, smartLogRetention: true, recordLimit: 200);
  final candidate = LotteryAssistantConfig(rooms: [], safeOnly: true, logLimit: 20, smartLogRetention: false, recordLimit: 20);
  final logSentinel = <String, Object>{'version': 2, 'capacity': 300, 'smartRetention': true, 'entries': ['round78-history-sentinel']};
  // Historical data only; no Account or authentication state is synthesized.
  final history = <String, Object?>{
    'accountId': 123, 'roomId': 456, 'lotteryId': 789, 'kind': '天选',
    'prize': 'round78-record-history', 'createdAt': '2026-01-01T00:00:00.000Z',
    'endsAt': null, 'state': 'unknown', 'message': 'round78-pending-sentinel',
    'confirmedJoined': false,
  };
  final recordSentinel = LotteryRecordSnapshot.encode(200, [history]);

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('lottery_partial_storage_');
    Hive.init(directory.path);
    real = await Hive.openBox<dynamic>('lottery_partial_storage_settings');
    box = _KeyFaultBox(real);
    GStorage.setting = box; // The only assignment in this isolate.
    await real.put(SettingBoxKey.retryCount, 0);
    expect(Accounts.main, isA<AnonymousAccount>());
    expect(Accounts.main.mid, 0);
    expect(Accounts.main.isLogin, isFalse);
  });
  setUp(() async {
    box.failures.clear();
    box.gates.clear();
    box.attempts.clear();
    box.settled.clear();
    await real.clear();
    await real.put(SettingBoxKey.retryCount, 0);
    await real.put(_config, original.toMap());
    await real.put(_logs, logSentinel);
    await real.put(_records, recordSentinel);
    await real.flush();
    events.clear();
    watch = real.watch().listen(events.add);
  });
  tearDown(() async { await watch?.cancel(); });
  tearDownAll(() async {
    await real.close();
    await directory.delete(recursive: true);
  });

  for (final failed in <Set<String>>[ {_config}, {_logs}, {_records}, {_logs, _records} ]) {
    testWidgets('real page import partial writes: ${failed.join('+')} fails', (tester) async {
      try {
        await tester.pumpWidget(_host(const LotteryAssistantPage()));
        await tester.pump();
        await _preview(tester, candidate);
        expect(box.attempts, isEmpty);
        expect(events, isEmpty, reason: 'Preview must be read-only');
        box.failures.addAll(failed);
        await tester.tap(find.text('替换当前配置'));
        await _until(tester, () => box.settled.length == (failed.contains(_config) ? 2 : 3));
        await _flush(tester, real);
        await tester.pump();
        if (failed.contains(_config)) {
          await _reveal(tester, find.text(_primaryError));
          expect(find.text(_primaryError), findsOneWidget);
          expect(real.get(_config), equals(original.toMap()));
          expect(real.get(_records), equals(recordSentinel));
          expect(box.attempts, isNot(contains(_records)));
          expect(events.where((e) => e.key == _config || e.key == _records), isEmpty);
          // Primary failure appends an error log; it is not a retention write.
          expect((real.get(_logs) as Map)['capacity'], 300);
        } else {
          expect(box.attempts, equals(_keys));
          expect(real.get(_config), equals(candidate.toMap()));
          for (final key in [_logs, _records]) {
            expect(events.where((e) => e.key == key).length, failed.contains(key) ? 0 : 1);
          }
          expect(events.map((e) => e.key), equals(_keys.where((key) => !failed.contains(key))));
          if (failed.contains(_logs)) {
            expect(real.get(_logs), equals(logSentinel));
            await _reveal(tester, find.textContaining(_logError));
            expect(find.textContaining(_logError), findsWidgets);
          }
          if (failed.contains(_records)) {
            expect(real.get(_records), equals(recordSentinel));
            await _reveal(tester, find.textContaining(_recordError));
            expect(find.textContaining(_recordError), findsWidgets);
          }
        }
        final primaryFailed = failed.contains(_config);
        final logCapacity = primaryFailed || failed.contains(_logs) ? 300 : 20;
        final recordCapacity = primaryFailed || failed.contains(_records) ? 200 : 20;
        await _policyUi(tester, safe: !primaryFailed, logs: logCapacity, records: recordCapacity);
        expect((real.get(_logs) as Map)['entries'].toString(), contains('round78-history-sentinel'));
        expect((real.get(_records) as Map)['records'], equals([history]));
        await _remove(tester);
        box.failures.clear();
        final persisted = real.toMap();
        final attemptCount = box.attempts.length;
        await tester.pumpWidget(_host(const LotteryAssistantPage()));
        await tester.pump();
        expect(find.text('重新检查并接管'), findsNothing);
        await _policyUi(tester, safe: !primaryFailed, logs: logCapacity, records: recordCapacity);
        expect(real.toMap(), equals(persisted));
        expect(box.attempts.length, attemptCount, reason: 'Remount reads each authoritative snapshot without repair writes');
        expect(tester.takeException(), isNull);
      } finally {
        box.releaseAll();
        box.failures.clear();
        await _flush(tester, real);
        await _remove(tester);
      }
    });
  }

  for (var disposeAt = 0; disposeAt < _keys.length; disposeAt++) {
    final stage = disposeAt;
    testWidgets('dispose during ${_keys[stage]} holds page lease through remaining real writes', (tester) async {
      try {
        for (final key in _keys.skip(stage)) { box.gates[key] = Completer<void>(); }
        await tester.pumpWidget(_host(const LotteryAssistantPage()));
        await tester.pump();
        await _preview(tester, candidate);
        await tester.tap(find.text('替换当前配置'));
        await _until(tester, () => box.attempts.contains(_keys[stage]));
        await _remove(tester);
        final successorKey = GlobalKey();
        await tester.pumpWidget(_host(LotteryAssistantPage(key: successorKey)));
        await tester.pump();
        final successorState = successorKey.currentState;
        expect(successorState, isNotNull);
        for (var pending = stage; pending < _keys.length; pending++) {
          expect(find.text('重新检查并接管'), findsOneWidget);
          final before = List<String>.of(box.attempts);
          await tester.tap(find.text('重新检查并接管'));
          await tester.pump();
          expect(find.text('重新检查并接管'), findsOneWidget);
          expect(box.attempts, equals(before), reason: 'Blocked successor cannot write');
          box.gates[_keys[pending]]!.complete();
          if (pending + 1 < _keys.length) {
            await _until(tester, () => box.attempts.contains(_keys[pending + 1]));
          }
        }
        await _until(tester, () => box.settled.length == 3);
        await _flush(tester, real);
        // Flush may finish before the lease's final continuation; bounded pumps
        // let that continuation settle without timers/pumpAndSettle assumptions.
        for (var turn = 0; turn < 10; turn++) { await tester.pump(const Duration(milliseconds: 10)); }
        await tester.tap(find.text('重新检查并接管'));
        await tester.pump();
        expect(find.text('重新检查并接管'), findsNothing);
        expect(identical(successorKey.currentState, successorState), isTrue,
          reason: 'The blocked successor must acquire in place, not be remounted');
        await _policyUi(tester, safe: true, logs: 20, records: 20);
        expect((real.get(_records) as Map)['records'], equals([history]));
        expect(box.attempts, equals(_keys));
        expect(events.map((e) => e.key), equals(_keys));
        expect(real.get(_config), equals(candidate.toMap()));
        expect((real.get(_logs) as Map)['capacity'], 20);
        expect((real.get(_records) as Map)['capacity'], 20);
        expect((real.get(_logs) as Map)['entries'].toString(), contains('round78-history-sentinel'));
        expect(identical(GStorage.setting, box), isTrue);
        expect(Accounts.main, isA<AnonymousAccount>());
        expect(tester.takeException(), isNull);
      } finally {
        box.releaseAll();
        await _flush(tester, real);
        await _remove(tester);
      }
    });
  }
}
