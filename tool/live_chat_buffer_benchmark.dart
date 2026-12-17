import 'dart:async';
import 'dart:collection';

import 'package:PiliPlus/pages/live_room/live_chat_buffer.dart';

const _messageCount = 100000;
const _batchSize = 20;

void main() {
  // Warm up both paths before comparing the fixed replay workload.
  _runActual(10000);
  _runReference(10000);
  final actual = _runActual(_messageCount);
  final reference = _runReference(_messageCount);
  if (actual.length != reference.length ||
      !_sameContents(actual.contents, reference.contents) ||
      actual.first != reference.first ||
      actual.last != reference.last ||
      actual.updates != reference.updates) {
    throw StateError('LiveChatBuffer diverged from list reference');
  }
  final actualMicros = actual.elapsed.inMicroseconds;
  final referenceMicros = reference.elapsed.inMicroseconds;

  print(
    'messages=$_messageCount batchSize=$_batchSize '
    'batches=${_messageCount ~/ _batchSize} capacity=500',
  );
  print('LiveChatBuffer: ${actualMicros}us updates=${actual.updates}');
  print('List/removeRange reference: ${referenceMicros}us');
  if (actualMicros > 0) {
    print('reference/actual=${(referenceMicros / actualMicros).toStringAsFixed(2)}x');
  }
  print('order=${actual.first}..${actual.last} length=${actual.length}');
}

_ReplayResult _runActual(int messageCount) {
  var updates = 0;
  final buffer = LiveChatBuffer<int>(
    canPublish: () => true,
    onPublish: () => updates++,
  );
  final stopwatch = Stopwatch()..start();
  for (var batchStart = 0; batchStart < messageCount; batchStart += _batchSize) {
    for (var i = batchStart; i < batchStart + _batchSize; i++) {
      buffer.add(i);
    }
    buffer.flush();
  }
  stopwatch.stop();
  final result = _ReplayResult(
    elapsed: stopwatch.elapsed,
    updates: updates,
    length: buffer.length,
    contents: List<int>.generate(buffer.length, (index) => buffer[index]),
    first: buffer[0],
    last: buffer[buffer.length - 1],
  );
  buffer.dispose();
  return result;
}

_ReplayResult _runReference(int messageCount) {
  final visible = <int>[];
  final pending = ListQueue<int>(LiveChatBuffer.capacity);
  Timer? timer;
  var updates = 0;
  final stopwatch = Stopwatch()..start();
  for (var batchStart = 0; batchStart < messageCount; batchStart += _batchSize) {
    for (var i = batchStart; i < batchStart + _batchSize; i++) {
      if (timer == null) {
        // Mirror the production predicate and timer-arm decision for each add.
        timer = Timer(LiveChatBuffer.interval, () {});
      }
      if (pending.length == LiveChatBuffer.capacity) pending.removeFirst();
      pending.addLast(i);
    }
    timer?.cancel();
    timer = null;
    if (pending.isNotEmpty) {
      final overflow = visible.length + pending.length - LiveChatBuffer.capacity;
      if (overflow > 0) visible.removeRange(0, overflow);
      visible.addAll(pending);
      pending.clear();
      updates++;
    }
  }
  stopwatch.stop();
  return _ReplayResult(
    elapsed: stopwatch.elapsed,
    updates: updates,
    length: visible.length,
    contents: List<int>.of(visible),
    first: visible.first,
    last: visible.last,
  );
}

final class _ReplayResult {
  const _ReplayResult({
    required this.elapsed,
    required this.updates,
    required this.length,
    required this.contents,
    required this.first,
    required this.last,
  });

  final Duration elapsed;
  final int updates;
  final int length;
  final List<int> contents;
  final int first;
  final int last;
}

bool _sameContents(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i++) {
    if (left[i] != right[i]) return false;
  }
  return true;
}
