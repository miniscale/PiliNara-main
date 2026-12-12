import 'dart:async';

import 'package:PiliPlus/models_new/live/lottery_log_book.dart';
import 'package:PiliPlus/models_new/live/lottery_owner.dart';
import 'package:flutter_test/flutter_test.dart';

class _BrokenVersion {
  @override
  bool operator ==(Object other) => throw StateError('cookie=private-restore');
  @override
  int get hashCode => 0;
}

void main() {
  test('imported retention is atomic on failure and later snapshots keep old policy', () async {
    var fail = true;
    Map<String, Object>? saved;
    final store = LotteryLogBook(saved: List.generate(30, (i) => 'old $i'), write: (value) async {
      if (fail) throw StateError('disk full');
      saved = value;
    });
    await expectLater(store.setRetention(capacity: 20, smartRetention: true), throwsStateError);
    expect(store.capacity, 300);
    expect(store.smartRetention, isFalse);
    expect(store.entries.length, 30);
    fail = false;
    await store.append(const LotteryLogEntry('after failure'));
    expect(saved!['capacity'], 300);
    expect(saved!['smartRetention'], false);
    await store.setRetention(capacity: 20, smartRetention: true);
    expect(store.capacity, 20);
    expect(store.smartRetention, isTrue);
    expect(store.entries.length, 20);
    final restored = LotteryLogBook(saved: saved, write: (_) async {});
    expect(restored.capacity, 20);
    expect(restored.smartRetention, isTrue);
  });

  test('partial imported fields resolve after earlier edits and before queued logs', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    final snapshots = <Map<String, Object>>[];
    final store = LotteryLogBook(write: (value) async {
      snapshots.add(value);
      if (snapshots.length == 1) { started.complete(); await release.future; }
    });
    final resize = store.setCapacity(21);
    await started.future;
    final imported = store.setRetention(smartRetention: false);
    final append = store.append(const LotteryLogEntry('queued'));
    release.complete();
    await Future.wait([resize, imported, append]);
    expect(store.capacity, 21);
    expect(store.smartRetention, isFalse);
    expect(snapshots.skip(1).every((value) => value['capacity'] == 21 && value['smartRetention'] == false), isTrue);
    await store.setRetention(capacity: 20);
    expect(store.smartRetention, isFalse);
    expect(store.capacity, 20);
  });

  test('unspecified import is inert but explicit policy cannot bypass read protection', () async {
    var writes = 0;
    final store = LotteryLogBook(read: () => throw StateError('private'), write: (_) async { writes++; });
    await store.setRetention();
    await expectLater(store.setRetention(capacity: 300, smartRetention: true), throwsStateError);
    await expectLater(store.setRetention(capacity: 20, smartRetention: false), throwsStateError);
    expect(writes, 0);
    expect(store.capacity, 300);
    expect(store.smartRetention, isTrue);
    expect(() => store.setRetention(capacity: 19), throwsFormatException);
  });

  test('owner retains import across config wait and log policy write until reload', () async {
    final coordinator = LotteryPageCoordinator();
    final owner = coordinator.acquire()!;
    final configRelease = Completer<void>();
    final logStarted = Completer<void>();
    final logRelease = Completer<void>();
    Object? saved;
    final store = LotteryLogBook(write: (value) async {
      logStarted.complete();
      await logRelease.future;
      saved = value;
    });
    final imported = owner.run(() async {
      await configRelease.future;
      await store.setRetention(capacity: 20, smartRetention: false);
    });
    owner.release();
    expect(coordinator.acquire(), isNull);
    configRelease.complete();
    await logStarted.future;
    expect(coordinator.acquire(), isNull);
    logRelease.complete();
    await imported;
    final successor = coordinator.acquire()!;
    final restored = LotteryLogBook(saved: saved, write: (_) async {});
    expect(restored.capacity, 20);
    expect(restored.smartRetention, isFalse);
    successor.release();
  });

  test('read failures are sanitized and every later write is blocked', () async {
    var reads = 0;
    var writes = 0;
    final book = LotteryLogBook(saved: ['must not fall back'], read: () {
      reads++;
      throw StateError('cookie=private-read');
    }, write: (_) async { writes++; });
    expect(reads, 1);
    expect(book.entries, isEmpty);
    expect(book.storageError, isNotNull);
    expect(book.storageError, isNot(contains('private')));
    await expectLater(book.append(const LotteryLogEntry('memory only')),
      throwsA(isA<StateError>().having((error) => error.message, 'safe message', book.storageError)));
    await expectLater(book.clear(), throwsStateError);
    await expectLater(book.setCapacity(20), throwsStateError);
    await expectLater(book.setSmartRetention(false), throwsStateError);
    expect(book.entries.single.text, 'memory only');
    expect(book.capacity, LotteryLogBook.defaultCapacity);
    expect(book.smartRetention, isTrue);
    expect(writes, 0);
  });

  test('damaged containers metadata and entries remain write protected', () async {
    final good = const LotteryLogEntry('recoverable').toMap();
    for (final saved in <Object>[
      'cookie=private-container', 3, {},
      {'version': _BrokenVersion(), 'capacity': 20, 'entries': [good]},
      {'version': 3, 'capacity': 20, 'entries': [good]},
      {'version': 1, 'capacity': 19, 'entries': [good]},
      {'version': 2, 'capacity': 20, 'smartRetention': 'private', 'entries': [good]},
      {'version': 1, 'capacity': 20},
      {'version': 1, 'capacity': 20, 'entries': 'private'},
      {'version': 1, 'capacity': 20, 'entries': [good], 'unknown': true},
      [good, null],
      {'version': 2, 'capacity': 20, 'smartRetention': false,
        'entries': [good, {...good, 'repeats': null}]},
      {'version': 1, 'capacity': 20, 'entries': [good, {...good, 'level': 'unknown'}]},
    ]) {
      var writes = 0;
      final book = LotteryLogBook(read: () => saved, write: (_) async { writes++; });
      final capacity = book.capacity;
      final policy = book.smartRetention;
      final before = book.entries.map((entry) => entry.text).toList();
      expect(book.storageError, isNotNull);
      expect(book.storageError, isNot(contains('private')));
      await expectLater(book.clear(), throwsStateError);
      expect(book.entries.map((entry) => entry.text), before);
      await expectLater(book.setCapacity(capacity == 20 ? 21 : 20), throwsStateError);
      await expectLater(book.setSmartRetention(!policy), throwsStateError);
      await expectLater(book.append(const LotteryLogEntry('memory only')), throwsStateError);
      expect(book.entries.first.text, 'memory only');
      expect(book.capacity, capacity);
      expect(book.smartRetention, policy);
      expect(writes, 0);
    }
  });

  test('null read and valid List v1 v2 snapshots remain writable', () async {
    for (final saved in <Object?>[null, ['legacy'],
      {'version': 1, 'capacity': 20, 'entries': ['legacy']},
      {'version': 2, 'capacity': 20, 'smartRetention': false, 'entries': ['legacy']},
    ]) {
      var writes = 0;
      final book = LotteryLogBook(saved: 'ignored corrupt fallback', read: () => saved,
        write: (_) async { writes++; });
      expect(book.storageError, isNull);
      expect(book.smartRetention, saved == null);
      expect(book.entries.map((entry) => entry.text), saved == null ? [] : ['legacy']);
      await book.append(const LotteryLogEntry('new'));
      await book.setSmartRetention(true);
      await book.setCapacity(21);
      await book.clear();
      expect(writes, 4);
    }
  });

  test('smart retention protects newest important events without reordering retained logs', () async {
    final store = LotteryLogBook(write: (_) async {});
    await store.setCapacity(20);
    await store.append(const LotteryLogEntry('won', level: LotteryLogLevel.won));
    for (var i = 0; i < 30; i++) {
      await store.append(LotteryLogEntry('normal $i'));
    }
    expect(store.entries.length, 20);
    expect(store.entries.first.text, 'normal 29');
    expect(store.entries.last.text, 'won');
    expect(store.entries[18].text, 'normal 11');
    await store.setSmartRetention(false);
    await store.append(const LotteryLogEntry('newest'));
    expect(store.entries.last.text, 'normal 11');
    expect(store.entries.any((entry) => entry.text == 'won'), isFalse);
  });

  test('priority still obeys count and text budgets when all logs are important', () async {
    final store = LotteryLogBook(write: (_) async {});
    await store.setCapacity(20);
    for (var i = 0; i < 25; i++) {
      await store.append(LotteryLogEntry('error $i', level: LotteryLogLevel.error));
    }
    expect(store.entries.length, 20);
    expect(store.entries.last.text, 'error 5');
    final huge = 'x' * (LotteryLogBook.textBudget - 2);
    await store.append(LotteryLogEntry(huge, level: LotteryLogLevel.won));
    await store.append(const LotteryLogEntry('ordinary'));
    expect(store.entries.single.text, huge);
    await store.clear();
    expect(store.entries, isEmpty);
    expect(store.smartRetention, isTrue);
  });

  test('v2 policy persists, legacy storage keeps chronological policy and invalid metadata fails closed', () async {
    Map<String, Object>? snapshot;
    final store = LotteryLogBook(write: (value) async { snapshot = value; });
    expect(store.smartRetention, isTrue);
    await store.setSmartRetention(false);
    expect(snapshot!['version'], 2);
    expect(LotteryLogBook(saved: snapshot, write: (_) async {}).smartRetention, isFalse);
    await store.setSmartRetention(true);
    expect(LotteryLogBook(saved: snapshot, write: (_) async {}).smartRetention, isTrue);
    expect(LotteryLogBook(saved: ['old'], write: (_) async {}).smartRetention, isFalse);
    expect(LotteryLogBook(saved: {'version': 1, 'capacity': 20, 'entries': ['old']},
        write: (_) async {}).smartRetention, isFalse);
    expect(LotteryLogBook(saved: {'version': 2, 'capacity': 20,
      'smartRetention': 'yes', 'entries': ['old']}, write: (_) async {}).entries, isEmpty);
  });

  test('failed policy save preserves old setting and queued events use the preserved policy', () async {
    var fail = true;
    Map<String, Object>? snapshot;
    final store = LotteryLogBook(write: (value) async {
      if (fail) throw StateError('disk full');
      snapshot = value;
    });
    await expectLater(store.setSmartRetention(false), throwsStateError);
    expect(store.smartRetention, isTrue);
    fail = false;
    await store.append(const LotteryLogEntry('after failure'));
    expect(snapshot!['smartRetention'], isTrue);
    await Future.wait([store.setSmartRetention(false), store.append(const LotteryLogEntry('queued'))]);
    expect(snapshot!['smartRetention'], isFalse);
    expect(store.entries.first.text, 'queued');
  });

  test('legacy text survives intact without inventing severity', () {
    final store = LotteryLogBook(saved: ['2026-12-11  错误也可能是旧说明\n完整正文', null, 3, 'older'],
        write: (_) async {});
    expect(store.capacity, 300);
    expect(store.entries.length, 2);
    expect(store.entries.first.category, LotteryLogCategory.legacy);
    expect(store.entries.first.level, LotteryLogLevel.info);
    expect(store.exportText(), '2026-12-11  错误也可能是旧说明\n完整正文\nolder');
  });

  test('structured storage roundtrips metadata, capacity and text', () async {
    Map<String, Object>? saved;
    final store = LotteryLogBook(write: (value) async { saved = value; });
    await store.setCapacity(2000);
    await store.append(const LotteryLogEntry('房间 10 实际所得待确认',
        level: LotteryLogLevel.won, category: LotteryLogCategory.result));
    final restored = LotteryLogBook(saved: saved, write: (_) async {});
    expect(restored.capacity, 2000);
    expect(restored.entries.single.level, LotteryLogLevel.won);
    expect(restored.entries.single.category, LotteryLogCategory.result);
    expect(restored.exportText(), '[won][result] 房间 10 实际所得待确认');
    expect(() => restored.entries.clear(), throwsUnsupportedError);
    expect(() => (saved!['entries'] as List).single['text'] = 'independent', returnsNormally);
    expect(store.entries.single.text, '房间 10 实际所得待确认');
  });

  test('restore displays valid rows but protects corrupt snapshots and unknown enums', () {
    final good = const LotteryLogEntry('valid').toMap();
    final store = LotteryLogBook(saved: {'version': 1, 'capacity': 20, 'entries': [
      null, 3, {'text': 'missing'}, {'text': 'unknown', 'level': 'future', 'category': 'room'}, good,
    ]}, write: (_) async {});
    expect(store.entries.map((e) => e.text), ['valid']);
    expect(store.storageError, isNotNull);
    for (final saved in [null, {}, {'version': 2, 'capacity': 20, 'entries': [good]},
      {'version': 1, 'capacity': 19, 'entries': [good]}]) {
      final invalid = LotteryLogBook(saved: saved, write: (_) async {});
      expect(invalid.entries, isEmpty);
      expect(invalid.capacity, 300);
      expect(invalid.storageError, saved == null ? isNull : isNotNull);
    }
  });

  test('capacity validates exact integer range and form input', () {
    expect(LotteryLogBook.parseCapacity(' 20 '), 20);
    expect(LotteryLogBook.parseCapacity('2000'), 2000);
    for (final input in ['', '19', '2001', '20.0', '-20', '2e2', '20x']) {
      expect(() => LotteryLogBook.parseCapacity(input), throwsFormatException);
    }
    for (final value in [null, 20.0, '20', true, 19, 2001]) {
      expect(LotteryLogBook.validCapacity(value), false);
    }
  });

  test('search covers all retained rows and combines case-insensitive filters', () async {
    final store = LotteryLogBook(write: (_) async {});
    await store.append(const LotteryLogEntry('Room10 Old TARGET',
        level: LotteryLogLevel.warning, category: LotteryLogCategory.discovery));
    for (var i = 0; i < 60; i++) {
      await store.append(LotteryLogEntry('new $i', category: LotteryLogCategory.room));
    }
    expect(store.filter(query: ' target ', level: LotteryLogLevel.warning,
        category: LotteryLogCategory.discovery).single.text, 'Room10 Old TARGET');
    expect(store.filter(query: 'target', level: LotteryLogLevel.won), isEmpty);
    expect(store.filter(category: LotteryLogCategory.room).length, 60);
    expect(store.entries.length, 61);
    expect(store.exportText().split('\n').length, 61);
    expect(store.exportText(), contains('Old TARGET'));
  });

  test('retention evicts oldest whole entries and respects total text budget', () async {
    final store = LotteryLogBook(saved: List.generate(30, (i) => 'row $i'), write: (_) async {});
    await store.setCapacity(20);
    expect(store.entries.last.text, 'row 19');
    await store.append(const LotteryLogEntry('new'));
    expect(store.entries.last.text, 'row 18');
    final huge = 'x' * (LotteryLogBook.textBudget - 1);
    await store.append(LotteryLogEntry(huge));
    expect(store.entries.single.text, huge);
    await store.append(const LotteryLogEntry('small'));
    expect(store.entries.single.text, 'small');
    await expectLater(store.append(LotteryLogEntry('x' * (LotteryLogBook.textBudget + 1))), throwsFormatException);
    expect(store.entries.single.text, 'small');
  });

  test('capacity save serializes later events and queued snapshots cannot revive old capacity', () async {
    final start = Completer<void>();
    final release = Completer<void>();
    final snapshots = <Map<String, Object>>[];
    final store = LotteryLogBook(saved: List.generate(30, (i) => 'old $i'), write: (snapshot) async {
      snapshots.add(snapshot);
      if (snapshots.length == 1) { start.complete(); await release.future; }
    });
    final resizing = store.setCapacity(20);
    await start.future;
    final event = store.append(const LotteryLogEntry('during save'));
    expect(store.capacity, 300);
    expect(store.entries.length, 30);
    release.complete();
    await Future.wait([resizing, event]);
    expect(store.capacity, 20);
    expect(store.entries.length, 20);
    expect(store.entries.first.text, 'during save');
    expect(store.entries.last.text, 'old 18');
    expect(snapshots.map((e) => e['capacity']), [20, 20]);
    final reloaded = LotteryLogBook(saved: snapshots.last, write: (_) async {});
    expect(reloaded.capacity, 20);
    expect(reloaded.entries.first.text, 'during save');
  });

  test('failed capacity save preserves full history and subsequent event uses old capacity', () async {
    var calls = 0;
    Map<String, Object>? snapshot;
    final store = LotteryLogBook(saved: List.generate(30, (i) => 'old $i'), write: (value) async {
      if (++calls == 1) throw StateError('disk full');
      snapshot = value;
    });
    final failing = expectLater(store.setCapacity(20), throwsStateError);
    final event = store.append(const LotteryLogEntry('after failed save'));
    await Future.wait([failing, event]);
    expect(store.capacity, 300);
    expect(store.entries.length, 31);
    expect(snapshot!['capacity'], 300);
    await store.setCapacity(20);
    expect(store.entries.length, 20);
  });

  test('failed event save remains in memory and is included in next successful snapshot', () async {
    var fail = true;
    Map<String, Object>? snapshot;
    final store = LotteryLogBook(write: (value) {
      if (fail) throw StateError('synchronous disk failure');
      snapshot = value;
      return Future.value();
    });
    await expectLater(store.append(const LotteryLogEntry('not yet stored')), throwsStateError);
    expect(store.entries.single.text, 'not yet stored');
    fail = false;
    await store.append(const LotteryLogEntry('retry snapshot'));
    expect(LotteryLogBook(saved: snapshot, write: (_) async {}).entries.map((e) => e.text),
        ['retry snapshot', 'not yet stored']);
  });

  test('clear is atomic on failure and later events are not accidentally cleared', () async {
    var fail = true;
    final store = LotteryLogBook(saved: ['old'], write: (_) async {
      if (fail) throw StateError('failed clear');
    });
    await expectLater(store.clear(), throwsStateError);
    expect(store.entries.single.text, 'old');
    fail = false;
    final clearing = store.clear();
    final next = store.append(const LotteryLogEntry('after clear'));
    await Future.wait([clearing, next]);
    expect(store.entries.single.text, 'after clear');
  });

  test('accepted log writes drain before successor page reads upgraded storage', () async {
    final coordinator = LotteryPageCoordinator();
    final owner = coordinator.acquire()!;
    final started = Completer<void>();
    final release = Completer<void>();
    Object? saved = ['legacy'];
    var calls = 0;
    final store = LotteryLogBook(saved: saved, write: (value) async {
      if (++calls == 1) { started.complete(); await release.future; }
      saved = value;
    });
    final resize = owner.run(() => store.setCapacity(20));
    final log = owner.run(() => store.append(const LotteryLogEntry('accepted')));
    await started.future;
    owner.release();
    expect(coordinator.acquire(), isNull);
    release.complete();
    await Future.wait([resize, log]);
    final successor = coordinator.acquire()!;
    final restored = LotteryLogBook(saved: saved, write: (_) async {});
    expect(restored.capacity, 20);
    expect(restored.entries.map((e) => e.text), ['accepted', 'legacy']);
    successor.release();
  });
}
