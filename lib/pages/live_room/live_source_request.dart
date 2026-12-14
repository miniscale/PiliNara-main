import 'package:PiliPlus/models_new/live/live_room_play_info/codec.dart';
import 'package:PiliPlus/models_new/live/live_room_play_info/stream.dart';

/// A room can lose the shared player without being disposed. A request that
/// started before it lost ownership must stay invalid even after it returns.
class LiveSourceRequests {
  LiveSourceRequests(this._ownsPlayer);

  final bool Function() _ownsPlayer;
  int _generation = 0;

  void invalidate() => _generation++;

  Future<void> run(
    Future<void> Function(bool Function() isCurrent) load,
  ) async {
    if (!_ownsPlayer()) return;
    final generation = ++_generation;
    await load(() => generation == _generation && _ownsPlayer());
  }
}

typedef LiveStreamChoice = ({int stream, int format, int codec, int url});

extension LiveStreamSelection on List<Stream> {
  CodecItem? codecAt(LiveStreamChoice choice) {
    final item = elementAtOrNull(choice.stream)?.format
        .elementAtOrNull(choice.format)
        ?.codec
        .elementAtOrNull(choice.codec);
    if (item == null ||
        item.baseUrl.isEmpty ||
        choice.url < 0 ||
        choice.url >= item.urlInfo.length) {
      return null;
    }
    return item;
  }

  /// Match the whole preference, never a mixture of indices from two streams.
  LiveStreamChoice? selectStream(List<dynamic>? preference, int url) {
    LiveStreamChoice? fallback;
    for (final (i, stream) in indexed) {
      for (final (j, format) in stream.format.indexed) {
        for (final (k, codec) in format.codec.indexed) {
          if (codec.baseUrl.isEmpty || codec.urlInfo.isEmpty) continue;
          final choice = (
            stream: i,
            format: j,
            codec: k,
            url: url >= 0 && url < codec.urlInfo.length ? url : 0,
          );
          fallback ??= choice;
          if (preference == null ||
              preference.length != 3 ||
              (stream.protocolName == preference[0] &&
                  format.formatName == preference[1] &&
                  codec.codecName == preference[2])) {
            return choice;
          }
        }
      }
    }
    return fallback;
  }
}
