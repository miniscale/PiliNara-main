import 'package:PiliPlus/models_new/live/live_superchat/item.dart';
import 'package:PiliPlus/models_new/live/live_superchat/user_info.dart';
import 'package:PiliPlus/pages/live_room/superchat/superchat_buffer.dart';
import 'package:flutter_test/flutter_test.dart';

SuperChatItem _item(int id, {int room = 42, int end = 105}) => SuperChatItem(
  id: id,
  roomid: room,
  uid: 1,
  price: 30,
  backgroundColor: '',
  backgroundBottomColor: '',
  backgroundPriceColor: '',
  messageFontColor: '',
  startSime: 90,
  endTime: end,
  message: 'SC $id',
  token: '',
  ts: 90,
  userInfo: UserInfo(face: '', faceFrame: null, uname: '', nameColor: ''),
);

void main() {
  late SuperChatBuffer chat;
  late int updates;

  void init({bool persistent = true, DateTime Function() now = DateTime.now}) {
    updates = 0;
    chat = SuperChatBuffer(
      roomId: 42,
      persistent: persistent,
      now: now,
      onChanged: () => updates++,
    );
    addTearDown(chat.dispose);
  }

  Iterable<int> ids() => chat.items.map((item) => item.id);

  test('late history preserves live order and deduplicates within a room', () {
    init();
    chat
      ..addLive(_item(1, room: 43))
      ..addLive(_item(3))
      ..addLive(_item(4))
      ..addHistory([_item(2), _item(3), _item(2), _item(1)])
      ..addLive(_item(3));
    expect(ids(), [4, 3, 2, 1]);
    expect(updates, 3);
  });

  test('history first counts an overlapping live message only once', () {
    init();
    chat
      ..addHistory([_item(3), _item(2), _item(1)])
      ..addLive(_item(3))
      ..addLive(_item(4));
    expect(ids(), [4, 3, 2, 1]);
    expect(updates, 2);
    expect(chat.items.clear, throwsUnsupportedError);
  });

  test('persistent history stays bounded without a panel', () {
    init();
    for (var i = 0; i < 1000; i++) {
      chat.addLive(_item(i));
      if (i == 499) expect(chat.items.length, 500);
    }
    chat.addHistory([_item(1)]);
    expect(ids(), List.generate(500, (index) => 999 - index));
    expect(updates, 1000);
    chat.addLive(_item(0)); // An evicted ID is no longer retained.
    expect(chat.items.first.id, 0);
    expect(chat.items.last.id, 501);
  });

  test('large history never displaces live items or overflows the cap', () {
    init();
    chat
      ..addLive(_item(1234))
      ..addHistory(Iterable.generate(1000, _item));
    expect(chat.items.length, 500);
    expect(chat.items.first.id, 1234);
    expect(chat.items.last.id, 498);
    expect(updates, 2);
  });

  testWidgets('offscreen expiry uses the earliest deadline', (tester) async {
    final start = tester.binding.clock.now();
    init(
      persistent: false,
      now: () =>
          DateTime.fromMillisecondsSinceEpoch(100250)
              .add(tester.binding.clock.now().difference(start)),
    );
    chat
      ..addLive(_item(1))
      ..addHistory([_item(2, end: 102), _item(3, end: 100), _item(4, end: 102)])
      ..addLive(_item(5, end: 101))
      ..addLive(_item(6)..expired = true);
    expect(ids(), [5, 1, 2, 4]);
    await tester.pump(const Duration(milliseconds: 749));
    expect(chat.items.length, 4);
    await tester.pump(const Duration(milliseconds: 1));
    expect(ids(), [1, 2, 4]);
    await tester.pump(const Duration(seconds: 1));
    expect(ids(), [1]);
    await tester.pump(const Duration(seconds: 3));
    expect(chat.items, isEmpty);
    expect(updates, 6);
  });

  testWidgets('valid mode bounds bursts and rejects late events', (
    tester,
  ) async {
    init(
      persistent: false,
      now: () => DateTime.fromMillisecondsSinceEpoch(100000),
    );
    for (var i = 0; i < 1000; i++) {
      chat.addLive(_item(i));
    }
    expect(chat.items.length, 500);
    chat
      ..dispose()
      ..addHistory([_item(1001)])
      ..addLive(_item(1002));
    await tester.pump(const Duration(seconds: 10));
    expect(chat.items, isEmpty);
    expect(updates, 1000);
  });
}
