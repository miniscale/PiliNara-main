import 'dart:async';
import 'dart:convert';
import 'package:PiliPlus/models_new/live/lottery_reminder_settings.dart';

import 'package:PiliPlus/models_new/live/lottery_config.dart';
import 'package:PiliPlus/models_new/live/lottery_rooms.dart';
import 'package:PiliPlus/models_new/live/lottery_settings.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _document() => {
  'format': LotteryAssistantConfig.format,
  'version': LotteryAssistantConfig.version,
  'safeOnly': true,
  'ignoreFollow': true,
  'ignoreMedal': true,
  'ignoreGuard': true,
  'ignoreLevel': true,
  'discovery': const LotteryDiscoverySettings().toMap(),
  'reminders': const LotteryReminderSettings().toMap(),
  'participation': const LotteryParticipationSettings().toMap(),
  'rooms': <Object?>[
    <String, Object?>{'id': '0010', 'title': '直播间 🐈', 'enabled': false},
    <String, Object?>{'id': 20, 'title': '', 'enabled': true},
  ],
};

LotteryAssistantConfig _config(String id, {bool safeOnly = false}) =>
    LotteryAssistantConfig(
      rooms: [LotteryRoomConfig(id: id, title: 'room $id', enabled: false)],
      safeOnly: safeOnly,
    );

Map<String, Object?> _legacyDocument(int version) {
  final document = _document()..['version'] = version;
  for (final key in ['ignoreMedal', 'ignoreGuard', 'ignoreLevel']) {
    document.remove(key);
  }
  if (version < 5) document.remove('ignoreFollow');
  if (version < 4) document.remove('participation');
  if (version < 3) document.remove('reminders');
  if (version < 2) document.remove('discovery');
  return document;
}

void main() {
  test('v8 native record capacity roundtrips independently of log policy', () async {
    for (final capacity in <int?>[null, 20, 200, 2000]) {
      final source = LotteryAssistantConfig(rooms: [], safeOnly: true,
        recordLimit: capacity, logLimit: 300, smartLogRetention: false);
      final writes = <Map<String, Object>>[];
      await LotteryConfigPersistence(write: (value) async { writes.add(value); }).save(source);
      for (final restored in [LotteryAssistantConfig.fromJson(source.toJson()),
        LotteryAssistantConfig.fromSaved(writes.single)]) {
        expect(restored.recordLimit, capacity);
        expect(restored.toMap().containsKey('recordLimit'), capacity != null);
        expect(restored.toMap()['version'], 8);
        expect(restored.logLimit, 300);
        expect(restored.smartLogRetention, false);
      }
    }
  });
  test('v1 through v7 leave record capacity unspecified and reject injected capacity', () {
    for (var version = 1; version <= 7; version++) {
      final document = _legacyDocument(version);
      if (version >= 6) document.addAll({'ignoreMedal': false, 'ignoreGuard': true, 'ignoreLevel': false});
      if (version == 7) document.addAll({'logLimit': 20, 'smartLogRetention': false});
      for (final restored in [LotteryAssistantConfig.fromMap(document), LotteryAssistantConfig.fromSaved(document)]) {
        expect(restored.recordLimit, isNull);
        expect(restored.toMap().containsKey('recordLimit'), false);
        expect(restored.logLimit, version == 7 ? 20 : null);
      }
      expect(() => LotteryAssistantConfig.fromMap({...document, 'recordLimit': 200}), throwsFormatException);
      expect(() => LotteryAssistantConfig.fromSaved({...document, 'recordLimit': 200}), throwsFormatException);
    }
  });
  test('malformed native record capacity rejects import recovery and all writes', () async {
    for (final bad in <Object?>[null, true, '200', 200.0, 19, 2001, -1, [], {}]) {
      final document = _document()..['recordLimit'] = bad;
      final before = jsonEncode(document);
      expect(() => LotteryAssistantConfig.fromMap(document), throwsFormatException);
      expect(() => LotteryAssistantConfig.fromSaved(document), throwsFormatException);
      final recovery = LotteryConfigRecovery(readConfig: () => document,
        readRooms: () => [], readSafeOnly: () => false);
      var writes = 0;
      await expectLater(LotteryConfigPersistence(recovery: recovery,
        write: (_) async { writes++; }).save(_config('1')), throwsStateError);
      expect(writes, 0);
      expect(jsonEncode(document), before);
    }
    for (final bad in [19, 2001]) {
      final config = LotteryAssistantConfig(rooms: [], safeOnly: true, recordLimit: bad);
      expect(config.toMap, throwsFormatException);
      expect(config.toJson, throwsFormatException);
      var writes = 0;
      expect(() => LotteryConfigPersistence(write: (_) async { writes++; }).save(config), throwsFormatException);
      expect(writes, 0);
    }
  });
  test('v7 log preferences roundtrip independently without inventing missing values', () {
    for (final capacity in <int?>[null, 20, 300, 2000]) {
      for (final smart in <bool?>[null, false, true]) {
        final config = LotteryAssistantConfig(rooms: [], safeOnly: true,
          logLimit: capacity, smartLogRetention: smart);
        for (final restored in [LotteryAssistantConfig.fromJson(config.toJson()),
          LotteryAssistantConfig.fromSaved(config.toMap())]) {
          expect(restored.logLimit, capacity);
          expect(restored.smartLogRetention, smart);
          expect(restored.toMap().containsKey('logLimit'), capacity != null);
          expect(restored.toMap().containsKey('smartLogRetention'), smart != null);
        }
      }
    }
  });
  test('v1 through v6 leave log policy unspecified and reject injected new fields', () {
    for (var version = 1; version <= 6; version++) {
      final document = _legacyDocument(version);
      if (version == 6) document.addAll({'ignoreMedal': false, 'ignoreGuard': false, 'ignoreLevel': false});
      for (final restored in [LotteryAssistantConfig.fromMap(document), LotteryAssistantConfig.fromSaved(document)]) {
        expect(restored.logLimit, isNull);
        expect(restored.smartLogRetention, isNull);
        expect(restored.toMap().containsKey('logLimit'), false);
        expect(restored.toMap().containsKey('smartLogRetention'), false);
      }
      for (final addition in [{'logLimit': 20}, {'smartLogRetention': false}]) {
        expect(() => LotteryAssistantConfig.fromMap({...document, ...addition}), throwsFormatException);
        expect(() => LotteryAssistantConfig.fromSaved({...document, ...addition}), throwsFormatException);
      }
    }
  });
  test('v7 malformed log preferences reject import recovery and block recovery writes', () async {
    for (final key in ['logLimit', 'smartLogRetention']) {
      final badValues = key == 'logLimit'
        ? <Object?>[null, true, '300', 300.0, 19, 2001, -1, [], {}]
        : <Object?>[null, 0, 1, 'false', [], {}];
      for (final bad in badValues) {
        final document = _document()..[key] = bad;
        final before = jsonEncode(document);
        expect(() => LotteryAssistantConfig.fromMap(document), throwsFormatException);
        expect(() => LotteryAssistantConfig.fromSaved(document), throwsFormatException);
        final recovery = LotteryConfigRecovery(readConfig: () => document,
          readRooms: () => [], readSafeOnly: () => false);
        var writes = 0;
        await expectLater(LotteryConfigPersistence(recovery: recovery,
          write: (_) async { writes++; }).save(_config('1')), throwsStateError);
        expect(writes, 0);
        expect(jsonEncode(document), before);
      }
    }
    for (final capacity in [19, 2001]) {
      final config = LotteryAssistantConfig(rooms: [], safeOnly: true, logLimit: capacity);
      expect(config.toMap, throwsFormatException);
      expect(config.toJson, throwsFormatException);
      var writes = 0;
      expect(() => LotteryConfigPersistence(write: (_) async { writes++; }).save(config), throwsFormatException);
      expect(writes, 0);
    }
  });
  group('config recovery write protection', () {
    test('missing data uses defaults and only an absent primary reads legacy', () {
      final reads = <String>[];
      final empty = LotteryConfigRecovery(
        readConfig: () { reads.add('config'); return null; },
        readRooms: () { reads.add('rooms'); return null; },
        readSafeOnly: () { reads.add('safeOnly'); return null; },
      );
      expect(reads, ['config', 'rooms', 'safeOnly']);
      expect(empty.config.toMap(), LotteryAssistantConfig(rooms: [], safeOnly: false).toMap());
      expect(empty.storageError, isNull);
      expect(empty.blockWrites, isFalse);

      final primary = LotteryConfigRecovery(
        readConfig: _document,
        readRooms: () => throw StateError('must not read legacy rooms'),
        readSafeOnly: () => throw StateError('must not read legacy filter'),
      );
      expect(primary.config.rooms.map((room) => room.id), ['10', '20']);
      expect(primary.config.safeOnly, isTrue);
      expect(primary.storageError, isNull);
      expect(primary.blockWrites, isFalse);

      final legacy = LotteryConfigRecovery(
        readConfig: () => null,
        readRooms: () => [
          {'id': '0010', 'title': 'legacy', 'enabled': false},
          {'id': '10', 'title': 'duplicate'},
        ],
        readSafeOnly: () => true,
      );
      expect(legacy.config.rooms.single.id, '10');
      expect(legacy.config.rooms.single.title, 'legacy');
      expect(legacy.config.rooms.single.enabled, isFalse);
      expect(legacy.config.safeOnly, isTrue);
      expect(legacy.blockWrites, isFalse);
    });

    for (final failure in <Object>[
      StateError('private read failure'), const FormatException('private decode failure'),
    ]) {
      test('primary read failure does not fall back: ${failure.runtimeType}', () {
        var legacyReads = 0;
        final recovery = LotteryConfigRecovery(
          readConfig: () => throw failure,
          readRooms: () { legacyReads++; return []; },
          readSafeOnly: () { legacyReads++; return true; },
        );
        expect(legacyReads, 0);
        expect(recovery.config.toMap(), LotteryAssistantConfig(rooms: [], safeOnly: false).toMap());
        expect(recovery.storageError, LotteryConfigRecovery.recoveryError);
        expect(recovery.storageError, isNot(contains('private')));
        expect(recovery.blockWrites, isTrue);
      });
    }

    test('bad primary structures and nested settings fail closed without legacy reads', () {
      for (final saved in <Object?>[
        [], 'invalid', 1, {},
        _document()..['version'] = LotteryAssistantConfig.version + 1,
        _document()..['safeOnly'] = 'true',
        _document()..['discovery'] = {},
        _document()..['reminders'] = false,
        _document()..['participation'] = [],
      ]) {
        var legacyReads = 0;
        final recovery = LotteryConfigRecovery(
          readConfig: () => saved,
          readRooms: () { legacyReads++; return []; },
          readSafeOnly: () { legacyReads++; return false; },
        );
        expect(legacyReads, 0);
        expect(recovery.config.rooms, isEmpty);
        expect(recovery.config.safeOnly, isFalse);
        expect(recovery.storageError, LotteryConfigRecovery.recoveryError);
        expect(recovery.blockWrites, isTrue);
      }
    });

    test('legacy failures discard partial recovery and every ordinary save makes zero writes', () async {
      final readers = <(Object? Function(), Object? Function(), Object? Function())>[
        (() => throw StateError('primary failed'), () => [], () => false),
        (() => _document()..['safeOnly'] = 'bad', () => [], () => false),
        (() => null, () => throw StateError('rooms failed'), () => false),
        (() => null, () => [{'id': '10', 'title': 'partial'}], () => throw StateError('filter failed')),
        (() => null, () => 'not a room list', () => false),
        (() => null, () => [], () => 'not a boolean'),
      ];
      for (final (readConfig, readRooms, readSafeOnly) in readers) {
        final recovery = LotteryConfigRecovery(
          readConfig: readConfig, readRooms: readRooms, readSafeOnly: readSafeOnly,
        );
        var writes = 0, applied = 0;
        final storage = LotteryConfigPersistence(recovery: recovery, write: (_) async { writes++; });
        expect(recovery.config.rooms, isEmpty);
        expect(recovery.storageError, LotteryConfigRecovery.recoveryError);
        for (final candidate in [
          recovery.config, _config('1'), _config('2', safeOnly: true),
          LotteryAssistantConfig(rooms: [], safeOnly: false, ignoreFollow: false,
            ignoreMedal: false, ignoreGuard: false, ignoreLevel: false),
        ]) {
          await expectLater(storage.save(candidate, afterWrite: () { applied++; }),
            throwsA(isA<StateError>().having((error) => error.message, 'message', LotteryConfigRecovery.recoveryError)));
        }
        expect(writes, 0);
        expect(applied, 0);
        expect(recovery.blockWrites, isTrue);
      }
    });

    test('recovery keeps historical capacity and defaults but protects malformed rows', () async {
      final validRows = [
        {'id': '0001'}, {'id': '1', 'title': 'duplicate'},
        for (var i = 2; i <= 1001; i++) {'id': i, 'title': 'x' * 501},
      ];
      for (final primary in [false, true]) {
        final recovery = LotteryConfigRecovery(
          readConfig: () => primary ? (_document()..['rooms'] = validRows) : null,
          readRooms: () => validRows, readSafeOnly: () => false,
        );
        expect(recovery.storageError, isNull);
        expect(recovery.config.rooms.length, 1001);
        expect(recovery.config.rooms.first.id, '1');
        expect(recovery.config.rooms.first.title, '');
        expect(recovery.config.rooms.first.enabled, isTrue);
        expect(recovery.config.rooms.last.title.length, 501);
        expect(() => recovery.config.toJson(), throwsFormatException);
        var writes = 0;
        await LotteryConfigPersistence(recovery: recovery, write: (_) async { writes++; }).save(recovery.config);
        expect(writes, 1);
      }
      for (final badRow in <Object?>[
        null, [], 'broken', {}, {'id': 'bad'},
        {'id': '1', 'title': null}, {'id': '1', 'enabled': 'true'},
        {'id': '1', 'notifyLive': 'false'},
      ]) {
        for (final primary in [false, true]) {
          final rows = [validRows.first, badRow];
          final recovery = LotteryConfigRecovery(
            readConfig: () => primary ? (_document()..['rooms'] = rows) : null,
            readRooms: () => rows, readSafeOnly: () => false,
          );
          expect(recovery.config.rooms, isEmpty);
          expect(recovery.storageError, LotteryConfigRecovery.recoveryError);
          var writes = 0;
          await expectLater(LotteryConfigPersistence(recovery: recovery,
            write: (_) async { writes++; }).save(_config('2')), throwsStateError);
          expect(writes, 0);
        }
      }
    });

    test('explicit replacement unlocks only after successful durable write', () async {
      final recovery = LotteryConfigRecovery(
        readConfig: () => throw StateError('read failed'), readRooms: () => null, readSafeOnly: () => null,
      );
      final entered = Completer<void>(), release = Completer<void>();
      final replacement = _config('2', safeOnly: true);
      var fail = true, attempts = 0, applied = 0;
      Map<String, Object>? durable;
      final storage = LotteryConfigPersistence(recovery: recovery, write: (snapshot) async {
        attempts++;
        if (fail) throw StateError('disk full');
        entered.complete();
        await release.future;
        durable = snapshot;
      });
      await expectLater(storage.save(replacement, replaceUnrecoverable: true,
        afterWrite: () { applied++; }), throwsStateError);
      expect(attempts, 1);
      expect(applied, 0);
      expect(durable, isNull);
      expect(recovery.storageError, LotteryConfigRecovery.recoveryError);
      await expectLater(storage.save(_config('3')), throwsStateError);
      expect(attempts, 1);

      fail = false;
      final pending = storage.save(replacement, replaceUnrecoverable: true, afterWrite: () {
        expect(durable, replacement.toMap());
        expect(recovery.storageError, isNull);
        applied++;
      });
      await entered.future;
      expect(recovery.blockWrites, isTrue);
      expect(recovery.config.rooms, isEmpty);
      expect(applied, 0);
      release.complete();
      await pending;
      expect(recovery.blockWrites, isFalse);
      expect(recovery.config.toMap(), replacement.toMap());
      expect(applied, 1);
    });

    test('queued fallback edits cannot overwrite confirmed replacement after gate clears', () async {
      final recovery = LotteryConfigRecovery(
        readConfig: () => {}, readRooms: () => null, readSafeOnly: () => null,
      );
      final entered = Completer<void>(), release = Completer<void>();
      final writes = <Map<String, Object>>[];
      final replacement = _config('2');
      var applied = 0;
      final storage = LotteryConfigPersistence(recovery: recovery, write: (snapshot) async {
        writes.add(snapshot);
        if (writes.length == 1) { entered.complete(); await release.future; }
      });
      final replace = storage.save(replacement, replaceUnrecoverable: true);
      await entered.future;
      final stale = expectLater(storage.save(recovery.config, afterWrite: () { applied++; }), throwsStateError);
      final staleFilter = expectLater(storage.save(_config('1', safeOnly: true)), throwsStateError);
      expect(writes.length, 1);
      release.complete();
      await Future.wait([replace, stale, staleFilter]);
      expect(recovery.blockWrites, isFalse);
      expect(writes, [replacement.toMap()]);
      expect(applied, 0);
      await storage.save(_config('3'), afterWrite: () { applied++; });
      expect(writes.length, 2);
      expect(writes.last, _config('3').toMap());
      expect(applied, 1);
    });

    test('afterWrite failure still propagates and does not undo a durable replacement', () async {
      final recovery = LotteryConfigRecovery(
        readConfig: () => {}, readRooms: () => null, readSafeOnly: () => null,
      );
      final writes = <Map<String, Object>>[];
      final storage = LotteryConfigPersistence(recovery: recovery, write: (snapshot) async { writes.add(snapshot); });
      await expectLater(storage.save(_config('2'), replaceUnrecoverable: true,
        afterWrite: () => throw StateError('apply failed')), throwsStateError);
      expect(recovery.storageError, isNull);
      await storage.save(_config('3'));
      expect(writes.map((snapshot) => (snapshot['rooms'] as List).single['id']), ['2', '3']);
    });
  });

  test('v6 preserves all identity preference combinations and existing settings', () {
    for (var mask = 0; mask < 8; mask++) {
      final source = LotteryAssistantConfig(
        rooms: [const LotteryRoomConfig(id: '10', title: 'room', enabled: false, notifyLive: true)],
        safeOnly: false, ignoreFollow: false,
        ignoreMedal: mask & 1 != 0, ignoreGuard: mask & 2 != 0, ignoreLevel: mask & 4 != 0,
        discovery: const LotteryDiscoverySettings(summarySeconds: 25, reduceIdle: false),
        reminders: const LotteryReminderSettings(joined: false, live: false),
        participation: const LotteryParticipationSettings(randomSeconds: 7, urgentSeconds: 8),
      );
      for (final restored in [LotteryAssistantConfig.fromJson(source.toJson()),
        LotteryAssistantConfig.fromSaved(source.toMap())]) {
        expect(restored.toMap(), source.toMap());
        expect([restored.ignoreMedal, restored.ignoreGuard, restored.ignoreLevel],
          [mask & 1 != 0, mask & 2 != 0, mask & 4 != 0]);
      }
    }
    final defaults = LotteryAssistantConfig(rooms: [], safeOnly: false);
    expect([defaults.ignoreMedal, defaults.ignoreGuard, defaults.ignoreLevel], [true, true, true]);
  });
  for (final version in [1, 2, 3, 4, 5]) {
    test('v$version identity defaults are true and injected identity fields reject', () {
      final document = _legacyDocument(version);
      if (version == 5) document['ignoreFollow'] = false;
      for (final restored in [LotteryAssistantConfig.fromMap(document), LotteryAssistantConfig.fromSaved(document)]) {
        expect([restored.ignoreMedal, restored.ignoreGuard, restored.ignoreLevel], [true, true, true]);
        expect(restored.ignoreFollow, version != 5);
        expect(LotteryAssistantConfig.fromJson(restored.toJson()).toMap(), restored.toMap());
      }
      for (final key in ['ignoreMedal', 'ignoreGuard', 'ignoreLevel']) {
        final injected = {...document, key: false};
        expect(() => LotteryAssistantConfig.fromMap(injected), throwsFormatException);
        expect(() => LotteryAssistantConfig.fromSaved(injected), throwsFormatException);
      }
    });
  }
  test('v5 still requires an explicit strictly boolean follow preference', () {
    for (final bad in <Object?>[null, 'false', 'true', 0, 1, [], {}]) {
      final document = _legacyDocument(5)..['ignoreFollow'] = bad;
      expect(() => LotteryAssistantConfig.fromMap(document), throwsFormatException);
      expect(() => LotteryAssistantConfig.fromSaved(document), throwsFormatException);
    }
    final missing = _legacyDocument(5)..remove('ignoreFollow');
    expect(() => LotteryAssistantConfig.fromMap(missing), throwsFormatException);
    expect(() => LotteryAssistantConfig.fromSaved(missing), throwsFormatException);
  });
  for (final key in ['ignoreMedal', 'ignoreGuard', 'ignoreLevel']) {
    test('v6 $key missing or invalid rejects the entire import and recovery', () {
      final missing = _document()..remove(key);
      expect(() => LotteryAssistantConfig.fromMap(missing), throwsFormatException);
      expect(() => LotteryAssistantConfig.fromSaved(missing), throwsFormatException);
      for (final bad in <Object?>[null, 'false', 'true', 0, 1, [], {}]) {
        final document = _document()..['ignoreMedal'] = false..['ignoreGuard'] = false
          ..['ignoreLevel'] = false..[key] = bad;
        final before = jsonEncode(document);
        expect(() => LotteryAssistantConfig.fromMap(document), throwsFormatException);
        expect(() => LotteryAssistantConfig.fromSaved(document), throwsFormatException);
        expect(jsonEncode(document), before);
      }
    });
  }
  test('current follow preference round-trips without storing runtime authorization', () {
    for (final ignore in [false, true]) {
      final source = LotteryAssistantConfig(rooms: [], safeOnly: false, ignoreFollow: ignore,
        participation: const LotteryParticipationSettings(randomSeconds: 7, urgentSeconds: 8));
      final restored = LotteryAssistantConfig.fromJson(source.toJson());
      expect(restored.ignoreFollow, ignore);
      expect(LotteryAssistantConfig.fromSaved(restored.toMap()).ignoreFollow, ignore);
      expect(restored.participation.randomSeconds, 7);
      for (final forbidden in ['autoFollow', 'autoJoin', 'joinAuthorized', 'grant', 'accountId']) {
        expect(restored.toMap().containsKey(forbidden), false);
      }
    }
    expect(LotteryAssistantConfig(rooms: [], safeOnly: false).ignoreFollow, true);
  });
  for (final version in [1, 2, 3, 4]) {
    test('v$version legacy preference defaults closed and keeps original timing', () {
      final legacy = _document()..['version'] = version..remove('ignoreFollow')
        ..remove('ignoreMedal')..remove('ignoreGuard')..remove('ignoreLevel');
      legacy['participation'] = const LotteryParticipationSettings(randomSeconds: 7, urgentSeconds: 8).toMap();
      if (version < 4) legacy.remove('participation');
      if (version < 3) legacy.remove('reminders');
      if (version < 2) legacy.remove('discovery');
      for (final restored in [LotteryAssistantConfig.fromMap(legacy), LotteryAssistantConfig.fromSaved(legacy)]) {
        expect(restored.ignoreFollow, true);
        expect(restored.participation.randomSeconds, version == 4 ? 7 : 60);
        expect(restored.toMap()['version'], LotteryAssistantConfig.version);
      }
      expect(() => LotteryAssistantConfig.fromMap({...legacy, 'ignoreFollow': false}), throwsFormatException);
    });
  }
  test('current follow preference rejects missing or loosely typed fields on import and recovery', () {
    for (final bad in <Object?>[null, 'false', 'true', 0, 1, [], {}]) {
      final document = _document()..['ignoreFollow'] = bad;
      expect(() => LotteryAssistantConfig.fromMap(document), throwsFormatException);
      expect(() => LotteryAssistantConfig.fromSaved(document), throwsFormatException);
    }
    expect(() => LotteryAssistantConfig.fromSaved(_document()..remove('ignoreFollow')), throwsFormatException);
  });
  test('all filtering preferences apply only after durable save and survive failures', () async {
    var current = LotteryAssistantConfig(rooms: [], safeOnly: false);
    var durable = current.toMap();
    var fail = true;
    final entered = Completer<void>(), release = Completer<void>();
    final persistence = LotteryConfigPersistence(write: (snapshot) async {
      if (fail) throw StateError('disk full');
      entered.complete(); await release.future; durable = snapshot;
    });
    void expectFilters(bool value) {
      expect([current.ignoreFollow, current.ignoreMedal, current.ignoreGuard, current.ignoreLevel],
        List.filled(4, value));
      expect([for (final key in ['ignoreFollow', 'ignoreMedal', 'ignoreGuard', 'ignoreLevel']) durable[key]],
        List.filled(4, value));
    }
    final candidate = LotteryAssistantConfig(rooms: [], safeOnly: false, ignoreFollow: false,
      ignoreMedal: false, ignoreGuard: false, ignoreLevel: false);
    await expectLater(persistence.save(candidate, afterWrite: () => current = candidate), throwsStateError);
    expectFilters(true);
    fail = false;
    final pending = persistence.save(candidate, afterWrite: () => current = candidate);
    await entered.future;
    expectFilters(true);
    release.complete(); await pending;
    expectFilters(false);
  });
  test('file reading supports chunked UTF-8, BOM and existing strict parsing', () async {
    final bytes = utf8.encode('\uFEFF${jsonEncode(_document())}');
    final text = await LotteryAssistantConfig.readUtf8(Stream.fromIterable([
      for (var i = 0; i < bytes.length; i++) [bytes[i]],
    ]));
    expect(LotteryAssistantConfig.fromJson(text).rooms.first.title, '直播间 🐈');
  });

  test('repeated BOM rejects equally in pasted text and split file bytes', () async {
    final json = jsonEncode(_document());
    for (final prefix in ['\uFEFF\uFEFF', '\uFEFF\uFEFF\uFEFF']) {
      final text = '$prefix$json';
      expect(() => LotteryAssistantConfig.fromJson(text), throwsFormatException);
      final bytes = utf8.encode(text);
      await expectLater(LotteryAssistantConfig.readUtf8(Stream.fromIterable([
        for (final byte in bytes) [byte],
      ])), throwsFormatException);
    }
  });

  test('file reading rejects malformed UTF-8 and excessive decoded text', () async {
    await expectLater(LotteryAssistantConfig.readUtf8(Stream.value([0xff])),
        throwsFormatException);
    await expectLater(LotteryAssistantConfig.readUtf8(
      Stream.value(utf8.encode(' ' * (LotteryAssistantConfig.maxTextLength + 1)))),
      throwsFormatException);
  });

  test('file reading stops oversized streams and propagates read failures', () async {
    var reachedTail = false;
    Stream<List<int>> oversized() async* {
      yield List.filled(LotteryAssistantConfig.maxFileBytes, 32);
      yield [32];
      reachedTail = true;
    }
    await expectLater(LotteryAssistantConfig.readUtf8(oversized()), throwsFormatException);
    expect(reachedTail, isFalse);
    await expectLater(LotteryAssistantConfig.readUtf8(
      Stream<List<int>>.error(StateError('read failed'))), throwsStateError);
  });

  test('portable settings round-trip without runtime or account fields', () {
    final config = LotteryAssistantConfig.fromJson(jsonEncode(_document()));
    final restored = LotteryAssistantConfig.fromJson(config.toJson());
    expect(restored.rooms.map((room) => room.id), ['10', '20']);
    expect(restored.rooms.map((room) => room.enabled), [false, true]);
    expect(restored.rooms.first.title, '直播间 🐈');
    expect(restored.safeOnly, isTrue);
    expect(restored.toMap().keys, ['format', 'version', 'safeOnly', 'discovery', 'reminders', 'participation', 'ignoreFollow', 'ignoreMedal', 'ignoreGuard', 'ignoreLevel', 'rooms']);
    expect((restored.toMap()['rooms'] as List).first.keys, ['id', 'title', 'enabled', 'notifyLive']);
  });

  test('empty room list is an explicit valid replacement', () {
    final empty = LotteryAssistantConfig(rooms: [], safeOnly: false);
    expect(LotteryAssistantConfig.fromJson(empty.toJson()).rooms, isEmpty);
  });

  test('canonical duplicates preserve first title, flag and order', () {
    final document = _document();
    (document['rooms'] as List).add({'id': '10', 'title': 'duplicate', 'enabled': true});
    final config = LotteryAssistantConfig.fromMap(document);
    expect(config.rooms.map((room) => room.id), ['10', '20']);
    expect(config.rooms.first.title, '直播间 🐈');
    expect(config.rooms.first.enabled, isFalse);
    expect((document['rooms'] as List).first['id'], '0010');
  });

  test('invalid roots, missing fields and unsupported versions are rejected', () {
    for (final value in <Object?>[null, [], true, '', 10]) {
      expect(() => LotteryAssistantConfig.fromMap(value), throwsFormatException);
    }
    for (final key in _document().keys) {
      final bad = _document()..remove(key);
      expect(() => LotteryAssistantConfig.fromMap(bad), throwsFormatException);
    }
    for (final version in <Object?>[null, true, '1', 1.0, 0, LotteryAssistantConfig.version + 1]) {
      final bad = _document()..['version'] = version;
      expect(() => LotteryAssistantConfig.fromMap(bad), throwsFormatException);
    }
    expect(() => LotteryAssistantConfig.fromMap(_document()..['format'] = 'other'),
        throwsFormatException);
  });

  test('unknown or credential and automation fields are never silently imported', () {
    for (final key in ['cookie', 'accountId', 'autoJoin', 'paid', 'unknown']) {
      expect(() => LotteryAssistantConfig.fromMap(_document()..[key] = true),
          throwsFormatException);
      final bad = _document();
      (bad['rooms'] as List).first[key] = true;
      expect(() => LotteryAssistantConfig.fromMap(bad), throwsFormatException);
    }
    final nonStringKey = <Object?, Object?>{..._document(), 1: 'bad'};
    expect(() => LotteryAssistantConfig.fromMap(nonStringKey), throwsFormatException);
  });

  test('malformed JSON and room list fail before any usable partial result', () {
    for (final text in ['', '{', '{"version":1,}', 'null', '[]']) {
      expect(() => LotteryAssistantConfig.fromJson(text), throwsFormatException);
    }
    for (final row in <Object?>[null, [], true, {}, '20',
      {'id': '10', 'title': 'duplicate with invalid enabled', 'enabled': 'true'}]) {
      final bad = _document();
      (bad['rooms'] as List).add(row);
      expect(() => LotteryAssistantConfig.fromMap(bad), throwsFormatException);
      expect((bad['rooms'] as List).first['id'], '0010');
    }
    for (final rows in <Object?>[null, {}, '10']) {
      expect(() => LotteryAssistantConfig.fromMap(_document()..['rooms'] = rows),
          throwsFormatException);
    }
  });

  test('input flags, room ids and title fields have strict types', () {
    for (final flag in <Object?>[null, 'true', 1, [], false]) {
      final bad = _document()..['safeOnly'] = flag;
      if (flag == false) {
        expect(LotteryAssistantConfig.fromMap(bad).safeOnly, isFalse);
      } else {
        expect(() => LotteryAssistantConfig.fromMap(bad), throwsFormatException);
      }
    }
    for (final entry in <(String, Object?)>[
      ('enabled', null), ('enabled', 'true'), ('enabled', 1),
      ('title', null), ('title', 10), ('title', 'x' * 501),
      ('id', 0), ('id', -1), ('id', 10.0), ('id', 'https://live.bilibili.com/10'),
      ('id', '99999999999999999999999'),
    ]) {
      final bad = _document();
      (bad['rooms'] as List).last[entry.$1] = entry.$2;
      expect(() => LotteryAssistantConfig.fromMap(bad), throwsFormatException,
          reason: '${entry.$1}: ${entry.$2}');
    }
  });

  test('external capacity limits apply before duplicate elimination', () {
    final document = _document();
    document['rooms'] = [for (var i = 0; i < LotteryAssistantConfig.maxRooms; i++)
      {'id': '${i + 1}', 'title': 'x' * LotteryAssistantConfig.maxTitleLength, 'enabled': true}];
    expect(LotteryAssistantConfig.maxRooms, 1000);
    expect(LotteryAssistantConfig.fromMap(document).rooms.length, 1000);
    (document['rooms'] as List).add({'id': '1', 'title': '', 'enabled': true});
    final before = jsonEncode(document);
    expect(() => LotteryAssistantConfig.fromMap(document), throwsFormatException);
    expect(jsonEncode(document), before);
    expect(() => LotteryAssistantConfig.fromJson(' ' * (LotteryAssistantConfig.maxFileBytes + 1)),
      throwsFormatException);
  });

  test('1000 maximum Chinese and JSON-escaped titles round-trip without truncation', () async {
    for (final title in ['中' * LotteryAssistantConfig.maxTitleLength,
      '\u0000' * LotteryAssistantConfig.maxTitleLength]) {
      final config = LotteryAssistantConfig(rooms: [
        for (var i = 1; i <= 1000; i++)
          LotteryRoomConfig(id: '$i', title: title, enabled: i.isEven, notifyLive: i.isOdd),
      ], safeOnly: false);
      final text = config.toJson();
      expect(utf8.encode(text).length, lessThanOrEqualTo(LotteryAssistantConfig.maxFileBytes));
      expect(utf8.encode(text).length, greaterThan(1024 * 1024));
      expect(LotteryAssistantConfig.fromJson(text).toMap(), config.toMap());
      final fromFile = await LotteryAssistantConfig.readUtf8(Stream.value(utf8.encode(text)));
      expect(LotteryAssistantConfig.fromJson(fromFile).toMap(), config.toMap());
      Map<String, Object>? saved;
      await LotteryConfigPersistence(write: (snapshot) async { saved = snapshot; }).save(config);
      expect(LotteryAssistantConfig.fromSaved(saved).toMap(), config.toMap());
    }
  });

  test('UTF-8 byte boundary is identical for text and files including BOM', () async {
    final base = jsonEncode(_document());
    for (final prefix in ['', '\uFEFF']) {
      final text = '$prefix$base${' ' * (LotteryAssistantConfig.maxFileBytes - utf8.encode('$prefix$base').length)}';
      expect(utf8.encode(text).length, LotteryAssistantConfig.maxFileBytes);
      final expected = LotteryAssistantConfig.fromJson(text).toMap();
      final fileText = await LotteryAssistantConfig.readUtf8(Stream.value(utf8.encode(text)));
      expect(LotteryAssistantConfig.fromJson(fileText).toMap(), expected);
      expect(() => LotteryAssistantConfig.fromJson('$text '), throwsFormatException);
      await expectLater(LotteryAssistantConfig.readUtf8(Stream.value(utf8.encode('$text '))),
        throwsFormatException);
    }
    final chinese = '中' * (LotteryAssistantConfig.maxFileBytes ~/ 3 + 1);
    expect(chinese.length, lessThan(LotteryAssistantConfig.maxTextLength));
    expect(() => LotteryAssistantConfig.fromJson(chinese), throwsA(isA<FormatException>()
      .having((error) => error.message, 'message', contains('UTF-8'))));
    await expectLater(LotteryAssistantConfig.readUtf8(Stream.value(utf8.encode(chinese))),
      throwsFormatException);
  });

  test('native export and import explicitly reject overlong titles without truncating', () {
    final title = '中' * (LotteryAssistantConfig.maxTitleLength + 1);
    final config = LotteryAssistantConfig(rooms: [LotteryRoomConfig(id: '1', title: title)], safeOnly: true);
    expect(() => config.toJson(), throwsFormatException);
    expect(() => LotteryAssistantConfig.fromMap(config.toMap()), throwsFormatException);
    expect(config.rooms.single.title, title);
  });

  test('snapshots do not alias input maps, exported maps or source lists', () {
    final source = _document();
    final config = LotteryAssistantConfig.fromMap(source);
    (source['rooms'] as List).first['title'] = 'changed';
    final exported = config.toMap();
    (exported['rooms'] as List).clear();
    expect(config.rooms.first.title, '直播间 🐈');
    expect(config.rooms.length, 2);
    expect(() => config.rooms.clear(), throwsUnsupportedError);
    final rooms = [const LotteryRoomConfig(id: '1', title: '')];
    final direct = LotteryAssistantConfig(rooms: rooms, safeOnly: false);
    rooms.clear();
    expect(direct.rooms.length, 1);
  });

  test('local recovery keeps legacy capacity without relaxing external import', () {
    final saved = _document();
    saved['rooms'] = [
      null, {'id': 'bad'},
      for (var i = 0; i <= LotteryAssistantConfig.maxRooms; i++) {'id': i + 1, 'title': 'x' * 501},
    ];
    final config = LotteryAssistantConfig.fromSaved(saved);
    expect(config.rooms.length, LotteryAssistantConfig.maxRooms + 1);
    expect(config.rooms.first.enabled, isTrue);
    expect(config.rooms.first.title.length, 501);
    expect(() => LotteryAssistantConfig.fromMap(saved), throwsFormatException);
    expect(() => config.toJson(), throwsFormatException);
    expect(() => LotteryAssistantConfig.fromSaved(saved..['version'] = LotteryAssistantConfig.version + 1),
        throwsFormatException);
  });

  test('ordered import writes both settings together and only then applies state', () async {
    final firstEntered = Completer<void>();
    final release = Completer<void>();
    final calls = <Map<String, Object>>[];
    LotteryAssistantConfig current = _config('1');
    final storage = LotteryConfigPersistence(write: (snapshot) async {
      calls.add(snapshot);
      if (calls.length == 1) {
        firstEntered.complete();
        await release.future;
      }
    });
    final first = storage.save(current);
    await firstEntered.future;
    final imported = _config('2', safeOnly: true);
    final pending = storage.save(imported, afterWrite: () => current = imported);
    await Future<void>.value();
    expect(current.rooms.single.id, '1');
    expect(calls.length, 1);
    release.complete();
    await Future.wait([first, pending]);
    expect(calls.length, 2);
    expect(calls.last, imported.toMap());
    expect(current.rooms.single.id, '2');
    expect(current.safeOnly, isTrue);
  });

  test('failed import preserves current state and does not block the next save', () async {
    final original = _config('1');
    var current = original;
    var durable = original.toMap();
    var fail = true;
    final storage = LotteryConfigPersistence(write: (snapshot) async {
      if (fail) throw StateError('disk full');
      durable = snapshot;
    });
    final imported = _config('2', safeOnly: true);
    await expectLater(storage.save(imported, afterWrite: () => current = imported),
        throwsStateError);
    expect(identical(current, original), isTrue);
    expect(durable, original.toMap());
    fail = false;
    await storage.save(imported, afterWrite: () => current = imported);
    expect(current.toMap(), imported.toMap());
    expect(durable, imported.toMap());
  });
}
