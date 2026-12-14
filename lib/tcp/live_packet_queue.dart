part of 'package:PiliPlus/tcp/live.dart';

/// Keep compressed children ahead of their siblings and later socket frames.
class _LivePacketQueue {
  _LivePacketQueue(this._dispatch, this._record, this._subscription);

  final void Function(int, dynamic) _dispatch;
  final void Function(_Failure) _record;
  final StreamSubscription? Function() _subscription;
  static final _zlib = ZLibDecoder();
  static const _brotli = BrotliDecoder();
  final _pending = Queue<({Uint8List data, bool compressed})>();
  Timer? _continuation;
  bool _draining = false;

  void add(Uint8List data) {
    _pending.add((data: data, compressed: false));
    if (!_draining) _drain();
  }

  void _drain() {
    _draining = true;
    final watch = Stopwatch()..start();
    for (var n = 0; n < 16 && _pending.isNotEmpty; n++) {
      final frame = _pending.removeFirst();
      _decode(frame.data, frame.compressed);
      if (watch.elapsedMicroseconds >= 2000) break;
    }
    if (_pending.isNotEmpty) {
      if (_continuation == null) _subscription()?.pause();
      _continuation = Timer(Duration.zero, _drain);
    } else {
      _draining = false;
      if (_continuation != null) {
        _continuation = null;
        _subscription()?.resume();
      }
    }
  }

  void _decode(Uint8List data, bool compressed) {
    final header = PackageHeaderRes.fromBytesData(data);
    if (header == null) {
      _record(_Failure.header);
      return;
    }
    // Advance only by a verified total size, even if this body is invalid.
    if (header.totalSize < data.length) {
      _pending.addFirst((
        data: Uint8List.sublistView(data, header.totalSize),
        compressed: compressed,
      ));
    }
    if (header.headerSize < 16 || header.headerSize > header.totalSize) {
      _record(_Failure.header);
      return;
    }
    if (header.operationCode == 3) return;
    final body = Uint8List.sublistView(
      data,
      header.headerSize,
      header.totalSize,
    );
    switch (header.protocolVer) {
      case 0:
      case 1:
        final dynamic message;
        try {
          message = jsonDecode(utf8.decode(body));
        } catch (_) {
          _record(_Failure.json);
          return;
        }
        _dispatch(header.operationCode, message);
      case 2:
      case 3:
        if (compressed) {
          _record(_Failure.protocol);
          return;
        }
        try {
          final decoded = header.protocolVer == 2
              ? _zlib.convert(body)
              : _brotli.convert(body);
          _pending.addFirst((
            data: decoded is Uint8List ? decoded : Uint8List.fromList(decoded),
            compressed: true,
          ));
        } catch (_) {
          _record(_Failure.compression);
        }
      default:
        _record(_Failure.protocol);
    }
  }

  void clear() {
    _continuation?.cancel();
    _continuation = null;
    _draining = false;
    _pending.clear();
  }
}
