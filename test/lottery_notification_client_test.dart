import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:PiliPlus/models_new/live/lottery_notification_client.dart';
import 'package:PiliPlus/models_new/live/lottery_lifecycle.dart';
import 'package:PiliPlus/models_new/live/lottery_reminder.dart';

void main() {
  const reminder = LotteryReminder(key: 'won:123:10:天选:20', title: '天选中奖', body: '房间 10 · 奖品待确认');
  test('unsupported platforms never invoke permission or native channel', () async {
    final client = LotteryNotificationClient(supported: false,
      invoke: (_, _) async => fail('unsupported channel'),
      requestPermission: () async => fail('unsupported permission'));
    expect(await client.status(), LotteryNotificationStatus.unsupported);
    expect(await client.authorize(allowed: () => true), LotteryNotificationStatus.unsupported);
    expect(await client.send(reminder, allowed: () => true), false);
  });
  test('explicit authorization checks actual platform status after grant', () async {
    var state = 'denied';
    var requests = 0;
    final calls = <String>[];
    final client = LotteryNotificationClient(supported: true,
      invoke: (method, args) async { calls.add(method); return state; },
      requestPermission: () async { requests++; state = 'ready'; return true; });
    expect(await client.authorize(allowed: () => true), LotteryNotificationStatus.ready);
    expect(requests, 1);
    expect(calls, ['lotteryNotificationStatus', 'lotteryNotificationStatus']);
    expect(await client.authorize(allowed: () => true), LotteryNotificationStatus.ready);
    expect(requests, 1);
  });
  test('permission grant cannot override channel disabled or a cancelled page', () async {
    final permission = Completer<bool>();
    var allowed = true;
    final client = LotteryNotificationClient(supported: true,
      invoke: (_, _) async => 'denied', requestPermission: () => permission.future);
    final pending = client.authorize(allowed: () => allowed);
    // Let the initial status read complete and enter the permission Future.
    await Future<void>.delayed(Duration.zero);
    allowed = false;
    permission.complete(true);
    expect(await pending, LotteryNotificationStatus.denied);
    final blocked = LotteryNotificationClient(supported: true,
      invoke: (_, _) async => 'denied', requestPermission: () async => true);
    expect(await blocked.authorize(allowed: () => true), LotteryNotificationStatus.denied);
  });
  test('cancellation during final authorization status overrides a ready reply', () async {
    final finalStatus = Completer<Object?>();
    final checkingFinalStatus = Completer<void>();
    var allowed = true;
    var requests = 0;
    final calls = <String>[];
    final client = LotteryNotificationClient(supported: true,
      invoke: (method, _) {
        calls.add(method);
        if (calls.length == 1) return Future<Object?>.value('denied');
        checkingFinalStatus.complete();
        return finalStatus.future;
      },
      requestPermission: () async { requests++; return true; });
    final pending = client.authorize(allowed: () => allowed);
    await checkingFinalStatus.future;
    allowed = false;
    finalStatus.complete('ready');
    expect(await pending, LotteryNotificationStatus.denied);
    expect(requests, 1);
    expect(calls, ['lotteryNotificationStatus', 'lotteryNotificationStatus']);
  });
  test('foreground restoration cannot revive authorization from an old action generation', () async {
    final lifecycle = LotteryPageLifecycle();
    final generation = lifecycle.actionGeneration;
    final permission = Completer<bool>();
    final requestingPermission = Completer<void>();
    final calls = <String>[];
    var requests = 0;
    final client = LotteryNotificationClient(supported: true,
      invoke: (method, _) async { calls.add(method); return requests == 0 ? 'denied' : 'ready'; },
      requestPermission: () { requests++; requestingPermission.complete(); return permission.future; });
    final pending = client.authorize(allowed: () => lifecycle.allowsAction(generation));
    await requestingPermission.future;
    lifecycle.setForeground(false);
    expect(lifecycle.allowsAction(generation), false);
    lifecycle.setForeground(true);
    expect(lifecycle.foreground, true);
    expect(lifecycle.allowsAction(generation), false);
    permission.complete(true);
    expect(await pending, LotteryNotificationStatus.denied);
    expect(calls, ['lotteryNotificationStatus']);
    // A fresh action may use the now-ready status without prompting again.
    final freshGeneration = lifecycle.actionGeneration;
    expect(await client.authorize(allowed: () => lifecycle.allowsAction(freshGeneration)), LotteryNotificationStatus.ready);
    expect(requests, 1);
    expect(calls, ['lotteryNotificationStatus', 'lotteryNotificationStatus']);
  });
  test('restored foreground rejects an old send while status was pending', () async {
    final lifecycle = LotteryPageLifecycle();
    final generation = lifecycle.actionGeneration;
    final status = Completer<Object?>();
    final calls = <String>[];
    final client = LotteryNotificationClient(supported: true,
      invoke: (method, _) {
        calls.add(method);
        if (calls.length == 1) return status.future;
        return Future<Object?>.value(method == 'lotteryNotificationStatus' ? 'ready' : 'accepted');
      }, requestPermission: () async => fail('send must not prompt'));
    final pending = client.send(reminder, allowed: () => lifecycle.allowsAction(generation));
    lifecycle
      ..setForeground(false)
      ..setForeground(true);
    expect(lifecycle.foreground, true);
    status.complete('ready');
    expect(await pending, false);
    expect(calls, ['lotteryNotificationStatus']);
    final freshGeneration = lifecycle.actionGeneration;
    expect(await client.send(reminder, allowed: () => lifecycle.allowsAction(freshGeneration)), true);
    expect(calls, ['lotteryNotificationStatus', 'lotteryNotificationStatus', 'lotteryNotificationShow']);
  });
  test('cancelled actions perform no authorization or send IO', () async {
    final client = LotteryNotificationClient(supported: true,
      invoke: (_, _) async => fail('cancelled action reached platform'),
      requestPermission: () async => fail('cancelled action prompted'));
    expect(await client.authorize(allowed: () => false), LotteryNotificationStatus.denied);
    expect(await client.send(reminder, allowed: () => false), false);
  });
  for (final response in <Object?>['denied', null, 'ok']) {
    test('late show reply $response preserves platform evidence after cancellation', () async {
      final show = Completer<Object?>();
      final started = Completer<void>();
      var allowed = true;
      final calls = <String>[];
      final client = LotteryNotificationClient(supported: true,
        invoke: (method, _) {
          calls.add(method);
          if (method == 'lotteryNotificationStatus') return Future<Object?>.value('ready');
          started.complete();
          return show.future;
        }, requestPermission: () async => fail('send must not prompt'));
      final pending = client.send(reminder, allowed: () => allowed);
      await started.future;
      allowed = false;
      // Attach the error observer before settling the channel Future.
      final result = response == null || response == 'ok'
          ? expectLater(pending, throwsStateError)
          : expectLater(pending, completion(response == 'accepted'));
      show.complete(response);
      await result;
      expect(calls, ['lotteryNotificationStatus', 'lotteryNotificationShow']);
    });
  }
  for (final stage in ['initial status', 'permission', 'final status', 'show']) {
    test('$stage failure propagates unchanged even after cancellation', () async {
      final reply = Completer<Object?>();
      final started = Completer<void>();
      final failure = StateError('failure at $stage');
      var allowed = true;
      var statuses = 0;
      var permissions = 0;
      final calls = <String>[];
      final client = LotteryNotificationClient(supported: true,
        invoke: (method, _) {
          calls.add(method);
          if (method == 'lotteryNotificationStatus') {
            statuses++;
            if (stage == 'initial status' || (stage == 'final status' && statuses == 2)) {
              started.complete();
              return reply.future;
            }
            return Future<Object?>.value(stage == 'show' ? 'ready' : 'denied');
          }
          started.complete();
          return reply.future;
        }, requestPermission: () {
          permissions++;
          if (stage == 'permission') {
            started.complete();
            return reply.future.then((value) => value as bool);
          }
          return Future<bool>.value(true);
        });
      final Future<Object?> pending = stage == 'show'
          ? client.send(reminder, allowed: () => allowed)
          : client.authorize(allowed: () => allowed);
      await started.future;
      allowed = false;
      final result = expectLater(pending, throwsA(same(failure)));
      reply.completeError(failure);
      await result;
      expect(permissions, stage == 'permission' || stage == 'final status' ? 1 : 0);
      expect(calls, stage == 'show'
          ? ['lotteryNotificationStatus', 'lotteryNotificationShow']
          : stage == 'final status'
              ? ['lotteryNotificationStatus', 'lotteryNotificationStatus']
              : ['lotteryNotificationStatus']);
    });
  }
  test('send checks status sends exact content and never requests permission', () async {
    final calls = <(String, Map<String, Object>?)>[];
    final client = LotteryNotificationClient(supported: true,
      invoke: (method, args) async { calls.add((method, args)); return method == 'lotteryNotificationStatus' ? 'ready' : 'accepted'; },
      requestPermission: () async => fail('send must not prompt'));
    expect(await client.send(reminder, allowed: () => true), true);
    expect(calls.map((call) => call.$1), ['lotteryNotificationStatus', 'lotteryNotificationShow']);
    expect(calls.first.$2, null);
    expect(calls.last.$2, {
      'key': reminder.key, 'title': reminder.title, 'body': reminder.body,
    });
  });
  test('account or background change while checking status prevents dispatch', () async {
    final status = Completer<Object?>();
    var allowed = true;
    var calls = 0;
    final client = LotteryNotificationClient(supported: true,
      invoke: (_, _) { calls++; return status.future; }, requestPermission: () async => false);
    final pending = client.send(reminder, allowed: () => allowed);
    allowed = false;
    status.complete('ready');
    expect(await pending, false);
    expect(calls, 1);
  });
  test('denied unknown response and transport failure never become accepted delivery', () async {
    for (final response in <Object?>['denied', null, true, 'ok']) {
      var calls = 0;
      final client = LotteryNotificationClient(supported: true,
        invoke: (_, _) async => ++calls == 1 ? 'ready' : response,
        requestPermission: () async => false);
      if (response == 'denied') {
        expect(await client.send(reminder, allowed: () => true), false);
      } else {
        await expectLater(client.send(reminder, allowed: () => true), throwsStateError);
      }
      expect(calls, 2);
    }
    final failed = LotteryNotificationClient(supported: true,
      invoke: (_, _) async => throw StateError('native failure'), requestPermission: () async => false);
    await expectLater(failed.status(), throwsStateError);
    await expectLater(failed.send(reminder, allowed: () => true), throwsStateError);
  });
  for (final (field, limit) in [('key', 250), ('title', 200), ('body', 2000)]) {
    test('emoji $field uses UTF-16 boundary $limit and rejects overflow before IO', () async {
      final calls = <(String, Map<String, Object>?)>[];
      final client = LotteryNotificationClient(supported: true,
        invoke: (method, args) async {
          calls.add((method, args));
          return method == 'lotteryNotificationStatus' ? 'ready' : 'accepted';
        }, requestPermission: () async => fail('send must not prompt'));
      LotteryReminder content(String value) => LotteryReminder(
        key: field == 'key' ? value : 'k',
        title: field == 'title' ? value : 't',
        body: field == 'body' ? value : 'b');
      final boundary = '😀' * (limit ~/ 2);
      expect(boundary.length, limit);
      expect(await client.send(content(boundary), allowed: () => true), true);
      expect(calls.map((call) => call.$1), ['lotteryNotificationStatus', 'lotteryNotificationShow']);
      expect(calls.last.$2![field], boundary);
      for (final suffix in ['x', '😀']) {
        final overflow = boundary + suffix;
        expect(overflow.length, greaterThan(limit));
        await expectLater(client.send(content(overflow), allowed: () => true), throwsFormatException);
      }
      expect(calls.length, 2);
    });
  }
  test('malformed content is rejected before native calls or permission', () async {
    final client = LotteryNotificationClient(supported: true,
      invoke: (_, _) async => fail('invalid content reached platform'), requestPermission: () async => fail('prompt'));
    for (final bad in [const LotteryReminder(key: '', title: 't', body: ''),
      const LotteryReminder(key: 'k', title: ' ', body: ''),
      LotteryReminder(key: 'k' * 251, title: 't', body: ''),
      LotteryReminder(key: 'k', title: 't' * 201, body: ''),
      LotteryReminder(key: 'k', title: 't', body: 'b' * 2001)]) {
      await expectLater(client.send(bad, allowed: () => true), throwsFormatException);
    }
  });
}
