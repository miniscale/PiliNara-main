import 'dart:async';

import 'package:PiliPlus/models_new/live/live_superchat/item.dart';
import 'package:collection/collection.dart';

/// One room's SC list, independent of whether its panel is mounted.
class SuperChatBuffer {
  SuperChatBuffer({
    required this.roomId,
    required this.persistent,
    required this.onChanged,
    this.now = DateTime.now,
  });

  static const capacity = 500;
  final int roomId;
  final bool persistent;
  final void Function() onChanged;
  final DateTime Function() now;
  final _items = QueueList<SuperChatItem>();
  final _ids = <int>{};
  late final items = UnmodifiableListView(_items);
  bool _disposed = false;
  Timer? _timer;
  int? _nextExpiry;

  void addLive(SuperChatItem item) {
    if (_disposed || !_accept(item)) return;
    if (_items.length == capacity) _ids.remove(_items.removeLast().id);
    _items.addFirst(item);
    onChanged();
  }

  /// Preserve API order after any live messages that arrived during the fetch.
  void addHistory(Iterable<SuperChatItem> history) {
    if (_disposed) return;
    final before = _items.length;
    for (final item in history) {
      if (_items.length == capacity) break;
      if (_accept(item)) _items.addLast(item);
    }
    if (_items.length != before) onChanged();
  }

  bool _accept(SuperChatItem item) {
    if (item.roomid != roomId || _ids.contains(item.id)) return false;
    if (!persistent) {
      final nowMs = now().millisecondsSinceEpoch;
      if (item.expired || item.endTime <= nowMs ~/ 1000) return false;
      if (_nextExpiry == null || item.endTime < _nextExpiry!) {
        _schedule(item.endTime, nowMs);
      }
    }
    return _ids.add(item.id);
  }

  // Only the earliest deadline needs a timer. An evicted item can cause an
  // early wake-up, but never keeps the item itself alive or delays expiry.
  void _schedule(int endTime, int nowMs) {
    _timer?.cancel();
    _nextExpiry = endTime;
    _timer = Timer(Duration(milliseconds: endTime * 1000 - nowMs), _expire);
  }

  void _expire() {
    _nextExpiry = null;
    _timer = null;
    final nowMs = now().millisecondsSinceEpoch;
    final before = _items.length;
    _items.removeWhere((item) {
      if (item.expired || item.endTime <= nowMs ~/ 1000) {
        _ids.remove(item.id);
        return true;
      }
      if (_nextExpiry == null || item.endTime < _nextExpiry!) {
        _nextExpiry = item.endTime;
      }
      return false;
    });
    if (_nextExpiry case final next?) _schedule(next, nowMs);
    if (_items.length != before) onChanged();
  }

  void removeOldest() {
    if (_items.isEmpty) return;
    _ids.remove(_items.removeLast().id);
    if (_items.isEmpty) {
      _timer?.cancel();
      _timer = null;
      _nextExpiry = null;
    }
    onChanged();
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _nextExpiry = null;
    _items.clear();
    _ids.clear();
  }
}
