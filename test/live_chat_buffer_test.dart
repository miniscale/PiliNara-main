import 'dart:collection';

import 'package:PiliPlus/pages/live_room/live_chat_buffer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late LiveChatBuffer<int> chat;
  late bool visible;
  late int updates;

  setUp(() {
    visible = true;
    updates = 0;
    chat = LiveChatBuffer<int>(
      canPublish: () => visible,
      onPublish: () => updates++,
    );
  });
  tearDown(() => chat.dispose());

  testWidgets('detached panel keeps the latest 500', (tester) async {
    visible = false;
    for (var i = 0; i < 100000; i++) {
      chat.add(i);
    }
    await tester.pump(const Duration(minutes: 1));
    expect(updates, 0);
    expect(chat.length, 0);
    expect(chat.pendingCount, 500);
    visible = true;
    chat.flush();
    expect(updates, 1);
    expect(chat.length, 500);
    expect(chat.pendingCount, 0);
    expect(chat[0], 99500);
    expect(chat[499], 99999);
  });

  testWidgets('100 messages/s yield five batches plus a tail', (tester) async {
    for (var i = 0; i < 100; i++) {
      chat.add(i);
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(updates, 5);
    expect(chat.length, 100);
    chat.add(100);
    await tester.pump(LiveChatBuffer.interval);
    expect(updates, 6);
    expect(chat[100], 100);
    await tester.pump(const Duration(seconds: 1));
    expect(updates, 6);
  });

  testWidgets('scrollback freezes rows and catches up', (tester) async {
    for (var i = 0; i < 500; i++) {
      chat.add(i);
    }
    chat
      ..flush()
      ..add(500);
    visible = false;
    await tester.pump(LiveChatBuffer.interval);
    expect(updates, 1);
    expect(chat[0], 0);
    for (var i = 501; i < 10500; i++) {
      chat.add(i);
    }
    expect(chat.length, 500);
    expect(chat[499], 499);
    expect(chat.pendingCount, 500);
    visible = true;
    chat.flush();
    expect(updates, 2);
    expect(chat[0], 10000);
    expect(chat[499], 10499);
    chat.add(10500);
    await tester.pump(LiveChatBuffer.interval);
    expect(chat.length, 500);
    expect(chat[0], 10001);
    expect(chat[499], 10500);
    expect(updates, 3);
  });

  testWidgets('disposal cancels batches and late events', (tester) async {
    chat
      ..add(0)
      ..flush()
      ..add(1)
      ..dispose()
      ..add(2)
      ..flush();
    await tester.pump(LiveChatBuffer.interval);
    expect(chat.isEmpty, isTrue);
    expect(updates, 1);
  });

  testWidgets('100000-message replay matches the original list buffer', (
    tester,
  ) async {
    final reference = _ListChatReference();
    var published = 0;

    void verify() {
      expect(chat.length, reference.visible.length);
      expect(chat.pendingCount, reference.pending.length);
      expect(updates, published);
      expect(
        List.generate(chat.length, (index) => chat[index]),
        reference.visible,
      );
      expect(chat.length, lessThanOrEqualTo(LiveChatBuffer.capacity));
      expect(chat.pendingCount, lessThanOrEqualTo(LiveChatBuffer.capacity));
    }

    void flush() {
      chat.flush();
      if (reference.flush(visible)) published++;
      verify();
    }

    for (var i = 0; i < 100000; i++) {
      // Repeat foreground, scrollback and detached/PiP-like publication gates.
      // The reference retains its visible rows during either blocked phase.
      final phase = i % 10000;
      if (phase == 3000 || phase == 6000) visible = false;
      if (phase == 5000 || phase == 9000) {
        visible = true;
        flush();
      }
      chat.add(i);
      reference.add(i);
      // Exercise small batches, wrapped heads and over-capacity hidden bursts.
      if (i % 20 == 19) flush();
    }
    flush();
    expect(chat[0], 99500);
    expect(chat[499], 99999);
    expect(() => chat[-1], throwsRangeError);
    expect(() => chat[chat.length], throwsRangeError);

    // Leave both histories populated and a foreground batch timer outstanding.
    chat.add(100000);
    visible = false;
    for (var i = 100001; i < 101000; i++) {
      chat.add(i);
    }
    expect(chat.length, 500);
    expect(chat.pendingCount, 500);
    final beforeDispose = updates;
    chat
      ..dispose()
      ..dispose();
    visible = true;
    chat
      ..add(101000)
      ..flush();
    await tester.pump(LiveChatBuffer.interval);
    expect(chat.length, 0);
    expect(chat.pendingCount, 0);
    expect(chat.isEmpty, isTrue);
    expect(updates, beforeDispose);
    expect(() => chat[0], throwsRangeError);
  });

  testWidgets('nullable messages survive queue wrap and full replacement', (
    tester,
  ) async {
    final nullable = LiveChatBuffer<int?>(
      canPublish: () => visible,
      onPublish: () {},
    );
    addTearDown(nullable.dispose);
    for (var i = 0; i < 1200; i++) {
      nullable.add(i.isEven ? null : i);
      if (i % 7 == 6) nullable.flush();
    }
    nullable.flush();
    expect(
      List.generate(nullable.length, (index) => nullable[index]),
      List<int?>.generate(500, (index) => index.isEven ? null : index + 700),
    );
    visible = false;
    for (var i = 0; i < 500; i++) {
      nullable.add(null);
    }
    visible = true;
    nullable.flush();
    expect(nullable.length, 500);
    expect(
      List.generate(nullable.length, (index) => nullable[index]),
      everyElement(isNull),
    );
  });
}

/// The pre-optimization algorithm, kept as an independent replay oracle.
class _ListChatReference {
  final visible = <int>[];
  final pending = ListQueue<int>();

  void add(int item) {
    if (pending.length == 500) pending.removeFirst();
    pending.addLast(item);
  }

  bool flush(bool canPublish) {
    if (pending.isEmpty || !canPublish) return false;
    final overflow = visible.length + pending.length - 500;
    if (overflow > 0) visible.removeRange(0, overflow);
    visible.addAll(pending);
    pending.clear();
    return true;
  }
}
