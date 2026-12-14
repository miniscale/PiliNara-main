import 'dart:collection';
import 'dart:math';

import 'package:PiliPlus/plugin/pl_player/models/preview_timeline.dart';
import 'package:flutter_test/flutter_test.dart';

class _CountingIndex extends ListBase<int> {
  int reads = 0;

  @override
  int get length => 4096;
  @override
  set length(int value) => throw UnsupportedError('read only');
  @override
  void operator []=(int index, int value) =>
      throw UnsupportedError('read only');
  @override
  int operator [](int index) {
    reads++;
    return index;
  }
}

void main() {
  test(
    'preserves frame offset, duplicates, boundaries and malformed order',
    () {
      for (final index in <List<int>>[
        [],
        [0],
        [0, 0, 0, 2, 6, 9, 9],
        [3, 1, 7, 1, 0],
      ]) {
        final original = index.toList();
        final timeline = PreviewTimeline(index);
        for (var second = -2; second <= 12; second++) {
          final count = original.where((time) => time <= second).length;
          expect(timeline.frameAt(second), max(0, count - 2));
        }
        expect(index, original);
      }
    },
  );

  test(
    'checks order once, searches logarithmically and caches same second',
    () {
      final index = _CountingIndex();
      final timeline = PreviewTimeline(index);
      index.reads = 0;
      expect(timeline.frameAt(1200), 1199);
      expect(index.reads, inInclusiveRange(1, 13));
      index.reads = 0;
      for (var i = 0; i < 60; i++) {
        expect(timeline.frameAt(1200), 1199);
      }
      expect(index.reads, 0);
      expect(timeline.frameAt(330), 329);
      expect(index.reads, inInclusiveRange(1, 13));
    },
  );
}
