import 'package:PiliPlus/models_new/live/live_danmaku/danmaku_msg.dart';
import 'package:PiliPlus/models_new/live/live_danmaku/live_emote.dart';
import 'package:PiliPlus/pages/danmaku/danmaku_model.dart';
import 'package:PiliPlus/pages/live_room/widgets/chat_panel.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final emote = BaseEmote.fromJson({
    'url': 'https://example.com/emote.png',
    'emoticon_unique': 'official_1',
    'width': 24,
  });

  InlineSpan span(Map<String, BaseEmote>? emots, {BaseEmote? whole}) =>
      LiveRoomChatPanel.buildMessageSpan(
        2,
        DanmakuMsg(
          name: 'User',
          text: '你好[+]世界',
          emots: emots,
          uemote: whole,
          extra: const LiveDanmaku(id: '1', mid: 1, dmType: 0, ts: 0, ct: 0),
        ),
      );

  test('absent, empty and empty-key emote maps preserve plain text', () {
    for (final map in <Map<String, BaseEmote>?>[
      null,
      {},
      {'': emote},
    ]) {
      final text = span(map) as TextSpan;
      expect(text.text, '你好[+]世界');
      expect(text.children, isNull);
    }
  });

  test('valid keys remain literal and ignore any empty key', () {
    final text = span({'': emote, '[+]': emote}) as TextSpan;
    expect(text.toPlainText(includePlaceholders: false), '你好世界');
    expect(text.children!.whereType<WidgetSpan>(), hasLength(1));
  });

  test('whole-message emotes retain priority', () {
    expect(span({}, whole: emote), isA<WidgetSpan>());
  });
}
