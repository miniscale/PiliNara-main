import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:PiliPlus/models_new/live/lottery_notification_platform.dart';
import 'package:PiliPlus/models_new/live/lottery_notification_client.dart';
import 'package:PiliPlus/models_new/live/lottery_reminder.dart';

void main() {
  const reminder = LotteryReminder(key: 'key', title: 'title', body: 'body');
  for (final os in ['ios', 'macos']) {
    test('$os uses only Apple bridge and explicitly authorizes before send', () async {
      final calls = <String>[];
      var granted = false;
      final client = LotteryNotificationPlatform.create(operatingSystem: os,
        androidInvoke: (_, _) async => fail('Android bridge'),
        androidPermission: () async => fail('Android permission'),
        appleInvoke: (method, arguments) async {
          calls.add(method);
          if (method == 'lotteryNotificationRequestPermission') { granted = true; return true; }
          if (method == 'lotteryNotificationStatus') return granted ? 'ready' : 'denied';
          expect(arguments, {'key': 'key', 'title': 'title', 'body': 'body'});
          return 'accepted';
        });
      expect(calls, isEmpty);
      expect(await client.send(reminder, allowed: () => true), isFalse);
      expect(calls, ['lotteryNotificationStatus']);
      calls.clear();
      expect(await client.authorize(allowed: () => true), LotteryNotificationStatus.ready);
      expect(calls, ['lotteryNotificationStatus', 'lotteryNotificationRequestPermission', 'lotteryNotificationStatus']);
      calls.clear();
      expect(await client.send(reminder, allowed: () => true), isTrue);
      expect(calls, ['lotteryNotificationStatus', 'lotteryNotificationShow']);
    });
    test('$os cancellation during permission prevents opt in and recheck', () async {
      var allowed = true;
      final permission = Completer<Object?>();
      final entered = Completer<void>();
      final calls = <String>[];
      final client = LotteryNotificationPlatform.create(operatingSystem: os,
        androidInvoke: (_, _) async => fail('Android'), androidPermission: () async => fail('Android'),
        appleInvoke: (method, _) async {
          calls.add(method);
          if (method == 'lotteryNotificationStatus') return 'denied';
          entered.complete(); return permission.future;
        });
      final pending = client.authorize(allowed: () => allowed);
      await entered.future;
      allowed = false; permission.complete(true);
      expect(await pending, LotteryNotificationStatus.denied);
      expect(calls, ['lotteryNotificationStatus', 'lotteryNotificationRequestPermission']);
    });
  }
  test('Android preserves existing permission and native transport', () async {
    var ready = false;
    var requested = 0;
    final client = LotteryNotificationPlatform.create(operatingSystem: 'android',
      androidInvoke: (method, _) async => method == 'lotteryNotificationStatus' ? (ready ? 'ready' : 'denied') : 'accepted',
      androidPermission: () async { requested++; ready = true; return true; },
      appleInvoke: (_, _) async => fail('Apple route'));
    expect(await client.authorize(allowed: () => true), LotteryNotificationStatus.ready);
    expect(requested, 1);
    expect(await client.send(reminder, allowed: () => true), isTrue);
  });
  test('unknown platforms perform no bridge or permission IO', () async {
    for (final os in ['windows', 'linux', 'web', '', 'IOS']) {
      final client = LotteryNotificationPlatform.create(operatingSystem: os,
        androidInvoke: (_, _) async => fail('Android'), androidPermission: () async => fail('Permission'),
        appleInvoke: (_, _) async => fail('Apple'));
      expect(await client.authorize(allowed: () => true), LotteryNotificationStatus.unsupported);
      expect(await client.send(reminder, allowed: () => true), isFalse);
    }
  });
  test('Apple permission errors and unknown wire values cannot authorize', () async {
    for (final value in <Object?>[null, 'true', 1, false, StateError('failed')]) {
      final client = LotteryNotificationPlatform.create(operatingSystem: 'ios',
        androidInvoke: (_, _) async => fail('Android'), androidPermission: () async => fail('Permission'),
        appleInvoke: (method, _) async {
          if (method == 'lotteryNotificationStatus') return 'denied';
          if (value is StateError) throw value;
          return value;
        });
      if (value == false) {
        expect(await client.authorize(allowed: () => true), LotteryNotificationStatus.denied);
      } else {
        await expectLater(client.authorize(allowed: () => true), throwsStateError);
      }
    }
  });
}
