import 'lottery_session.dart' show positiveInteger;

/// Only for the dedicated GetWinners response requested with this lottery ID.
/// The source protocol can omit the ID; an explicit invalid/conflicting ID
/// must never be replaced with the request's ID.
Map<String, dynamic>? redPocketWinnersForRequest(Map<String, dynamic> data, int id) {
  if (positiveInteger(id) == null) return null;
  const keys = ['id', 'lot_id', 'lottery_id', 'lotteryId'];
  if (keys.any(data.containsKey)) {
    for (final key in keys) {
      if (data.containsKey(key) && positiveInteger(data[key]) != id) return null;
    }
    return lotteryPayloadWithId(data, id);
  }
  if (!const ['winner_info', 'winner_list', 'winners']
      .any((key) => data[key] is List)) return null;
  return {...data, 'lot_id': id};
}

const _viewerAliases = [
  'is_fansclub', '_viewer_is_fansclub', 'viewer_is_fansclub', 'viewerIsFansclub',
];

// Match LiveLottery's boolean semantics. Unknown is sticky while walking back
// through the selected activity's parents; sibling activities contribute nothing.
void _mergeViewerHints(Map<String, dynamic> selected, Map<String, dynamic> parent) {
  bool? viewer;
  var present = false;
  var unknown = false;
  for (final fields in [selected, parent]) {
    for (final key in _viewerAliases) {
      if (!fields.containsKey(key)) continue;
      present = true;
      final raw = fields[key];
      final bool? value;
      if (raw is bool) {
        value = raw;
      } else if (raw == 0 || raw == '0' || raw == 'false') {
        value = false;
      } else if (raw == 1 || raw == '1' || raw == 'true') {
        value = true;
      } else {
        value = null;
      }
      if (value == null || (viewer != null && viewer != value)) unknown = true;
      if (value != null) viewer = value;
    }
  }
  for (final key in _viewerAliases) {
    if (parent.containsKey(key) && !selected.containsKey(key)) {
      selected[key] = parent[key];
    }
  }
  if (present) selected['_viewer_is_fansclub'] = unknown ? null : viewer;
}

/// Selects only the requested activity from known detail response containers.
Map<String, dynamic>? lotteryPayloadWithId(Object? value, int id) {
  if (value is List) {
    for (final item in value) {
      final nested = lotteryPayloadWithId(item, id);
      if (nested != null) return nested;
    }
    return null;
  }
  if (value is! Map) return null;
  final map = Map<String, dynamic>.fromEntries(
    value.entries.where((entry) => entry.key is String)
        .map((entry) => MapEntry(entry.key as String, entry.value)),
  );
  int? found;
  for (final key in const ['id', 'lot_id', 'lottery_id', 'lotteryId']) {
    if (!map.containsKey(key)) continue;
    final parsed = positiveInteger(map[key]);
    // Conflicting identities cannot safely establish which event this is.
    if (parsed == null || (found != null && found != parsed)) return null;
    found = parsed;
  }
  if (found == id) {
    _mergeViewerHints(map, const {});
    return map;
  }
  for (final key in const [
    'data', 'anchor', 'lottery', 'lottery_info', 'info', 'lot_info', 'list', 'items',
  ]) {
    final nested = lotteryPayloadWithId(map[key], id);
    if (nested != null) {
      _mergeViewerHints(nested, map);
      return nested;
    }
  }
  return null;
}
