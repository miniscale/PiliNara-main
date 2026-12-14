import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:brotli/brotli.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

part 'live_packet_queue.dart';

class PackageHeader {
  final int protocolVer;
  final int operationCode;
  final int seq;

  @override
  String toString() {
    return 'PackageHeader{protocolVer: $protocolVer, operationCode: $operationCode, seq: $seq}';
  }

  const PackageHeader({
    required this.protocolVer,
    required this.operationCode,
    required this.seq,
  });

  Uint8List toBytes(int contentSize) {
    final bytes = ByteData(0x10)
      ..setInt32(0, 0x10 + contentSize, Endian.big)
      ..setInt16(4, 0x10, Endian.big)
      ..setInt16(6, protocolVer, Endian.big)
      ..setInt32(8, operationCode, Endian.big)
      ..setInt32(12, seq, Endian.big);
    return bytes.buffer.asUint8List();
  }
}

class PackageHeaderRes extends PackageHeader {
  PackageHeaderRes({
    required this.totalSize,
    required this.headerSize,
    required super.protocolVer,
    required super.operationCode,
    required super.seq,
  });
  final int totalSize;
  final int headerSize;

  static PackageHeaderRes? fromBytesData(Uint8List data) {
    if (data.length < 16) return null;
    final byteData = ByteData.sublistView(data);

    final totalSize = byteData.getUint32(0, Endian.big);
    final headerSize = byteData.getUint16(4, Endian.big);
    if (totalSize < 16 || totalSize > data.length) return null;
    final protocolVer = byteData.getUint16(6, Endian.big);
    final operationCode = byteData.getUint32(8, Endian.big);
    final seq = byteData.getUint32(12, Endian.big);

    return PackageHeaderRes(
      totalSize: totalSize,
      headerSize: headerSize,
      protocolVer: protocolVer,
      operationCode: operationCode,
      seq: seq,
    );
  }

  @override
  String toString() {
    return 'PackageHeaderRes{totalSize: $totalSize, headerSize: $headerSize, protocolVer: $protocolVer, operationCode: $operationCode, seq: $seq}';
  }
}

abstract class Message {
  String toJsonStr();
}

class AuthMessage implements Message {
  int roomid;
  int uid;
  int protover;
  String platform;
  int type;
  String key;

  AuthMessage({
    required this.roomid,
    required this.uid,
    required this.protover,
    required this.platform,
    required this.type,
    required this.key,
  });

  @override
  String toJsonStr() {
    final message = {
      'roomid': roomid,
      'uid': uid,
      'protover': protover,
      'platform': platform,
      'type': type,
      'key': key,
    };
    return jsonEncode(message);
  }
}

abstract class AbstractPackage<T> {
  PackageHeader header;
  T body;
  Uint8List marshal();
  AbstractPackage({required this.header, required this.body});
}

//认证包
class AuthPackage extends AbstractPackage<Message> {
  AuthPackage({required super.header, required super.body});

  @override
  Uint8List marshal() {
    final json = utf8.encode(body.toJsonStr());
    final buffer = BytesBuilder()
      ..add(header.toBytes(json.length))
      ..add(json);
    return buffer.toBytes();
  }
}

//心跳包
class HeartbeatPackage extends AbstractPackage<dynamic> {
  HeartbeatPackage({required super.header, super.body});

  @override
  Uint8List marshal() {
    return header.toBytes(0);
  }
}

enum LiveStreamStatus { reconnecting, failed }

enum _Failure {
  address,
  timeout,
  network,
  handshake,
  authentication,
  disconnected,
  heartbeat,
  header,
  compression,
  protocol,
  json,
  listener,
}

class LiveMessageStream {
  LiveMessageStream({
    required this.streamToken,
    required this.roomId,
    required this.uid,
    required this.servers,
    this.onStatus,
    this.onDiagnostic,
    this.connect = _connect,
  });

  final String streamToken;
  final int roomId, uid;
  final List<String> servers;
  final void Function(LiveStreamStatus)? onStatus;
  final void Function(String)? onDiagnostic;
  final WebSocketChannel Function(Uri, HttpClient) connect;
  static const connectTimeout = Duration(seconds: 8);
  static const _retrySeconds = [1, 2, 4];
  final _eventListeners = <void Function(dynamic)>[];
  final _failures = <_Failure, int>{};
  late final _packets = _LivePacketQueue(
    _dispatch,
    _record,
    () => _socketSubscription,
  );
  int _attempt = 0;
  int _retries = 0;
  bool _active = true;
  bool get isActive => _active;
  HttpClient? _client;
  WebSocketChannel? _channel;
  StreamSubscription? _socketSubscription;
  Completer<void>? _opening;
  Timer? _deadline;
  Timer? _heartbeat;
  Timer? _retry;
  Future<void>? _initializing;

  static WebSocketChannel _connect(Uri uri, HttpClient client) =>
      IOWebSocketChannel.connect(uri, customClient: client);

  Future<void> init() => _initializing ??= _open();

  Future<void> _open() async {
    if (!_active) return;
    final authPackage = AuthPackage(
      header: const PackageHeader(
        protocolVer: 1,
        operationCode: 7,
        seq: 1,
      ),
      body: AuthMessage(
        roomid: roomId,
        uid: uid,
        protover: 3,
        platform: 'web',
        type: 2,
        key: streamToken,
      ),
    );

    // Start after the last candidate if it upgraded but then stopped responding.
    for (var index = 0; index < servers.length; index++) {
      if (!_active) return;
      final server = servers[_attempt % servers.length];
      _attempt++;
      try {
        final uri = Uri.parse(server);
        // Closing a channel's sink alone may wait for the HTTP upgrade.
        final client = _client = HttpClient()
          ..connectionTimeout = connectTimeout;
        final channel = _channel = connect(uri, client);
        final opening = _opening = Completer<void>();
        _deadline = Timer(connectTimeout, () {
          if (!opening.isCompleted) {
            opening.completeError(TimeoutException('ready'));
          }
        });
        channel.ready.then(
          (_) {
            if (!opening.isCompleted) opening.complete();
          },
          onError: (Object error) {
            if (!opening.isCompleted) opening.completeError(error);
          },
        );
        await opening.future;
        if (!_active) return;
        _opening = null;
        _deadline?.cancel();
        _socketSubscription = channel.stream.listen(
          (data) {
            if (identical(_channel, channel)) onData(data);
          },
          onDone: () => _lost(channel, _Failure.disconnected),
          onError: (Object _) => _lost(channel, _Failure.disconnected),
        );
        _deadline = Timer(
          connectTimeout,
          () => _lost(channel, _Failure.authentication),
        );
        channel.sink.add(authPackage.marshal());
        return;
      } catch (error) {
        if (!_active) return;
        _release();
        final cause = error is WebSocketChannelException ? error.inner : error;
        _record(switch (cause) {
          TimeoutException() => _Failure.timeout,
          SocketException() => _Failure.network,
          FormatException() || ArgumentError() => _Failure.address,
          _ => _Failure.handshake,
        });
      }
    }
    if (servers.isEmpty) _record(_Failure.address);
    _recover();
  }

  void _record(_Failure failure) {
    final count = _failures.update(failure, (n) => n + 1, ifAbsent: () => 1);
    // Log exponentially less often for repeated failures, never payloads or URLs.
    if ((count & (count - 1)) == 0) {
      onDiagnostic?.call('attempt=$_attempt ${failure.name}=$count');
    }
  }

  void _lost(WebSocketChannel channel, _Failure reason) {
    if (!_active || !identical(channel, _channel)) return;
    _release();
    _record(reason);
    _recover();
  }

  void _recover() {
    if (!_active) return;
    if (_retries >= _retrySeconds.length || servers.isEmpty) {
      close();
      onDiagnostic?.call('attempts=$_attempt failures=$_failures');
      onStatus?.call(.failed);
      return;
    }
    _retry = Timer(Duration(seconds: _retrySeconds[_retries++]), _open);
    if (_retries == 1) onStatus?.call(.reconnecting);
  }

  void _startHeartbeat(WebSocketChannel channel) {
    _deadline?.cancel();
    _heartbeat ??= Timer.periodic(const Duration(seconds: 30), (timer) {
      final package = HeartbeatPackage(
        header: PackageHeader(
          protocolVer: 1,
          operationCode: 2,
          seq: timer.tick,
        ),
      );
      try {
        channel.sink.add(package.marshal());
      } catch (_) {
        _lost(channel, _Failure.heartbeat);
      }
    });
  }

  void addEventListener(void Function(dynamic) func) {
    if (_active) _eventListeners.add(func);
  }

  void onData(dynamic data) {
    if (!_active) return;
    if (data is! List<int>) {
      _record(_Failure.header);
      return;
    }
    _packets.add(data is Uint8List ? data : Uint8List.fromList(data));
  }

  void _dispatch(int operation, dynamic body) {
    final channel = _channel;
    if (operation == 8 && channel != null) {
      if (body is! Map || body['code'] != 0) {
        _lost(channel, _Failure.authentication);
        return;
      }
      _startHeartbeat(channel);
    }
    final length = _eventListeners.length;
    for (var i = 0; i < length && _active; i++) {
      try {
        _eventListeners[i](body);
      } catch (_) {
        _record(_Failure.listener);
      }
    }
  }

  void _release() {
    final channel = _channel;
    _channel = null;
    _deadline?.cancel();
    _heartbeat?.cancel();
    _heartbeat = null;
    _packets.clear();
    final opening = _opening;
    _opening = null;
    if (opening != null && !opening.isCompleted) opening.complete();
    _client?.close(force: true);
    _client = null;
    _socketSubscription?.cancel().ignore();
    _socketSubscription = null;
    channel?.sink.close().ignore();
  }

  void close() {
    if (!_active) return;
    _active = false;
    _retry?.cancel();
    _eventListeners.clear();
    _release();
  }
}
