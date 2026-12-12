import 'dart:async';
import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_rooms.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:PiliPlus/models_new/live/lottery_automation.dart';
import 'package:flutter_test/flutter_test.dart';

final _at = DateTime.utc(2026, 12, 11, 8);
LiveLottery _lottery({int id = 1, String kind = '天选', bool? safe = true, int seconds = 600}) =>
  LiveLottery(id: id, kind: kind, prize: 'test', requirement: '', joinSafety: safe,
    endsAt: _at.add(Duration(seconds: seconds)));
LotteryRoomResolution _identity(int input, [int canonical = 200]) =>
  LotteryRoomResolution.fromRoomInit({'room_id': canonical}, input, _at)!;

class _Gateway implements LotteryGateway {
  @override
  int accountId = 123;
  @override
  bool isCurrent = true;
  int submits = 0;
  int canonical = 200;
  bool unknown = false;
  @override
  Future<LotteryJoinDetail> check(int room, LiveLottery lottery) async =>
    LotteryJoinDetail(roomId: canonical, lottery: lottery, joined: false);
  @override
  Future<int> submit(LotteryJoinDetail detail, {required bool Function() allowed}) async {
    if (!allowed()) throw StateError('cancelled');
    submits++;
    if (unknown) throw StateError('response unknown');
    return 0;
  }
  @override
  Future<LotteryOutcome> outcome(LotteryParticipation record) async =>
    const LotteryOutcome(LotteryParticipationState.unknown, 'read only');
}

void main() {
  late LotteryAutomationQueue queue;
  late int revision;
  late DateTime now;
  late Set<String> recorded;
  void arm({bool anchor = true, bool red = false}) {
    final captured = revision;
    queue.arm(LotteryAutomationGrant(accountId: 123, anchor: anchor, redPocket: red,
      isCurrent: () => revision == captured));
  }
  LotteryQueueOffer offer({int id = 1, int input = 10, int canonical = 200,
      bool? safe = true, String kind = '天选', int seconds = 600, bool enabled = true}) =>
    queue.offer(requestedRoomId: input, identity: _identity(input, canonical),
      lottery: _lottery(id: id, kind: kind, safe: safe, seconds: seconds),
      enabled: enabled, now: now, recorded: recorded.contains);
  Future<void> run(Future<void> Function(LotteryAutomationTask, bool Function()) join,
      {bool busy = false, bool allowed = true, void Function(LotteryAutomationTask, Object)? error}) =>
    queue.run(now: () => now, allowed: () => allowed, busy: () => busy,
      recorded: recorded.contains, join: join, onError: error ?? (_, _) {});
  setUp(() {
    revision = 0; now = _at; recorded = {};
    queue = LotteryAutomationQueue(chooseDelay: (max) => max);
  });

  test('default off and grants cannot authorize other types or revive after account round trip', () async {
    expect(queue.authorized, isFalse);
    expect(offer(), LotteryQueueOffer.disabled);
    arm();
    expect(offer(kind: '人气红包'), LotteryQueueOffer.disabled);
    expect(offer(kind: '未知'), LotteryQueueOffer.disabled);
    expect(queue.authorized, isTrue);
    expect(offer(), LotteryQueueOffer.queued);
    revision += 2; // Account ID can return to 123, revision cannot return.
    now = now.add(const Duration(seconds: 60));
    await run((_, _) async => fail('stale grant dispatched'));
    expect(queue.authorized, isFalse);
    expect(() => queue.arm(LotteryAutomationGrant(accountId: 0, anchor: true,
      redPocket: true, isCurrent: () => true)), throwsStateError);
    queue.disarm();
    revision = 0;
    expect(queue.authorized, isFalse);
    expect(queue.pending, isEmpty);
  });

  for (final throws in [false, true]) {
    test('observed invalid grant stays revoked (throws=$throws)', () {
      var valid = true;
      final grant = LotteryAutomationGrant(accountId: 123, anchor: true, redPocket: false,
        isCurrent: () {
          if (!valid && throws) throw StateError('lost grant');
          return valid;
        });
      queue.arm(grant); offer();
      valid = false;
      expect(queue.authorized, isFalse);
      expect(queue.pending, isEmpty);
      valid = true;
      expect(queue.authorized, isFalse);
      expect(offer(), LotteryQueueOffer.disabled);
      expect(() => queue.arm(grant), throwsStateError);
    });

    test('run allowed pauses without consuming authorization (throws=$throws)', () async {
      queue = LotteryAutomationQueue(chooseDelay: (_) => 0);
      arm(); offer();
      await queue.run(now: () => now, allowed: () {
        if (throws) throw StateError('paused');
        return false;
      }, busy: () => false, recorded: recorded.contains,
        join: (_, _) async => fail('paused dispatch'), onError: (_, _) {});
      expect(queue.authorized, isTrue);
      expect(queue.pending, hasLength(1));
      expect(queue.attempts, 0);
      var sent = 0;
      await run((_, _) async { sent++; });
      expect(sent, 1);
    });
  }

  test('grant identity is consumed across queues even by an invalid first arm', () {
    var valid = false;
    final grant = LotteryAutomationGrant(accountId: 123, anchor: true,
      redPocket: false, isCurrent: () => valid);
    expect(() => queue.arm(grant), throwsStateError);
    valid = true;
    expect(() => queue.arm(grant), throwsStateError);
    final other = LotteryAutomationQueue(chooseDelay: (_) => 0);
    expect(() => other.arm(grant), throwsStateError);
    final fresh = LotteryAutomationGrant(accountId: 123, anchor: true,
      redPocket: false, isCurrent: () => true);
    queue.arm(fresh);
    offer();
    expect(() => queue.arm(fresh), throwsStateError);
    expect(queue.pending, hasLength(1));
    queue.disarm();
    expect(() => queue.arm(fresh), throwsStateError);
    expect(() => other.arm(fresh), throwsStateError);
  });

  for (final source in ['recorded', 'delay', 'authorization']) {
    for (final replace in [false, true]) {
      test('offer cannot cross generation after $source callback (replace=$replace)', () {
        var trigger = false;
        void interrupt() {
          if (!trigger) return;
          trigger = false;
          queue.disarm();
          if (replace) {
            arm();
            expect(offer(), LotteryQueueOffer.queued);
          }
        }
        queue = LotteryAutomationQueue(chooseDelay: (_) {
          if (source == 'delay') interrupt();
          return 0;
        });
        queue.arm(LotteryAutomationGrant(accountId: 123, anchor: true,
          redPocket: false, isCurrent: () {
            if (source == 'authorization' && trigger) {
              interrupt();
              return false;
            }
            return true;
          }));
        trigger = true;
        expect(queue.offer(requestedRoomId: 10, identity: _identity(10),
          lottery: _lottery(), enabled: true, now: now, recorded: (_) {
            if (source == 'recorded') interrupt();
            return source == 'recorded';
          }), LotteryQueueOffer.disabled);
        expect(queue.authorized, replace);
        expect(queue.pending.length, replace ? 1 : 0);
        if (replace) expect(offer(id: 2), LotteryQueueOffer.queued);
      });
    }
  }

  for (final source in ['recorded', 'delay']) {
    test('offer latches $source callback grant loss before inserting tasks', () {
      var valid = true;
      queue = LotteryAutomationQueue(chooseDelay: (_) {
        if (source == 'delay') valid = false;
        return 0;
      });
      queue.arm(LotteryAutomationGrant(accountId: 123, anchor: true,
        redPocket: false, isCurrent: () => valid));
      expect(queue.offer(requestedRoomId: 10, identity: _identity(10),
        lottery: _lottery(), enabled: true, now: now, recorded: (_) {
          if (source == 'recorded') valid = false;
          return false;
        }), LotteryQueueOffer.disabled);
      valid = true;
      expect(queue.authorized, isFalse);
      expect(queue.pending, isEmpty);
    });
  }

  for (final sampled in [false, true]) {
    test('old authorization sample $sampled cannot affect a replacement grant', () {
      var replace = false;
      queue.arm(LotteryAutomationGrant(accountId: 123, anchor: true,
        redPocket: false, isCurrent: () {
          if (replace) { replace = false; arm(); return sampled; }
          return true;
        }));
      replace = true;
      expect(queue.authorized, isFalse);
      expect(queue.authorized, isTrue);
    });
  }

  test('throwing first arm consumes the grant identity', () {
    var throws = true;
    final grant = LotteryAutomationGrant(accountId: 123, anchor: true,
      redPocket: false, isCurrent: () {
        if (throws) throw StateError('unavailable');
        return true;
      });
    expect(() => queue.arm(grant), throwsStateError);
    throws = false;
    expect(() => LotteryAutomationQueue(chooseDelay: (_) => 0).arm(grant), throwsStateError);
  });

  test('jitter sampled once and every known alias shares the canonical key', () async {
    var draws = 0;
    queue = LotteryAutomationQueue(chooseDelay: (max) { draws++; return max; });
    arm(red: true);
    expect(offer(), LotteryQueueOffer.queued);
    now = now.add(const Duration(seconds: 20));
    expect(offer(input: 30), LotteryQueueOffer.updated);
    expect(draws, 1);
    expect(queue.pending.single.scheduledAt, _at.add(const Duration(seconds: 60)));
    expect(queue.pending.single.key, '123:200:天选:1');
    expect(offer(kind: '人气红包'), LotteryQueueOffer.queued);
    await run((_, _) async => fail('too early'));
    now = _at.add(const Duration(seconds: 60));
    var sent = 0;
    await run((_, _) async { sent++; });
    expect(sent, 1); // One item per tick, including simultaneous due events.
    expect(queue.pending, hasLength(1));
  });

  test('urgent deadlines override delay but never skip safety expiry or record guards', () async {
    arm();
    offer(id: 1); offer(id: 2, seconds: 29); offer(id: 3, seconds: 20);
    expect(offer(id: 4, safe: null), LotteryQueueOffer.unsafe);
    expect(offer(id: 5, seconds: 3), LotteryQueueOffer.unsafe);
    recorded.add('123:200:天选:2');
    final dispatched = <int>[];
    await run((task, _) async { dispatched.add(task.lottery.id); });
    expect(dispatched, [3]);
    expect(queue.pending.single.lottery.id, 1);
  });

  test('new unsafe observation removes an old safe task and never requeues it in same run', () async {
    arm(); offer();
    expect(offer(safe: false), LotteryQueueOffer.unsafe);
    expect(queue.pending, isEmpty);
    expect(offer(), LotteryQueueOffer.remembered);
    offer(id: 2);
    expect(offer(id: 2, enabled: false), LotteryQueueOffer.disabled);
    expect(queue.pending, isEmpty);
    offer(id: 3);
    expect(offer(id: 4, canonical: 300), LotteryQueueOffer.queued);
    expect(queue.pending.single.roomId, 300);
    now = _at.add(const Duration(minutes: 5));
    expect(offer(id: 4, canonical: 300), LotteryQueueOffer.unsafe);
    expect(queue.pending, isEmpty);
    await run((_, _) async => fail('unsafe task dispatched'));
  });

  test('queue capacity remembered identities and per-run attempt limits remain bounded', () async {
    queue = LotteryAutomationQueue(chooseDelay: (_) => 0, capacity: 1, maxAttempts: 1);
    arm();
    expect(offer(), LotteryQueueOffer.queued);
    expect(offer(id: 2), LotteryQueueOffer.full);
    var sends = 0;
    await run((_, _) async { sends++; });
    expect(offer(), LotteryQueueOffer.remembered);
    expect(offer(id: 2), LotteryQueueOffer.queued);
    await run((_, _) async => fail('attempt limit bypassed'));
    expect(sends, 1);
    expect(queue.attempts, 1);
    queue.retain((_) => false);
    expect(offer(id: 3), LotteryQueueOffer.full);
  });

  test('serialized drain survives disarm and rearm without overlapping old work', () async {
    queue = LotteryAutomationQueue(chooseDelay: (_) => 0);
    arm(); offer();
    final drain = Completer<void>();
    bool Function()? oldAllowed;
    final first = run((_, allowed) async { oldAllowed = allowed; await drain.future; });
    expect(queue.running, isTrue);
    queue.disarm(); arm(); offer(id: 2);
    expect(oldAllowed!(), isFalse);
    await run((_, _) async => fail('overlapped in-flight operation'));
    drain.complete(); await first;
    var dispatched = 0;
    await run((_, _) async { dispatched++; });
    expect(dispatched, 1);
    expect(queue.running, isFalse);
  });

  test('late errors and old allowed callbacks cannot affect the new run', () async {
    queue = LotteryAutomationQueue(chooseDelay: (_) => 0);
    var oldValid = true;
    queue.arm(LotteryAutomationGrant(accountId: 123, anchor: true,
      redPocket: false, isCurrent: () => oldValid));
    offer();
    final drain = Completer<void>();
    bool Function()? oldAllowed;
    var errors = 0;
    final first = run((_, allowed) async {
      oldAllowed = allowed;
      await drain.future;
      throw StateError('late failure');
    }, error: (_, _) { errors++; });
    queue.disarm(); arm(); offer(id: 2);
    oldValid = false;
    expect(oldAllowed!(), isFalse);
    expect(queue.authorized, isTrue);
    await run((_, _) async => fail('old dispatcher has not drained'));
    drain.complete(); await first;
    expect(errors, 0);
    expect(queue.pending.single.lottery.id, 2);
    expect(queue.attempts, 0);
    var sent = 0;
    await run((_, _) async { sent++; });
    expect(sent, 1);
  });

  for (final source in ['allowed', 'recorded', 'busy']) {
    test('run callback $source cannot dispatch or remove a replacement task', () async {
      queue = LotteryAutomationQueue(chooseDelay: (_) => 0);
      arm(); offer();
      var trigger = true;
      void replace() {
        if (!trigger) return;
        trigger = false;
        arm(); offer();
      }
      await queue.run(now: () => now, allowed: () {
        if (source == 'allowed') replace();
        return true;
      }, busy: () {
        if (source == 'busy') replace();
        return false;
      }, recorded: (_) {
        if (source == 'recorded') replace();
        return true;
      }, join: (_, _) async => fail('old run dispatched'), onError: (_, _) {});
      expect(queue.authorized, isTrue);
      expect(queue.pending, hasLength(1));
      expect(queue.attempts, 0);
    });
  }

  test('busy paused failed and throwing guards never cause automatic retry', () async {
    queue = LotteryAutomationQueue(chooseDelay: (_) => 0);
    arm(); offer();
    await run((_, _) async => fail('busy'), busy: true);
    await run((_, _) async => fail('paused'), allowed: false);
    expect(queue.attempts, 0);
    var errors = 0;
    await run((_, _) async { throw StateError('failed preflight'); }, error: (_, _) { errors++; });
    expect(errors, 1);
    expect(offer(), LotteryQueueOffer.remembered);
    await run((_, _) async => fail('retried'));
    expect(() => queue.arm(LotteryAutomationGrant(accountId: 123, anchor: true, redPocket: false,
      isCurrent: () => throw StateError('unavailable'))), throwsStateError);
  });

  test('published timestamp and malformed random samples do not resample or send', () {
    arm();
    queue.offer(requestedRoomId: 10, identity: _identity(10), lottery: _lottery(), enabled: true,
      now: now, recorded: recorded.contains, publishedAt: now.subtract(const Duration(seconds: 10)));
    expect(queue.pending.single.scheduledAt, now.add(const Duration(seconds: 50)));
    queue = LotteryAutomationQueue(chooseDelay: (_) => -1); arm();
    expect(() => offer(), throwsStateError);
    expect(queue.pending, isEmpty);
    expect(() => LotteryAutomationQueue(chooseDelay: (_) => 0, randomSeconds: 3601), throwsArgumentError);
    expect(() => LotteryAutomationQueue(chooseDelay: (_) => 0, urgentSeconds: 4), throwsArgumentError);
  });

  test('durable dispatch fails closed on save error cancellation and canonical rebound', () async {
    for (final mode in ['save', 'cancel', 'rebound']) {
      queue = LotteryAutomationQueue(chooseDelay: (_) => 0); arm(); offer();
      final gateway = _Gateway()..canonical = mode == 'rebound' ? 300 : 200;
      final session = LotterySession(now: () => now, persist: (_) async {
        if (mode == 'save') throw StateError('disk failure');
        if (mode == 'cancel') queue.disarm();
      });
      await run((task, allowed) async {
        await session.join(gateway: gateway, roomId: task.requestedRoomId,
          expected: task.lottery, expectedCanonicalRoomId: task.roomId, allowed: allowed);
      });
      expect(gateway.submits, 0, reason: mode);
      expect(session.records.length, mode == 'rebound' ? 0 : 1);
      if (mode != 'rebound') expect(session.records.single.state, LotteryParticipationState.submitting);
    }
  });

  test('unknown submission restores as protected intent and new run cannot repeat it', () async {
    queue = LotteryAutomationQueue(chooseDelay: (_) => 0); arm(); offer();
    List<Map<String, Object?>> snapshot = [];
    final gateway = _Gateway()..unknown = true;
    var session = LotterySession(now: () => now, persist: (rows) async { snapshot = rows; });
    Future<void> dispatch(LotteryAutomationTask task, bool Function() allowed) async {
      await session.join(gateway: gateway, roomId: task.requestedRoomId,
        expected: task.lottery, expectedCanonicalRoomId: task.roomId, allowed: allowed);
    }
    await run(dispatch);
    expect(gateway.submits, 1);
    expect(session.records.single.state, LotteryParticipationState.unknown);
    session = LotterySession(now: () => now, persist: (_) async {},
      records: snapshot.map(LotteryParticipation.fromMap));
    recorded.addAll(session.records.map((row) => row.key));
    arm();
    expect(offer(input: 30), LotteryQueueOffer.recorded);
    await run(dispatch);
    expect(gateway.submits, 1);
  });
}
