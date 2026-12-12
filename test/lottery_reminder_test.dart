import 'dart:async';
import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:PiliPlus/models_new/live/lottery_activity.dart';
import 'package:PiliPlus/models_new/live/lottery_lifecycle.dart';
import 'package:PiliPlus/models_new/live/lottery_notification_client.dart';
import 'package:PiliPlus/models_new/live/lottery_reminder.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';

void main() {
  final start = DateTime.utc(2026, 12, 11);
  test('live reminders require selected same-stream offline to live evidence', () {
    final state = LotteryLiveReminder();
    LotteryReminder? read(int status, int seconds, {int revision = 1, int room = 10, bool selected = true}) {
      final at = start.add(Duration(seconds: seconds));
      return state.observe(accountRevision: revision, roomId: room,
          observation: LotteryLiveObservation(status, at), now: at, selected: selected);
    }
    expect(read(1, 0), null);
    expect(read(0, 1), null);
    expect(read(1, 2), isNotNull);
    expect(read(1, 2), null);
    expect(read(1, 3), null);
    expect(read(0, 4), null);
    expect(read(1, 5, revision: 2), null);
    expect(read(0, 6), null);
    expect(read(1, 7, room: 20), null);
    expect(read(0, 8), null);
    expect(read(0, 9, selected: false), null);
    expect(read(1, 10), null);
    expect(read(2, 11), null);
    expect(read(1, 12), isNotNull);
    state.reset();
    expect(read(1, 13), null);
  });
  test('missing stale future and reversed observations cannot provide baseline', () {
    for (final bad in <LotteryLiveObservation?>[null,
      LotteryLiveObservation(0, start.subtract(const Duration(minutes: 6))),
      LotteryLiveObservation(0, start.add(const Duration(minutes: 1))),
      LotteryLiveObservation(9, start)]) {
      final state = LotteryLiveReminder();
      state.observe(accountRevision: 1, roomId: 10, observation: bad, now: start, selected: true);
      expect(state.observe(accountRevision: 1, roomId: 10,
        observation: LotteryLiveObservation(1, start), now: start, selected: true), null);
    }
    final state = LotteryLiveReminder();
    state.observe(accountRevision: 1, roomId: 10,
      observation: LotteryLiveObservation(0, start), now: start, selected: true);
    final reversed = start.subtract(const Duration(seconds: 1));
    expect(state.observe(accountRevision: 1, roomId: 10,
      observation: LotteryLiveObservation(1, reversed), now: reversed, selected: true), null);
    expect(state.observe(accountRevision: 1, roomId: 10,
      observation: LotteryLiveObservation(1, start), now: start, selected: true), null);
  });
  test('winner content never substitutes pool for personal prize', () {
    final won = LotteryParticipation(accountId: 123, roomId: 10, lotteryId: 20,
      kind: '天选', prize: '奖池一百份', createdAt: start,
      state: LotteryParticipationState.won, message: '明确 UID 证据');
    expect(LotteryReminder.won(won)!.body, '房间 10 · 奖品待确认');
    final detail = won.update(state: LotteryParticipationState.won, message: '', personalPrize: '电池 × 6');
    expect(LotteryReminder.won(detail)!.body, '房间 10 · 电池 × 6');
    expect(LotteryReminder.won(detail)!.key, LotteryReminder.won(won)!.key);
    expect(LotteryReminder.won(won.update(state: LotteryParticipationState.unknown, message: '')), null);
  });
  test('discovery suppresses recorded intents, ended and unsupported activities', () {
    LiveLottery activity({String kind = '天选', DateTime? endsAt}) => LiveLottery(
      id: 20, kind: kind, prize: '奖池', requirement: '', endsAt: endsAt);
    LotteryReminder? found(LiveLottery item, {bool recorded = false, int account = 123, int room = 10}) =>
      LotteryReminder.found(item, accountId: account, roomId: room, now: start, hasParticipation: recorded);
    final detected = found(activity())!;
    expect(detected.title, '发现天选（尚未参与）');
    expect(found(activity(), recorded: true), null);
    expect(found(activity(endsAt: start)), null);
    expect(found(activity(kind: '未知')), null);
    expect(found(activity(), account: 0), null);
    expect(found(activity(), room: 0), null);
    expect(found(activity(kind: '人气红包'))!.key, isNot(detected.key));
    expect(found(activity(), account: 124)!.key, isNot(detected.key));
    expect(found(activity(), room: 11)!.key, isNot(detected.key));
    expect(found(activity(endsAt: start.add(const Duration(seconds: 1)))), isNotNull);
  });
  const reminder = LotteryReminder(key: 'event', title: 'title', body: 'body');
  test('concurrent delivery reserves key until platform acceptance then deduplicates', () async {
    final book = LotteryReminderDelivery();
    final response = Completer<bool>();
    var sends = 0;
    Future<bool> send(LotteryReminder _) { sends++; return response.future; }
    final pending = book.deliver(reminder, allowed: () => true, now: () => start, send: send);
    expect(await book.deliver(reminder, allowed: () => true, now: () => start, send: send), false);
    response.complete(true);
    expect(await pending, true);
    expect(await book.deliver(reminder, allowed: () => true, now: () => start, send: send), false);
    expect(sends, 1);
    expect(book.receiptCount, 1);
  });
  for (final response in ['accepted', 'cancelled']) {
    test('late show $response after lifecycle cancellation preserves receipt and retry semantics', () async {
      final book = LotteryReminderDelivery();
      final lifecycle = LotteryPageLifecycle();
      final generation = lifecycle.actionGeneration;
      final showReply = Completer<Object?>();
      final showStarted = Completer<void>();
      final calls = <String>[];
      var shows = 0;
      final client = LotteryNotificationClient(supported: true,
        invoke: (method, _) {
          calls.add(method);
          if (method == 'lotteryNotificationStatus') return Future<Object?>.value('ready');
          shows++;
          if (shows == 1) {
            showStarted.complete();
            return showReply.future;
          }
          return Future<Object?>.value('accepted');
        }, requestPermission: () async => fail('delivery must not prompt'));
      Future<bool> deliver(int action) => book.deliver(reminder,
        allowed: () => lifecycle.allowsAction(action), now: () => start,
        send: (item) => client.send(item, allowed: () => lifecycle.allowsAction(action)));
      final pending = deliver(generation);
      await showStarted.future;
      expect(book.receiptCount, 0);
      lifecycle
        ..setForeground(false)
        ..setForeground(true);
      expect(lifecycle.allowsAction(generation), false);
      final freshGeneration = lifecycle.actionGeneration;
      expect(lifecycle.allowsAction(freshGeneration), true);
      // A fresh page action still cannot reuse the in-flight reservation.
      expect(await deliver(freshGeneration), false);
      expect(calls, ['lotteryNotificationStatus', 'lotteryNotificationShow']);
      showReply.complete(response);
      final accepted = response == 'accepted';
      expect(await pending, accepted);
      expect(book.receiptCount, accepted ? 1 : 0);
      // Accepted cannot be undone by cancellation; cancelled is explicitly retryable.
      expect(await deliver(freshGeneration), !accepted);
      expect(book.receiptCount, 1);
      expect(shows, accepted ? 1 : 2);
      expect(calls, accepted
        ? ['lotteryNotificationStatus', 'lotteryNotificationShow']
        : ['lotteryNotificationStatus', 'lotteryNotificationShow',
           'lotteryNotificationStatus', 'lotteryNotificationShow']);
      expect(await deliver(freshGeneration), false);
      expect(book.receiptCount, 1);
      expect(shows, accepted ? 1 : 2);
    });
  }
  test('false exception and disabled delivery leave retry available', () async {
    final book = LotteryReminderDelivery();
    var sends = 0;
    Future<bool> ok(LotteryReminder _) async { sends++; return true; }
    expect(await book.deliver(reminder, allowed: () => false, now: () => start, send: ok), false);
    expect(sends, 0);
    expect(await book.deliver(reminder, allowed: () => true, now: () => start, send: (_) async => false), false);
    await expectLater(book.deliver(reminder, allowed: () => true, now: () => start,
      send: (_) async => throw StateError('platform failed')), throwsStateError);
    expect(book.receiptCount, 0);
    expect(await book.deliver(reminder, allowed: () => true, now: () => start, send: ok), true);
    expect(sends, 1);
  });
  test('pending platform sends are bounded and cancellation rechecks before send', () async {
    final book = LotteryReminderDelivery();
    final response = Completer<bool>();
    final jobs = <Future<bool>>[];
    var sends = 0;
    Future<bool> send(LotteryReminder _) { sends++; return response.future; }
    for (var i = 0; i < LotteryReminderDelivery.maxPending; i++) {
      jobs.add(book.deliver(LotteryReminder(key: '$i', title: '', body: ''),
        allowed: () => true, now: () => start, send: send));
    }
    expect(await book.deliver(reminder, allowed: () => true, now: () => start, send: send), false);
    expect(sends, LotteryReminderDelivery.maxPending);
    response.complete(false);
    expect(await Future.wait(jobs), everyElement(false));
    var checks = 0;
    expect(await book.deliver(reminder, allowed: () => ++checks < 2,
        now: () => start, send: (_) async { fail('cancelled send'); }), false);
    expect(book.receiptCount, 0);
    expect(await book.deliver(reminder, allowed: () => true, now: () => start,
        send: (_) async => true), true);
  });
  test('receipt retention is bounded expires and handles reversed clocks', () async {
    final book = LotteryReminderDelivery();
    var at = start;
    Future<bool> send(LotteryReminder r) => book.deliver(r, allowed: () => true,
        now: () => at, send: (_) async => true);
    for (var i = 0; i < 1000; i++) {
      expect(await send(LotteryReminder(key: '$i', title: '', body: '')), true);
    }
    expect(book.receiptCount, LotteryReminderDelivery.maxReceipts);
    expect(await send(reminder), true);
    expect(await send(reminder), false);
    at = start.add(const Duration(days: 1));
    expect(await send(reminder), true);
    expect(book.receiptCount, 1);
    at = start;
    expect(await send(reminder), true);
    expect(book.receiptCount, 1);
  });
}
