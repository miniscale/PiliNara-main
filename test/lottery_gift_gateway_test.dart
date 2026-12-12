import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_gift_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_gift_policy.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:flutter_test/flutter_test.dart';

class _Transport implements LotteryGiftTransport {
  Map<String, dynamic> balance = {'gold': 100};
  Object? receipt = {'code': 0};
  int reads = 0, sends = 0;
  Future<void> Function()? onRead, onSend;
  @override
  Future<Map<String, dynamic>> readGiftWallet({required bool Function() allowed}) async {
    reads++;
    await onRead?.call();
    return balance;
  }
  @override
  Future<Object?> joinAnchorGift(LotteryActionPlan plan, {required bool Function() allowed}) async {
    sends++;
    expect(allowed(), true);
    await onSend?.call();
    return receipt;
  }
}

void main() {
  final start = DateTime.utc(2026, 12, 11);
  late DateTime clock;
  late bool current, active;
  late _Transport transport;
  late LotteryGiftGateway gateway;
  late LotteryActionPlan plan;
  setUp(() {
    clock = start;
    current = active = true;
    transport = _Transport();
    gateway = LotteryGiftGateway(accountId: 123, transport: transport,
      isCurrent: () => current, now: () => clock);
    plan = LotteryActionPlan(accountId: 123, roomId: 200, lotteryId: 300,
      lotteryKind: '天选', targetUid: 42, action: LotteryActionKind.gift,
      endsAt: start.add(const Duration(minutes: 1)), giftId: 7, quantity: 2, unitGold: 50);
  });
  Future<LotteryGiftBalance> wallet() => gateway.wallet(allowed: () => active,
    currency: LotteryGiftCurrency.gold);

  test('wallet defaults unknown; explicit currency binds integer amount and request start', () async {
    await expectLater(gateway.wallet(allowed: () => active), throwsStateError);
    transport.onRead = () async { clock = start.add(const Duration(seconds: 2)); };
    final balance = await wallet();
    expect(balance.accountId, 123);
    expect(balance.gold, 100);
    expect(balance.checkedAt, start);
    expect(balance.currency, LotteryGiftCurrency.gold);
  });
  test('wallet refuses malformed fractional negative and unsafe balances', () async {
    for (final value in <Object?>[null, -1, 0.5, true, '1.0', '1e2', 9007199254740992]) {
      transport.balance = {'gold': value};
      await expectLater(wallet(), throwsStateError);
    }
    for (final value in <Object>[0, '0', 100, '100', 9007199254740991]) {
      transport.balance = {'gold': value};
      expect((await wallet()).gold, int.parse('$value'));
    }
  });
  test('wallet refuses cancellation and account replacement before and after await', () async {
    active = false;
    await expectLater(wallet(), throwsStateError);
    expect(transport.reads, 0);
    active = true; current = false;
    await expectLater(wallet(), throwsStateError);
    expect(transport.reads, 0);
    current = true;
    transport.onRead = () async { current = false; };
    await expectLater(wallet(), throwsStateError);
    current = true;
    transport.onRead = () async { active = false; };
    await expectLater(wallet(), throwsStateError);
  });
  test('wallet age includes transport latency; rollback rejected and ten seconds allowed', () async {
    transport.onRead = () async { clock = start.add(const Duration(seconds: 10)); };
    expect((await wallet()).checkedAt, start);
    clock = start;
    transport.onRead = () async { clock = start.add(const Duration(milliseconds: 10001)); };
    await expectLater(wallet(), throwsStateError);
    clock = start;
    transport.onRead = () async { clock = start.subtract(const Duration(milliseconds: 1)); };
    await expectLater(wallet(), throwsStateError);
  });
  test('wallet unsupported currencies and throwing authorization fail closed', () async {
    for (final currency in [LotteryGiftCurrency.unknown, LotteryGiftCurrency.silver, LotteryGiftCurrency.bag]) {
      await expectLater(gateway.wallet(allowed: () => true, currency: currency), throwsStateError);
    }
    await expectLater(gateway.wallet(allowed: () => throw StateError('lease')), throwsStateError);
  });
  test('raw participation result never establishes charge evidence', () async {
    for (final code in [0, 9100001]) {
      transport.receipt = {'code': code, 'chargeConfirmed': true, 'gold': 100};
      final receipt = await gateway.submit(plan, allowed: () => active);
      expect(receipt.joinCode, code);
      expect(receipt.chargeConfirmed, false);
    }
    for (final raw in <Object?>[null, [], {}, {'code': '0'}, {'code': 0.5}, {'code': -400}]) {
      transport.receipt = raw;
      final receipt = await gateway.submit(plan, allowed: () => active);
      expect(receipt.joinCode, isNull);
      expect(receipt.chargeConfirmed, false);
    }
  });
  test('submit checks account identity permission deadline and plan shape before send', () async {
    active = false;
    await expectLater(gateway.submit(plan, allowed: () => active), throwsStateError);
    active = true; current = false;
    await expectLater(gateway.submit(plan, allowed: () => active), throwsStateError);
    current = true; clock = plan.endsAt.subtract(const Duration(seconds: 3));
    await expectLater(gateway.submit(plan, allowed: () => active), throwsStateError);
    clock = start;
    final wrong = LotteryGiftGateway(accountId: 124, transport: transport,
      isCurrent: () => true, now: () => clock);
    await expectLater(wrong.submit(plan, allowed: () => true), throwsStateError);
    final follow = LotteryActionPlan(accountId: 123, roomId: 200, lotteryId: 300,
      lotteryKind: '天选', targetUid: 42, action: LotteryActionKind.follow, endsAt: plan.endsAt);
    await expectLater(gateway.submit(follow, allowed: () => true), throwsStateError);
    expect(transport.sends, 0);
  });
  test('transport error propagates without retry or fallback request', () async {
    transport.onSend = () async => throw StateError('offline timeout');
    await expectLater(gateway.submit(plan, allowed: () => active), throwsStateError);
    expect(transport.sends, 1);
    expect(transport.reads, 0);
  });
  test('late receipt survives cancellation for the original coordinator to drain', () async {
    transport.onSend = () async { active = current = false; };
    final receipt = await gateway.submit(plan, allowed: () => active);
    expect(receipt.joinCode, 0);
    expect(receipt.chargeConfirmed, false);
    expect(transport.sends, 1);
  });
  test('gateway plus coordinator persists two intents and retains unknown charge budget', () async {
    final order = <String>[];
    final session = LotterySession(now: () => clock, persist: (_) async { order.add('participation'); });
    final ledger = LotteryActionLedger(now: () => clock, write: (_) async { order.add('action'); });
    final grant = LotteryActionGrant(accountId: 123, runId: 'gateway', isCurrent: () => active,
      giftLimitGold: 100, totalGold: 100);
    transport.onSend = () async { order.add('send'); active = current = false; };
    Future<LotteryActionEntry> execute() => session.executePaidJoin(ledger: ledger,
      plan: plan, grant: grant, allowed: () => active, ready: () => true,
      prepare: () async => LotteryJoinDetail(roomId: 200, anchorUid: 42, joined: false,
        lottery: LiveLottery(id: 300, kind: '天选', prize: 'award', requirement: 'gift', endsAt: plan.endsAt)),
      send: (allowed) => gateway.submit(plan, allowed: allowed));
    final result = await execute();
    expect(order, ['action', 'participation', 'send', 'participation', 'action']);
    expect(result.state, LotteryActionState.unknown);
    expect(ledger.spentGold(123, 'gateway'), 100);
    expect(session.records.single.confirmedJoined, true);
    active = current = true;
    await expectLater(execute(), throwsStateError);
    expect(transport.sends, 1);
  });
}
