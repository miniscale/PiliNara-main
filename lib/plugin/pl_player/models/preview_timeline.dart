import 'dart:math' show max;

import 'package:collection/collection.dart';

/// One immutable-by-convention time index per video shot response.
final class PreviewTimeline {
  PreviewTimeline(this.index)
    : _sorted = index.isSorted(Comparable.compare)
          ? index
          : (index.toList()..sort());

  final List<int> index;
  final List<int> _sorted;
  int? _seconds;
  late int _frame;

  int frameAt(int seconds) {
    if (_seconds == seconds) return _frame;

    // Count all timestamps <= seconds, including duplicates. Sorting a copy
    // for malformed responses preserves the original count and image order.
    var low = 0;
    var high = _sorted.length;
    while (low < high) {
      final middle = low + ((high - low) >> 1);
      if (_sorted[middle] <= seconds) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    _seconds = seconds;
    return _frame = max(0, low - 2);
  }
}
