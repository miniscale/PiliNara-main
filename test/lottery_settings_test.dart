import 'dart:async';

import 'package:PiliPlus/models_new/live/lottery_settings.dart';
import 'package:PiliPlus/models_new/live/lottery_config.dart';
import 'package:PiliPlus/models_new/live/lottery_rooms.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const defaults = LotteryDiscoverySettings();
  const custom = LotteryDiscoverySettings(summarySeconds: 30, redSeconds: 120,
      readGapMs: 2000, reduceIdle: false, idleAfterSeconds: 180, idleSeconds: 300,
      reduceOffline: false, offlineSeconds: 60);
  LotteryAssistantConfig config(LotteryDiscoverySettings discovery) => LotteryAssistantConfig(
    rooms: [const LotteryRoomConfig(id: '10', title: 'existing', enabled: false)],
    safeOnly: true, discovery: discovery);

  test('participation timing validates every bound and excludes authorization', () {
    const timing = LotteryParticipationSettings();
    expect(timing.toMap(), {'randomSeconds': 60, 'urgentSeconds': 30});
    for (final entry in LotteryParticipationSettings.numericFields.entries) {
      for (final bound in [entry.value.min, entry.value.max]) {
        expect(LotteryParticipationSettings.fromMap({...timing.toMap(), entry.key: bound}).toMap()[entry.key], bound);
      }
      for (final bad in <Object?>[entry.value.min - 1, entry.value.max + 1, '30', 30.0, null, true, [], {}]) {
        expect(() => LotteryParticipationSettings.fromMap({...timing.toMap(), entry.key: bad}), throwsFormatException);
      }
      expect(() => LotteryParticipationSettings.fromMap(timing.toMap()..remove(entry.key)), throwsFormatException);
    }
    for (final key in ['autoJoin', 'authorized', 'accountId', 'cookie', 'unknown']) {
      expect(() => LotteryParticipationSettings.fromMap({...timing.toMap(), key: true}), throwsFormatException);
    }
    for (final bad in <Object?>[null, [], 'timing', true]) {
      expect(() => LotteryParticipationSettings.fromMap(bad), throwsFormatException);
    }
  });
  test('participation timing form rejects loose numbers and preserves zero', () {
    final values = {'randomSeconds': ' 000 ', 'urgentSeconds': ' 005 '};
    expect(LotteryParticipationSettings.fromInput(values).toMap(), {'randomSeconds': 0, 'urgentSeconds': 5});
    for (final text in ['', '1.5', '-1', '+5', '1e2', 'NaN', '9999999999999999999999999']) {
      expect(() => LotteryParticipationSettings.fromInput({...values, 'randomSeconds': text}), throwsFormatException);
    }
    expect(() => LotteryParticipationSettings.fromInput({}), throwsFormatException);
  });
  test('version four timing round-trip and old backups retain their own reminder semantics', () {
    const timing = LotteryParticipationSettings(randomSeconds: 3600, urgentSeconds: 120);
    final current = LotteryAssistantConfig(rooms: [const LotteryRoomConfig(id: '10', title: '', notifyLive: true)],
      safeOnly: false, discovery: custom, participation: timing);
    expect(LotteryAssistantConfig.fromJson(current.toJson()).participation.toMap(), timing.toMap());
    final exported = current.toMap();
    (exported['participation'] as Map)['randomSeconds'] = 0;
    expect(current.participation.randomSeconds, 3600);
    for (final version in [1, 2, 3]) {
      final legacy = current.toMap()..['version'] = version..remove('participation')..remove('ignoreFollow')..remove('ignoreMedal')..remove('ignoreGuard')..remove('ignoreLevel');
      if (version < 3) {
        legacy.remove('reminders');
        for (final row in legacy['rooms'] as List) { (row as Map).remove('notifyLive'); }
      }
      if (version == 1) legacy.remove('discovery');
      for (final restored in [LotteryAssistantConfig.fromMap(legacy), LotteryAssistantConfig.fromSaved(legacy)]) {
        expect(restored.participation.toMap(), const LotteryParticipationSettings().toMap());
        expect(restored.rooms.single.notifyLive, version == 3);
        expect(restored.discovery.toMap(), version == 1 ? defaults.toMap() : custom.toMap());
      }
      expect(() => LotteryAssistantConfig.fromMap({...legacy, 'participation': timing.toMap()}), throwsFormatException);
    }
    for (final invalid in <Object?>[null, {}, {'randomSeconds': 0, 'urgentSeconds': 30, 'authorized': true}]) {
      final bad = {...current.toMap(), 'participation': invalid};
      expect(() => LotteryAssistantConfig.fromMap(bad), throwsFormatException);
      expect(() => LotteryAssistantConfig.fromSaved(bad), throwsFormatException);
    }
  });
  test('timing persistence applies only after success and failed writes leave the durable policy intact', () async {
    var current = config(defaults);
    var durable = current.toMap();
    final entered = Completer<void>();
    final release = Completer<void>();
    var fail = true;
    final storage = LotteryConfigPersistence(write: (snapshot) async {
      if (fail) throw StateError('disk full');
      entered.complete(); await release.future; durable = snapshot;
    });
    final candidate = LotteryAssistantConfig(rooms: current.rooms, safeOnly: current.safeOnly,
      participation: const LotteryParticipationSettings(randomSeconds: 0, urgentSeconds: 5));
    await expectLater(storage.save(candidate, afterWrite: () => current = candidate), throwsStateError);
    expect(current.participation.randomSeconds, 60);
    expect(durable, current.toMap());
    fail = false;
    final pending = storage.save(candidate, afterWrite: () => current = candidate);
    await entered.future;
    expect(current.participation.randomSeconds, 60);
    release.complete(); await pending;
    expect(current.participation.randomSeconds, 0);
    expect(durable, candidate.toMap());
  });
  test('default settings and units round-trip as immutable snapshots', () {
    final value = defaults.toMap();
    expect(value, {
      'summarySeconds': 10, 'redSeconds': 60, 'readGapMs': 1500,
      'idleAfterSeconds': 600, 'idleSeconds': 240, 'offlineSeconds': 240,
      'reduceIdle': true, 'reduceOffline': true,
    });
    final loaded = LotteryDiscoverySettings.fromMap(value);
    value['summarySeconds'] = 555;
    expect(loaded.summarySeconds, 10);
    expect(LotteryDiscoverySettings.fromMap(custom.toMap()).toMap(), custom.toMap());
  });
  test('each setting accepts its exact bounds and rejects out-of-range and loose types', () {
    for (final entry in LotteryDiscoverySettings.numericFields.entries) {
      for (final number in [entry.value.min, entry.value.max]) {
        final value = defaults.toMap()..[entry.key] = number;
        expect(LotteryDiscoverySettings.fromMap(value).toMap()[entry.key], number);
      }
      for (final bad in <Object?>[entry.value.min - 1, entry.value.max + 1,
          '${entry.value.initial}', entry.value.initial.toDouble(), null, true, [], {}]) {
        final Map<String, Object?> value = {...defaults.toMap(), entry.key: bad};
        expect(() => LotteryDiscoverySettings.fromMap(value), throwsFormatException,
            reason: '${entry.key}: $bad');
      }
    }
  });
  test('unknown, missing and invalid switches cannot be silently applied', () {
    for (final value in <Object?>[null, [], true, 'settings']) {
      expect(() => LotteryDiscoverySettings.fromMap(value), throwsFormatException);
    }
    for (final key in defaults.toMap().keys) {
      expect(() => LotteryDiscoverySettings.fromMap(defaults.toMap()..remove(key)), throwsFormatException);
    }
    for (final key in ['autoJoin', 'csrf', 'unknown']) {
      expect(() => LotteryDiscoverySettings.fromMap(defaults.toMap()..[key] = true), throwsFormatException);
    }
    for (final key in ['reduceIdle', 'reduceOffline']) {
      for (final value in <Object?>['true', 0, null]) {
        expect(() => LotteryDiscoverySettings.fromMap({...defaults.toMap(), key: value}), throwsFormatException);
      }
    }
  });
  test('form parser accepts trimmed decimal integers with explicit switches', () {
    final input = {for (final entry in LotteryDiscoverySettings.numericFields.entries)
      entry.key: ' 00${entry.value.initial} '};
    final parsed = LotteryDiscoverySettings.fromInput(input, reduceIdle: false, reduceOffline: true);
    expect(parsed.summarySeconds, 10);
    expect(parsed.readGapMs, 1500);
    expect(parsed.reduceIdle, false);
    expect(parsed.reduceOffline, true);
    for (final text in ['', '1.5', '5.0', '1e2', '-5', '+10', '999999999999999999999999']) {
      expect(() => LotteryDiscoverySettings.fromInput({...input, 'summarySeconds': text},
          reduceIdle: true, reduceOffline: true), throwsFormatException);
    }
    expect(() => LotteryDiscoverySettings.fromInput({}, reduceIdle: true, reduceOffline: true), throwsFormatException);
  });
  test('version one backup and local state migrate with explicit defaults', () {
    final legacy = config(custom).toMap()..['version'] = 1..remove('discovery')..remove('reminders')..remove('participation')..remove('ignoreFollow')..remove('ignoreMedal')..remove('ignoreGuard')..remove('ignoreLevel');
    for (final row in legacy['rooms'] as List) { (row as Map).remove('notifyLive'); }
    for (final loaded in [LotteryAssistantConfig.fromMap(legacy), LotteryAssistantConfig.fromSaved(legacy)]) {
      expect(loaded.discovery.toMap(), defaults.toMap());
      expect(loaded.rooms.single.id, '10');
      expect(loaded.rooms.single.enabled, false);
      expect(loaded.safeOnly, true);
      expect(loaded.toMap()['version'], LotteryAssistantConfig.version);
    }
    expect(legacy['version'], 1);
    expect(legacy.containsKey('discovery'), false);
    expect(() => LotteryAssistantConfig.fromMap({...legacy, 'discovery': custom.toMap()}), throwsFormatException);
  });
  test('current version export/import preserves all discovery settings and other config', () {
    final original = config(custom);
    final restored = LotteryAssistantConfig.fromJson(original.toJson());
    expect(restored.toMap(), original.toMap());
    expect(restored.discovery.toMap(), custom.toMap());
    final exported = restored.toMap();
    (exported['discovery'] as Map)['summarySeconds'] = 500;
    expect(restored.discovery.summarySeconds, 30);
    for (final value in <Object?>[null, {}, [], {'autoJoin': true}]) {
      final broken = {...original.toMap(), 'discovery': value};
      expect(() => LotteryAssistantConfig.fromMap(broken), throwsFormatException);
      expect(() => LotteryAssistantConfig.fromSaved(broken), throwsFormatException);
    }
    expect(() => config(const LotteryDiscoverySettings(summarySeconds: 0)).toJson(), throwsFormatException);
  });
  test('queued policy snapshot applies only after write and retains room identity', () async {
    var current = config(defaults);
    final entered = Completer<void>();
    final release = Completer<void>();
    final writes = <Map<String, Object>>[];
    final persistence = LotteryConfigPersistence(write: (snapshot) async {
      writes.add(snapshot);
      if (writes.length == 1) { entered.complete(); await release.future; }
    });
    final previous = persistence.save(current);
    await entered.future;
    final replacement = config(custom);
    final next = persistence.save(replacement, afterWrite: () => current = replacement);
    expect(current.discovery.toMap(), defaults.toMap());
    expect(writes.length, 1);
    release.complete();
    await Future.wait([previous, next]);
    expect(current.discovery.toMap(), custom.toMap());
    expect(current.rooms.single.id, '10');
    expect(current.rooms.single.enabled, false);
    expect(writes.last, replacement.toMap());
  });
  test('policy storage failure preserves current settings and permits retry', () async {
    var current = config(defaults);
    var durable = current.toMap();
    var fail = true;
    final persistence = LotteryConfigPersistence(write: (snapshot) async {
      if (fail) throw StateError('disk full');
      durable = snapshot;
    });
    final replacement = config(custom);
    await expectLater(persistence.save(replacement, afterWrite: () => current = replacement), throwsStateError);
    expect(current.discovery.toMap(), defaults.toMap());
    expect(durable, current.toMap());
    fail = false;
    await persistence.save(replacement, afterWrite: () => current = replacement);
    expect(current.discovery.toMap(), custom.toMap());
    expect(durable, replacement.toMap());
  });
}
