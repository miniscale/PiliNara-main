import 'dart:convert';

import 'package:PiliPlus/models_new/live/lottery_config.dart';
import 'package:PiliPlus/models_new/live/lottery_config_import.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> script([Map<String, Object?> values = const {}]) => {
  'schema': 'bili-lottery-config', 'version': 1, 'exportedAt': 123,
  'config': <String, Object?>{
    'rooms': <Object?>[
      <String, Object?>{'roomId': 12, 'name': '直播间 🐈', 'enabled': false,
        'notifyLive': true, 'anchorUid': 34, 'addedAt': 100},
      <String, Object?>{'roomId': 56},
    ], ...values,
  },
};

LotteryConfigImport parse(Map<String, Object?> document) =>
    LotteryConfigImport.fromJson(jsonEncode(document));

void main() {
  test('script recordLimit is not equivalent to native admission capacity', () {
    final baseline = parse(script()).config.toMap();
    expect(baseline.containsKey('recordLimit'), false);
    expect(parse(script()).notes.any((note) => note.startsWith('recordLimit ')), false);
    for (final value in <num>[0, -1, 20, 20.9, 200, 200.0, 2000, 2001, 1e300]) {
      final document = script({'recordLimit': value});
      final before = jsonEncode(document);
      final preview = parse(document);
      expect(preview.config.recordLimit, isNull);
      expect(preview.config.toMap(), baseline);
      final note = preview.notes.where((note) => note.startsWith('recordLimit ')).single;
      for (final explanation in ['未迁移', '删除旧参与历史', '准入上限', '阻止新参与', '防重凭据', '保留本机当前记录容量']) {
        expect(note, contains(explanation));
      }
      expect(preview.notes.where((note) => note.startsWith('本次未迁移')).single, contains('recordLimit'));
      expect(jsonEncode(document), before);
    }
  });
  test('malformed script recordLimit rejects entire preview without mutation', () {
    for (final bad in <Object?>[null, true, '200', [], {}]) {
      final document = script({'recordLimit': bad});
      final before = jsonEncode(document);
      expect(() => parse(document), throwsFormatException);
      expect(jsonEncode(document), before);
    }
    for (final literal in ['1e999', '-1e999']) {
      final text = jsonEncode(script({'recordLimit': 'NONFINITE'})).replaceFirst('"NONFINITE"', literal);
      expect(() => LotteryConfigImport.fromJson(text), throwsFormatException);
    }
  });
  test('native v8 record capacity remains portable without script migration notes', () {
    for (final capacity in [20, 200, 2000]) {
      final document = LotteryAssistantConfig(rooms: [], safeOnly: true,
        recordLimit: capacity, logLimit: 300, smartLogRetention: false).toMap();
      final before = jsonEncode(document);
      final preview = parse(document);
      expect(preview.config.recordLimit, capacity);
      expect(preview.notes, isEmpty);
      expect(preview.config.toMap(), document);
      expect(jsonEncode(document), before);
    }
    final document = LotteryAssistantConfig(rooms: [], safeOnly: true).toMap();
    for (final bad in <Object?>[null, true, '200', 200.0, 19, 2001, [], {}]) {
      expect(() => parse({...document, 'recordLimit': bad}), throwsFormatException);
    }
  });
  test('script log capacity follows zero fallback clamp and effective floor semantics', () {
    for (final (value, expected) in <(num, int)>[
      (0, 300), (-1, 20), (19, 20), (20, 20), (20.9, 20),
      (300, 300), (300.0, 300), (300.9, 300), (2000, 2000), (2001, 2000), (1e300, 2000),
    ]) {
      final document = script({'logLimit': value});
      final before = jsonEncode(document);
      final preview = parse(document);
      expect(preview.config.logLimit, expected);
      expect(preview.config.smartLogRetention, isNull);
      expect(LotteryAssistantConfig.fromSaved(preview.config.toMap()).logLimit, expected);
      expect(LotteryConfigImport.fromJson(preview.config.toJson()).config.logLimit, expected);
      expect(preview.notes.any((note) => note.startsWith('logLimit 按')), value != expected);
      expect(preview.notes.join(), contains('调大不能恢复'));
      expect(jsonEncode(document), before);
    }
  });
  test('script smart retention maps explicit bool only and leaves missing fields unspecified', () {
    final defaults = parse(script()).config;
    expect(defaults.logLimit, isNull);
    expect(defaults.smartLogRetention, isNull);
    for (final smart in [false, true]) {
      for (final capacity in <int?>[null, 20, 2000]) {
        final preview = parse(script({'smartLogRetention': smart, if (capacity != null) 'logLimit': capacity}));
        expect(preview.config.smartLogRetention, smart);
        expect(preview.config.logLimit, capacity);
        expect(LotteryConfigImport.fromJson(preview.config.toJson()).config.toMap(), preview.config.toMap());
        expect(preview.notes.join(), contains('不迁移原脚本请求/响应关联组'));
        expect(preview.notes.join(), contains('日志策略单独保存'));
        expect(preview.notes.any((note) => note.startsWith('本次未迁移') &&
          (note.contains('smartLogRetention') || note.contains('logLimit'))), false);
      }
    }
  });
  test('malformed script log preferences reject whole preview without mutation', () {
    for (final key in ['logLimit', 'smartLogRetention']) {
      for (final bad in <Object?>[null, '300', [], {}, if (key == 'logLimit') true else 0]) {
        final document = script({'logLimit': 20, 'smartLogRetention': false, key: bad});
        final before = jsonEncode(document);
        expect(() => parse(document), throwsFormatException);
        expect(jsonEncode(document), before);
      }
    }
    for (final value in ['1e999', '-1e999']) {
      final text = jsonEncode(script({'logLimit': 'NONFINITE'})).replaceFirst('"NONFINITE"', value);
      expect(() => LotteryConfigImport.fromJson(text), throwsFormatException);
    }
  });
  test('1000 script rooms with maximum titles export and restore without grants', () async {
    for (final title in ['中' * LotteryAssistantConfig.maxTitleLength,
      '\u0000' * LotteryAssistantConfig.maxTitleLength]) {
      final document = script({
        'rooms': List.generate(1000, (i) => {
          'roomId': i + 1, 'name': title, 'enabled': i.isEven, 'notifyLive': i.isOdd,
        }),
        'autoJoinAnchor': true, 'autoJoinRedPocket': true, 'autoFollow': true,
      });
      final before = jsonEncode(document);
      final imported = parse(document).config;
      expect(imported.rooms, hasLength(1000));
      expect(imported.rooms.last.title, title);
      expect(imported.rooms.last.enabled, false);
      expect(imported.rooms.last.notifyLive, true);
      final text = imported.toJson();
      expect(utf8.encode(text).length, greaterThan(1024 * 1024));
      expect(LotteryConfigImport.fromJson(text).config.toMap(), imported.toMap());
      final fileText = await LotteryAssistantConfig.readUtf8(Stream.value(utf8.encode(text)));
      expect(LotteryConfigImport.fromJson(fileText).config.toMap(), imported.toMap());
      expect(LotteryAssistantConfig.fromSaved(imported.toMap()).toMap(), imported.toMap());
      expect(jsonEncode(document), before);
      for (final key in ['autoJoinAnchor', 'autoJoinRedPocket', 'autoFollow', 'authorized']) {
        expect(imported.toMap().containsKey(key), false);
      }
    }
  });

  test('script text and file imports share the UTF-8 boundary including a split BOM', () async {
    final document = script({'floating': {'padding': ''}});
    final baseline = jsonEncode(document);
    final count = (LotteryAssistantConfig.maxFileBytes - utf8.encode(baseline).length - 3) ~/ 3;
    document['config'] = {...document['config'] as Map, 'floating': {'padding': '中' * count}};
    final encoded = '\uFEFF${jsonEncode(document)}';
    final text = '$encoded${' ' * (LotteryAssistantConfig.maxFileBytes - utf8.encode(encoded).length)}';
    final bytes = utf8.encode(text);
    expect(bytes.length, LotteryAssistantConfig.maxFileBytes);
    expect(text.length, lessThan(LotteryAssistantConfig.maxTextLength));
    final expected = LotteryConfigImport.fromJson(text).config.toMap();
    final fileText = await LotteryAssistantConfig.readUtf8(Stream.fromIterable([
      bytes.sublist(0, 1), bytes.sublist(1, 2), bytes.sublist(2, 4),
      for (var i = 4; i < bytes.length; i += 65536)
        bytes.sublist(i, i + 65536 > bytes.length ? bytes.length : i + 65536),
    ]));
    expect(LotteryConfigImport.fromJson(fileText).config.toMap(), expected);
    expect(() => LotteryConfigImport.fromJson('$text '), throwsFormatException);
    await expectLater(LotteryAssistantConfig.readUtf8(Stream.value(utf8.encode('$text '))),
      throwsFormatException);
  });

  test('1001 rows and a late overlong title reject the entire script without mutation', () {
    final rows = List.generate(1000, (i) => <String, Object?>{'roomId': i + 1});
    final tooMany = script({'rooms': [...rows, {'roomId': 1001}]});
    final tooLong = script({'rooms': [...rows.take(999),
      {'roomId': 1000, 'name': '中' * (LotteryAssistantConfig.maxTitleLength + 1)}]});
    for (final document in [tooMany, tooLong]) {
      final before = jsonEncode(document);
      expect(() => parse(document), throwsFormatException);
      expect(jsonEncode(document), before);
    }
  });
  test('legacy red flags explain distinct meanings without changing imported configuration', () {
    final baseline = parse(script()).config.toMap();
    for (final key in ['tryUnknownRed', 'redEligibility']) {
      for (final value in [false, true]) {
        final preview = parse(script({key: value}));
        expect(preview.config.toMap(), baseline);
        expect(preview.config.safeOnly, true);
        final note = preview.notes.where((note) => note.startsWith('$key ')).single;
        expect(note, contains(key == 'tryUnknownRed' ? '兼容保留字段' : '行为未迁移'));
        expect(preview.notes.where((note) => note.startsWith('本次未迁移')).single, contains(key));
        expect(preview.config.toMap().containsKey(key), false);
        final other = key == 'tryUnknownRed' ? 'redEligibility' : 'tryUnknownRed';
        expect(preview.notes.any((note) => note.startsWith('$other ')), false);
      }
    }
    final combined = parse(script({'tryUnknownRed': true, 'redEligibility': false}));
    expect(combined.config.toMap(), baseline);
    expect(combined.notes.where((note) => note.startsWith('tryUnknownRed ')), hasLength(1));
    expect(combined.notes.where((note) => note.startsWith('redEligibility ')), hasLength(1));
    expect(parse(script()).notes.any((note) => note.startsWith('tryUnknownRed ') || note.startsWith('redEligibility ')), false);
  });
  test('legacy red flags still reject malformed values without modifying input', () {
    for (final key in ['tryUnknownRed', 'redEligibility']) {
      for (final bad in <Object?>[null, 0, 1, 'false', 'true', [], {}]) {
        final document = script({key: bad});
        final before = jsonEncode(document);
        expect(() => parse(document), throwsFormatException);
        expect(jsonEncode(document), before);
      }
    }
  });
  test('script identity filters migrate all boolean combinations without grants', () {
    for (var mask = 0; mask < 8; mask++) {
      final flags = <String, Object?>{
        'ignoreMedal': mask & 1 != 0, 'ignoreGuard': mask & 2 != 0, 'ignoreLevel': mask & 4 != 0,
      };
      final preview = parse(script({...flags, 'ignoreFollow': false,
        'autoJoinAnchor': true, 'autoJoinRedPocket': true, 'autoFollow': true,
        'redEligibility': true, 'tryUnknownRed': true}));
      expect([preview.config.ignoreMedal, preview.config.ignoreGuard, preview.config.ignoreLevel],
        [mask & 1 != 0, mask & 2 != 0, mask & 4 != 0]);
      expect(preview.config.ignoreFollow, false);
      expect(preview.config.safeOnly, true);
      expect(LotteryAssistantConfig.fromSaved(preview.config.toMap()).toMap(), preview.config.toMap());
      final ignored = preview.notes.where((note) => note.startsWith('本次未迁移')).single;
      for (final key in flags.keys) {
        expect(ignored, isNot(contains(key)));
      }
      for (final key in ['autoJoinAnchor', 'autoJoinRedPocket', 'autoFollow', 'redEligibility', 'tryUnknownRed']) {
        expect(ignored, contains(key));
        expect(preview.config.toMap().containsKey(key), false);
      }
      expect(preview.notes.join(), contains('不会授权身份资格或参与'));
    }
  });
  test('missing script identity filters default independently to true', () {
    final defaults = parse(script()).config;
    expect([defaults.ignoreMedal, defaults.ignoreGuard, defaults.ignoreLevel], [true, true, true]);
    for (final key in ['ignoreMedal', 'ignoreGuard', 'ignoreLevel']) {
      final config = parse(script({key: false})).config;
      expect(config.ignoreMedal, key != 'ignoreMedal');
      expect(config.ignoreGuard, key != 'ignoreGuard');
      expect(config.ignoreLevel, key != 'ignoreLevel');
    }
  });
  for (final key in ['ignoreMedal', 'ignoreGuard', 'ignoreLevel']) {
    test('script $key rejects explicit nonbooleans atomically', () {
      for (final bad in <Object?>[null, 0, 1, 'false', 'true', [], {}]) {
        final document = script({'ignoreMedal': false, 'ignoreGuard': false, 'ignoreLevel': false, key: bad});
        final before = jsonEncode(document);
        expect(() => parse(document), throwsFormatException);
        expect(jsonEncode(document), before);
      }
    });
  }
  test('native v5 import preserves false follow and v6 identity fields remain required', () {
    final v5 = parse(script({'ignoreFollow': false})).config.toMap()..['version'] = 5
      ..remove('ignoreMedal')..remove('ignoreGuard')..remove('ignoreLevel');
    final preview = parse(v5);
    expect(preview.notes, isEmpty);
    expect(preview.config.ignoreFollow, false);
    expect([preview.config.ignoreMedal, preview.config.ignoreGuard, preview.config.ignoreLevel], [true, true, true]);
    expect(() => parse({...v5}..remove('ignoreFollow')), throwsFormatException);
    for (final key in ['ignoreMedal', 'ignoreGuard', 'ignoreLevel']) {
      expect(() => parse({...v5, key: false}), throwsFormatException);
      expect(() => parse(preview.config.toMap()..remove(key)), throwsFormatException);
    }
  });
  test('script follow filtering migrates exact preference without importing execution grants', () {
    for (final ignore in [false, true]) {
      final preview = parse(script({'ignoreFollow': ignore, 'autoFollow': true,
        'autoJoinAnchor': true, 'autoJoinRedPocket': true}));
      expect(preview.config.ignoreFollow, ignore);
      expect(LotteryAssistantConfig.fromSaved(preview.config.toMap()).ignoreFollow, ignore);
      final ignored = preview.notes.where((note) => note.startsWith('本次未迁移')).single;
      expect(ignored, contains('autoFollow'));
      expect(ignored, isNot(contains('ignoreFollow')));
      expect(preview.config.toJson(), isNot(contains('autoFollow')));
      expect(preview.notes.join(), contains('不会授权关注或参与'));
    }
    expect(parse(script()).config.ignoreFollow, true);
  });
  test('script follow filtering rejects malformed values rather than defaulting open', () {
    for (final bad in <Object?>[null, 0, 1, 'false', 'true', [], {}]) {
      expect(() => parse(script({'ignoreFollow': bad})), throwsFormatException);
    }
  });
  test('script export maps supported settings and produces recoverable current backup only', () {
    final document = script({
      'pollInterval': 25, 'redPollSeconds': 45, 'readRequestGapMs': 200,
      'idleRoomEnabled': false, 'idleRoomMinutes': 120,
      'idlePollSeconds': 90, 'dormantPollSeconds': 180, 'ignoreDormantRoom': false,
      'notifyJoined': false, 'notifyAward': false, 'notifyFailed': false,
      'notifyFoundRed': false, 'notifyFoundAnchor': true, 'notifyLive': false,
      'autoJoinAnchor': true, 'autoJoinRedPocket': true, 'autoFollow': true,
      'autoUnfollowAfterLottery': true, 'giftBatteryLimit': 10,
      'notifyBrowser': true, 'redEligibility': false,
    });
    final before = jsonEncode(document);
    final preview = parse(document);
    final config = preview.config;
    expect(jsonEncode(document), before);
    expect(config.rooms.map((room) => room.id), ['12', '56']);
    expect(config.rooms.first.title, '直播间 🐈');
    expect(config.rooms.map((room) => room.enabled), [false, true]);
    expect(config.rooms.map((room) => room.notifyLive), [true, false]);
    expect(config.discovery.toMap(), {
      'summarySeconds': 25, 'redSeconds': 45, 'readGapMs': 200,
      'idleAfterSeconds': 120, 'idleSeconds': 90, 'offlineSeconds': 180,
      'reduceIdle': false, 'reduceOffline': false,
    });
    expect(config.reminders.toMap(), {'joined': false, 'won': false, 'failed': false,
      'foundRed': false, 'foundAnchor': true, 'live': false});
    expect(config.safeOnly, isTrue);
    final restored = LotteryAssistantConfig.fromJson(config.toJson());
    expect(restored.toMap(), config.toMap());
    expect(config.toJson(), isNot(contains('autoFollow')));
    expect(config.toJson(), isNot(contains('giftBatteryLimit')));
    expect(config.toJson(), isNot(contains('notifyBrowser')));
    expect(preview.notes.join(), contains('autoFollow'));
    expect(preview.notes.join(), contains('giftBatteryLimit'));
  });

  test('script timing uses stored minutes with visible conversion but never imports grants', () {
    final preview = parse(script({'randomJoinMinutes': 1.5, 'urgentJoinSeconds': 45,
      'autoJoinAnchor': true, 'autoJoinRedPocket': true}));
    expect(preview.config.participation.toMap(), {'randomSeconds': 90, 'urgentSeconds': 45});
    expect(preview.notes.join(), contains('分钟乘 60'));
    final encoded = preview.config.toJson();
    expect(encoded, isNot(contains('autoJoinAnchor')));
    expect(encoded, isNot(contains('authorized')));
    expect(parse(script()).config.participation.toMap(), {'randomSeconds': 60, 'urgentSeconds': 30});
    expect(parse(script({'randomJoinMinutes': 0, 'urgentJoinSeconds': 5})).config.participation.randomSeconds, 0);
  });
  test('script timing clamps fractional and extreme finite values with preview notes', () {
    for (final value in [-10, 100, 1e300]) {
      final preview = parse(script({'randomJoinMinutes': value, 'urgentJoinSeconds': value}));
      expect(preview.config.participation.randomSeconds, value < 0 ? 0 : 3600);
      expect(preview.config.participation.urgentSeconds, value < 0 ? 5 : (value > 120 ? 120 : 100));
      expect(preview.notes.join(), contains('已调整'));
    }
    final fractional = parse(script({'randomJoinMinutes': 0.001, 'urgentJoinSeconds': 5.1}));
    expect(fractional.config.participation.toMap(), {'randomSeconds': 1, 'urgentSeconds': 6});
    for (final value in <Object?>[null, '1', true, [], {}]) {
      expect(() => parse(script({'randomJoinMinutes': value})), throwsFormatException);
    }
  });
  test('legacy minute heuristic uses original fields before defaults', () {
    expect(parse(script({'idleRoomMinutes': 2})).config.discovery.idleAfterSeconds, 120);
    expect(parse(script({'idleRoomMinutes': 2, 'dormantPollSeconds': 240}))
        .config.discovery.idleAfterSeconds, 60);
    expect(parse(script()).config.discovery.idleAfterSeconds, 600);
    expect(parse(script({'idleRoomMinutes': 2})).notes.join(), contains('分钟转为秒'));
  });

  test('numeric conversion bounds and rounds up with visible notes', () {
    final preview = parse(script({'pollInterval': 5.2, 'redPollSeconds': 1000,
      'readRequestGapMs': -1, 'idleRoomMinutes': 1e300, 'idlePollSeconds': 29,
      'dormantPollSeconds': 999}));
    expect(preview.config.discovery.toMap(), {
      'summarySeconds': 6, 'redSeconds': 240, 'readGapMs': 0,
      'idleAfterSeconds': 600, 'idleSeconds': 30, 'offlineSeconds': 600,
      'reduceIdle': true, 'reduceOffline': true,
    });
    expect(preview.notes.where((note) => note.contains('已调整')).length, 6);
  });

  test('missing legacy reminder preferences use original defaults and only-fail compatibility', () {
    final defaults = parse(script()).config.reminders;
    expect(defaults.joined, isTrue);
    expect(defaults.won, isTrue);
    expect(defaults.foundAnchor, isFalse);
    final onlyFail = parse(script({'notifyOnlyFail': true})).config.reminders;
    expect(onlyFail.joined, isFalse);
    expect(onlyFail.won, isFalse);
    expect(onlyFail.failed, isTrue);
    expect(parse(script({'notifyOnlyFail': true, 'notifyJoined': true}))
        .config.reminders.joined, isTrue);
  });

  test('native v1 v2 v3 use original strict parser without migration notes', () {
    final current = parse(script()).config.toMap();
    for (final version in [1, 2, 3, 4]) {
      final document = jsonDecode(jsonEncode(current)) as Map<String, dynamic>;
      document['version'] = version;
      document.remove('ignoreFollow');
      document.remove('ignoreMedal');
      document.remove('ignoreGuard');
      document.remove('ignoreLevel');
      if (version < 4) document.remove('participation');
      if (version < 3) {
        document.remove('reminders');
        for (final room in document['rooms'] as List) {
          (room as Map).remove('notifyLive');
        }
      }
      if (version == 1) document.remove('discovery');
      final preview = parse(document);
      expect(preview.notes, isEmpty);
      expect(preview.config.rooms.length, 2);
    }
    expect(() => parse({...current, 'autoJoinAnchor': true}), throwsFormatException);
  });

  test('unknown versions, envelopes, sensitive fields and invalid ignored fields reject whole import', () {
    for (final document in <Map<String, Object?>>[
      {...script(), 'version': 2}, {...script(), 'version': 1.0},
      {...script(), 'schema': 'unknown'}, {...script(), 'token': 'secret'},
      {...script(), 'config': []}, script({'cookie': 'secret'}),
      script({'autoFollow': 'true'}), script({'pollInterval': '10'}),
      script({'notifyLive': null}), script({'floating': []}),
      script({'sectionOrder': [1]}), script({'coordinationMode': 'unknown'}),
    ]) {
      expect(() => parse(document), throwsFormatException);
    }
    expect(() => LotteryConfigImport.fromJson('{'), throwsFormatException);
    expect(() => LotteryConfigImport.fromJson(' ' * (LotteryAssistantConfig.maxTextLength + 1)),
        throwsFormatException);
  });

  test('room identities, duplicates, invalid tail and source limits reject atomically', () {
    for (final id in <Object?>[null, 0, -1, 1.5, '12', 9007199254740992]) {
      expect(() => parse(script({'rooms': [{'roomId': id}]})), throwsFormatException);
    }
    for (final tail in <Object?>[
      null, {'roomId': 12}, {'roomId': 22, 'enabled': 'yes'},
      {'roomId': 22, 'notifyLive': 1}, {'roomId': 22, 'cookie': 'secret'},
      {'roomId': 22, 'name': 'x' * 501},
    ]) {
      expect(() => parse(script({'rooms': [{'roomId': 12}, tail]})), throwsFormatException);
    }
    expect(() => parse(script({'rooms': List.generate(LotteryAssistantConfig.maxRooms + 1, (i) => {'roomId': i + 1})})),
        throwsFormatException);
    expect(parse(script({'rooms': []})).config.rooms, isEmpty);
    expect(parse(script({'rooms': [{'roomId': 9007199254740991}]})).config.rooms.single.id,
        '9007199254740991');
  });

  test('conversion is preview only and persistence failure retains old snapshot', () async {
    final old = parse(script({'rooms': [{'roomId': 99}]})).config;
    var applied = old;
    var fail = true;
    var writes = 0;
    final persistence = LotteryConfigPersistence(write: (_) async {
      writes++;
      if (fail) throw StateError('disk full');
    });
    final preview = parse(script({'logLimit': 20, 'smartLogRetention': false}));
    expect(writes, 0);
    await expectLater(persistence.save(preview.config, afterWrite: () => applied = preview.config),
        throwsStateError);
    expect(applied, same(old));
    fail = false;
    await persistence.save(preview.config, afterWrite: () => applied = preview.config);
    expect(applied.rooms.first.id, '12');
    expect(applied.logLimit, 20);
    expect(applied.smartLogRetention, false);
    expect(writes, 2);
  });
}
