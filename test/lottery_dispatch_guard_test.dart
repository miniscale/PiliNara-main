import 'dart:async';
import 'dart:typed_data';
import 'package:cookie_jar/cookie_jar.dart';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:PiliPlus/http/lottery_dispatch_guard.dart';
import 'package:PiliPlus/http/retry_interceptor.dart';

class _Adapter implements HttpClientAdapter {
  int sends = 0;
  int closes = 0;
  final entered = Completer<void>();
  Completer<ResponseBody>? response;
  RequestOptions? last;

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) {
    sends++;
    last = options;
    if (!entered.isCompleted) entered.complete();
    return response?.future ?? Future.value(ResponseBody.fromString(
      '{"code":0}', 200, headers: {'content-type': ['application/json']}));
  }

  @override
  void close({bool force = false}) { closes++; }
}

class _WaitingCookies extends DefaultCookieJar {
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<List<Cookie>> loadForRequest(Uri uri) async {
    entered.complete();
    await release.future;
    return super.loadForRequest(uri);
  }
}

class _WaitingTransformer extends SyncTransformer {
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<String> transformRequest(RequestOptions options) async {
    entered.complete();
    await release.future;
    return super.transformRequest(options);
  }
}

void main() {
  late Dio dio;
  late _Adapter adapter;
  late bool allowed;
  late Object account;
  late Object current;
  late int revision;
  late int capturedRevision;

  setUp(() {
    adapter = _Adapter();
    dio = Dio()..httpClientAdapter = adapter;
    allowed = true;
    account = Object();
    current = account;
    revision = capturedRevision = 1;
  });
  tearDown(() => dio.close(force: true));

  Future<Response<dynamic>> send({void Function()? check}) =>
      lotteryDispatchRequest(dio, 'POST', 'https://offline.invalid/lottery',
        data: {'csrf': 'offline'},
        options: Options(followRedirects: false, maxRedirects: 0,
          extra: {'skipRetry': true,
            LotteryDispatchGuard.extraKey: LotteryDispatchGuard(check ?? () {
              if (!allowed || !identical(account, current) ||
                  revision != capturedRevision) {
                throw StateError('revoked');
              }
            }),
          }),
      );

  test('valid request keeps interceptors transformer options and shared pool', () async {
    var requests = 0;
    var responses = 0;
    dio.interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
      requests++; o.headers['cookie'] = 'offline=1'; h.next(o);
    }, onResponse: (r, h) { responses++; h.next(r); }));
    expect((await send()).data, {'code': 0});
    expect(adapter.sends, 1);
    expect(requests, 1);
    expect(responses, 1);
    expect(adapter.last!.headers['cookie'], 'offline=1');
    expect(adapter.last!.followRedirects, false);
    expect(adapter.last!.maxRedirects, 0);
    expect(adapter.last!.extra['skipRetry'], true);
    expect(adapter.closes, 0);
    expect(dio.httpClientAdapter, same(adapter));
    await dio.get<dynamic>('https://offline.invalid/ordinary');
    expect(adapter.sends, 2);
  });

  for (final change in ['stop', 'replace', 'away-return', 'throw']) {
    test('async cookie preparation blocks $change before real adapter', () async {
      final cookies = _WaitingCookies();
      await cookies.saveFromResponse(Uri.parse('https://offline.invalid'),
        [Cookie('offline', '1')]);
      // Real CookieJar Future with the same await/next shape as AccountManager.
      // Flutter's manager itself is covered in live_lottery_http_test.dart.
      dio.interceptors.add(InterceptorsWrapper(onRequest: (o, h) async {
        final loaded = await cookies.loadForRequest(o.uri);
        o.headers['cookie'] = loaded.map((c) => '${c.name}=${c.value}').join('; ');
        h.next(o);
      }));
      var throwCheck = false;
      final result = send(check: () {
        if (throwCheck) throw StateError('callback failed');
        if (!allowed || !identical(current, account) ||
            revision != capturedRevision) {
          throw StateError('revoked');
        }
      });
      final assertion = expectLater(result, throwsA(isA<DioException>()
        .having((e) => e.type, 'type', DioExceptionType.cancel)));
      await cookies.entered.future;
      switch (change) {
        case 'stop': allowed = false;
        case 'replace': current = Object(); revision++;
        case 'away-return': current = Object(); revision++; current = account; revision++;
        case 'throw': throwCheck = true;
      }
      cookies.release.complete();
      await assertion;
      expect(adapter.sends, 0);
      expect(adapter.closes, 0);
    });
  }

  test('later async transformer cancellation blocks adapter', () async {
    final transformer = _WaitingTransformer();
    dio.transformer = transformer;
    final pending = send();
    final assertion = expectLater(pending, throwsA(isA<DioException>()));
    await transformer.entered.future;
    allowed = false;
    transformer.release.complete();
    await assertion;
    expect(adapter.sends, 0);
  });

  test('current pool replacement during preparation is respected', () async {
    final transformer = _WaitingTransformer();
    dio.transformer = transformer;
    final pending = send();
    await transformer.entered.future;
    final replacement = _Adapter();
    dio.httpClientAdapter = replacement;
    transformer.release.complete();
    await pending;
    expect(adapter.sends, 0);
    expect(replacement.sends, 1);
    expect(replacement.closes, 0);
  });

  test('already dispatched receipt survives revoked grant and account', () async {
    adapter.response = Completer<ResponseBody>();
    final pending = send();
    await adapter.entered.future;
    allowed = false; current = Object(); revision++;
    adapter.response!.complete(ResponseBody.fromString('{"code":0}', 200,
      headers: {'content-type': ['application/json']}));
    expect((await pending).data, {'code': 0});
    expect(adapter.sends, 1);
    expect(adapter.closes, 0);
  });

  test('ordinary source requests do not require a lottery guard', () async {
    allowed = false;
    await dio.post<dynamic>('https://offline.invalid/ordinary', data: {'x': 1});
    expect(adapter.sends, 1);
  });

  for (final redirect in [false, true]) {
    test('scoped request never escapes through shared retry: redirect=$redirect', () async {
      dio.interceptors.add(RetryInterceptor(dio, 2, 0));
      adapter.response = Completer<ResponseBody>();
      final pending = send();
      final assertion = expectLater(pending, throwsA(isA<DioException>()));
      await adapter.entered.future;
      if (redirect) {
        adapter.response!.complete(ResponseBody.fromString('', 302,
          headers: {'location': ['/other']}));
      } else {
        adapter.response!.completeError(DioException(
          requestOptions: adapter.last!, type: DioExceptionType.connectionError));
      }
      await assertion;
      expect(adapter.sends, 1);
    });
  }

  test('revocation with shared retry installed never reaches source pool', () async {
    dio.interceptors.add(RetryInterceptor(dio, 2, 0));
    allowed = false;
    await expectLater(send(), throwsA(isA<DioException>()));
    expect(adapter.sends, 0);
  });

  test('concurrent scoped cancellation cannot close another in-flight request', () async {
    final firstEntered = Completer<void>();
    final releaseFirst = Completer<void>();
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) async {
      if (options.queryParameters['lane'] == 'cancel') {
        firstEntered.complete();
        await releaseFirst.future;
      }
      handler.next(options);
    }));
    var firstAllowed = true;
    adapter.response = Completer<ResponseBody>();
    final first = lotteryDispatchRequest(dio, 'POST', 'https://offline.invalid/lottery',
      queryParameters: {'lane': 'cancel'}, options: Options(extra: {
        'skipRetry': true,
        LotteryDispatchGuard.extraKey: LotteryDispatchGuard(() {
          if (!firstAllowed) throw StateError('first grant revoked');
        }),
      }));
    final rejected = expectLater(first, throwsA(isA<DioException>()));
    await firstEntered.future;
    final second = send();
    await adapter.entered.future;
    firstAllowed = false;
    releaseFirst.complete();
    await rejected;
    expect(adapter.sends, 1);
    expect(adapter.closes, 0);
    adapter.response!.complete(ResponseBody.fromString('{"code":0}', 200,
      headers: {'content-type': ['application/json']}));
    expect((await second).data, {'code': 0});
    expect(adapter.sends, 1);
    expect(adapter.closes, 0);
  });

  test('failed scoped request leaves source pool reusable', () async {
    adapter.response = Completer<ResponseBody>();
    final first = send();
    final rejected = expectLater(first, throwsA(isA<DioException>()));
    await adapter.entered.future;
    adapter.response!.completeError(DioException(
      requestOptions: adapter.last!, type: DioExceptionType.connectionError));
    await rejected;
    expect(adapter.closes, 0);
    adapter.response = null;
    expect((await send()).data, {'code': 0});
    expect(adapter.sends, 2);
    expect(adapter.closes, 0);
    expect(dio.httpClientAdapter, same(adapter));
  });

  test('missing guard fails closed in scoped helper', () async {
    await expectLater(lotteryDispatchRequest(dio, 'POST',
      'https://offline.invalid/lottery', options: Options()),
      throwsArgumentError);
    expect(adapter.sends, 0);
  });
}
