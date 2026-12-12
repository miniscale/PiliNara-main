import 'dart:async';

import 'package:PiliPlus/models_new/live/lottery_lifecycle.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('resuming allows new work without reviving pre-background work', () {
    final lifecycle = LotteryPageLifecycle();
    final action = lifecycle.actionGeneration;
    final query = lifecycle.refreshGeneration;
    expect(lifecycle.allowsAction(action), isTrue);
    expect(lifecycle.allowsRefresh(query), isTrue);
    lifecycle.setForeground(false);
    expect(lifecycle.allowsAction(action), isFalse);
    expect(lifecycle.allowsRefresh(query), isFalse);
    lifecycle.setForeground(true);
    expect(lifecycle.allowsAction(action), isFalse);
    expect(lifecycle.allowsRefresh(query), isFalse);
    expect(lifecycle.allowsAction(lifecycle.actionGeneration), isTrue);
    expect(lifecycle.allowsRefresh(lifecycle.refreshGeneration), isTrue);
  });

  test('monitoring changes invalidate queries but preserve manual actions', () {
    final lifecycle = LotteryPageLifecycle();
    final action = lifecycle.actionGeneration;
    final query = lifecycle.refreshGeneration;
    lifecycle.invalidateRefresh();
    lifecycle.invalidateRefresh();
    expect(lifecycle.allowsRefresh(query), isFalse);
    expect(lifecycle.allowsRefresh(lifecycle.refreshGeneration), isTrue);
    expect(lifecycle.allowsAction(action), isTrue);
  });

  test('late results stay cancelled after a background and resume cycle', () async {
    final lifecycle = LotteryPageLifecycle();
    final action = lifecycle.actionGeneration;
    final query = lifecycle.refreshGeneration;
    final response = Completer<void>();
    var applied = 0;
    Future<void> receiveAction() async {
      await response.future;
      if (lifecycle.allowsAction(action)) applied++;
    }
    Future<void> receiveQuery() async {
      await response.future;
      if (lifecycle.allowsRefresh(query)) applied++;
    }
    final pending = [receiveAction(), receiveQuery()];
    lifecycle.setForeground(false);
    lifecycle.setForeground(true);
    response.complete();
    await Future.wait(pending);
    expect(applied, 0);
  });

  test('dispose permanently blocks work even after resume notifications', () {
    final lifecycle = LotteryPageLifecycle();
    final action = lifecycle.actionGeneration;
    final query = lifecycle.refreshGeneration;
    lifecycle.dispose();
    lifecycle.setForeground(true);
    lifecycle.invalidateRefresh();
    expect(lifecycle.foreground, isFalse);
    expect(lifecycle.allowsAction(action), isFalse);
    expect(lifecycle.allowsRefresh(query), isFalse);
    expect(lifecycle.allowsAction(lifecycle.actionGeneration), isFalse);
    expect(lifecycle.allowsRefresh(lifecycle.refreshGeneration), isFalse);
  });
}
