import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:PiliPlus/http/lottery_dispatch_guard.dart';
import 'package:PiliPlus/http/retry_interceptor.dart';

// This suite deliberately uses real loopback sockets, never service endpoints.
class _Server {
  final HttpServer server;
  final List<String> paths = [];
  final List<Future<void>> tasks = [];
  final List<Object> errors = [];
  late final StreamSubscription<HttpRequest> subscription;
  bool _closed = false;
  _Server._(this.server);
  void recordError(Object error, StackTrace stack) => errors.add('$error\n$stack');

  static Future<_Server> start(Future<void> Function(HttpRequest) handle) async {
    final result = _Server._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    result.subscription = result.server.listen((request) {
      result.paths.add(request.uri.path);
      result.tasks.add(Future<void>.sync(() => handle(request)).catchError(result.recordError));
    }, onError: result.recordError);
    // Teardown reports cleanup failures separately from any primary assertion.
    addTearDown(() async {
      await result.close();
      expect(result.errors, isEmpty, reason: 'Loopback server/cleanup failures');
    });
    return result;
  }

  String url(String path) => 'http://127.0.0.1:${server.port}$path';
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try { await server.close(force: true); } catch (e, s) { errors.add('$e\n$s'); }
    try { await subscription.cancel(); } catch (e, s) { errors.add('$e\n$s'); }
    try { await Future.wait(tasks); } catch (e, s) { errors.add('$e\n$s'); }
  }
}

Future<void> _json(HttpRequest request, [Object value = const {'code': 0}]) async {
  request.response.headers.contentType = ContentType.json;
  request.response.write(jsonEncode(value));
  await request.response.close();
}

Dio _client() {
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 3),
    receiveTimeout: const Duration(seconds: 3), sendTimeout: const Duration(seconds: 3)));
  dio.httpClientAdapter = IOHttpClientAdapter(createHttpClient: () => HttpClient()
    ..findProxy = (_) => 'DIRECT');
  dio.interceptors.add(RetryInterceptor(dio, 2, 0));
  return dio;
}

Future<Response<dynamic>> _send(Dio dio, String url, {
  String method = 'POST', Map<String, dynamic>? data,
  Map<String, dynamic>? query, void Function()? check,
}) {
  final uri = Uri.parse(url);
  if (uri.scheme != 'http' || uri.host != '127.0.0.1' || !uri.hasPort) {
    throw ArgumentError('Only explicit IPv4 loopback endpoints are allowed');
  }
  return lotteryDispatchRequest(dio, method, url, data: data,
    queryParameters: query,
    options: Options(contentType: Headers.formUrlEncodedContentType,
      followRedirects: false, maxRedirects: 0, extra: {
        'skipRetry': true,
        LotteryDispatchGuard.extraKey: LotteryDispatchGuard(check ?? () {}),
      }));
}

void main() {
  test('real socket preserves form bytes query and decoded JSON', () async {
    String? body;
    String? contentType;
    int? contentLength;
    Map<String, String>? query;
    String? method;
    final server = await _Server.start((r) async {
      method = r.method;
      query = r.uri.queryParameters;
      contentType = r.headers.contentType?.mimeType;
      contentLength = r.headers.contentLength;
      body = await utf8.decoder.bind(r).join();
      await _json(r, {'code': 0, 'data': {'text': '回执😀'}});
    });
    final dio = _client();
    try {
      final form = {'csrf': 'offline+&=% token', 'statistics': jsonEncode({'text': '中文 空格😀&=+'}),
        'id': 20, 'empty': ''};
      final response = await _send(dio, server.url('/form'), data: form,
        query: {'w_rid': 'offline+&=%', 'wts': 1});
      expect(response.data, {'code': 0, 'data': {'text': '回执😀'}});
      expect(method, 'POST');
      expect(contentType, Headers.formUrlEncodedContentType);
      expect(contentLength, utf8.encode(body!).length);
      expect(Uri.splitQueryString(body!), form.map((k, v) => MapEntry(k, '$v')));
      expect(query, {'w_rid': 'offline+&=%', 'wts': '1'});
      expect(server.paths, ['/form']);
    } finally { dio.close(force: true); await server.close(); }
  });

  for (final method in ['GET', 'POST']) {
    for (final status in [302, 303, 307, 308]) {
      test('real $method $status never follows Location or retries', () async {
        final target = await _Server.start((r) async { await r.drain<void>(); await _json(r); });
        final source = await _Server.start((r) async {
          await r.drain<void>();
          r.response.statusCode = status;
          r.response.headers.set(HttpHeaders.locationHeader, target.url('/must-not-arrive'));
          await r.response.close();
        });
        final dio = _client();
        try {
          await expectLater(_send(dio, source.url('/redirect'), method: method,
            data: method == 'POST' ? {'csrf': 'offline'} : null),
            throwsA(isA<DioException>().having((e) => e.response?.statusCode, 'status', status)));
          expect(source.paths, ['/redirect']);
          expect(target.paths, isEmpty);
        } finally { dio.close(force: true); await source.close(); await target.close(); }
      });
    }
  }

  for (final failure in ['disconnect', 'malformed-json']) {
    test('received POST $failure is never replayed and source pool stays usable', () async {
      var posts = 0;
      final server = await _Server.start((r) async {
        await r.drain<void>();
        if (r.uri.path == '/failure') {
          posts++;
          if (failure == 'disconnect') {
            final socket = await r.response.detachSocket(writeHeaders: false);
            socket.destroy();
          } else {
            r.response.headers.contentType = ContentType.json;
            r.response.write('{broken');
            await r.response.close();
          }
        } else { await _json(r); }
      });
      final dio = _client();
      final adapter = dio.httpClientAdapter;
      try {
        await expectLater(_send(dio, server.url('/failure'), data: {'csrf': 'offline'}),
          throwsA(isA<DioException>()));
        expect(posts, 1);
        expect((await _send(dio, server.url('/after'), data: {'id': 2})).data, {'code': 0});
        expect(server.paths, ['/failure', '/after']);
        expect(dio.httpClientAdapter, same(adapter));
      } finally { dio.close(force: true); await server.close(); }
    });
  }

  test('dispatched socket receipt survives revocation without closing another request', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final server = await _Server.start((r) async {
      await r.drain<void>();
      if (r.uri.path == '/late') { entered.complete(); await release.future; }
      await _json(r, {'code': 0, 'path': r.uri.path});
    });
    final dio = _client();
    var allowed = true;
    try {
      final late = _send(dio, server.url('/late'), data: {'id': 1}, check: () {
        if (!allowed) throw StateError('revoked');
      });
      await entered.future.timeout(const Duration(seconds: 3));
      allowed = false;
      expect((await _send(dio, server.url('/parallel'))).data, {'code': 0, 'path': '/parallel'});
      release.complete();
      expect((await late).data, {'code': 0, 'path': '/late'});
      expect((await _send(dio, server.url('/after'))).data, {'code': 0, 'path': '/after'});
      expect(server.paths, ['/late', '/parallel', '/after']);
    } finally {
      if (!release.isCompleted) release.complete();
      dio.close(force: true); await server.close();
    }
  });

  test('revocation during preparation yields zero loopback requests and pool survives', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final server = await _Server.start((r) async { await r.drain<void>(); await _json(r); });
    final dio = _client();
    var allowed = true;
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) async {
      if (options.uri.path == '/revoked') { entered.complete(); await release.future; }
      handler.next(options);
    }));
    try {
      final pending = _send(dio, server.url('/revoked'), data: {'csrf': 'offline'}, check: () {
        if (!allowed) throw StateError('revoked');
      });
      final rejected = expectLater(pending, throwsA(isA<DioException>()
        .having((e) => e.type, 'type', DioExceptionType.cancel)));
      await entered.future.timeout(const Duration(seconds: 3));
      allowed = false; release.complete(); await rejected;
      expect(server.paths, isEmpty);
      expect((await _send(dio, server.url('/after'))).data, {'code': 0});
      expect(server.paths, ['/after']);
    } finally {
      if (!release.isCompleted) release.complete();
      dio.close(force: true); await server.close();
    }
  });
}
