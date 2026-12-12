import 'dart:typed_data';

import 'package:dio/dio.dart';

/// Request-local permission, captured with the original account generation and
/// caller grant. The check must be synchronous and throw when permission ends.
class LotteryDispatchGuard {
  static const extraKey = 'lotteryDispatchGuard';
  final void Function() check;

  const LotteryDispatchGuard(this.check);
}

/// Keeps the shared client's interceptor/transformer pipeline, but checks after
/// all its asynchronous preparation, immediately before adapter delegation.
/// The scoped client borrows the pool; it never owns or closes that pool.
Future<Response<dynamic>> lotteryDispatchRequest(
  Dio source,
  String method,
  String url, {
  Map<String, dynamic>? queryParameters,
  Object? data,
  required Options options,
}) async {
  final guard = options.extra?[LotteryDispatchGuard.extraKey];
  if (guard is! LotteryDispatchGuard) {
    throw ArgumentError('A lottery dispatch guard is required');
  }
  final scoped = source.clone(
    httpClientAdapter: _LotteryDispatchAdapter(source, guard),
  );
  try {
    return await scoped.request<dynamic>(url,
      data: data,
      queryParameters: queryParameters,
      options: options.copyWith(method: method),
    );
  } finally {
    scoped.close();
  }
}

class _LotteryDispatchAdapter implements HttpClientAdapter {
  final Dio source;
  final LotteryDispatchGuard guard;

  _LotteryDispatchAdapter(this.source, this.guard);

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) {
    try {
      guard.check();
    } catch (_) {
      throw DioException.requestCancelled(
        requestOptions: options,
        reason: 'Lottery dispatch permission expired',
      );
    }
    // No await between permission check and the real adapter entry. Resolve the
    // current adapter here so network-change pool replacement remains effective.
    return source.httpClientAdapter.fetch(options, requestStream, cancelFuture);
  }

  @override
  void close({bool force = false}) {} // Borrowed pool remains owned by source.
}
