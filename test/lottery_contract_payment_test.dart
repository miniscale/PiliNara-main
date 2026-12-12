import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_gift_executor.dart';
import 'package:PiliPlus/models_new/live/lottery_gift_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_gift_policy.dart';
import 'package:PiliPlus/models_new/live/lottery_gift_preflight.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:flutter_test/flutter_test.dart';

// Synthetic transport responses only; no fixture asserts a wire payment contract.
class _PaymentTransport implements LotteryTransport, LotteryGiftTransport {
  _PaymentTransport(this.end);
  final DateTime end;
  Object? response = {'code': 0};
  int count = 2, unit = 50, gift = 7, sends = 0;
  final events = <String>[];

  @override
  Future<Map<String, dynamic>> roomInit(int roomId) async {
    events.add('room');
    return {'room_id': 200, 'uid': 42};
  }

  @override
  Future<Map<String, dynamic>> anchorCheck(int roomId) async {
    events.add('activity');
    return {'id': 300, 'join_type': 1, 'require_type': 0,
      'require_value': 0, 'joined': false, 'gift_id': gift, 'gift_num': count,
      'gift_price': unit, 'cur_gift_num': 0,
      'end_time': end.millisecondsSinceEpoch ~/ 1000};
  }

  @override
  Future<Map<String, dynamic>> readGiftWallet({required bool Function() allowed}) async {
    expect(allowed(), isTrue);
    events.add('wallet');
    return {'gold': 100};
  }

  @override
  Future<Object?> joinAnchorGift(LotteryActionPlan plan, {required bool Function() allowed}) async {
    expect(allowed(), isTrue);
    expect([plan.giftId, plan.quantity, plan.unitGold], [7, 2, 50]);
    sends++;
    events.add('send');
    return response;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected payment request ${invocation.memberName}');
}

void main() {
  final at = DateTime.utc(2026, 12, 12);
  late LotteryGiftTarget target;
  late _PaymentTransport transport;
  late LotteryGiftPreflightGateway preflight;
  late LotteryGiftGateway gateway;
  late LotteryActionGrant grant;
  late LotteryActionLedger ledger;
  late LotterySession session;
  late LotteryGiftExecutor executor;
  late Map<String, Object> savedActions;
  late List<Map<String, Object?>> savedParticipation;

  void connect() {
    executor = LotteryGiftExecutor(session: session, actions: ledger, now: () => at);
  }

  setUp(() {
    target = LotteryGiftTarget(accountId: 123, roomId: 200, lotteryId: 300,
      targetUid: 42, endsAt: at.add(const Duration(minutes: 1)));
    transport = _PaymentTransport(target.endsAt);
    preflight = LotteryGiftPreflightGateway(accountId: 123, transport: transport,
      isCurrent: () => true, now: () => at);
    gateway = LotteryGiftGateway(accountId: 123, transport: transport,
      isCurrent: () => true, now: () => at);
    grant = LotteryActionGrant(accountId: 123, runId: 'payment_contract',
      isCurrent: () => true, giftLimitGold: 100, totalGold: 100);
    savedActions = {};
    savedParticipation = [];
    ledger = LotteryActionLedger(now: () => at, write: (snapshot) async {
      savedActions = snapshot;
      transport.events.add('action');
    });
    session = LotterySession(now: () => at, persist: (rows) async {
      savedParticipation = rows;
      transport.events.add('participation');
    });
    connect();
  });

  Future<LotteryGiftPreflight> observe() => preflight.check(target,
    allowed: () => true, currency: LotteryGiftCurrency.gold);

  Future<LotteryActionEntry> execute(LotteryGiftObservation initial) => executor.join(
    expected: target, initial: initial, grant: grant, allowed: () => true,
    enabled: true, ignoreGift: false,
    readWallet: (allowed) => gateway.wallet(allowed: allowed, currency: LotteryGiftCurrency.gold),
    refresh: (allowed) => preflight.check(target, allowed: allowed, currency: LotteryGiftCurrency.gold),
    send: (plan, allowed) => gateway.submit(plan, allowed: allowed));

  final responses = <String, Object?>{
    'zero without debit details': {'code': 0},
    'legacy accepted code without debit details': {'code': 9100001},
    'explicit failure': {'code': -400, 'message': 'denied'},
    'string zero is not a numeric code': {'code': '0'},
    'nested success cannot override outer error': {'code': -400, 'data': {'code': 0}},
  };
  for (final entry in responses.entries) {
    test('${entry.key}: combined chain reserves budget and restart cannot replay', () async {
      final initial = (await observe()).observation;
      transport.events.clear();
      transport.response = entry.value;
      final result = await execute(initial);
      expect(transport.events, ['wallet', 'room', 'activity', 'action',
        'participation', 'send', 'participation', 'action']);
      expect(result.state, LotteryActionState.unknown);
      expect(ledger.spentGold(123, 'payment_contract'), 100);
      final joined = entry.key == 'zero without debit details';
      expect(session.records.single.confirmedJoined, joined);
      expect(session.records.single.state, joined
        ? LotteryParticipationState.joined : LotteryParticipationState.unknown);
      ledger = LotteryActionLedger(now: () => at, saved: savedActions,
        write: (_) async => fail('restart replay must not write action intent'));
      session = LotterySession(now: () => at,
        records: savedParticipation.map(LotteryParticipation.fromMap),
        persist: (_) async => fail('restart replay must not write participation intent'));
      connect();
      transport.events.clear();
      await expectLater(execute(initial), throwsStateError);
      expect(transport.events, isEmpty);
      expect(transport.sends, 1);
      expect(ledger.entries.single.state, LotteryActionState.unknown);
      expect(ledger.spentGold(123, 'payment_contract'), 100);
    });
  }

  for (final change in ['same total with changed quantity and unit', 'different gift at same total']) {
    test('$change is refused by real preflight to executor chain before intents', () async {
      final initial = (await observe()).observation;
      transport.events.clear();
      if (change == 'same total with changed quantity and unit') {
        transport.count = 1;
        transport.unit = 100;
      } else {
        transport.gift = 8;
      }
      await expectLater(execute(initial), throwsStateError);
      expect(transport.events, ['wallet', 'room', 'activity']);
      expect(transport.sends, 0);
      expect(ledger.entries, isEmpty);
      expect(session.records, isEmpty);
      expect(savedActions, isEmpty);
      expect(savedParticipation, isEmpty);
    });
  }
}
