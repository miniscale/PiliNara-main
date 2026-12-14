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
}
