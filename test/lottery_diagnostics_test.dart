import 'dart:async';

import 'package:PiliPlus/models_new/live/lottery_diagnostics.dart';
import 'package:PiliPlus/models_new/live/lottery_log_book.dart';
import 'package:flutter_test/flutter_test.dart';

class _UnreadableSettingsMap implements Map<String, bool> {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('cookie=private-restore');
}

void main() {
  LotteryDiagnostics tracer([Object? saved]) => LotteryDiagnostics(saved: saved, write: (_) async {});
  const enabled = LotteryDiagnosticSettings(enabled: true);

  test('read errors and damaged settings stay disabled and reject every save', () async {
    final readers = <Object? Function()>[
      () => throw StateError('cookie=private-read'),
      () => _UnreadableSettingsMap(),
      () => 'cookie=private-settings',
      () => [],
      () => {},
      () => {...enabled.toMap(), 'start': 'private'},
      () => {...enabled.toMap(), 'unknown': true},
    ];
    for (final read in readers) {
      var writes = 0;
      final trace = LotteryDiagnostics(saved: enabled.toMap(), read: read,
        write: (_) async { writes++; });
      expect(trace.settings.toMap(), const LotteryDiagnosticSettings().toMap());
      expect(trace.storageError, isNotNull);
      expect(trace.storageError, isNot(contains('private')));
      for (final candidate in [enabled, const LotteryDiagnosticSettings(), enabled]) {
        await expectLater(trace.save(candidate),
          throwsA(isA<StateError>().having((error) => error.message, 'safe message', trace.storageError)));
      }
      final messages = <String>[];
      expect(await trace.run(LotteryRequestKind.result, 'Read', () async => 42,
        allowed: () => true, emit: (text, _) => messages.add(text)), 42);
      expect(messages, isEmpty);
      expect(trace.settings.toMap(), const LotteryDiagnosticSettings().toMap());
      expect(writes, 0);
    }
  });

  test('null and valid reads override saved fallback and remain writable', () async {
    for (final saved in <Object?>[null, enabled.toMap()]) {
      var reads = 0;
      var writes = 0;
      final trace = LotteryDiagnostics(saved: 'ignored corrupt fallback', read: () {
        reads++;
        return saved;
      }, write: (_) async { writes++; });
      expect(reads, 1);
      expect(trace.storageError, isNull);
      expect(trace.settings.enabled, saved != null);
      await trace.save(enabled);
      expect(trace.settings.enabled, isTrue);
      await trace.save(const LotteryDiagnosticSettings());
      expect(trace.settings.enabled, isFalse);
      expect(writes, 2);
    }
  });

  test('operation context is isolated and attaches only to important events', () async {
    final first = LotteryRequestContext();
    final second = LotteryRequestContext();
    final trace = tracer(enabled.toMap());
    await Future.wait([
      trace.run(LotteryRequestKind.result, 'Read', () async => {'cookie': 'secret'},
        allowed: () => true, emit: (text, _) => first.add(text), accountId: 1),
      trace.run(LotteryRequestKind.result, 'Other', () async => 1,
        allowed: () => true, emit: (text, _) => second.add(text), accountId: 2),
    ]);
    expect(first.attach('ordinary', important: false), 'ordinary');
    final event = first.attach('won', important: true);
    expect(event, contains('账号 1'));
    for (final excluded in ['账号 2', 'Other', 'cookie', 'secret']) {
      expect(event, isNot(contains(excluded)));
    }
    expect(second.attach('failed', important: true), isNot(contains('账号 1')));
    expect(LotteryRequestContext().attach('business', important: true), 'business');
  });

  test('cancelled disabled and superseded requests do not enter operation context', () async {
    for (final mode in ['disabled', 'cancelled', 'settings']) {
      final trace = tracer(mode == 'disabled' ? null : enabled.toMap());
      final context = LotteryRequestContext();
      final pending = Completer<int>();
      var allowed = true;
      final work = trace.run(LotteryRequestKind.result, 'Read', () => pending.future,
        allowed: () => allowed, emit: (text, _) => context.add(text));
      if (mode == 'cancelled') allowed = false;
      if (mode == 'settings') await trace.save(const LotteryDiagnosticSettings());
      pending.complete(1);
      await work;
      expect(context.attach('business', important: true), 'business');
    }
  });

  test('already captured context is invalidated before attachment on cancellation or setting change', () async {
    final trace = tracer(enabled.toMap());
    var allowed = true;
    final cancelled = trace.context(allowed: () => allowed)..add('captured');
    expect(cancelled.attach('event', important: true), contains('captured'));
    allowed = false;
    expect(cancelled.attach('event', important: true), 'event');
    final stale = trace.context(allowed: () => true)..add('old generation');
    await trace.save(const LotteryDiagnosticSettings());
    await trace.save(enabled);
    expect(stale.attach('event', important: true), 'event');
    final throwing = trace.context(allowed: () => throw StateError('guard'))..add('secret');
    expect(throwing.attach('event', important: true), 'event');
  });

  test('operation context enforces count and character bounds with visible omission', () {
    final count = LotteryRequestContext();
    for (var i = 0; i < 1000; i++) { count.add('request $i'); }
    final text = count.attach('business', important: true);
    expect(text, contains('request 15'));
    expect(text, isNot(contains('request 16')));
    expect(text, contains('部分未保留'));
    final size = LotteryRequestContext()..add('x' * LotteryRequestContext.maxCharacters)..add('overflow');
    final bounded = size.attach('business', important: true);
    expect(bounded, isNot(contains('overflow')));
    expect(bounded, contains('部分未保留'));
    expect(bounded.length, lessThan(LotteryRequestContext.maxCharacters + 100));
  });

  test('important context survives eviction search export recovery and failed persistence together', () async {
    var fail = false;
    Map<String, Object>? saved;
    final book = LotteryLogBook(write: (snapshot) async {
      if (fail) throw StateError('disk full');
      saved = snapshot;
    });
    await book.setCapacity(20);
    final context = LotteryRequestContext()..add('result/Read · 账号 1 · 活动 99');
    final event = LotteryLogEntry(context.attach('confirmed win', important: true),
      level: LotteryLogLevel.won, category: LotteryLogCategory.result);
    fail = true;
    await expectLater(book.append(event), throwsStateError);
    expect(book.entries.single.text, event.text);
    fail = false;
    for (var i = 0; i < 30; i++) { await book.append(LotteryLogEntry('ordinary $i')); }
    expect(book.entries.length, 20);
    expect(book.entries.last.text, event.text);
    final restored = LotteryLogBook(saved: saved, write: (_) async {});
    expect(restored.filter(query: '活动 99').single.text, event.text);
    expect(restored.exportText(), contains(event.text));
    await restored.setSmartRetention(false);
    await restored.append(const LotteryLogEntry('new'));
    expect(restored.filter(query: '活动 99'), isEmpty);
  });

  test('preferences roundtrip strictly and corrupt recovery keeps diagnostics disabled', () {
    expect(tracer().settings.enabled, isFalse);
    expect(LotteryDiagnosticSettings.fromMap(enabled.toMap()).toMap(), enabled.toMap());
    for (final invalid in <Object?>[null, [], {}, {...enabled.toMap(), 'cookie': true},
      {...enabled.toMap(), 'start': 'yes'}]) {
      expect(() => LotteryDiagnosticSettings.fromMap(invalid), throwsFormatException);
      expect(tracer(invalid).settings.enabled, isFalse);
      expect(tracer(invalid).storageError, invalid == null ? isNull : isNotNull);
    }
    expect(() => enabled.withField('unknown', true), throwsFormatException);
  });

  test('disabled and per-category gates never change or duplicate requests', () async {
    final trace = tracer();
    final emitted = <String>[];
    var requests = 0;
    Future<int> request() async => ++requests;
    for (final kind in LotteryRequestKind.values) {
      expect(await trace.run(kind, 'Read', request, allowed: () => true,
          emit: (text, _) => emitted.add(text)), requests);
    }
    expect(requests, 3);
    expect(emitted, isEmpty);
    await trace.save(enabled.withField('discovery', false));
    await trace.run(LotteryRequestKind.discovery, 'Read', request,
      allowed: () => true, emit: (text, _) => emitted.add(text));
    expect(requests, 4);
    expect(emitted, isEmpty);
    await trace.run(LotteryRequestKind.result, 'Read', request,
      allowed: () => true, emit: (text, _) => emitted.add(text));
    expect(requests, 5);
    expect(emitted.single, contains('result/Read'));
  });

  test('grouped diagnostic includes only operation identity and shape never payload', () async {
    final trace = tracer(enabled.toMap());
    final messages = <String>[];
    final keys = <String?>[];
    final secret = {'cookie': 'secret-token', 'csrf': 'private', 'w_rid': 'signature',
      'data': {'password': 'not for logging'}};
    final result = await trace.run(LotteryRequestKind.participation, 'Join', () async => secret,
      allowed: () => true, emit: (text, key) { messages.add(text); keys.add(key); },
      accountId: 1, roomId: 2, lotteryId: 3, page: 4);
    expect(result, same(secret));
    expect(messages.single, contains('账号 1 · 房间 2 · 活动 3 · 页 4'));
    expect(messages.single, contains('开始 → 完成'));
    expect(messages.single, contains('响应对象（4 项）'));
    for (final value in ['secret-token', 'private', 'signature', 'password', 'cookie', 'csrf', 'w_rid']) {
      expect('${messages.single}${keys.single}', isNot(contains(value)));
    }
  });

  test('diagnostic sink clock and allowed callback failures cannot replace outcomes', () async {
    final trace = tracer(enabled.toMap());
    final failure = StateError('cookie=secret-error');
    final cases = <({bool Function() allowed, DateTime Function()? clock,
      void Function(String, String?) emit})>[
      (allowed: () => throw StateError('guard'), clock: null, emit: (_, _) {}),
      (allowed: () => true, clock: () => throw StateError('clock'), emit: (_, _) {}),
      (allowed: () => true, clock: null, emit: (_, _) => throw StateError('sink')),
    ];
    for (final scenario in cases) {
      expect(await trace.run(LotteryRequestKind.result, 'Query', () async => 42,
          allowed: scenario.allowed, emit: scenario.emit, now: scenario.clock), 42);
      await expectLater(trace.run<int>(LotteryRequestKind.result, 'Query', () async => throw failure,
          allowed: scenario.allowed, emit: scenario.emit, now: scenario.clock), throwsA(same(failure)));
    }
    final messages = <String>[];
    await expectLater(trace.run<int>(LotteryRequestKind.result, 'Query', () async => throw failure,
      allowed: () => true, emit: (text, _) => messages.add(text)), throwsA(same(failure)));
    expect(messages.single, contains('失败'));
    expect(messages.single, isNot(contains('secret-error')));
  });

  test('cancellation and successful setting generation changes discard old diagnostics', () async {
    final trace = tracer(enabled.toMap());
    final messages = <String>[];
    for (final changePolicy in [false, true]) {
      var allowed = true;
      final response = Completer<int>();
      final pending = trace.run(LotteryRequestKind.discovery, 'Query', () => response.future,
        allowed: () => allowed, emit: (text, _) => messages.add(text));
      if (changePolicy) {
        await trace.save(const LotteryDiagnosticSettings());
        await trace.save(enabled);
      } else {
        allowed = false;
      }
      response.complete(1);
      expect(await pending, 1);
    }
    expect(messages, isEmpty);
  });

  test('save failure preserves preferences and queue recovers without cancelling accepted diagnostics', () async {
    var fail = true;
    final trace = LotteryDiagnostics(saved: enabled.toMap(), write: (_) async {
      if (fail) throw StateError('disk full');
    });
    final response = Completer<int>();
    final messages = <String>[];
    final pending = trace.run(LotteryRequestKind.result, 'Query', () => response.future,
      allowed: () => true, emit: (text, _) => messages.add(text));
    await expectLater(trace.save(const LotteryDiagnosticSettings()), throwsStateError);
    expect(trace.settings.enabled, isTrue);
    response.complete(1);
    await pending;
    expect(messages.length, 1);
    fail = false;
    await trace.save(const LotteryDiagnosticSettings());
    expect(trace.settings.enabled, isFalse);
  });

  test('phase summary and merge switches are independent; invalid operation never logs arbitrary text', () async {
    final messages = <String>[];
    final keys = <String?>[];
    for (final policy in [enabled.withField('end', false),
      enabled.withField('start', false).withField('summary', false).withField('merge', false),
      enabled.withField('start', false).withField('end', false)]) {
      final trace = tracer(policy.toMap());
      await trace.run(LotteryRequestKind.result, 'Query', () async => ['secret'],
        allowed: () => true, emit: (text, key) { messages.add(text); keys.add(key); });
    }
    expect(messages.length, 2);
    expect(messages.first, endsWith('开始'));
    expect(messages.last, isNot(contains('开始')));
    expect(messages.last, isNot(contains('响应')));
    expect(keys.last, isNull);
    await tracer(enabled.toMap()).run(LotteryRequestKind.result, 'cookie=private', () async => 1,
      allowed: () => true, emit: (text, _) => messages.add(text));
    expect(messages.length, 2);
  });

  test('merge keys isolate account room activity page and outcome, excluding elapsed time', () async {
    final trace = tracer(enabled.toMap());
    final keys = <String?>[];
    Future<void> read(int account, int room, int lottery, int page, {bool fail = false}) async {
      try {
        await trace.run(LotteryRequestKind.result, 'Query', () async {
          if (fail) throw StateError('network');
          return 1;
        }, allowed: () => true, emit: (_, key) => keys.add(key),
          accountId: account, roomId: room, lotteryId: lottery, page: page);
      } catch (_) { /* Expected failure for outcome isolation. */ }
    }
    await read(1, 2, 3, 4);
    await read(1, 2, 3, 4);
    await read(2, 2, 3, 4);
    await read(1, 3, 3, 4);
    await read(1, 2, 4, 4);
    await read(1, 2, 3, 5);
    await read(1, 2, 3, 4, fail: true);
    expect(keys[0], keys[1]);
    expect(keys.skip(1).toSet().length, 6);
  });

  test('adjacent diagnostics merge whole groups and preserve latest text, count and export', () async {
    Map<String, Object>? snapshot;
    final book = LotteryLogBook(write: (value) async { snapshot = value; });
    LotteryLogEntry event(String text, [String key = 'result:Query:1']) =>
      LotteryLogEntry(text, category: LotteryLogCategory.diagnostic, mergeKey: key);
    await book.append(event('first start → complete'));
    await book.append(event('latest start → complete'));
    expect(book.entries.single.repeats, 2);
    expect(book.entries.single.text, 'latest start → complete');
    expect(book.exportText(), contains('[重复 2 次]'));
    expect(book.filter(query: '重复 2').length, 1);
    expect(LotteryLogBook(saved: snapshot, write: (_) async {}).entries.single.repeats, 2);
    await book.append(const LotteryLogEntry('business event'));
    await book.append(event('after business'));
    expect(book.entries.length, 3);
    expect(book.entries.first.repeats, 1);
    await book.append(event('another room', 'result:Query:2'));
    expect(book.entries.length, 4);
  });

  test('only ordinary diagnostics merge; count cap and corrupt repeat metadata stay bounded', () async {
    final book = LotteryLogBook(write: (_) async {});
    for (final category in [LotteryLogCategory.diagnostic, LotteryLogCategory.result]) {
      for (final level in [LotteryLogLevel.warning, LotteryLogLevel.won]) {
        for (var i = 0; i < 2; i++) {
          await book.append(LotteryLogEntry('important', category: category, level: level, mergeKey: 'same'));
        }
      }
    }
    expect(book.entries.length, 8);
    await book.append(const LotteryLogEntry('cap', category: LotteryLogCategory.diagnostic,
      mergeKey: 'cap', repeats: 1000000));
    await book.append(const LotteryLogEntry('after cap', category: LotteryLogCategory.diagnostic,
      mergeKey: 'cap'));
    expect(book.entries.first.repeats, 1);
    expect(book.entries[1].repeats, 1000000);
    final base = const LotteryLogEntry('x').toMap();
    for (final bad in <Map<String, Object>>[
      {...base, 'repeats': 2}, {...base, 'mergeKey': '', 'repeats': 2},
      {...base, 'mergeKey': 'key', 'repeats': -1},
      {...base, 'mergeKey': 'key', 'repeats': 1000001},
    ]) {
      expect(LotteryLogEntry.restore(bad), isNull);
    }
  });

  test('repeat suffix cannot exceed text budget or erase the newest group', () async {
    final book = LotteryLogBook(write: (_) async {});
    final text = 'x' * LotteryLogBook.textBudget;
    final event = LotteryLogEntry(text, category: LotteryLogCategory.diagnostic, mergeKey: 'same');
    await book.append(event);
    await book.append(event);
    expect(book.entries.single.text, text);
    expect(book.entries.single.repeats, 1);
    expect(book.entries.single.displayText.length, LotteryLogBook.textBudget);
  });

  test('failed merged write remains visible and is retried in next successful snapshot', () async {
    var fail = false;
    Map<String, Object>? snapshot;
    final book = LotteryLogBook(write: (value) async {
      if (fail) throw StateError('disk full');
      snapshot = value;
    });
    const event = LotteryLogEntry('group', category: LotteryLogCategory.diagnostic, mergeKey: 'key');
    await book.append(event);
    fail = true;
    await expectLater(book.append(event), throwsStateError);
    expect(book.entries.single.repeats, 2);
    fail = false;
    await book.append(const LotteryLogEntry('next'));
    expect(LotteryLogBook(saved: snapshot, write: (_) async {}).entries[1].repeats, 2);
  });
}
