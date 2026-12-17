import 'dart:async';
import 'dart:collection';

import 'package:collection/collection.dart';

/// Keep the list being read stable while the panel is paused or detached.
/// New messages always enter a separate bounded queue, even in PiP.
class LiveChatBuffer<T> {
  LiveChatBuffer({required this.canPublish, required this.onPublish});

  static const capacity = 500;
  static const interval = Duration(milliseconds: 200);
  final bool Function() canPublish;
  final void Function() onPublish;
  final _pending = ListQueue<T>(capacity);
  // Indexed reads and eviction from the front are both constant time. A List
  // would shift the retained history on every batch once it reaches capacity.
  final _visible = QueueList<T>(capacity);
  Timer? _timer;
  bool _disposed = false;

  bool get isEmpty => _visible.isEmpty && _pending.isEmpty;
  int get pendingCount => _pending.length;
  int get length => _visible.length;
  T operator [](int index) => _visible[index];

  void add(T item) {
    if (_disposed) return;
    if (_pending.length == capacity) _pending.removeFirst();
    _pending.addLast(item);
    if (_timer != null || !canPublish()) return;
    _timer = Timer(interval, flush);
  }

  void flush() {
    _timer?.cancel();
    _timer = null;
    if (_pending.isEmpty || !canPublish()) return;
    // Drain directly so publishing needs neither an iterator nor a second pass
    // to clear pending references. Neither queue grows past capacity.
    while (_pending.isNotEmpty) {
      if (_visible.length == capacity) _visible.removeFirst();
      _visible.addLast(_pending.removeFirst());
    }
    onPublish();
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _pending.clear();
    _visible.clear();
  }
}
