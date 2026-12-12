import 'dart:async';
import 'dart:typed_data';
import 'dart:io' show HttpOverrides;
import 'package:cookie_jar/cookie_jar.dart';
import 'package:PiliPlus/http/lottery_dispatch_guard.dart';
import 'package:PiliPlus/utils/accounts/account_manager/account_mgr.dart';
import 'package:PiliPlus/models_new/live/lottery_diagnostics.dart';
import 'dart:convert';

import 'package:PiliPlus/http/live_lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/http/retry_interceptor.dart';
import 'package:PiliPlus/models/common/account_type.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

class _CookieGate extends DefaultCookieJar {
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<List<Cookie>> loadForRequest(Uri uri) async {
    entered.complete();
    await release.future;
    return super.loadForRequest(uri);
  }
}

class _DispatchAdapter implements HttpClientAdapter {
  int sends = 0;
  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    sends++;
    return ResponseBody.fromString('{"code":0}', 200,
      headers: {'content-type': ['application/json']});
  }
  @override
  void close({bool force = false}) {}
}

class _Transport {
  Object? body = {'code': 0, 'data': <String, dynamic>{}};
  final calls = <({String method, String url, Map<String, dynamic>? query,
    Map<String, dynamic>? data, Options options})>[];

  Future<Response<dynamic>> request(
    String method,
    String url, {
    Map<String, dynamic>? queryParameters,
    Map<String, dynamic>? data,
    required Options options,
  }) async {
    calls.add((method: method, url: url, query: queryParameters,
      data: data, options: options));
    return Response<dynamic>(data: body, requestOptions: RequestOptions(path: url));
  }
}

LoginAccount _account({String mid = '123', String csrf = 'csrf'}) => LoginAccount(
  BiliCookieJar.fromJson({'DedeUserID': mid, 'bili_jct': csrf}), null, null,
);

void main() {
  // Flutter's test binding blocks real HTTP even if account initialization
  // tries to refresh the anonymous fingerprint in the background.
  // Read from the root zone so a caller's zoned override is not promoted to
  // global state when restoring the binding's process-wide HTTP override.
  final previousHttpOverrides = Zone.root.run(() => HttpOverrides.current);
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(() => HttpOverrides.global = previousHttpOverrides);
  late Account previous;
  late LoginAccount account;
  late _Transport transport;
  late LiveLotteryHttp http;
  late List<Map<String, Object>> signedInputs;

  setUp(() {
    previous = Accounts.main;
    account = _account();
    Accounts.accountMode[AccountType.main.index] = account;
    transport = _Transport();
    signedInputs = [];
    http = LiveLotteryHttp(
      account: account,
      request: transport.request,
      sign: (params) async {
        signedInputs.add(Map.of(params));
        return {'wts': 1, 'w_rid': 'offline-signature'};
      },
    );
  });

  tearDown(() => Accounts.accountMode[AccountType.main.index] = previous);

  test('all GET routes capture account and disable retry and redirects', () async {
    await http.anchorCheck(10);
    await http.redPocketInfo(10, 20);
    await http.roomInit(10);
    await http.redPocketWinners(20);
    await http.anchorAwardRecord();
    await http.anchorAwardRecord(page: 2);
    expect(transport.calls.map((call) => Uri.parse(call.url).path), [
      '/xlive/lottery-interface/v1/Anchor/Check',
      '/xlive/lottery-interface/v1/popularityRedPocket/RedPocketGetInfo',
      '/room/v1/Room/room_init',
      '/xlive/lottery-interface/v1/popularityRedPocket/RedPocketGetWinners',
      '/xlive/lottery-interface/v1/Anchor/AwardRecord',
      '/xlive/lottery-interface/v1/Anchor/AwardRecord',
    ]);
    expect(transport.calls[0].query!['roomid'], 10);
    expect(transport.calls[0].query!['_'], isA<int>());
    expect(transport.calls[1].query, {'room_id': 10, 'lot_id': 20});
    expect(transport.calls[2].query, {'id': 10});
    expect(transport.calls[3].query, {'lot_id': 20, 'write_off_only': false});
    expect(transport.calls[4].query, {'page': 1});
    expect(transport.calls[5].query, {'page': 2});
    for (final call in transport.calls) {
      expect(call.method, 'GET');
      expect(Uri.parse(call.url).origin, 'https://api.live.bilibili.com');
      expect(identical(call.options.extra!['account'], account), isTrue);
      expect(call.options.extra!['skipRetry'], isTrue);
      expect(call.options.followRedirects, isFalse);
      expect(call.options.maxRedirects, 0);
    }
  });

  test('read accepts numeric zero and preserves a red-pocket list', () async {
    transport.body = {'code': 0.0, 'data': <Object>[]};
    expect(await http.redPocketInfo(10, 20), isEmpty);
    await expectLater(http.anchorCheck(10), throwsA(isA<LiveLotteryException>()));
  });

  test('reads reject absent, string or nonzero code and malformed data', () async {
    for (final body in <Object?>[
      null, [], {'data': {}}, {'code': '0', 'data': {}},
      {'code': 1, 'data': {}}, {'code': 0, 'data': null},
      {'code': 0, 'data': 'unknown'}, {'code': 0, 'data': 1},
    ]) {
      transport.body = body;
      await expectLater(http.redPocketInfo(10, 20), throwsA(isA<LiveLotteryException>()));
    }
    transport.body = {'code': -101, 'message': '登录失效'};
    await expectLater(http.roomInit(10), throwsA(
      isA<LiveLotteryException>().having((e) => e.code, 'code', -101)
        .having((e) => e.message, 'message', '登录失效'),
    ));
  });

  test('anchor joins sign an empty query and send only the free form fields', () async {
    expect(await http.joinAnchor(10, 20, allowed: () => true), 0);
    expect(signedInputs, [<String, Object>{}]);
    final call = transport.calls.single;
    expect(call.url, 'https://api.live.bilibili.com/xlive/lottery-interface/v1/Anchor/Join');
    expect(call.query, {'wts': 1, 'w_rid': 'offline-signature'});
    expect(call.data, {
      'id': 20, 'platform': 'pc', 'room_id': 10,
      'jump_from_str': '', 'session_id': '',
      'spm_id': '444.8.interaction.anchor_draw_auto',
      'live_statistics': jsonEncode({
        'pc_client': 'pink', 'jumpfrom': '-99998', 'room_category': '0',
        'lottery_id': 20, 'lottery_type': 1, 'trackid': '-99998',
      }),
      'csrf': 'csrf', 'csrf_token': 'csrf', 'visit_id': '',
    });
    expect(call.options.contentType, Headers.formUrlEncodedContentType);
    expect(identical(call.options.extra!['account'], account), isTrue);
    expect(call.options.extra!['skipRetry'], isTrue);
    expect(call.options.followRedirects, isFalse);
    expect(call.options.maxRedirects, 0);
  });

  test('red-pocket draws use captured uid, no WBI and no receive_type', () async {
    expect(await http.drawRedPocket(10, 20, 30, allowed: () => true), 0);
    final call = transport.calls.single;
    expect(call.url, 'https://api.live.bilibili.com/xlive/lottery-interface/v1/popularityRedPocket/RedPocketDraw');
    expect(call.query, isNull);
    expect(signedInputs, isEmpty);
    expect(call.data, {
      'uid': 123, 'ruid': 30, 'room_id': 10, 'lot_id': 20,
      'spm_id': 'live.live-room-detail.red-envelope.extract',
      'jump_from': '', 'session_id': '',
      'statistics': jsonEncode({'appId': 0, 'platform': 3, 'version': '', 'abtest': ''}),
      'csrf': 'csrf', 'csrf_token': 'csrf', 'visit_id': '',
    });
    expect(call.options.contentType, Headers.formUrlEncodedContentType);
    expect(identical(call.options.extra!['account'], account), isTrue);
    expect(call.options.extra!['skipRetry'], isTrue);
    expect(call.options.followRedirects, isFalse);
    expect(call.options.maxRedirects, 0);
  });

  test('POST accepts only 0 and already-participated code 9100001', () async {
    for (final code in [0, 9100001]) {
      transport.body = {'code': code};
      expect(await http.drawRedPocket(10, 20, 30, allowed: () => true), code);
    }
    transport.body = {'code': -400, 'message': '请求错误'};
    await expectLater(http.drawRedPocket(10, 20, 30, allowed: () => true), throwsA(
      isA<LiveLotteryException>().having((e) => e.code, 'code', -400),
    ));
  });

  test('missing or nonnumeric POST code is an unconfirmed outcome', () async {
    for (final body in <Object?>[
      null, 'unknown', {}, {'message': 'connection lost'}, {'code': '0'},
      {'code': 0.5},
    ]) {
      transport.body = body;
      await expectLater(http.drawRedPocket(10, 20, 30, allowed: () => true), throwsA(
        isA<LiveLotteryException>().having((e) => e.message, 'message', '操作结果待确认'),
      ));
    }
  });

  test('transport exceptions never establish POST success', () async {
    final failing = LiveLotteryHttp(account: account,
      request: (method, url, {queryParameters, data, required options}) async {
        throw StateError('offline transport failure');
      },
    );
    await expectLater(failing.drawRedPocket(10, 20, 30, allowed: () => true), throwsA(
      isA<LiveLotteryException>().having((e) => e.message, 'message', '操作结果待确认'),
    ));
  });

  test('POST rejects anonymous, invalid mid, absent csrf and same-mid replacement', () async {
    for (final current in <Account>[
      AnonymousAccount(), _account(mid: '0'), _account(csrf: ''),
    ]) {
      Accounts.accountMode[AccountType.main.index] = current;
      final guarded = LiveLotteryHttp(account: current, request: transport.request);
      await expectLater(guarded.drawRedPocket(10, 20, 30, allowed: () => true), throwsA(isA<LiveLotteryException>()));
    }
    Accounts.accountMode[AccountType.main.index] = _account();
    expect(Accounts.main == account, isTrue);
    await expectLater(http.joinAnchor(10, 20, allowed: () => true), throwsA(isA<LiveLotteryException>()));
    expect(transport.calls, isEmpty);
    expect(signedInputs, isEmpty);
  });

  test('account change while awaiting signature cancels POST', () async {
    final signing = Completer<Map<String, Object>>();
    final guarded = LiveLotteryHttp(account: account, request: transport.request,
      sign: (_) => signing.future);
    final pending = guarded.joinAnchor(10, 20, allowed: () => true);
    final assertion = expectLater(pending, throwsA(isA<LiveLotteryException>()));
    Accounts.accountMode[AccountType.main.index] = _account();
    signing.complete({'wts': 1, 'w_rid': 'signature'});
    await assertion;
    expect(transport.calls, isEmpty);
  });

  test('lifecycle cancellation while awaiting WBI signing prevents the POST', () async {
    final signing = Completer<Map<String, Object>>();
    final signingStarted = Completer<void>();
    var allowed = true;
    final guarded = LiveLotteryHttp(account: account, request: transport.request,
      sign: (_) {
        signingStarted.complete();
        return signing.future;
      });
    final pending = guarded.joinAnchor(10, 20, allowed: () => allowed);
    final assertion = expectLater(pending, throwsA(
      isA<LiveLotteryException>().having((e) => e.message, 'message', '操作已取消，未发送请求'),
    ));
    await signingStarted.future;
    expect(transport.calls, isEmpty);
    allowed = false;
    signing.complete({'wts': 1, 'w_rid': 'signature'});
    await assertion;
    expect(transport.calls, isEmpty);
  });

  test('same-instance account return cancels signing and old transport capture', () async {
    final signing = Completer<Map<String, Object>>();
    final guarded = LiveLotteryHttp(account: account, request: transport.request,
        sign: (_) => signing.future);
    final pending = guarded.joinAnchor(10, 20, allowed: () => true);
    final assertion = expectLater(pending, throwsA(isA<LiveLotteryException>()));
    final revision = Accounts.mainRevision;
    Accounts.accountMode[AccountType.main.index] = _account(mid: '456');
    Accounts.accountMode[AccountType.main.index] = account;
    expect(identical(Accounts.main, account), true);
    expect(Accounts.mainRevision, revision + 2);
    expect(guarded.isCurrent, false);
    expect(http.isCurrent, false);
    signing.complete({'wts': 1, 'w_rid': 'signature'});
    await assertion;
    expect(transport.calls, isEmpty);
    final fresh = LiveLotteryHttp(account: account, request: transport.request);
    expect(fresh.isCurrent, true);
    expect(await fresh.drawRedPocket(10, 20, 30, allowed: () => true), 0);
  });

  test('GET retains captured account even after main account changes', () async {
    Accounts.accountMode[AccountType.main.index] = _account(mid: '456');
    await http.roomInit(10);
    expect(identical(transport.calls.single.options.extra!['account'], account), isTrue);
  });

  test('optional diagnostics do not expose transport payloads or change routes', () async {
    final diagnostics = LotteryDiagnostics(
      saved: const LotteryDiagnosticSettings(enabled: true).toMap(), write: (_) async {});
    final logs = <String>[];
    http = LiveLotteryHttp(account: account, request: transport.request,
      diagnostics: diagnostics, onDiagnostic: (text, key) => logs.add('$text $key'),
      sign: (_) async => {'wts': 1, 'w_rid': 'private-signature'});
    transport.body = {'code': 0, 'data': {'cookie': 'private-body'}};
    await http.anchorCheck(10);
    await http.redPocketWinners(20);
    await http.joinAnchor(10, 30, allowed: () => true);
    expect(transport.calls.length, 3);
    expect(logs.length, 3);
    expect(logs[0], contains('discovery/Check'));
    expect(logs[1], contains('result/RedPocketGetWinners'));
    expect(logs[2], contains('participation/Join'));
    expect(logs[2], contains('活动 30'));
    for (final secret in ['private-body', 'private-signature', 'csrf', 'w_rid']) {
      expect(logs.join(), isNot(contains(secret)));
    }
  });

  test('diagnostic cancellation or throwing observer cannot change HTTP outcomes', () async {
    final diagnostics = LotteryDiagnostics(
      saved: const LotteryDiagnosticSettings(enabled: true).toMap(), write: (_) async {});
    var logs = 0;
    http = LiveLotteryHttp(account: account, request: transport.request,
      diagnostics: diagnostics, diagnosticAllowed: () => false,
      onDiagnostic: (_, _) { logs++; });
    await http.anchorCheck(10);
    expect(logs, 0);
    http = LiveLotteryHttp(account: account, request: transport.request,
      diagnostics: diagnostics, onDiagnostic: (_, _) => throw StateError('sink'));
    expect(await http.drawRedPocket(10, 20, 30, allowed: () => true), 0);
    await expectLater(http.drawRedPocket(10, 20, 30, allowed: () => false),
      throwsA(isA<LiveLotteryException>()));
    expect(transport.calls.length, 2);
  });

  test('relationship routes bind captured account csrf and never sign or enable retries', () async {
    transport.body = {'code': 0, 'data': {'attribute': 0}};
    expect(await http.readRelation(42, allowed: () => true), {'attribute': 0});
    expect(transport.calls.single.url, 'https://api.bilibili.com/x/relation');
    expect(transport.calls.single.query, {'fid': 42});
    for (final follow in [true, false]) {
      final body = await http.modifyRelation(42, follow: follow, allowed: () => true);
      expect(body, same(transport.body));
      final call = transport.calls.last;
      expect(call.url, 'https://api.bilibili.com/x/relation/modify');
      expect(call.data, {'fid': 42, 'act': follow ? 1 : 2, 're_src': 11,
        'csrf': 'csrf', 'csrf_token': 'csrf', 'visit_id': ''});
      expect(call.options.contentType, Headers.formUrlEncodedContentType);
    }
    for (final call in transport.calls) {
      expect(identical(call.options.extra!['account'], account), true);
      expect(call.options.extra!['skipRetry'], true); expect(call.options.followRedirects, false);
      expect(call.options.maxRedirects, 0);
    }
    expect(signedInputs, isEmpty);
  });
  test('invalid target cancelled grant and changed account prevent relationship dispatch', () async {
    for (final uid in [0, -1, 9007199254740992]) {
      await expectLater(http.readRelation(uid, allowed: () => true), throwsA(isA<LiveLotteryException>()));
      await expectLater(http.modifyRelation(uid, follow: true, allowed: () => true), throwsA(isA<LiveLotteryException>()));
    }
    await expectLater(http.modifyRelation(42, follow: true, allowed: () => false), throwsA(isA<LiveLotteryException>()));
    Accounts.accountMode[AccountType.main.index] = _account(mid: '456');
    await expectLater(http.readRelation(42, allowed: () => true), throwsA(isA<LiveLotteryException>()));
    expect(transport.calls, isEmpty);
  });
  test('late relationship writes preserve raw receipt but cancelled reads are discarded', () async {
    final read = Completer<Response<dynamic>>();
    final guarded = LiveLotteryHttp(account: account,
      request: (method, url, {queryParameters, data, required options}) => read.future);
    var allowed = true;
    final pending = guarded.readRelation(42, allowed: () => allowed);
    final assertion = expectLater(pending, throwsA(isA<LiveLotteryException>()));
    allowed = false; read.complete(Response(data: {'code': 0, 'data': {'attribute': 0}}, requestOptions: RequestOptions(path: 'offline')));
    await assertion;
    allowed = true;
    final write = Completer<Response<dynamic>>();
    final captured = LiveLotteryHttp(account: account,
      request: (method, url, {queryParameters, data, required options}) => write.future);
    final sent = captured.modifyRelation(42, follow: true, allowed: () => allowed);
    allowed = false;
    final receipt = {'code': 0};
    write.complete(Response(data: receipt, requestOptions: RequestOptions(path: 'offline')));
    expect(await sent, same(receipt));
  });
  LotteryActionPlan giftPlan({int accountId = 123, int giftId = 7, DateTime? endsAt,
    LotteryActionKind action = LotteryActionKind.gift}) => LotteryActionPlan(
    accountId: accountId, roomId: 10, lotteryId: 20, lotteryKind: '天选', targetUid: 42,
    action: action, endsAt: endsAt ?? DateTime.now().add(const Duration(minutes: 2)),
    giftId: giftId, quantity: 2, unitGold: 50);

  test('wallet reads authenticated getStatus without retry redirect or signing', () async {
    transport.body = {'code': 0, 'data': {'gold': '100'}};
    expect(await http.readGiftWallet(allowed: () => true), {'gold': '100'});
    final call = transport.calls.single;
    expect(call.method, 'GET');
    expect(call.url, 'https://api.live.bilibili.com/pay/v1/Exchange/getStatus');
    expect(call.query, isEmpty);
    expect(call.data, isNull);
    expect(call.options.extra!['account'], same(account));
    expect(call.options.extra!['skipRetry'], true);
    expect(call.options.followRedirects, false);
    expect(call.options.maxRedirects, 0);
    expect(signedInputs, isEmpty);
  });
  test('wallet refuses cancellation and stale account before dispatch', () async {
    await expectLater(http.readGiftWallet(allowed: () => false), throwsA(isA<LiveLotteryException>()));
    Accounts.accountMode[AccountType.main.index] = _account(mid: '456');
    await expectLater(http.readGiftWallet(allowed: () => true), throwsA(isA<LiveLotteryException>()));
    expect(transport.calls, isEmpty);
  });
  test('wallet discards late data after cancellation or account replacement', () async {
    for (final replace in [false, true]) {
      Accounts.accountMode[AccountType.main.index] = account;
      final response = Completer<Response<dynamic>>();
      var allowed = true;
      final guarded = LiveLotteryHttp(account: account,
        request: (method, url, {queryParameters, data, required options}) => response.future);
      final pending = guarded.readGiftWallet(allowed: () => allowed);
      final assertion = expectLater(pending, throwsA(isA<LiveLotteryException>()));
      if (replace) { Accounts.accountMode[AccountType.main.index] = _account(); }
      else { allowed = false; }
      response.complete(Response(data: {'code': 0, 'data': {'gold': 100}}, requestOptions: RequestOptions(path: 'offline')));
      await assertion;
    }
  });
  test('paid participation uses one signed combined form and preserves raw receipt', () async {
    final receipt = {'code': 0, 'data': {'unverified_charge': true}};
    transport.body = receipt;
    expect(await http.joinAnchorGift(giftPlan(), allowed: () => true), same(receipt));
    expect(signedInputs, [<String, Object>{}]);
    final call = transport.calls.single;
    expect(call.url, 'https://api.live.bilibili.com/xlive/lottery-interface/v1/Anchor/Join');
    expect(call.method, 'POST');
    expect(call.query, {'wts': 1, 'w_rid': 'offline-signature'});
    expect(call.data, {
      'id': 20, 'platform': 'pc', 'room_id': 10, 'jump_from_str': '', 'session_id': '',
      'spm_id': '444.8.interaction.anchor_draw_auto',
      'live_statistics': jsonEncode({'pc_client': 'pink', 'jumpfrom': '-99998', 'room_category': '0',
        'lottery_id': 20, 'lottery_type': 1, 'trackid': '-99998'}),
      'gift_id': 7, 'gift_num': 2, 'csrf': 'csrf', 'csrf_token': 'csrf', 'visit_id': '',
    });
    expect(call.options.contentType, Headers.formUrlEncodedContentType);
    expect(call.options.extra!['account'], same(account));
    expect(call.options.extra!['skipRetry'], true);
    expect(call.options.followRedirects, false);
    expect(call.options.maxRedirects, 0);
  });
  test('paid transport validates plan account action and deadline before signing', () async {
    for (final plan in [giftPlan(accountId: 456), giftPlan(giftId: 0),
      giftPlan(endsAt: DateTime.now()), giftPlan(action: LotteryActionKind.follow)]) {
      await expectLater(http.joinAnchorGift(plan, allowed: () => true), throwsA(anything));
    }
    await expectLater(http.joinAnchorGift(giftPlan(), allowed: () => false), throwsA(isA<LiveLotteryException>()));
    expect(transport.calls, isEmpty);
    expect(signedInputs, isEmpty);
  });
  test('paid signature wait rechecks caller freshness and account generation', () async {
    for (final replace in [false, true]) {
      Accounts.accountMode[AccountType.main.index] = account;
      final signing = Completer<Map<String, Object>>();
      var allowed = true;
      final guarded = LiveLotteryHttp(account: account, request: transport.request, sign: (_) => signing.future);
      final pending = guarded.joinAnchorGift(giftPlan(), allowed: () => allowed);
      final assertion = expectLater(pending, throwsA(isA<LiveLotteryException>()));
      if (replace) { Accounts.accountMode[AccountType.main.index] = _account(); }
      else { allowed = false; }
      signing.complete({'wts': 1, 'w_rid': 'signature'});
      await assertion;
    }
    expect(transport.calls, isEmpty);
  });
  test('paid unknown or late response never starts another request', () async {
    for (final body in <Object?>[null, {'code': '0'}, {'code': 9100001}, {'code': -400}]) {
      transport.body = body;
      expect(await http.joinAnchorGift(giftPlan(), allowed: () => true), same(body));
    }
    expect(transport.calls.length, 4);
    final response = Completer<Response<dynamic>>();
    final sent = Completer<void>();
    var allowed = true;
    final guarded = LiveLotteryHttp(account: account, sign: (_) async => {},
      request: (method, url, {queryParameters, data, required options}) {
        sent.complete(); return response.future;
      });
    final pending = guarded.joinAnchorGift(giftPlan(), allowed: () => allowed);
    await sent.future;
    allowed = false;
    Accounts.accountMode[AccountType.main.index] = _account();
    final receipt = {'code': 0};
    response.complete(Response(data: receipt, requestOptions: RequestOptions(path: 'offline')));
    expect(await pending, same(receipt));
  });
  test('paid transport failure remains unknown with no fallback', () async {
    var sends = 0;
    final guarded = LiveLotteryHttp(account: account, sign: (_) async => {},
      request: (method, url, {queryParameters, data, required options}) async {
        sends++; throw StateError('offline timeout');
      });
    await expectLater(guarded.joinAnchorGift(giftPlan(), allowed: () => true), throwsA(isA<LiveLotteryException>()));
    expect(sends, 1);
  });

  for (final change in ['valid', 'stop', 'replace', 'away-return', 'throw']) {
    test('real AccountManager cookie wait dispatch guard: $change', () async {
      final jar = _CookieGate();
      jar.domainCookies.addAll(account.cookieJar.domainCookies);
      final captured = LoginAccount(jar, null, null);
      Accounts.accountMode[AccountType.main.index] = captured;
      final adapter = _DispatchAdapter();
      final dio = Dio()..httpClientAdapter = adapter;
      var allowed = true;
      var throwAllowed = false;
      Future<void>? settled;
      addTearDown(() async {
        // Revoke dispatch before releasing a gate left pending by a failure.
        allowed = false;
        if (!jar.release.isCompleted) jar.release.complete();
        try {
          await settled;
        } finally {
          dio.close(force: true);
        }
      });
      // Avoid loading application preferences in this offline interceptor test.
      AccountManager.blockServer = 'https://offline.invalid/blocked';
      dio.interceptors.add(AccountManager());
      final guarded = LiveLotteryHttp(account: captured,
        request: (method, url, {queryParameters, data, required options}) =>
          lotteryDispatchRequest(dio, method, url, queryParameters: queryParameters,
            data: data, options: options));
      final pending = guarded.drawRedPocket(10, 20, 30, allowed: () {
        if (throwAllowed) throw StateError('grant callback failed');
        return allowed;
      });
      // Observe completion separately so cleanup can drain the real request
      // even when an earlier assertion fails. The matcher still checks errors.
      settled = pending.then<void>((_) {}, onError: (Object _, StackTrace _) {});
      final assertion = change == 'valid'
        ? expectLater(pending, completion(0))
        : expectLater(pending, throwsA(isA<LiveLotteryException>()));
      await jar.entered.future;
      switch (change) {
        case 'valid': break;
        case 'stop': allowed = false;
        case 'replace': Accounts.accountMode[AccountType.main.index] = _account();
        case 'away-return':
          Accounts.accountMode[AccountType.main.index] = _account(mid: '456');
          Accounts.accountMode[AccountType.main.index] = captured;
        case 'throw': throwAllowed = true;
      }
      jar.release.complete();
      await assertion;
      expect(adapter.sends, change == 'valid' ? 1 : 0);
    });
  }

  test('skipRetry bypasses both connection retry and redirect handling', () async {
    for (final redirect in [false, true]) {
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      var sends = 0;
      dio.interceptors.add(RetryInterceptor(dio, 2, 0));
      dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
        sends++;
        handler.reject(DioException(
          requestOptions: options,
          type: redirect ? DioExceptionType.badResponse : DioExceptionType.connectionError,
          response: redirect ? Response<dynamic>(
            requestOptions: options, statusCode: 302,
            headers: Headers.fromMap({'location': ['/redirect']}),
          ) : null,
        ), true);
      }));
      await expectLater(dio.get<dynamic>('https://offline.invalid/lottery',
        options: Options(extra: {'skipRetry': true}, followRedirects: true),
      ), throwsA(isA<DioException>()));
      expect(sends, 1);
    }
  });
}
