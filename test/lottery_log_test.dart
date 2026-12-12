import 'dart:async';

import 'package:PiliPlus/models_new/live/lottery_log.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('queued settings keep the latest room list and filter value', () async {
    final queue = LotteryWriteQueue();
    final started = Completer<void>();
    final release = Completer<void>();
    final stored = <String, Object>{};
    final writes = <String>[];
    final oldRooms = queue.run(() async {
      writes.add('old rooms');
      started.complete();
      await release.future;
      stored['rooms'] = ['10'];
    });
    final enable = queue.run(() async {
      writes.add('enable');
      stored['safeOnly'] = true;
    });
    final newRooms = queue.run(() async {
      writes.add('new rooms');
      stored['rooms'] = ['20', '10'];
    });
    final disable = queue.run(() async {
      writes.add('disable');
      stored['safeOnly'] = false;
    });
    await started.future;
    expect(writes, ['old rooms']);
    expect(stored, isEmpty);
    release.complete();
    await Future.wait([oldRooms, enable, newRooms, disable]);
    expect(writes, ['old rooms', 'enable', 'new rooms', 'disable']);
    expect(stored, {'rooms': ['20', '10'], 'safeOnly': false});
  });

  test('writes snapshots in order without overlapping storage calls', () async {
    final first = Completer<void>();
    final started = Completer<void>();
    final writes = <List<String>>[];
    final store = LotteryLogPersistence(write: (logs) async {
      writes.add(logs);
      if (writes.length == 1) {
        started.complete();
        await first.future;
      }
    });
    final logs = ['old'];
    final oldSave = store.save(logs);
    logs.insert(0, 'new');
    final newSave = store.save(logs);
    logs.clear();
    await started.future;
    expect(writes, [['old']]);
    first.complete();
    await Future.wait([oldSave, newSave]);
    expect(writes, [['old'], ['new', 'old']]);
  });

  test('a failed write is reported but does not block later snapshots', () async {
    final writes = <List<String>>[];
    final store = LotteryLogPersistence(write: (logs) async {
      writes.add(logs);
      if (writes.length == 1) throw StateError('disk unavailable');
    });
    final failed = expectLater(store.save(['old']), throwsStateError);
    final next = store.save(['new', 'old']);
    await failed;
    await next;
    expect(writes, [['old'], ['new', 'old']]);
  });

  test('synchronous storage failure is also reported and the queue recovers', () async {
    var calls = 0;
    final store = LotteryLogPersistence(write: (_) {
      if (++calls == 1) throw StateError('synchronous failure');
      return Future<void>.value();
    });
    await expectLater(store.save(['old']), throwsStateError);
    await store.save(['new']);
    expect(calls, 2);
  });
}
