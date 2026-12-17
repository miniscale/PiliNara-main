import 'dart:async';

import 'package:PiliPlus/plugin/pl_player/utils/live_progress_scheduler.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('60 Hz live progress keeps timer constructions bounded for one minute', () {
    fakeAsync((async) {
      final scheduler = LiveProgressScheduler(
        onWake: (_) {},
        clock: () => async.elapsed,
      );
      var positionEvents = 0;
      scheduler.onProgress();
      final driver = Timer.periodic(
        const Duration(microseconds: 16667),
        (_) {
          positionEvents++;
          scheduler.onProgress();
        },
      );

      async.elapse(const Duration(seconds: 60));
      driver.cancel();

      expect(positionEvents, 3599);
      expect(scheduler.timerStartCount, greaterThan(0));
      // The old implementation rebuilt two timers per advancing position.
      // The shared deadline scheduler should stay below 2% of position events.
      expect(scheduler.timerStartCount, lessThan(positionEvents ~/ 50));
      scheduler.clear();
    });
  });

  test('stall deadline follows the last advancing position plus 15 seconds', () {
    fakeAsync((async) {
      final wakeups = <({int atMicros, int expired})>[];
      final scheduler = LiveProgressScheduler(
        onWake: (expired) => wakeups.add((
          atMicros: async.elapsed.inMicroseconds,
          expired: expired,
        )),
        clock: () => async.elapsed,
      );

      scheduler.startStallDeadline();
      async.elapse(const Duration(seconds: 14));
      scheduler.onProgress();
      async.elapse(const Duration(seconds: 1));

      expect(
        wakeups.where(
          (wake) => wake.expired & LiveProgressScheduler.stallExpired != 0,
        ),
        isEmpty,
      );

      async.elapse(const Duration(seconds: 14));
      final stall = wakeups.singleWhere(
        (wake) => wake.expired & LiveProgressScheduler.stallExpired != 0,
      );
      expect(stall.atMicros, const Duration(seconds: 29).inMicroseconds);
      scheduler.clear();
    });
  });

  test('a silent window reports a progress gap at its lazy deadline', () {
    fakeAsync((async) {
      final wakeups = <({int atMicros, int expired})>[];
      final scheduler = LiveProgressScheduler(
        onWake: (expired) {
          wakeups.add((
            atMicros: async.elapsed.inMicroseconds,
            expired: expired,
          ));
        },
        clock: () => async.elapsed,
      );

      scheduler.onProgress();
      async.elapse(const Duration(seconds: 1));
      scheduler.onProgress();
      async.elapse(const Duration(milliseconds: 2001));

      // The scheduler has no dedicated two-second timer. The next position
      // callback observes the gap on its monotonic clock and starts a new
      // stability window with that position as its first sample.
      expect(scheduler.onProgress(), LiveProgressScheduler.gapExpired);
      expect(wakeups, isEmpty);
      async.elapse(const Duration(seconds: 10));
      final gap = wakeups.singleWhere(
        (wake) => wake.expired & LiveProgressScheduler.gapExpired != 0,
      );
      expect(
        gap.atMicros,
        const Duration(seconds: 13).inMicroseconds + 1000,
      );
      scheduler.clear();
    });
  });

  test('a progress exactly on the two-second gap boundary starts a new window', () {
    fakeAsync((async) {
      final scheduler = LiveProgressScheduler(
        onWake: (_) {},
        clock: () => async.elapsed,
      );

      scheduler.onProgress();
      async.elapse(const Duration(seconds: 2));
      expect(scheduler.onProgress(), LiveProgressScheduler.gapExpired);
      scheduler.clear();
    });
  });

  test('continuous progress keeps the ten second stability window', () {
    fakeAsync((async) {
      final wakeups = <({int atMicros, int expired})>[];
      final scheduler = LiveProgressScheduler(
        onWake: (expired) => wakeups.add((
          atMicros: async.elapsed.inMicroseconds,
          expired: expired,
        )),
        clock: () => async.elapsed,
      );

      scheduler.onProgress();
      final driver = Timer.periodic(const Duration(milliseconds: 500), (_) {
        scheduler.onProgress();
      });
      async.elapse(const Duration(seconds: 10));
      driver.cancel();

      final stable = wakeups.singleWhere(
        (wake) => wake.expired & LiveProgressScheduler.stableExpired != 0,
      );
      expect(stable.atMicros, const Duration(seconds: 10).inMicroseconds);
      scheduler.clear();
    });
  });

  for (final invalidation in ['source switch', 'dispose']) {
    test('clear after $invalidation prevents stale deadline callbacks', () {
      fakeAsync((async) {
        final wakeups = <int>[];
        final scheduler = LiveProgressScheduler(
          onWake: wakeups.add,
          clock: () => async.elapsed,
        );

        scheduler.onProgress();
        scheduler.clear();
        async.elapse(const Duration(seconds: 20));

        expect(scheduler.hasTimer, isFalse);
        expect(wakeups, isEmpty);
      });
    });
  }
}
