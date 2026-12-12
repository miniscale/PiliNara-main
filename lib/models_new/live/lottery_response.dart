class LiveLotteryException implements Exception {
  final String message;
  final int? code;

  const LiveLotteryException(this.message, {this.code});

  @override
  String toString() => message;
}

/// Response checks shared by the HTTP adapter and offline regression tests.
abstract final class LotteryResponse {
  static int? _code(Object? value) =>
      value is num && value.isFinite && value == value.truncateToDouble()
      ? value.toInt()
      : null;

  static String _message(Map body, String fallback) {
    final message = body['message'] ?? body['msg'];
    return message is String && message.isNotEmpty ? message : fallback;
  }

  static Object read(Object? body) {
    if (body is! Map) {
      throw const LiveLotteryException('查询响应结构未知');
    }
    final code = _code(body['code']);
    if (code != 0) {
      throw LiveLotteryException(_message(body, '查询失败'), code: code);
    }
    final data = body['data'];
    if (data is Map || data is List) return data as Object;
    throw const LiveLotteryException('查询数据结构未知');
  }

  static Map<String, dynamic> asMap(Object data) {
    if (data is Map && data.keys.every((key) => key is String)) {
      return Map<String, dynamic>.from(data);
    }
    throw const LiveLotteryException('查询数据结构未知');
  }

  static int participation(Object? body) {
    // A response without a valid code cannot establish whether an operation
    // was accepted, including Request.post's converted network-error map.
    final code = body is Map ? _code(body['code']) : null;
    if (code == null) throw const LiveLotteryException('操作结果待确认');
    if (code == 0 || code == 9100001) return code;
    throw LiveLotteryException(_message(body as Map, '参与失败'), code: code);
  }
}
