import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:PiliPlus/models_new/live/lottery_config.dart';
import 'package:PiliPlus/models_new/live/lottery_rooms.dart';
import 'package:PiliPlus/models_new/live/lottery_reminder_settings.dart';

void main() {
  const defaults = LotteryReminderSettings();
  LotteryAssistantConfig config({LotteryReminderSettings reminders = defaults, bool selected = true}) =>
      LotteryAssistantConfig(rooms: [LotteryRoomConfig(id: '10', title: '主播', enabled: false, notifyLive: selected)],
        safeOnly: true, reminders: reminders);
  test('explicit event defaults and independent immutable updates', () {
    expect(defaults.toMap(), {'joined': true, 'won': true, 'failed': true,
      'foundRed': true, 'foundAnchor': false, 'live': true});
    for (final event in LotteryReminderEvent.values) {
      final edited = defaults.withEvent(event, !defaults.allows(event));
      for (final other in LotteryReminderEvent.values) {
        expect(edited.allows(other), other == event ? !defaults.allows(other) : defaults.allows(other));
      }
      final exported = edited.toMap()..[event.name] = defaults.allows(event);
      expect(edited.allows(event), !exported[event.name]!);
    }
  });
  test('saved preferences reject missing unknown credential authorization and loose fields', () {
    for (final root in <Object?>[null, [], true, 'settings']) {
      expect(() => LotteryReminderSettings.fromMap(root), throwsFormatException);
    }
    for (final key in defaults.toMap().keys) {
      expect(() => LotteryReminderSettings.fromMap(defaults.toMap()..remove(key)), throwsFormatException);
      for (final value in <Object?>[null, 'true', 1, {}, []]) {
        expect(() => LotteryReminderSettings.fromMap({...defaults.toMap(), key: value}), throwsFormatException);
      }
    }
    for (final key in ['enabled', 'permission', 'csrf', 'autoJoin']) {
      expect(() => LotteryReminderSettings.fromMap({...defaults.toMap(), key: true}), throwsFormatException);
      expect(() => LotteryAssistantConfig.fromMap({...config().toMap(), key: true}), throwsFormatException);
    }
  });
  test('version three preserves room selection and preferences without runtime authorization', () {
    final original = config(reminders: defaults.withEvent(LotteryReminderEvent.foundAnchor, true));
    final imported = LotteryAssistantConfig.fromJson(original.toJson());
    final saved = LotteryAssistantConfig.fromSaved(imported.toMap());
    expect(saved.toMap(), original.toMap());
    expect(saved.rooms.single.notifyLive, true);
    expect(saved.rooms.single.enabled, false);
    expect(saved.reminders.foundAnchor, true);
    expect(saved.toMap().containsKey('enabled'), false);
    expect(saved.toMap().containsKey('permission'), false);
    expect(saved.toMap().containsKey('notificationsEnabled'), false);
    final snapshot = saved.toMap();
    (snapshot['reminders'] as Map)['live'] = false;
    (snapshot['rooms'] as List).first['notifyLive'] = false;
    expect(saved.reminders.live, true);
    expect(saved.rooms.single.notifyLive, true);
  });
  for (final version in [1, 2]) {
    test('version $version import and local recovery use defaults and no selected rooms', () {
      final legacy = config().toMap()..['version'] = version..remove('reminders')..remove('participation')..remove('ignoreFollow')..remove('ignoreMedal')..remove('ignoreGuard')..remove('ignoreLevel');
      if (version == 1) legacy.remove('discovery');
      for (final row in legacy['rooms'] as List) { (row as Map).remove('notifyLive'); }
      for (final restored in [LotteryAssistantConfig.fromMap(legacy), LotteryAssistantConfig.fromSaved(legacy)]) {
        expect(restored.rooms.single.notifyLive, false);
        expect(restored.reminders.toMap(), defaults.toMap());
        expect(restored.rooms.single.enabled, false);
        expect(restored.toMap()['version'], LotteryAssistantConfig.version);
      }
      expect(() => LotteryAssistantConfig.fromMap({...legacy, 'reminders': defaults.toMap()}), throwsFormatException);
      (legacy['rooms'] as List).first['notifyLive'] = true;
      expect(() => LotteryAssistantConfig.fromMap(legacy), throwsFormatException);
      expect(LotteryAssistantConfig.fromSaved(legacy).rooms.single.notifyLive, false);
    });
  }
  test('version three requires valid preferences and validates even duplicate room flags', () {
    for (final value in <Object?>[null, {}, 'settings', {'live': true}]) {
      final broken = {...config().toMap(), 'reminders': value};
      expect(() => LotteryAssistantConfig.fromMap(broken), throwsFormatException);
      expect(() => LotteryAssistantConfig.fromSaved(broken), throwsFormatException);
    }
    for (final value in <Object?>[null, 'true', 1]) {
      final document = config().toMap();
      document['rooms'] = <Object?>[
        ...document['rooms'] as List,
        {'id': '10', 'title': '', 'enabled': true, 'notifyLive': value},
      ];
      expect(() => LotteryAssistantConfig.fromMap(document), throwsFormatException);
    }
    final optional = config().toMap();
    (optional['rooms'] as List).first.remove('notifyLive');
    expect(LotteryAssistantConfig.fromMap(optional).rooms.single.notifyLive, false);
  });
  test('queued preference snapshot applies only after durable write with room choice intact', () async {
    var current = config(selected: false);
    final entered = Completer<void>();
    final release = Completer<void>();
    final persistence = LotteryConfigPersistence(write: (_) async { entered.complete(); await release.future; });
    final replacement = config(reminders: defaults.withEvent(LotteryReminderEvent.won, false));
    final pending = persistence.save(replacement, afterWrite: () => current = replacement);
    await entered.future;
    expect(current.rooms.single.notifyLive, false);
    expect(current.reminders.won, true);
    release.complete();
    await pending;
    expect(current.rooms.single.notifyLive, true);
    expect(current.reminders.won, false);
  });
  test('failed preference save preserves flags and policy then permits retry', () async {
    var current = config(selected: false);
    var fail = true;
    var durable = current.toMap();
    final persistence = LotteryConfigPersistence(write: (snapshot) async {
      if (fail) throw StateError('storage failed');
      durable = snapshot;
    });
    final replacement = config(reminders: defaults.withEvent(LotteryReminderEvent.live, false));
    await expectLater(persistence.save(replacement, afterWrite: () => current = replacement), throwsStateError);
    expect(current.rooms.single.notifyLive, false);
    expect(current.reminders.live, true);
    expect(durable, current.toMap());
    fail = false;
    await persistence.save(replacement, afterWrite: () => current = replacement);
    expect(current.rooms.single.notifyLive, true);
    expect(current.reminders.live, false);
    expect(durable, replacement.toMap());
  });
}
