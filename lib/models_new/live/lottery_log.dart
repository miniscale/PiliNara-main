/// Orders storage operations and keeps the queue usable after a failed write.
class LotteryWriteQueue {
  Future<void> _tail = Future<void>.value();

  Future<void> run(Future<void> Function() write) {
    final operation = _tail.then((_) => write());
    // Let the caller report failure, while keeping later saves usable.
    _tail = operation.catchError((Object _) {});
    return operation;
  }
}

/// Serializes log snapshots so a slower old write cannot overwrite newer logs.
class LotteryLogPersistence {
  LotteryLogPersistence({required this.write});

  final Future<void> Function(List<String> logs) write;
  final _queue = LotteryWriteQueue();

  Future<void> save(Iterable<String> logs) {
    final snapshot = List<String>.unmodifiable(logs);
    return _queue.run(() => write(snapshot));
  }
}
