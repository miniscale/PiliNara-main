/// One assistant page owns the ledger and settings in this Dart isolate.
/// Closing a page stops accepting work, but ownership is retained until all
/// accepted operations (including queued writes and submitted requests) settle.
class LotteryPageCoordinator {
  LotteryPageLease? _owner;

  LotteryPageLease? acquire() {
    if (_owner != null) return null;
    return _owner = LotteryPageLease._(this);
  }
}

class LotteryPageLease {
  LotteryPageLease._(this._coordinator);
  final LotteryPageCoordinator _coordinator;
  bool _released = false;
  int _pending = 0;

  Future<T> run<T>(Future<T> Function() operation) async {
    if (_released) throw StateError('助手页面已关闭，不能开始新操作');
    _pending++;
    try {
      return await operation();
    } finally {
      _pending--;
      _tryRelease();
    }
  }

  void release() {
    _released = true;
    _tryRelease();
  }

  void _tryRelease() {
    if (_released && _pending == 0 && identical(_coordinator._owner, this)) {
      _coordinator._owner = null;
    }
  }
}
