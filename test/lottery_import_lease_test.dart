import 'dart:async';

import 'package:PiliPlus/models_new/live/lottery_config.dart';
import 'package:PiliPlus/models_new/live/lottery_log_book.dart';
import 'package:PiliPlus/models_new/live/lottery_owner.dart';
import 'package:PiliPlus/models_new/live/lottery_records.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:flutter_test/flutter_test.dart';

// Model composition only. This does not invoke _applyConfiguration, mounted,
// dispose, or the page's partial-failure catch policy. Page coverage lives in
// lottery_assistant_partial_storage_widget_test.dart.
class _Stores {
  final started = List.generate(3, (_) => Completer<void>());
  final gates = List.generate(3, (_) => Completer<void>());
  final writes = <int>[];
  final disk = <int, Object>{};
  late final config = LotteryConfigPersistence(write: (snapshot) => write(0, snapshot));
  late final logs = LotteryLogBook(write: (snapshot) => write(1, snapshot));
  late final session = LotterySession(
    persist: (_) async => fail('snapshot writer required'),
    persistSnapshot: (capacity, rows) => write(2, LotteryRecordSnapshot.encode(capacity, rows)),
  );

  Future<void> write(int stage, Object snapshot) async {
    writes.add(stage);
    started[stage].complete();
    await gates[stage].future;
    disk[stage] = snapshot;
  }

  // Compose real public persistence operations, without recreating view policy.
  Future<void> save() async {
    await config.save(LotteryAssistantConfig(rooms: [], safeOnly: true,
      logLimit: 20, smartLogRetention: false, recordLimit: 30));
    await logs.setRetention(capacity: 20, smartRetention: false);
    await session.setCapacity(30);
  }
}

void main() {
  for (var closeAt = 0; closeAt < 3; closeAt++) {
    test('real stores retain lease after release at stage $closeAt through final snapshot', () async {
      final coordinator = LotteryPageCoordinator();
      final lease = coordinator.acquire()!;
      final stores = _Stores();
      final pending = lease.run(stores.save);
      for (var stage = 0; stage < 3; stage++) {
        await stores.started[stage].future;
        expect(stores.writes, List.generate(stage + 1, (index) => index));
        if (stage == closeAt) lease.release();
        expect(coordinator.acquire(), isNull);
        if (stage >= closeAt) {
          var invoked = false;
          await expectLater(lease.run(() async { invoked = true; }), throwsStateError);
          expect(invoked, isFalse);
        }
        stores.gates[stage].complete();
      }
      await pending;
      expect(stores.disk.keys, [0, 1, 2]);
      expect(stores.session.busy, isFalse);
      final successor = coordinator.acquire()!;
      expect(LotteryAssistantConfig.fromSaved(stores.disk[0]).recordLimit, 30);
      final logs = LotteryLogBook(saved: stores.disk[1], write: (_) async {});
      expect(logs.capacity, 20);
      expect(logs.smartRetention, isFalse);
      expect(LotteryRecordSnapshot.restore(stores.disk[2]).capacity, 30);
      lease.release();
      expect(coordinator.acquire(), isNull);
      successor.release();
    });
  }

  for (var failAt = 0; failAt < 3; failAt++) {
    test('real stage $failAt write failure reaches lease caller before takeover', () async {
      final coordinator = LotteryPageCoordinator();
      final lease = coordinator.acquire()!;
      final stores = _Stores();
      final error = StateError('stage $failAt disk failure');
      final pending = lease.run(stores.save);
      final failure = expectLater(pending, throwsA(same(error)));
      lease.release();
      for (var stage = 0; stage <= failAt; stage++) {
        await stores.started[stage].future;
        expect(coordinator.acquire(), isNull);
        if (stage == failAt) {
          stores.gates[stage].completeError(error);
        } else {
          stores.gates[stage].complete();
        }
      }
      await failure;
      expect(stores.writes, List.generate(failAt + 1, (index) => index));
      expect(stores.disk.keys, List.generate(failAt, (index) => index));
      expect(stores.logs.capacity, failAt <= 1 ? 300 : 20);
      expect(stores.session.capacity, 200);
      expect(stores.session.busy, isFalse);
      final successor = coordinator.acquire();
      expect(successor, isNotNull);
      successor!.release();
    });
  }
}
