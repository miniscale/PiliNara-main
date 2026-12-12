import 'dart:async';
import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_gift_executor.dart';
import 'package:PiliPlus/models_new/live/lottery_gift_policy.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final start = DateTime.utc(2026, 12, 11);
  late DateTime clock;
  late bool active;
  late int sends, actionWrites, participationWrites;
  late List<String> order;
  late LotteryGiftTarget target;
  late LotteryGiftObservation initial;
  late LotteryGiftPreflight checked;
  late LotteryGiftBalance balance;
  late LotteryActionGrant grant;
  late LotteryActionLedger actions;
  late LotterySession session;
  late LotteryGiftExecutor executor;
  Future<void> Function()? walletHook, refreshHook, signHook, actionHook, participationHook;
  bool Function()? permission, allowedHook;
  var executorClockThrows = false;

  LotteryGiftObservation observation({LotteryGiftTarget? binding, int giftId = 7,
    int count = 2, int unit = 50, DateTime? at}) => LotteryGiftObservation.parse(
    target: binding ?? target, roomInit: {'room_id': 200, 'uid': 42},
    detail: {'id': 300, 'join_type': 1, 'gift_id': giftId, 'gift_num': count,
      'gift_price': unit, 'cur_gift_num': 0},
    checkedAt: at ?? start, roomCheckedAt: at ?? start,
    currency: LotteryGiftCurrency.gold, joined: false, otherConditionsVerified: true)!;
  LotteryJoinDetail detail({int roomId = 200, int host = 42, bool? joined = false,
    DateTime? end}) => LotteryJoinDetail(roomId: roomId, anchorUid: host, joined: joined,
      lottery: LiveLottery(id: 300, kind: '天选', prize: 'award', requirement: 'gift', endsAt: end ?? target.endsAt));
  LotteryGiftBalance wallet({int gold = 100, int accountId = 123, DateTime? at}) =>
    LotteryGiftBalance.parse({'gold': gold}, accountId: accountId,
      checkedAt: at ?? start, currency: LotteryGiftCurrency.gold)!;

  Future<LotteryActionEntry> execute({bool enabled = true, bool ignoreGift = false}) =>
    executor.join(expected: target, initial: initial, grant: grant, allowed: () => allowedHook?.call() ?? active,
      enabled: enabled, ignoreGift: ignoreGift, readWallet: (allowed) async {
        permission = allowed;
        expect(session.busy, true);
        order.add('wallet');
        await walletHook?.call();
        if (!allowed()) throw StateError('wallet cancelled');
        return balance;
      }, refresh: (allowed) async {
        permission = allowed;
        expect(session.busy, true);
        order.add('refresh');
        await refreshHook?.call();
        if (!allowed()) throw StateError('refresh cancelled');
        return checked;
      }, send: (plan, allowed) async {
        expect(plan.giftId, 7); expect(plan.quantity, 2); expect(plan.unitGold, 50);
        expect(session.busy, true); expect(actions.busy, true);
        permission = allowed;
        await signHook?.call();
        if (!allowed()) throw StateError('sign cancelled');
        sends++; order.add('send');
        return const LotteryPaidReceipt(joinCode: 0);
      });

  setUp(() {
    clock = start; active = true;
    sends = actionWrites = participationWrites = 0;
    order = [];
    walletHook = refreshHook = signHook = actionHook = participationHook = null;
    target = LotteryGiftTarget(accountId: 123, roomId: 200, lotteryId: 300,
      targetUid: 42, endsAt: start.add(const Duration(minutes: 1)));
    initial = observation();
    checked = LotteryGiftPreflight(observation: observation(), detail: detail());
    balance = wallet();
    grant = LotteryActionGrant(accountId: 123, runId: 'executor', isCurrent: () => active,
      giftLimitGold: 100, totalGold: 100);
    actions = LotteryActionLedger(now: () => clock, write: (_) async {
      actionWrites++; order.add('action'); await actionHook?.call();
    });
    session = LotterySession(now: () => clock, persist: (_) async {
      participationWrites++; order.add('participation'); await participationHook?.call();
    });
    permission = allowedHook = null;
    executorClockThrows = false;
    executor = LotteryGiftExecutor(session: session, actions: actions, now: () {
      if (executorClockThrows) throw StateError('clock unavailable');
      return clock;
    });
  });

  void noIntent() {
    expect(sends, 0); expect(actionWrites, 0); expect(participationWrites, 0);
    expect(actions.entries, isEmpty); expect(session.records, isEmpty);
  }

  test('preflight under gate then two intents precede one send; no budget refund', () async {
    final result = await execute();
    expect(order, ['wallet', 'refresh', 'action', 'participation', 'send', 'participation', 'action']);
    expect(result.state, LotteryActionState.unknown);
    expect(session.records.single.confirmedJoined, true);
    expect(actions.spentGold(123, 'executor'), 100);
    await expectLater(execute(), throwsStateError);
    expect(sends, 1);
  });
  test('default disabled and ignore gift never read or create intents', () async {
    await expectLater(executor.join(expected: target, initial: initial, grant: grant,
      allowed: () => true, readWallet: (_) async => fail('wallet'),
      refresh: (_) async => fail('refresh'), send: (_, _) async => fail('send')), throwsStateError);
    await expectLater(execute(enabled: false), throwsStateError);
    await expectLater(execute(ignoreGift: true), throwsStateError);
    expect(order, isEmpty); noIntent();
  });
  test('initial stale future and revoked grant stop before reads', () async {
    clock = start.add(const Duration(milliseconds: 10001));
    await expectLater(execute(), throwsStateError);
    clock = start.subtract(const Duration(milliseconds: 1));
    await expectLater(execute(), throwsStateError);
    clock = start; active = false;
    await expectLater(execute(), throwsStateError);
    expect(order, isEmpty); noIntent();
  });
  test('changed quote fields all refuse without durable intent', () async {
    for (final changed in [observation(giftId: 8), observation(count: 1), observation(unit: 49)]) {
      checked = LotteryGiftPreflight(observation: changed, detail: detail());
      await expectLater(execute(), throwsStateError);
      noIntent();
    }
  });
  test('wallet account balance and stale observation cannot pass preflight', () async {
    for (final invalid in [wallet(gold: 99), wallet(accountId: 124),
      wallet(at: start.subtract(const Duration(seconds: 11)))]) {
      balance = invalid;
      await expectLater(execute(), throwsStateError); noIntent();
    }
    balance = wallet();
    checked = LotteryGiftPreflight(observation: observation(at: start.add(const Duration(seconds: 1))), detail: detail());
    await expectLater(execute(), throwsStateError); noIntent();
  });
  test('real detail identity joined state and exact deadline bind before intents', () async {
    for (final invalid in [detail(roomId: 201), detail(host: 43), detail(joined: true),
      detail(joined: null), detail(end: target.endsAt.add(const Duration(seconds: 1)))]) {
      checked = LotteryGiftPreflight(observation: observation(), detail: invalid);
      await expectLater(execute(), throwsStateError); noIntent();
    }
  });
  test('wallet await cancellation releases gate without continuing preflight', () async {
    walletHook = () async { active = false; };
    await expectLater(execute(), throwsStateError);
    expect(order, ['wallet']); expect(session.busy, false); noIntent();
  });
  test('refresh await expiry stops before writes', () async {
    refreshHook = () async { clock = start.add(const Duration(milliseconds: 10001)); };
    await expectLater(execute(), throwsStateError);
    expect(order, ['wallet', 'refresh']); noIntent();
  });
  test('failed wallet read propagates and never creates durable intents', () async {
    walletHook = () async => throw StateError('wallet timeout');
    await expectLater(execute(), throwsStateError);
    noIntent(); expect(session.busy, false);
  });
  test('action save consuming evidence lifetime keeps budget with zero sends', () async {
    actionHook = () async { clock = start.add(const Duration(milliseconds: 10001)); };
    expect((await execute()).state, LotteryActionState.unknown);
    expect(sends, 0); expect(participationWrites, 0);
    expect(actions.entries.length, 1); expect(actions.spentGold(123, 'executor'), 100);
  });
  test('participation save expiry preserves both intents and never dispatches', () async {
    participationHook = () async { clock = start.add(const Duration(milliseconds: 10001)); };
    final result = await execute();
    expect(sends, 0); expect(result.state, LotteryActionState.unknown);
    expect(session.records.single.state, LotteryParticipationState.unknown);
    expect(actions.spentGold(123, 'executor'), 100);
  });
  test('signature delay rechecks snapshot freshness without ledger busy false rejection', () async {
    signHook = () async { clock = start.add(const Duration(seconds: 10)); };
    expect((await execute()).state, LotteryActionState.unknown);
    expect(sends, 1); // inclusive 10 second age, despite ledger busy + its own intent
  });
  test('signature expiry or revocation keeps dual barriers and sends zero requests', () async {
    signHook = () async { clock = start.add(const Duration(milliseconds: 10001)); };
    final result = await execute();
    expect(sends, 0); expect(result.state, LotteryActionState.unknown);
    expect(session.records.single.state, LotteryParticipationState.unknown);
    expect(actions.spentGold(123, 'executor'), 100);
  });
  test('wallet freshness cannot be renewed by a newer activity refresh', () async {
    balance = wallet(at: start.subtract(const Duration(seconds: 9)));
    refreshHook = () async { clock = start.add(const Duration(seconds: 2)); };
    await expectLater(execute(), throwsStateError);
    noIntent();
  });
  test('signature revocation keeps two intents without dispatch', () async {
    signHook = () async { active = false; };
    expect((await execute()).state, LotteryActionState.unknown);
    expect(sends, 0); expect(session.records.single.confirmedJoined, false);
    expect(actions.spentGold(123, 'executor'), 100);
  });
  test('failed participation intent surfaces storage error through executor', () async {
    participationHook = () async => throw StateError('disk');
    await expectLater(execute(), throwsStateError);
    expect(sends, 0); expect(actions.spentGold(123, 'executor'), 100);
    expect(session.records.single.state, LotteryParticipationState.submitting);
    expect(session.busy, false);
  });
  for (final stage in ['wallet', 'refresh', 'action', 'participation', 'send']) {
    for (final failure in ['rollback', 'expired', 'revoked', 'throwing clock']) {
      test('$stage observed $failure cannot recover in the same gift execution', () async {
        var interrupted = false;
        bool? acceptedBeforeFailure, rejected, recovered;
        Future<void> interrupt() async {
          if (interrupted) return;
          interrupted = true;
          clock = start.add(const Duration(seconds: 9));
          acceptedBeforeFailure = permission!();
          if (failure == 'rollback') {
            clock = start.add(const Duration(seconds: 1));
          } else if (failure == 'expired') {
            clock = start.add(const Duration(milliseconds: 10001));
          } else if (failure == 'revoked') {
            active = false;
          } else {
            executorClockThrows = true;
          }
          rejected = permission!();
          clock = start.add(const Duration(seconds: 9));
          active = true;
          executorClockThrows = false;
          recovered = permission!();
        }
        switch (stage) {
          case 'wallet': walletHook = interrupt;
          case 'refresh': refreshHook = interrupt;
          case 'action': actionHook = interrupt;
          case 'participation': participationHook = interrupt;
          case 'send': signHook = interrupt;
        }
        if (stage == 'wallet' || stage == 'refresh') {
          await expectLater(execute(), throwsStateError);
          noIntent();
        } else {
          expect((await execute()).state, LotteryActionState.unknown);
          expect(sends, 0);
          expect(actions.spentGold(123, 'executor'), 100);
          expect(session.records.length, stage == 'action' ? 0 : 1);
        }
        expect(acceptedBeforeFailure, true);
        expect(rejected, false, reason: '$stage must reject $failure');
        expect(recovered, false, reason: '$stage must latch $failure');
        expect(session.busy, false);
      });
    }
  }
  for (final innerFails in [false, true]) {
    test('reentrant allowed preserves inner clock history and failure latch ($innerFails)', () async {
      bool? inner, outer, recovered;
      walletHook = () async {
        allowedHook = () {
          allowedHook = null; // Exactly one nested permission check.
          clock = start.add(Duration(seconds: innerFails ? 11 : 9));
          inner = permission!();
          clock = start.add(const Duration(seconds: 1));
          return true;
        };
        outer = permission!();
        clock = start.add(const Duration(seconds: 9));
        recovered = permission!();
      };
      await expectLater(execute(), throwsStateError);
      expect(inner, !innerFails);
      expect(outer, false);
      expect(recovered, false);
      noIntent();
    });
  }
  test('normal increasing samples across every wait preserve inclusive ten seconds', () async {
    var seconds = 0;
    Future<void> advance() async {
      if (sends > 0) return;
      clock = start.add(Duration(seconds: ++seconds));
      expect(permission!(), true);
    }
    walletHook = refreshHook = actionHook = participationHook = advance;
    signHook = () async {
      clock = start.add(const Duration(seconds: 10));
      expect(permission!(), true);
    };
    await execute();
    expect(sends, 1);
  });

  test('shared session lock spans wallet await and prevents concurrent executor', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    walletHook = () { entered.complete(); return release.future; };
    final pending = execute();
    await entered.future;
    expect(session.busy, true);
    await expectLater(execute(), throwsStateError);
    expect(order, ['wallet']);
    release.complete();
    await pending;
    expect(sends, 1); expect(session.busy, false);
  });
}
