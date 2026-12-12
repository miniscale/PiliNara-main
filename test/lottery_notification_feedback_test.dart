import 'dart:async';
import 'package:PiliPlus/models_new/live/lottery_notification_client.dart';
import 'package:PiliPlus/models_new/live/lottery_reminder.dart';
import 'package:PiliPlus/models_new/live/lottery_notification_feedback.dart';
import 'package:PiliPlus/models_new/live/lottery_lifecycle.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const reminder = LotteryReminder(key: 'event', title: 'title', body: 'body');
  final at = DateTime.utc(2026, 12, 12);

  // Model composition only: this harness does not mount the Flutter page.
  for (final response in ['accepted', 'cancelled']) {
    test('late native $response preserves receipt independently of cancelled feedback', () async {
      final feedback = LotteryNotificationFeedback();
      feedback.completeSend(feedback.beginSend(), allowed: true, error: 'visible');
      final lifecycle = LotteryPageLifecycle();
      final action = lifecycle.actionGeneration;
      final book = LotteryReminderDelivery();
      final started = Completer<void>();
      final reply = Completer<Object?>();
      var shows = 0;
      final client = LotteryNotificationClient(supported: true,
        invoke: (method, _) {
          if (method == 'lotteryNotificationStatus') return Future<Object?>.value('ready');
          shows++;
          if (shows == 1) { started.complete(); return reply.future; }
          return Future<Object?>.value('accepted');
        }, requestPermission: () async => fail('send prompted'));
      Future<bool> deliver(int generation) => book.deliver(reminder,
        allowed: () => lifecycle.allowsAction(generation), now: () => at,
        send: (item) async {
          final token = feedback.beginSend();
          final accepted = await client.send(item, allowed: () => lifecycle.allowsAction(generation));
          feedback.completeSend(token, allowed: lifecycle.allowsAction(generation),
            error: accepted ? null : 'denied');
          return accepted;
        });
      final pending = deliver(action);
      await started.future;
      lifecycle..setForeground(false)..setForeground(true);
      reply.complete(response);
      final accepted = response == 'accepted';
      expect(await pending, accepted);
      expect(feedback.sendError, 'visible');
      expect(book.receiptCount, accepted ? 1 : 0);
      expect(await deliver(lifecycle.actionGeneration), !accepted);
      expect(shows, accepted ? 1 : 2);
      expect(book.receiptCount, 1);
      expect(feedback.sendError, accepted ? 'visible' : null);
    });
  }

  for (final oldResponse in ['accepted', 'unknown']) {
    test('reversed native $oldResponse cannot erase newer denial feedback', () async {
      final feedback = LotteryNotificationFeedback()
        ..permissionError = 'permission'
        ..preferenceError = 'storage';
      final book = LotteryReminderDelivery();
      final replies = {'older': Completer<Object?>(), 'newer': Completer<Object?>()};
      final starts = {'older': Completer<void>(), 'newer': Completer<void>()};
      var shows = 0;
      final client = LotteryNotificationClient(supported: true,
        invoke: (method, args) {
          if (method == 'lotteryNotificationStatus') return Future<Object?>.value('ready');
          shows++;
          final key = args!['key']! as String;
          starts[key]!.complete();
          return replies[key]!.future;
        }, requestPermission: () async => fail('send prompted'));
      Future<bool> deliver(String key) => book.deliver(
        LotteryReminder(key: key, title: 'title', body: 'body'),
        allowed: () => true, now: () => at, send: (item) async {
          final token = feedback.beginSend();
          try {
            final accepted = await client.send(item, allowed: () => true);
            feedback.completeSend(token, allowed: true, error: accepted ? null : 'denied');
            return accepted;
          } catch (_) {
            feedback.completeSend(token, allowed: true, error: 'uncertain');
            rethrow;
          }
        });
      final older = deliver('older');
      // Attach the failure expectation before settling a possibly unknown reply.
      final olderResult = oldResponse == 'accepted'
        ? expectLater(older, completion(true)) : expectLater(older, throwsStateError);
      await starts['older']!.future;
      final newer = deliver('newer');
      await starts['newer']!.future;
      replies['newer']!.complete('denied');
      expect(await newer, false);
      expect(feedback.sendError, 'denied');
      replies['older']!.complete(oldResponse);
      await olderResult;
      expect(feedback.sendError, 'denied');
      expect(feedback.permissionError, 'permission');
      expect(feedback.preferenceError, 'storage');
      expect(book.receiptCount, oldResponse == 'accepted' ? 1 : 0);
      expect(shows, 2);
      if (oldResponse == 'accepted') {
        expect(await deliver('older'), false);
        expect(shows, 2);
        expect(feedback.sendError, 'denied');
      }
    });
  }

  test('failure then accepted clears sending error only', () {
    final feedback = LotteryNotificationFeedback()
      ..permissionError = 'permission'
      ..preferenceError = 'storage';
    expect(feedback.completeSend(feedback.beginSend(), allowed: true, error: 'send'), isTrue);
    expect(feedback.sendError, 'send');
    expect(feedback.completeSend(feedback.beginSend(), allowed: true), isTrue);
    expect(feedback.sendError, isNull);
    expect(feedback.permissionError, 'permission');
    expect(feedback.preferenceError, 'storage');
  });

  test('older success cannot erase newer failure completing first', () {
    final feedback = LotteryNotificationFeedback();
    final older = feedback.beginSend();
    final newer = feedback.beginSend();
    expect(feedback.completeSend(newer, allowed: true, error: 'new failure'), isTrue);
    expect(feedback.completeSend(older, allowed: true), isFalse);
    expect(feedback.sendError, 'new failure');
  });

  test('older false or exception cannot replace newer accepted result', () {
    for (final error in ['not accepted', 'exception']) {
      final feedback = LotteryNotificationFeedback();
      final older = feedback.beginSend();
      final newer = feedback.beginSend();
      expect(feedback.completeSend(newer, allowed: true), isTrue);
      expect(feedback.completeSend(older, allowed: true, error: error), isFalse);
      expect(feedback.sendError, isNull);
    }
  });

  test('old success and failure are ignored while newer attempt is pending', () {
    for (final error in <String?>[null, 'old failure']) {
      final feedback = LotteryNotificationFeedback();
      feedback.completeSend(feedback.beginSend(), allowed: true, error: 'visible');
      final older = feedback.beginSend();
      final newer = feedback.beginSend();
      expect(feedback.completeSend(older, allowed: true, error: error), isFalse);
      expect(feedback.sendError, 'visible');
      expect(feedback.completeSend(newer, allowed: true), isTrue);
      expect(feedback.sendError, isNull);
    }
  });

  test('authorization cleanup permanently invalidates pending results', () {
    final feedback = LotteryNotificationFeedback()
      ..permissionError = 'permission'
      ..preferenceError = 'storage';
    final old = feedback.beginSend();
    feedback.clearForAuthorization();
    expect(feedback.permissionError, isNull);
    expect(feedback.preferenceError, 'storage');
    expect(feedback.completeSend(old, allowed: true, error: 'late'), isFalse);
    expect(feedback.sendError, isNull);
    expect(feedback.completeSend(feedback.beginSend(), allowed: true, error: 'new'), isTrue);
  });

  test('preference cleanup permanently invalidates pending results', () {
    final feedback = LotteryNotificationFeedback()
      ..permissionError = 'permission'
      ..preferenceError = 'storage';
    final old = feedback.beginSend();
    feedback.clearForPreferences();
    expect(feedback.preferenceError, isNull);
    expect(feedback.permissionError, 'permission');
    expect(feedback.completeSend(old, allowed: true, error: 'late'), isFalse);
    expect(feedback.sendError, isNull);
  });

  test('import invalidation preserves feedback but rejects old results', () {
    final feedback = LotteryNotificationFeedback();
    feedback.completeSend(feedback.beginSend(), allowed: true, error: 'visible');
    final old = feedback.beginSend();
    feedback.invalidateSending();
    expect(feedback.completeSend(old, allowed: true), isFalse);
    expect(feedback.completeSend(old, allowed: true, error: 'late'), isFalse);
    expect(feedback.sendError, 'visible');
  });

  test('background resume and dispose cannot revive old UI results', () {
    for (final dispose in [false, true]) {
      final lifecycle = LotteryPageLifecycle();
      final action = lifecycle.actionGeneration;
      final feedback = LotteryNotificationFeedback();
      feedback.completeSend(feedback.beginSend(), allowed: true, error: 'visible');
      final old = feedback.beginSend();
      if (dispose) {
        lifecycle.dispose();
      } else {
        lifecycle.setForeground(false);
      }
      lifecycle.setForeground(true);
      expect(lifecycle.allowsAction(action), isFalse);
      for (final error in <String?>[null, 'late']) {
        expect(feedback.completeSend(old, allowed: lifecycle.allowsAction(action), error: error), isFalse);
        expect(feedback.sendError, 'visible');
      }
      if (!dispose) {
        expect(feedback.completeSend(feedback.beginSend(),
          allowed: lifecycle.allowsAction(lifecycle.actionGeneration)), isTrue);
        expect(feedback.sendError, isNull);
      }
    }
  });

  test('one attempt cannot publish twice and unissued tokens are rejected', () {
    final feedback = LotteryNotificationFeedback();
    expect(feedback.completeSend(0, allowed: true), isFalse);
    expect(feedback.completeSend(999, allowed: true), isFalse);
    final attempt = feedback.beginSend();
    expect(feedback.completeSend(attempt, allowed: true), isTrue);
    expect(feedback.completeSend(attempt, allowed: true, error: 'duplicate'), isFalse);
    expect(feedback.sendError, isNull);
  });
}
