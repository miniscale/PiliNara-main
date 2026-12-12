import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_gift_policy.dart';
import 'package:flutter_test/flutter_test.dart';

final _at = DateTime.utc(2026, 12, 11, 8);
final _end = _at.add(const Duration(minutes: 1));
const _policy = LotteryGiftPolicy();

LotteryGiftTarget _target({int account = 123, int room = 200, int lottery = 1,
  int host = 42, String kind = '天选', DateTime? end}) => LotteryGiftTarget(
    accountId: account, roomId: room, lotteryId: lottery, targetUid: host,
    kind: kind, endsAt: end ?? _end);

Map<String, Object?> _detail() => {'id': 1, 'join_type': 1,
  'gift_id': 9, 'gift_num': 2, 'gift_price': 50, 'cur_gift_num': 0};
Map<String, Object?> _room() => {'room_id': 200, 'uid': 42};

LotteryGiftObservation? _observe({LotteryGiftTarget? target,
  Map? room, Map? detail, DateTime? at, DateTime? roomAt,
  LotteryGiftCurrency currency = LotteryGiftCurrency.gold,
  bool? joined = false, bool conditions = true}) => LotteryGiftObservation.parse(
    target: target ?? _target(), roomInit: room ?? _room(), detail: detail ?? _detail(),
    checkedAt: at ?? _at, roomCheckedAt: roomAt ?? _at, currency: currency,
    joined: joined, otherConditionsVerified: conditions);

LotteryGiftBalance? _balance({Object? gold = 1000, int account = 123,
  DateTime? at, LotteryGiftCurrency currency = LotteryGiftCurrency.gold}) =>
    LotteryGiftBalance.parse({'gold': gold}, accountId: account,
      checkedAt: at ?? _at, currency: currency);

LotteryActionGrant _grant({int account = 123, String run = 'run_1',
  int limit = 1000, int total = 1000, bool Function()? current}) =>
    LotteryActionGrant(accountId: account, runId: run, isCurrent: current ?? () => true,
      giftLimitGold: limit, totalGold: total);

LotteryActionPlan _plan({int account = 123, int lottery = 1, int host = 42,
  int gift = 9, int quantity = 2, int unit = 50}) => LotteryActionPlan(
    accountId: account, roomId: 200, lotteryId: lottery, targetUid: host,
    lotteryKind: '天选', action: LotteryActionKind.gift, endsAt: _end,
    giftId: gift, quantity: quantity, unitGold: unit);

LotteryActionEntry _entry({LotteryActionState state = LotteryActionState.unknown,
  String run = 'run_1', int account = 123, int lottery = 2, int unit = 50}) =>
    LotteryActionEntry(plan: _plan(account: account, lottery: lottery, unit: unit),
      runId: run, createdAt: _at, state: state);

LotteryActionLedger _ledger([List<LotteryActionEntry> entries = const []]) =>
    LotteryActionLedger(now: () => _at, write: (_) async => fail('preflight must not write'),
      saved: {'version': 1, 'entries': [for (final entry in entries) entry.toMap()]});

class _Fixture {
  LotteryGiftTarget target = _target();
  LotteryGiftObservation? initial = _observe();
  LotteryGiftObservation? refreshed = _observe();
  LotteryGiftBalance? balance = _balance();
  LotteryActionGrant grant = _grant();
  LotteryActionLedger ledger = _ledger();
  DateTime now = _at;
  LotteryGiftDecision decide({bool enabled = true, bool ignoreGift = false}) =>
      _policy.evaluate(expected: target, initial: initial, refreshed: refreshed,
        balance: balance, grant: grant, ledger: ledger, now: now,
        enabled: enabled, ignoreGift: ignoreGift);
}

void main() {
  test('quote targets compare deadline instants across local and UTC representations', () {
    final target = _target();
    final local = _target(end: _end.toLocal());
    expect(target.same(local), isTrue);
    expect(_observe()!.sameQuote(_observe(target: local)!), isTrue);
    final fixture = _Fixture()..refreshed = _observe(target: local);
    expect(fixture.decide().allowed, isTrue);
    expect(target.same(_target(end: _end.add(const Duration(seconds: 1)))), isFalse);
  });
  test('decimal limit parses exact hundredths without rounding or truncation', () {
    for (final pair in {'0': 0, '0.00': 0, '0.01': 1, '0.1': 10, '1': 100,
      '1.10': 110, '9.99': 999, '10': 1000, '10.00': 1000}.entries) {
      expect(LotteryGiftPolicy.parseLimit(pair.key), pair.value, reason: pair.key);
    }
    for (final value in ['', ' ', '.01', '01', '1.', '-1', '+1', '1e0', '0x1',
      '1.001', '0.009', '10.01', '11', '99', '100', 'NaN', 'Infinity',
      ' 1', '1 ', '1\n', '１', '1,00', '999999999999999999999999999999']) {
      expect(LotteryGiftPolicy.parseLimit(value), isNull, reason: value);
    }
  });

  test('default currency joined state and other requirements never grant permission', () {
    expect(LotteryGiftObservation.parse(target: _target(), roomInit: _room(),
      detail: _detail(), checkedAt: _at, roomCheckedAt: _at), isNull);
    expect(_observe(currency: LotteryGiftCurrency.unknown), isNull);
    expect(_observe(joined: null), isNull);
    expect(_observe(joined: true), isNull);
    expect(_observe(conditions: false), isNull);
    expect(LotteryGiftBalance.parse({'gold': 1000}, accountId: 123, checkedAt: _at), isNull);
    for (final currency in LotteryGiftCurrency.values) {
      expect(_observe(currency: currency) != null, currency == LotteryGiftCurrency.gold);
      expect(_balance(currency: currency) != null, currency == LotteryGiftCurrency.gold);
    }
  });

  test('strict integer fields accept digits but not doubles negatives malformed or unsafe values', () {
    final strings = _detail().map((key, value) => MapEntry(key, value.toString()));
    expect(_observe(detail: strings), isNotNull);
    for (final key in ['id', 'join_type', 'gift_id', 'gift_num', 'gift_price', 'cur_gift_num']) {
      for (final bad in <Object?>[null, true, -1, 1.0, 1.5, double.nan, double.infinity,
        '', ' 1', '1 ', '1\n', '1.0', '1e0', '-1', '+1', '9007199254740992',
        9007199254740992, 9223372036854775807, '99999999999999999999999999999']) {
        expect(_observe(detail: {..._detail(), key: bad}), isNull, reason: '$key=$bad');
      }
    }
  });

  test('each missing required identity price quantity or already-sent count is unknown', () {
    for (final key in _detail().keys) {
      final detail = _detail()..remove(key);
      expect(_observe(detail: detail), isNull, reason: key);
    }
    for (final key in _room().keys) {
      final room = _room()..remove(key);
      expect(_observe(room: room), isNull, reason: key);
    }
    expect(_observe(detail: {'giftId': 9, 'giftNum': 2, 'giftPrice': 50,
      'id': 1, 'joinType': 1, 'curGiftNum': 0}), isNull);
    expect(_observe(detail: {..._detail(), 'gift_price': null, 'award_price': 50,
      'total_price': 100, 'giftPrice': 50}), isNull);
  });

  test('room_init canonical aliases must agree and detail uid is not a host identity', () {
    expect(_observe(room: {'roomid': '200', 'ruid': '42'}), isNotNull);
    expect(_observe(room: {'real_room_id': 200, 'anchor_uid': 42}), isNotNull);
    expect(_observe(room: {..._room(), 'roomid': 201}), isNull);
    expect(_observe(room: {..._room(), 'real_room_id': null}), isNull);
    expect(_observe(room: {..._room(), 'anchor_uid': 43}), isNull);
    expect(_observe(room: {'room_id': 200}, detail: {..._detail(), 'uid': 42}), isNull);
    expect(_observe(detail: {..._detail(), 'uid': 123}), isNotNull);
    for (final pair in {'room_id': 201, 'roomid': 201, 'real_room_id': 201,
      'ruid': 43, 'anchor_uid': 43}.entries) {
      expect(_observe(detail: {..._detail(), pair.key: pair.value}), isNull);
    }
  });

  test('conflicting aliases cannot be hidden by canonical gift fields', () {
    for (final pair in {'giftId': 10, 'giftNum': 3, 'giftPrice': 51,
      'joinType': 0, 'curGiftNum': 1}.entries) {
      expect(_observe(detail: {..._detail(), pair.key: pair.value}), isNull);
    }
    expect(_observe(detail: {..._detail(), 'giftId': '9', 'giftNum': '2',
      'giftPrice': '50', 'joinType': '1', 'curGiftNum': '0'}), isNotNull);
    expect(_observe(detail: {..._detail(), 'giftNum': null}), isNull);
  });

  test('unknown status or positive sent quantity never produces another gift', () {
    for (final status in <Object?>[0, 1, 2, 3, null, 'bad']) {
      expect(_observe(detail: {..._detail(), 'status': status}), isNull);
    }
    for (final key in ['joined', 'is_join', 'is_joined', 'has_joined', 'join_status']) {
      for (final value in <Object?>[true, 1, '1', 'true', null, 'unknown', 0.0]) {
        expect(_observe(detail: {..._detail(), key: value}), isNull);
      }
      for (final value in <Object?>[false, 0, '0', 'false']) {
        expect(_observe(detail: {..._detail(), key: value}), isNotNull);
      }
    }
    for (final count in [1, 2, 3, 1000]) {
      expect(_observe(detail: {..._detail(), 'cur_gift_num': count}), isNull);
    }
    for (final status in <Object?>[1, 2, 99, null, 'unknown']) {
      expect(_observe(detail: {..._detail(), 'lot_status': status}), isNull);
    }
  });

  test('all activity status aliases must be absent or strictly zero', () {
    expect(_observe(), isNotNull);
    for (final key in ['lot_status', 'lotStatus']) {
      for (final value in <Object?>[1, 2, 99, null, 'unknown', false, 0.0, '0\n']) {
        expect(_observe(detail: {..._detail(), key: value}), isNull, reason: '$key=$value');
        expect(_observe(detail: {..._detail(), 'lot_status': 0, 'lotStatus': 0,
          key: value}), isNull, reason: 'conflict $key=$value');
      }
      for (final value in <Object>[0, '0']) {
        expect(_observe(detail: {..._detail(), key: value}), isNotNull);
      }
    }
    expect(_observe(detail: {..._detail(), 'lot_status': '0', 'lotStatus': 0}), isNotNull);
  });

  test('gift cost is positive and bounded before multiplication including overflow inputs', () {
    for (final pair in <(Object, Object)>[(0, 1), (1, 0), (1001, 1), (1, 1001),
      (2, 501), (1000, 1000), (9007199254740991, 9007199254740991),
      (9223372036854775807, 9223372036854775807)]) {
      expect(_observe(detail: {..._detail(), 'gift_num': pair.$1,
        'gift_price': pair.$2}), isNull);
    }
    for (final pair in [(1, 1000), (1000, 1), (2, 500), (1, 1)]) {
      final observation = _observe(detail: {..._detail(), 'gift_num': pair.$1,
        'gift_price': pair.$2});
      expect(observation, isNotNull);
      expect(observation!.totalGold, pair.$1 * pair.$2);
    }
    expect(_observe(detail: {..._detail(), 'gift_id': 0}), isNull);
    expect(_observe(detail: {..._detail(), 'gift_id': 9007199254740991}), isNotNull);
  });

  test('invalid account real room activity host and unsupported activity types are refused', () {
    for (final bad in [0, -1, 9007199254740992]) {
      for (final target in [_target(account: bad), _target(room: bad),
        _target(lottery: bad), _target(host: bad)]) {
        expect(_observe(target: target), isNull);
      }
      expect(_balance(account: bad), isNull);
    }
    for (final kind in ['人气红包', 'anchor', '', 'unknown']) {
      expect(_observe(target: _target(kind: kind)), isNull);
    }
    expect(_observe(target: _target(end: DateTime.fromMillisecondsSinceEpoch(0))), isNull);
  });

  test('wallet accepts exact nonnegative safe integers only without reward fallback', () {
    for (final value in <Object?>[0, '0', 1000, '1000', 9007199254740991]) {
      expect(_balance(gold: value), isNotNull);
    }
    for (final value in <Object?>[null, -1, 1.0, 1.5, true, double.nan,
      double.infinity, '1.00', ' 1', '1 ', '1\n', '1e3',
      9007199254740992, '9223372036854775808']) {
      expect(_balance(gold: value), isNull);
    }
    expect(LotteryGiftBalance.parse({'balance': 1000, 'total_price': 1000},
      accountId: 123, checkedAt: _at, currency: LotteryGiftCurrency.gold), isNull);
  });

  test('default disabled and ignore filtering dominate complete evidence', () {
    final f = _Fixture();
    expect(_policy.evaluate(expected: f.target, initial: f.initial,
      refreshed: f.refreshed, balance: f.balance, grant: f.grant,
      ledger: f.ledger, now: f.now).reason, 'disabledOrFiltered');
    expect(f.decide(enabled: false).allowed, false);
    expect(f.decide(ignoreGift: true).allowed, false);
  });

  test('ready decision contains exact ledger parameters and has no persistence side effects', () {
    final f = _Fixture();
    final result = f.decide();
    expect(result.reason, 'readyForLedger');
    expect(result.allowed, true);
    expect(result.plan!.toMap(), _plan().toMap());
    expect(result.plan!.gold, 100);
    expect(f.ledger.entries, isEmpty);
    expect(f.ledger.spentGold(123, 'run_1'), 0);
  });

  test('missing initial refreshed quote and wallet fail closed', () {
    expect((_Fixture()..initial = null).decide().reason, 'unknownEvidence');
    expect((_Fixture()..refreshed = null).decide().reason, 'unknownEvidence');
    expect((_Fixture()..balance = null).decide().reason, 'unknownEvidence');
  });

  test('zero limits invalid grants changed account and invalidated generations refuse', () {
    for (final grant in [
      LotteryActionGrant(accountId: 123, runId: 'run_1', isCurrent: () => true),
      _grant(limit: 0), _grant(total: 0), _grant(limit: -1), _grant(total: -1),
      _grant(limit: 1001), _grant(total: 100001), _grant(limit: 99),
      _grant(account: 456), _grant(run: ''), _grant(run: 'bad secret!'),
      _grant(current: () => false), _grant(current: () => throw StateError('revoked'))]) {
      expect((_Fixture()..grant = grant).decide().reason, 'unauthorizedOrZeroBudget');
    }
    var revision = 1;
    final f = _Fixture()..grant = _grant(current: () => revision == 1);
    expect(f.decide().allowed, true);
    revision = 3; // Switching away and back never revives the captured generation.
    expect(f.decide().allowed, false);
  });

  test('refreshed identities and deadline must match captured account room activity and host', () {
    for (final target in [_target(account: 456), _target(room: 201),
      _target(lottery: 2), _target(host: 43),
      _target(end: _end.add(const Duration(seconds: 1)))]) {
      final changed = _observe(target: target,
        room: {'room_id': target.roomId, 'uid': target.targetUid},
        detail: {..._detail(), 'id': target.lotteryId});
      expect(changed, isNotNull);
      expect((_Fixture()..initial = changed).decide().reason, 'identityOrCurrencyChanged');
      expect((_Fixture()..refreshed = changed).decide().reason, 'identityOrCurrencyChanged');
      expect((_Fixture()..target = target).decide().reason, 'identityOrCurrencyChanged');
    }
    expect((_Fixture()..balance = _balance(account: 456)).decide().reason, 'identityOrCurrencyChanged');
  });

  test('gift price quantity or gift identity changes stop even when total cost stays equal', () {
    for (final detail in [
      {..._detail(), 'gift_id': 10}, {..._detail(), 'gift_num': 3},
      {..._detail(), 'gift_price': 49}, {..._detail(), 'gift_num': 1, 'gift_price': 100}]) {
      expect((_Fixture()..refreshed = _observe(detail: detail)).decide().reason, 'quoteChanged');
    }
  });

  test('each room activity and wallet observation expires after ten seconds or in future', () {
    final old = _at.subtract(const Duration(seconds: 10, microseconds: 1));
    final future = _at.add(const Duration(microseconds: 1));
    for (final date in [old, future]) {
      for (final f in [
        _Fixture()..initial = _observe(at: date),
        _Fixture()..initial = _observe(roomAt: date),
        _Fixture()..refreshed = _observe(at: date),
        _Fixture()..refreshed = _observe(roomAt: date),
        _Fixture()..balance = _balance(at: date)]) {
        expect(f.decide().reason, 'staleEvidence');
      }
    }
    final boundary = _at.subtract(const Duration(seconds: 10));
    final f = _Fixture()
      ..initial = _observe(at: boundary, roomAt: boundary)
      ..refreshed = _observe(at: boundary, roomAt: boundary)
      ..balance = _balance(at: boundary);
    expect(f.decide().allowed, true);
  });

  test('older recheck cannot replace a newer initial activity or room observation', () {
    final older = _at.subtract(const Duration(microseconds: 1));
    expect((_Fixture()..refreshed = _observe(at: older)).decide().reason, 'staleEvidence');
    expect((_Fixture()..refreshed = _observe(roomAt: older)).decide().reason, 'staleEvidence');
  });

  test('unknown expired and exactly three-second deadline do not pass', () {
    for (final end in [_at.subtract(const Duration(seconds: 1)), _at,
      _at.add(const Duration(seconds: 3))]) {
      final target = _target(end: end);
      final f = _Fixture()..target = target
        ..initial = _observe(target: target)..refreshed = _observe(target: target);
      expect(f.decide().reason, 'endedOrTooClose');
    }
    final target = _target(end: _at.add(const Duration(seconds: 3, microseconds: 1)));
    final f = _Fixture()..target = target
      ..initial = _observe(target: target)..refreshed = _observe(target: target);
    expect(f.decide().allowed, true);
  });

  test('exact balance and per-action limit pass while one hundredth short fails', () {
    final f = _Fixture()..balance = _balance(gold: 100)..grant = _grant(limit: 100, total: 100);
    expect(f.decide().allowed, true);
    f.balance = _balance(gold: 99);
    expect(f.decide().reason, 'insufficientBalance');
    f.balance = _balance(gold: 0);
    expect(f.decide().reason, 'insufficientBalance');
  });

  test('all persisted gift states reserve budget including intent unknown and rejected', () {
    for (final state in LotteryActionState.values) {
      final f = _Fixture()..ledger = _ledger([_entry(state: state)])
        ..grant = _grant(total: 200);
      expect(f.decide().allowed, true);
      f.grant = _grant(total: 199);
      expect(f.decide().reason, 'runBudget');
      f.grant = _grant(total: 99);
      expect(f.decide().reason, 'runBudget');
    }
  });

  test('existing activity intent blocks changed gift and new run for every state', () {
    for (final state in LotteryActionState.values) {
      final f = _Fixture()..ledger = _ledger([_entry(state: state, lottery: 1)])
        ..grant = _grant(run: 'new_run')
        ..initial = _observe(detail: {..._detail(), 'gift_id': 10, 'gift_price': 10})
        ..refreshed = _observe(detail: {..._detail(), 'gift_id': 10, 'gift_price': 10});
      expect(f.decide().reason, 'existingIntent');
    }
  });

  test('budgets isolate captured account and run without releasing other entries', () {
    final f = _Fixture()..ledger = _ledger([
      _entry(account: 456), _entry(run: 'other_run', lottery: 3)])
      ..grant = _grant(total: 100);
    expect(f.decide().allowed, true);
    expect(f.ledger.entries.length, 2);
  });

  test('maximum safe identities and exact ten-battery plans remain valid', () {
    const maxId = 9007199254740991;
    final target = _target(account: maxId, room: maxId, lottery: maxId, host: maxId);
    for (final pair in [(1000, 1), (1, 1000), (2, 500)]) {
      final quote = _observe(target: target,
        room: {'room_id': maxId, 'uid': maxId},
        detail: {..._detail(), 'id': maxId, 'gift_id': maxId,
          'gift_num': pair.$1, 'gift_price': pair.$2});
      final f = _Fixture()..target = target..initial = quote..refreshed = quote
        ..balance = _balance(account: maxId, gold: 1000)
        ..grant = _grant(account: maxId, limit: 1000, total: 1000);
      final decision = f.decide();
      expect(decision.allowed, true);
      expect(decision.plan!.gold, 1000);
      expect(decision.plan!.quantity, pair.$1);
      expect(decision.plan!.unitGold, pair.$2);
    }
  });

  test('full ledger cannot produce new preflight plans or prune existing entries', () {
    final f = _Fixture()..ledger = _ledger([
      for (var index = 0; index < LotteryActionLedger.capacity; index++)
        _entry(lottery: index + 2),
    ]);
    expect(f.ledger.storageFailed, false);
    expect(f.decide().reason, 'ledgerUnavailable');
    expect(f.ledger.entries.length, LotteryActionLedger.capacity);
  });

  test('damaged ledger refuses plans instead of treating restored budget as empty', () {
    final f = _Fixture()..ledger = LotteryActionLedger(saved: {'version': 9},
      write: (_) async => fail('no write'));
    expect(f.decide().reason, 'ledgerUnavailable');
  });

  test('busy ledger refuses plan under its existing serial gate', () async {
    final f = _Fixture();
    LotteryGiftDecision? duringSave;
    f.ledger = LotteryActionLedger(now: () => _at, write: (_) async {
      duringSave = f.decide();
    });
    await f.ledger.execute(plan: _plan(lottery: 2), grant: _grant(),
      allowed: () => true, send: (_) async => LotteryActionState.confirmed);
    expect(duringSave!.reason, 'ledgerUnavailable');
    expect(f.decide().allowed, true);
  });
}
