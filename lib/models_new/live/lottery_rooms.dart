/// The durable identity and display name of a monitored room.
class LotteryRoomConfig {
  const LotteryRoomConfig({required this.id, required this.title, this.enabled = true, this.notifyLive = false});

  final String id;
  final String title;
  final bool enabled;
  final bool notifyLive;

  /// Match manual room entry: positive decimal digits, normalized once.
  static String? parseId(Object? value) {
    if (value is! String && value is! int) return null;
    final input = value.toString().trim();
    if (input.isEmpty || input.codeUnits.any((code) => code < 48 || code > 57)) {
      return null;
    }
    final id = int.tryParse(input);
    return id != null && id > 0 ? id.toString() : null;
  }

  /// Accept a room number or a direct Bilibili live-room URL without resolving
  /// redirects. Durable settings continue to use [parseId], never URLs.
  static String? parseInput(String value) {
    final input = value.trim();
    final id = parseId(input);
    if (id != null) return id;
    if (input.contains(RegExp(r'\s'))) return null;
    final address = input.toLowerCase().startsWith('live.bilibili.com/')
        ? 'https://$input'
        : input;
    // Match the original address before URI normalization can erase explicit
    // default ports, decode digits or collapse non-direct paths.
    final match = RegExp(
      r'^https?://live\.bilibili\.com/([0-9]+)/?(?:[?#].*)?$',
      caseSensitive: false,
    ).firstMatch(address);
    return match == null ? null : parseId(match.group(1));
  }

  /// Ignore individual corrupt entries and keep the first canonical identity.
  static List<LotteryRoomConfig> restore(Object? saved, {bool allowReminders = false}) {
    if (saved is! List) return [];
    final result = <LotteryRoomConfig>[];
    final ids = <String>{};
    for (final item in saved) {
      if (item is! Map) continue;
      final id = parseId(item['id']);
      if (id == null || !ids.add(id)) continue;
      final title = item['title'];
      result.add(LotteryRoomConfig(
        id: id,
        title: title is String ? title : '',
        enabled: !item.containsKey('enabled') || item['enabled'] == true,
        notifyLive: allowReminders && item['notifyLive'] == true,
      ));
    }
    return result;
  }
}

/// Fresh room_init identity links every historical canonical-room record to
/// the current input alias. Never guess this link from a title or activity ID.
class LotteryRoomResolution {
  const LotteryRoomResolution._(this.requestedId, this.canonicalId, this.observedAt);
  final int requestedId;
  final int canonicalId;
  final DateTime observedAt;

  static int? _id(Object? value) {
    if (value is int) return value > 0 && value <= 9007199254740991 ? value : null;
    if (value is String && RegExp(r'^[0-9]+$').hasMatch(value)) {
      return _id(int.tryParse(value));
    }
    return null;
  }

  static LotteryRoomResolution? fromRoomInit(Map data, int requestedId, DateTime at) {
    if (_id(requestedId) == null) return null;
    int? canonical;
    for (final field in const ['room_id', 'roomid', 'real_room_id']) {
      if (!data.containsKey(field)) continue;
      final value = _id(data[field]);
      if (value == null || (canonical != null && canonical != value)) return null;
      canonical = value;
    }
    return canonical == null ? null : LotteryRoomResolution._(requestedId, canonical, at);
  }

  int? canonicalFor(int requestedId, DateTime now) => this.requestedId != requestedId ||
      now.isBefore(observedAt) || now.difference(observedAt) >= const Duration(minutes: 5)
      ? null : canonicalId;
}

/// Per-room cancellation; re-enabling never revives previously captured work.
class LotteryRoomRunState {
  LotteryRoomRunState({bool enabled = true}) : _enabled = enabled;

  bool _enabled;
  int _generation = 0;
  bool get enabled => _enabled;
  int get generation => _generation;

  void setEnabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    _generation++;
  }

  bool allows(int generation) => _enabled && generation == _generation;
}
