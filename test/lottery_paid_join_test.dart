import 'dart:async';

import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final start = DateTime.utc(2026, 12, 11, 8);
  late DateTime clock;
  late bool active, fresh;
  late int sends, participationWrites, actionWrites;
  late List<String> order;
  late LotterySession session;
  late LotteryActionLedger ledger;
  late LotteryActionPlan plan;
  late LotteryActionGrant grant;
  late LotteryJoinDetail detail;
  Future<void> Function()? onParticipationWrite;
  Future<void> Function()? onActionWrite;
  Future<LotteryJoinDetail> Function()? onPrepare;
  Future<LotteryPaidReceipt> Function(bool Function())? onSend;

  Future<LotteryActionEntry> execute() => session.executePaidJoin(
    ledger: ledger, plan: plan, grant: grant, allowed: () => active,
    ready: () => fresh,
    prepare: () async => onPrepare == null ? detail : await onPrepare!(),
    send: (allowed) async {
      sends++;
      order.add('send');
      expect(allowed(), true);
      expect(participationWrites, 1);
      expect(actionWrites, 1);
      expect(session.busy, true);
      expect(ledger.busy, true);
      return onSend == null ? const LotteryPaidReceipt(joinCode: 0) : await onSend!(allowed);
    },
  );

  setUp(() {
    clock = start;
    active = true;
    fresh = true;
    sends = 0;
    participationWrites = 0;
    actionWrites = 0;
    order = [];
    onParticipationWrite = null;
    onActionWrite = null;
    onPrepare = null;
    onSend = null;
    plan = LotteryActionPlan(accountId: 123, roomId: 200, lotteryId: 300,
      lotteryKind: '天选', targetUid: 42, action: LotteryActionKind.gift,
      endsAt: start.add(const Duration(minutes: 1)), giftId: 7, quantity: 2, unitGold: 50);
    grant = LotteryActionGrant(accountId: 123, runId: 'paid_1', isCurrent: () => active,
      giftLimitGold: 100, totalGold: 100);
    detail = LotteryJoinDetail(roomId: 200, anchorUid: 42, joined: false,
      lottery: LiveLottery(id: 300, kind: '天选', prize: 'award', requirement: 'gift', endsAt: plan.endsAt));
    session = LotterySession(now: () => clock, persist: (_) async {
      participationWrites++;
      order.add('participation');
      await onParticipationWrite?.call();
    });
    ledger = LotteryActionLedger(now: () => clock, write: (_) async {
      actionWrites++;
      order.add('action');
      await onActionWrite?.call();
    });
  });

  test('combined submission saves both intents before one send; join is not charge evidence', () async {
    final result = await execute();
    expect(order, ['action', 'participation', 'send', 'participation', 'action']);
    expect(result.state, LotteryActionState.unknown);
    expect(session.records.single.confirmedJoined, true);
    expect(session.records.single.state, LotteryParticipationState.joined);
    expect(ledger.spentGold(123, 'paid_1'), 100);
    expect(session.busy, false);
    expect(ledger.busy, false);
    await expectLater(execute(), throwsStateError);
    expect(sends, 1);
  });

  test('separate explicit charge evidence may confirm charge', () async {
    onSend = (_) async => const LotteryPaidReceipt(joinCode: 0, chargeConfirmed: true);
    expect((await execute()).state, LotteryActionState.confirmed);
    expect(ledger.spentGold(123, 'paid_1'), 100);
  });

  test('failed action intent write creates no participation and sends nothing', () async {
    onActionWrite = () async => throw StateError('action disk');
    await expectLater(execute(), throwsStateError);
    expect(sends, 0);
    expect(session.records, isEmpty);
    expect(participationWrites, 0);
    expect(ledger.storageFailed, true);
    expect(ledger.spentGold(123, 'paid_1'), 100);
  });

  test('failed participation intent write sends nothing and surfaces storage failure', () async {
    onParticipationWrite = () async => throw StateError('participation disk');
    await expectLater(execute(), throwsStateError);
    expect(sends, 0);
    expect(session.records.single.state, LotteryParticipationState.submitting);
    expect(ledger.entries.single.state, LotteryActionState.unknown);
    expect(ledger.spentGold(123, 'paid_1'), 100);
    onParticipationWrite = null;
    await expectLater(execute(), throwsStateError);
    expect(sends, 0);
  });

  test('restart with only saved action intent cannot create or send another joint request', () async {
    final saved = <String, Object>{'version': 1, 'entries': [LotteryActionEntry(
      plan: plan, runId: 'old_run', createdAt: start,
      state: LotteryActionState.intent).toMap()]};
    ledger = LotteryActionLedger(now: () => clock, saved: saved,
      write: (_) async => fail('must not overwrite existing action intent'));
    expect((await execute()).state, LotteryActionState.unknown);
    expect(session.records, isEmpty);
    expect(sends, 0);
  });

  test('failed participation result save preserves guards and is visible', () async {
    onParticipationWrite = () async {
      if (participationWrites == 2) throw StateError('result disk');
    };
    await expectLater(execute(), throwsStateError);
    expect(sends, 1);
    expect(ledger.entries.single.state, LotteryActionState.unknown);
    expect(session.records.single.confirmedJoined, true);
    expect(ledger.spentGold(123, 'paid_1'), 100);
    await expectLater(execute(), throwsStateError);
    expect(sends, 1);
  });

  test('failed action result save preserves charge budget and joined record', () async {
    onActionWrite = () async {
      if (actionWrites == 2) throw StateError('result disk');
    };
    await expectLater(execute(), throwsStateError);
    expect(sends, 1);
    expect(ledger.storageFailed, true);
    expect(session.records.single.confirmedJoined, true);
    expect(ledger.spentGold(123, 'paid_1'), 100);
  });

  for (final atAction in [true, false]) {
    test('cancel during ${atAction ? 'action' : 'participation'} persistence prevents send', () async {
      if (atAction) {
        onActionWrite = () async { active = false; };
      } else {
        onParticipationWrite = () async { active = false; };
      }
      expect((await execute()).state, LotteryActionState.unknown);
      expect(sends, 0);
      expect(ledger.spentGold(123, 'paid_1'), 100);
      expect(session.records.length, atAction ? 0 : 1);
    });
  }

  test('quote expires during participation save; zero sends and unknown participation', () async {
    onParticipationWrite = () async { fresh = false; };
    await execute();
    expect(sends, 0);
    expect(session.records.single.state, LotteryParticipationState.unknown);
  });

  test('deadline crossed during participation save prevents send', () async {
    onParticipationWrite = () async { clock = plan.endsAt.subtract(const Duration(seconds: 3)); };
    await execute();
    expect(sends, 0);
    expect(session.records.single.state, LotteryParticipationState.unknown);
  });

  test('signing callback sees cancellation and does not deliver; no automatic retry', () async {
    var deliveries = 0;
    onSend = (allowed) async {
      await Future<void>.value();
      active = false;
      if (!allowed()) throw StateError('cancelled during signing');
      deliveries++;
      return const LotteryPaidReceipt(joinCode: 0);
    };
    await execute();
    expect(deliveries, 0);
    expect(session.records.single.state, LotteryParticipationState.unknown);
    active = true;
    await expectLater(execute(), throwsStateError);
    expect(sends, 1);
  });

  test('late response drains under original identities after cancellation', () async {
    onSend = (allowed) async {
      active = false;
      expect(allowed(), false);
      return const LotteryPaidReceipt(joinCode: 0, chargeConfirmed: true);
    };
    final result = await execute();
    expect(result.plan.accountId, 123);
    expect(result.state, LotteryActionState.confirmed);
    expect(session.records.single.accountId, 123);
    expect(session.records.single.confirmedJoined, true);
    expect(participationWrites, 2);
    expect(actionWrites, 2);
  });

  test('unknown receipt retains both unknown states and budget', () async {
    onSend = (_) async => throw StateError('timeout');
    expect((await execute()).state, LotteryActionState.unknown);
    expect(session.records.single.state, LotteryParticipationState.unknown);
    expect(ledger.spentGold(123, 'paid_1'), 100);
  });

  test('shared busy gate covers preparation and final action persistence', () async {
    final prepared = Completer<LotteryJoinDetail>();
    final drained = Completer<void>();
    final draining = Completer<void>();
    onPrepare = () => prepared.future;
    onActionWrite = () async {
      if (actionWrites == 2) {
        draining.complete();
        await drained.future;
      }
    };
    final pending = execute();
    expect(session.busy, true);
    await expectLater(session.clearEnded(), throwsStateError);
    await expectLater(execute(), throwsStateError);
    prepared.complete(detail);
    await draining.future;
    expect(session.busy, true);
    await expectLater(session.clearEnded(), throwsStateError);
    drained.complete();
    await pending;
    expect(session.busy, false);
  });

  test('mismatched room host activity deadline or unknown join state never reserves', () async {
    for (final invalid in [
      LotteryJoinDetail(roomId: 201, anchorUid: 42, joined: false, lottery: detail.lottery),
      LotteryJoinDetail(roomId: 200, anchorUid: 43, joined: false, lottery: detail.lottery),
      LotteryJoinDetail(roomId: 200, anchorUid: 42, joined: null, lottery: detail.lottery),
      LotteryJoinDetail(roomId: 200, anchorUid: 42, joined: true, lottery: detail.lottery),
      LotteryJoinDetail(roomId: 200, anchorUid: 42, joined: false,
        lottery: LiveLottery(id: 301, kind: '天选', prize: '', requirement: '', endsAt: plan.endsAt)),
      LotteryJoinDetail(roomId: 200, anchorUid: 42, joined: false,
        lottery: LiveLottery(id: 300, kind: '天选', prize: '', requirement: '',
          endsAt: plan.endsAt.add(const Duration(seconds: 1)))),
    ]) {
      onPrepare = () async => invalid;
      await expectLater(execute(), throwsStateError);
    }
    expect(actionWrites, 0);
    expect(participationWrites, 0);
    expect(sends, 0);
  });

  test('default grant rejects before preparation and writes', () async {
    grant = LotteryActionGrant(accountId: 123, runId: 'none', isCurrent: () => true);
    onPrepare = () async => fail('unauthorized preparation');
    await expectLater(execute(), throwsStateError);
    expect(order, isEmpty);
  });
}
