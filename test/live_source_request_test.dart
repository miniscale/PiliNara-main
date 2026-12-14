import 'dart:async' show Completer;

import 'package:PiliPlus/models_new/live/live_room_play_info/stream.dart';
import 'package:PiliPlus/pages/live_room/live_source_request.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a later request supersedes an outstanding room response', () async {
    final requests = LiveSourceRequests(() => true);
    final pending = Completer<void>();
    final applied = <int>[];
    final old = requests.run((current) async {
      await pending.future;
      if (current()) applied.add(1);
    });
    await requests.run((current) async {
      if (current()) applied.add(2);
    });
    pending.complete();
    await old;
    expect(applied, [2]);
  });

  test('leaving and reclaiming a room never revives old work', () async {
    var owns = true;
    final requests = LiveSourceRequests(() => owns);
    late bool Function() check;
    await requests.run((current) async {
      check = current;
    });
    expect(check(), isTrue);
    owns = false;
    expect(check(), isFalse);
    requests.invalidate();
    await requests.run((_) async => fail('inactive page started a request'));
    owns = true;
    expect(check(), isFalse);
    await requests.run((current) async => expect(current(), isTrue));
  });

  Stream source(String protocol, String name, List<String> codecs) =>
      Stream.fromJson({
        'protocol_name': protocol,
        'format': [
          {
            'format_name': name,
            'codec': [
              for (final codec in codecs)
                {
                  'codec_name': codec,
                  'current_qn': 400,
                  'accept_qn': [400],
                  'base_url': '/live',
                  'url_info': [
                    {'host': 'https://example.invalid', 'extra': ''},
                  ],
                },
            ],
          },
        ],
      }, null);

  test('selection matches the complete tuple and clamps a stale CDN', () {
    final streams = [
      source('http_stream', 'flv', ['avc']),
      source('http_hls', 'ts', ['avc', 'hevc']),
    ];
    final choice = streams.selectStream(['http_hls', 'ts', 'hevc'], 4)!;
    expect(choice, (stream: 1, format: 0, codec: 1, url: 0));
    expect(streams.codecAt(choice)?.codecName, 'hevc');
    expect(streams.selectStream(['http_hls', 'flv', 'hevc'], 0)?.stream, 0);
  });

  test('empty and stale stream options cannot be applied', () {
    final streams = [
      source('http_hls', 'ts', ['avc', 'hevc']),
    ];
    final codecs = streams.single.format.single.codec;
    codecs.first.urlInfo.clear();
    final choice = streams.selectStream(null, 0)!;
    expect(choice.codec, 1);
    codecs.last.baseUrl = '';
    expect(streams.codecAt(choice), isNull);
    expect(streams.selectStream(null, 0), isNull);
    streams.clear();
    expect(streams.codecAt(choice), isNull);
  });
}
