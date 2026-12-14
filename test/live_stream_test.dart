import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:PiliPlus/tcp/live.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class _Sink extends Fake implements WebSocketSink {
  final operations = <int>[];
  bool closed = false;
  bool failWrites = false;

  @override
  void add(dynamic data) {
    if (closed || failWrites) throw StateError('write failed');
    operations.add(ByteData.sublistView(data as Uint8List).getUint32(8));
  }

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    closed = true;
  }
}

class _Socket extends Fake implements WebSocketChannel {
  _Socket({bool pending = false}) {
    if (!pending) handshake.complete();
  }

  final handshake = Completer<void>();
  final incoming = StreamController<Uint8List>(sync: true);

  @override
  final _Sink sink = _Sink();
  @override
  Future<void> get ready => handshake.future;
  @override
  Stream<Uint8List> get stream => incoming.stream;
}

Uint8List _packet(List<int> body, {int version = 0, int operation = 5}) {
  final header = PackageHeader(
    protocolVer: version,
    operationCode: operation,
    seq: 1,
  );
  return Uint8List.fromList([...header.toBytes(body.length), ...body]);
}

Uint8List _message(int n) => _packet(utf8.encode('$n'));

Uint8List _many(int count) => Uint8List.fromList([
  for (var i = 0; i < count; i++) ..._message(i),
]);

void main() {
  late List<LiveStreamStatus> states;
  late List<String> diagnostics;
  late List<_Socket> sockets;
  late List<String> hosts;
  late LiveMessageStream stream;

  LiveMessageStream create({
    int serverCount = 1,
    _Socket Function(int)? open,
  }) {
    states = [];
    diagnostics = [];
    sockets = [];
    hosts = [];
    return stream = LiveMessageStream(
      streamToken: 'private-token',
      roomId: 1,
      uid: 2,
      servers: List.generate(serverCount, (i) => 'wss://server$i.invalid/sub'),
      onStatus: states.add,
      onDiagnostic: diagnostics.add,
      connect: (uri, client) {
        hosts.add(uri.host);
        final socket = open?.call(sockets.length) ?? _Socket();
        sockets.add(socket);
        return socket;
      },
    );
  }

  tearDown(() => stream.close());

  testWidgets('timeout closes first candidate and ignores late success', (
    tester,
  ) async {
    final initial = create(
      serverCount: 2,
      open: (i) => _Socket(pending: i == 0),
    ).init();
    await tester.pump(LiveMessageStream.connectTimeout);
    await initial;
    expect(sockets, hasLength(2));
    expect(sockets.first.sink.closed, isTrue);
    sockets.first.handshake.complete();
    await tester.pump();
    expect(sockets.first.sink.operations, isEmpty);
    expect(sockets.last.sink.operations, [7]);
    expect(diagnostics, contains('attempt=1 timeout=1'));
    expect(states, isEmpty);
    stream.close();
  });

  testWidgets('close during handshake settles init without fallback', (
    tester,
  ) async {
    final initial = create(
      serverCount: 2,
      open: (_) => _Socket(pending: true),
    ).init();
    stream.close();
    await initial;
    expect(sockets.single.sink.closed, isTrue);
    sockets.single.handshake.completeError(StateError('late'));
    await tester.pump(const Duration(minutes: 1));
    expect(sockets, hasLength(1));
    expect(states, isEmpty);
    expect(diagnostics, isEmpty);
    expect(stream.isActive, isFalse);
  });

  testWidgets('auth timeout rotates to the next host', (tester) async {
    await create(serverCount: 2).init();
    await tester.pump(LiveMessageStream.connectTimeout);
    expect(sockets.single.sink.closed, isTrue);
    expect(diagnostics, contains('attempt=1 authentication=1'));
    await tester.pump(const Duration(seconds: 1));
    expect(hosts, ['server0.invalid', 'server1.invalid']);
    stream.close();
  });

  testWidgets('failure budget spans retries and logs only categories', (
    tester,
  ) async {
    await create(
      serverCount: 2,
      open: (i) {
        final socket = _Socket(pending: true);
        socket.handshake.completeError(
          i.isEven
              ? WebSocketChannelException.from(
                  const SocketException('private-token'),
                )
              : const WebSocketException('private-token'),
        );
        return socket;
      },
    ).init();
    expect(sockets, hasLength(2));
    for (final delay in [1, 2, 4]) {
      await tester.pump(Duration(seconds: delay));
    }
    await tester.pump(const Duration(minutes: 5));
    expect(sockets, hasLength(8));
    expect(sockets.every((s) => s.sink.closed), isTrue);
    expect(stream.isActive, isFalse);
    expect(states, [LiveStreamStatus.reconnecting, LiveStreamStatus.failed]);
    expect(diagnostics.last, contains('attempts=8'));
    expect(diagnostics.last, contains('network: 4'));
    expect(diagnostics.last, contains('handshake: 4'));
    expect(diagnostics.join(), isNot(contains('private-token')));
    expect(diagnostics.join(), isNot(contains('invalid')));
  });

  testWidgets('unexpected closure retries, manual stop cancels backoff', (
    tester,
  ) async {
    await create().init();
    unawaited(sockets.single.incoming.close());
    await tester.pump(Duration.zero);
    expect(sockets.single.incoming.hasListener, isFalse);
    expect(states, [LiveStreamStatus.reconnecting]);
    await tester.pump(const Duration(milliseconds: 999));
    expect(sockets, hasLength(1));
    await tester.pump(const Duration(milliseconds: 1));
    expect(sockets, hasLength(2));
    sockets.last.incoming.addError(StateError('socket error'));
    expect(sockets.last.sink.closed, isTrue);
    stream.close();
    await tester.pump(const Duration(minutes: 1));
    expect(sockets, hasLength(2));
    expect(states, [LiveStreamStatus.reconnecting]);
  });

  testWidgets('failed heartbeat disconnects and retries once', (tester) async {
    await create().init();
    final socket = sockets.single;
    socket.incoming.add(
      _packet(utf8.encode('{"code":0}'), operation: 8, version: 1),
    );
    await tester.pump(const Duration(seconds: 30));
    expect(socket.sink.operations, [7, 2]);
    socket.sink.failWrites = true;
    await tester.pump(const Duration(seconds: 30));
    expect(socket.sink.closed, isTrue);
    expect(diagnostics, contains('attempt=1 heartbeat=1'));
    await tester.pump(const Duration(seconds: 1));
    expect(sockets, hasLength(2));
    stream.close();
  });

  testWidgets('malformed data and listener errors preserve valid siblings', (
    tester,
  ) async {
    final received = <dynamic>[];
    final invalidHeader = _message(4);
    ByteData.sublistView(invalidHeader).setUint16(4, 30);
    create()
      ..addEventListener((_) => throw StateError('private-token'))
      ..addEventListener(received.add)
      ..onData('unexpected text')
      ..onData(Uint8List(15))
      ..onData(Uint8List(16))
      ..onData(
        Uint8List.fromList([
          ..._packet(
            zlib.encode([
              ..._message(1),
              ..._packet(utf8.encode('private-token')),
              ..._packet([0xff]),
              ...invalidHeader,
              ..._message(2),
              ...Uint8List(12),
            ]),
            version: 2,
          ),
          ..._packet([1, 2], version: 2),
          ..._packet([], operation: 3),
          ..._message(3),
        ]),
      );
    await tester.pump(Duration.zero);
    expect(received, [1, 2, 3]);
    expect(diagnostics.join(), contains('json=2'));
    expect(diagnostics.join(), contains('listener=2'));
    expect(diagnostics.join(), contains('compression=1'));
    expect(diagnostics.join(), isNot(contains('private-token')));
  });

  testWidgets('compressed bursts yield and preserve cross-frame order', (
    tester,
  ) async {
    final received = <dynamic>[];
    await create().init();
    stream.addEventListener(received.add);
    final source = sockets.single.incoming
      ..add(_packet(zlib.encode(_many(1000)), version: 2));
    expect(received.length, lessThanOrEqualTo(16));
    expect(source.isPaused, isTrue);
    source.add(_message(1000));
    await tester.pump(Duration.zero);
    expect(received, List.generate(1001, (i) => i));
    expect(source.isPaused, isFalse);
    stream.close();
  });

  testWidgets('close drops the queued tail and subsequent frames', (
    tester,
  ) async {
    final received = <dynamic>[];
    create()
      ..addEventListener(received.add)
      ..onData(_many(100));
    final before = received.length;
    expect(before, inInclusiveRange(1, 16));
    stream
      ..close()
      ..onData(_message(101));
    await tester.pump(const Duration(minutes: 1));
    expect(received, hasLength(before));
  });
}
