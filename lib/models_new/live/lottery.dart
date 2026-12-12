import 'package:PiliPlus/models_new/live/lottery_eligibility.dart';

/// A detected lottery, not a confirmation of eligibility or participation.
class LiveLottery {
  const LiveLottery({
    required this.id,
    required this.kind,
    required this.prize,
    required this.requirement,
    this.joinSafety,
    this.joinSafetyReason,
    this.endsAt,
    this.identityCondition,
  });

  final int id;
  final String kind;
  final String prize;
  final String requirement;
  /// Conservative classification from public payload fields; never authorizes a request.
  final bool? joinSafety;
  final String? joinSafetyReason;
  final DateTime? endsAt;

  /// Raw structured identity requirements, never participation authority.
  /// Absent for legacy/manual fixtures and red pockets with a separate protocol.
  final LotteryEligibilityCondition? identityCondition;

  /// Shared discovery filter for lists, summaries and counts. Visibility grants
  /// nothing and never changes the independent conservative joinSafety result.
  bool visibleWithIdentityFilters({
    required bool safeOnly,
    LotteryEligibilityPreferences preferences = const LotteryEligibilityPreferences(),
  }) {
    if (safeOnly && joinSafety != true) return false;
    final condition = identityCondition;
    return condition == null || !preferences.filters(condition.kind);
  }

  /// Read-only protocol diagnostics; no account observation or inferred consent.
  String? get identityDiagnosticText {
    final condition = identityCondition;
    if (condition == null) return null;
    final kind = condition.kind;
    final identityName = switch (kind) {
      LotteryEligibilityKind.medal => '勋章（类型2）',
      LotteryEligibilityKind.guard => '大航海（类型3）',
      LotteryEligibilityKind.level => '等级（类型5）',
      _ => null,
    };
    if (identityName != null) {
      return '$identityName身份条件未核验，不能参与；关闭过滤仅改变展示，不授予参与资格';
    }
    final diagnosis = LotteryEligibilityDiagnosis.diagnose(condition);
    if (kind == LotteryEligibilityKind.follow) {
      return '关注条件未核验，仍须沿用独立关注核验流程；展示不授予参与资格';
    }
    if (diagnosis.status == LotteryEligibilityStatus.satisfied) {
      return '接口未声明身份限制；不代表其他参与条件已满足，也不授予参与资格';
    }
    return '身份条件未知（字段缺失、非法、冲突或类型未支持），不能据此参与';
  }

  bool get expired => endsAt != null && !endsAt!.isAfter(DateTime.now());

  static int number(Object? value) {
    if (value is int) return value;
    if (value is double && value.isFinite && value == value.truncateToDouble()) {
      return value.toInt();
    }
    final parsed = int.tryParse(value?.toString() ?? '');
    return parsed ?? 0;
  }

  static String text(Object? value) => value is String ? value.trim() : '';

  static Map _map(Object? value, String field) {
    if (value is Map) return value;
    throw FormatException('$field must be an object');
  }

  static List _list(Object? value, String field) {
    if (value is List) return value;
    throw FormatException('$field must be a list');
  }

  static DateTime? _timestamp(int seconds) {
    if (seconds <= 0 || seconds > 253402300799) return null;
    return DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
  }

  static DateTime? _endTime(Map data, DateTime now, {bool anchor = false}) {
    const endKeys = ['end_time', 'endTime'];
    const serverKeys = ['current_time', 'current_timestamp', 'currentTime'];
    final end = _integerAliases(data, endKeys);
    final server = _integerAliases(data, serverKeys);
    if ((endKeys.any(data.containsKey) && end == null) ||
        (serverKeys.any(data.containsKey) && server == null) ||
        (server != null && server > 253402300799)) return null;
    DateTime? resolve(int seconds) {
      final absolute = _timestamp(seconds);
      if (absolute == null) return null;
      if (server != null && server > 0 && (seconds - server).abs() < 3153600000) {
        return now.add(Duration(seconds: seconds - server));
      }
      return absolute;
    }
    if (end != null && end > 0) return resolve(end);
    if (anchor && data.containsKey('time')) {
      final remaining = _nonNegativeInteger(data['time']);
      return remaining != null && remaining < 3153600000
          ? now.add(Duration(seconds: remaining)) : null;
    }
    final start = _integerAliases(data, ['start_time', 'startTime']);
    final duration = _integerAliases(data, ['last_time', 'lastTime']);
    if (!anchor && start != null && start > 0 &&
        duration != null && duration > 0 && duration < 3153600000) {
      return resolve(start + duration);
    }
    return null;
  }

  // Safety checks must never use number(): its display fallback erases bad data.
  static int? _nonNegativeInteger(Object? value) {
    if (value is int) {
      return value >= 0 && value <= 9007199254740991 ? value : null;
    }
    if (value is double) {
      if (!value.isFinite || value < 0 || value > 9007199254740991 ||
          value != value.truncateToDouble()) return null;
      return value.toInt();
    }
    if (value is String && RegExp(r'^\d+$').hasMatch(value.trim())) {
      final parsed = int.tryParse(value.trim());
      return parsed != null && parsed >= 0 && parsed <= 9007199254740991
          ? parsed : null;
    }
    return null;
  }

  static bool? _boolean(Object? value) {
    if (value is bool) return value;
    if (value == 0 || value == '0' || value == 'false') return false;
    if (value == 1 || value == '1' || value == 'true') return true;
    return null;
  }

  static int? _integerAliases(Map data, List<String> keys) {
    int? result;
    for (final key in keys) {
      if (!data.containsKey(key)) continue;
      final value = _nonNegativeInteger(data[key]);
      if (value == null || (result != null && result != value)) return null;
      result = value;
    }
    return result;
  }

  static bool? _viewerFansclub(Map data) {
    bool? result;
    for (final key in const [
      '_viewer_is_fansclub', 'viewer_is_fansclub', 'viewerIsFansclub',
    ]) {
      if (!data.containsKey(key)) continue;
      final value = _boolean(data[key]);
      if (value == null || (result != null && result != value)) return null;
      result = value;
    }
    return result;
  }

  // Unknown wins over conditions: malformed/conflicting fields stay unknown.
  static bool? _combine(Iterable<bool?> checks) {
    if (checks.contains(null)) return null;
    return !checks.contains(false);
  }

  static List<bool?> _extraActions(Map data) {
    final checks = <bool?>[];
    for (final keys in const [
      ['gift_id', 'giftId'], ['gift_num', 'giftNum'],
      ['gift_price', 'giftPrice'], ['cur_gift_num', 'curGiftNum'],
      ['join_type', 'joinType'], ['require_type', 'requireType'],
    ]) {
      if (keys.any(data.containsKey)) {
        final value = _integerAliases(data, keys);
        final unknownCode = value != null &&
            ((keys.first == 'join_type' && value > 1) ||
             (keys.first == 'require_type' && value > 5));
        checks.add(value == null || unknownCode ? null : value == 0);
      }
    }
    if (const ['require_value', 'requireValue'].any(data.containsKey)) {
      final value = _integerAliases(data, ['require_value', 'requireValue']);
      final type = _integerAliases(data, ['require_type', 'requireType']);
      checks.add(value == null ? null : value == 0 ? true :
          type == null || type == 0 ? null : false);
    }
    for (final key in const [
      'need_follow', 'needFollow', 'need_join_fans_club', 'needJoinFansClub',
      'need_join_fan_club', 'needJoinFanClub', 'need_buy', 'needBuy', 'need_pay', 'needPay',
    ]) {
      if (!data.containsKey(key)) continue;
      final value = _boolean(data[key]);
      checks.add(value == null ? null : !value);
    }
    if (data.containsKey('danmu')) {
      final value = data['danmu'];
      checks.add(value is String ? value.trim().isEmpty : null);
    }
    // Validate viewer aliases even when this lottery does not require membership.
    if (const ['_viewer_is_fansclub', 'viewer_is_fansclub', 'viewerIsFansclub']
        .any(data.containsKey)) {
      checks.add(_viewerFansclub(data) == null ? null : true);
    }
    return checks;
  }

  static bool? _conditionText(Map data, {
    bool conditionKnown = false,
    bool fansclubSatisfied = false,
  }) {
    for (final key in const [
      'require_text', 'requireText', 'join_requirement_text', 'join_type_text',
      'disable_text', 'disabled_text', 'disableText',
    ]) {
      if (!data.containsKey(key)) continue;
      final value = data[key];
      if (value is! String) return null;
      final hint = value.trim();
      if (hint.isEmpty) continue;
      if (const ['无额外条件', '无条件'].contains(hint)) {
        if (conditionKnown) return null;
        continue;
      }
      if (const ['免费', '免费参与'].contains(hint)) continue;
      if (fansclubSatisfied && RegExp(r'^(需要加入粉丝团|粉丝团|已加入粉丝团)$')
          .hasMatch(hint)) continue;
      if (conditionKnown && RegExp(r'关注|弹幕|礼物|付费|购买|粉丝团|入团|分享')
          .hasMatch(hint)) continue;
      // Free codes plus an unexplained condition description are contradictory.
      return null;
    }
    return true;
  }

  static bool? _anchorFree(Map data) {
    final joinType = _integerAliases(data, ['join_type', 'joinType']);
    final requireType = _integerAliases(data, ['require_type', 'requireType']);
    final checks = <bool?>[
      joinType == null || joinType > 1 ? null : joinType == 0,
      requireType == null || requireType > 5 ? null : requireType == 0,
      ..._extraActions(data),
    ];
    return _combine([
      ...checks,
      _conditionText(data, conditionKnown: checks.contains(false)),
    ]);
  }

  static String _anchorFreeReason(Map data) {
    final safety = _anchorFree(data);
    if (safety == true) return '接口字段符合免费且无额外动作；仍需官方页面确认';
    if (safety == false) return '接口显示存在关注、弹幕、礼物或资格条件';
    return '参与条件字段缺失、非法或互相矛盾，资格未知';
  }

  factory LiveLottery.anchor(Map data, {DateTime? now}) {
    final requirements = <String>[
      text(data['join_type_text']),
      text(data['require_text']),
      if (text(data['danmu']).isNotEmpty) '弹幕：${text(data['danmu'])}',
      if (number(data['gift_id']) > 0 || number(data['gift_num']) > 0)
        '礼物条件：${text(data['gift_name'])} × ${number(data['gift_num'])}',
    ].where((value) => value.isNotEmpty).toSet();
    final prize = text(data['award_name']);
    final quantity = number(data['award_num']);
    return LiveLottery(
      id: number(data['id']),
      kind: '天选',
      prize: prize.isEmpty ? '奖品信息待确认' : '$prize × ${quantity > 0 ? quantity : 1}',
      requirement: requirements.isEmpty ? '参与条件待确认' : requirements.join('；'),
      joinSafety: _anchorFree(data),
      joinSafetyReason: _anchorFreeReason(data),
      identityCondition: LotteryEligibilityCondition.parse(data),
      endsAt: _endTime(data, now ?? DateTime.now(), anchor: true),
    );
  }

  static bool? _redFree(Map data) {
    final requirement = _nonNegativeInteger(data['join_requirement']);
    final receiveType = _nonNegativeInteger(data['receive_type']);
    final type = _nonNegativeInteger(data['rp_type']);
    // Legacy gift pockets remain display-only, regardless of other fields.
    if (type == 4) return false;
    final viewer = _viewerFansclub(data);
    final fansclubType = type == 0 || type == 3;
    bool? requirementSafe;
    if (requirement == 0) {
      requirementSafe = true;
    } else if (requirement == 1) {
      // The source script's requirementTextOf / join planner identifies 1
      // as following the anchor or sender. Never infer existing follow state.
      requirementSafe = false;
    } else if (requirement == 2 && fansclubType) {
      requirementSafe = viewer;
    }
    final checks = <bool?>[
      requirementSafe,
      receiveType == null || receiveType > 1 ? null : receiveType == 0,
      type == null || type > 3 ? null : true,
      ..._extraActions(data),
    ];
    return _combine([
      ...checks,
      _conditionText(data,
        conditionKnown: checks.contains(false),
        fansclubSatisfied: requirement == 2 && fansclubType && viewer == true,
      ),
    ]);
  }

  static String _redFreeReason(Map data) {
    final safety = _redFree(data);
    if (safety == true) return '接口字段符合免费条件；仍需官方页面确认';
    if (safety == false) return '接口显示存在关注、弹幕、礼物、分享或资格条件';
    return '免费条件字段缺失、非法或互相矛盾，默认跳过参与';
  }

  factory LiveLottery.redPocket(Map data, {DateTime? now}) {
    final type = number(data['rp_type']);
    final legacyGift = type == 4;
    final descriptions = <String>[
      text(data['require_text']),
      text(data['join_requirement_text']),
      text(data['disable_text'] ?? data['disabled_text']),
      if (data['join_requirement'] != null) '领取条件代码 ${data['join_requirement']}',
      if (data['receive_type'] != null) '领取方式代码 ${data['receive_type']}',
      if (legacyGift) '红包类型4，仅展示，不表示可参与；费用与资格尚未核验',
    ].where((value) => value.isNotEmpty).toSet();
    final awards = data['awards'] ?? data['award_list'] ?? data['awardList'];
    final prizes = <String>[];
    if (awards != null) {
      if (awards is! List) throw FormatException('awards must be a list');
      for (final item in awards) {
        if (item is! Map) throw FormatException('award item must be an object');
        final name = text(item['gift_name']);
        if (name.isNotEmpty) {
          final count = number(item['num'] ?? item['gift_num'] ?? item['count']);
          prizes.add('$name × ${count > 0 ? count : 1}');
        }
      }
    }
    final intimacy = text(data['intimacy_desc']);
    final id = number(data['lot_id'] ?? data['lottery_id'] ?? data['lotteryId'] ?? data['id']);
    return LiveLottery(
      id: id,
      kind: legacyGift ? '旧礼物红包' : '人气红包',
      prize: prizes.isNotEmpty ? prizes.join('、') : (intimacy.isEmpty ? '红包奖品待确认' : intimacy),
      requirement: descriptions.isEmpty ? '参与条件待确认' : descriptions.join('；'),
      joinSafety: legacyGift ? false : _redFree(data),
      joinSafetyReason: legacyGift ? '红包类型4，仅展示，不表示可参与；费用与资格尚未核验' : _redFreeReason(data),
      endsAt: _endTime(data, now ?? DateTime.now()),
    );
  }

  static List<LiveLottery> parseSummary(Object payload) {
    final root = _map(payload, 'summary');
    final data = root['data'] == null ? root : _map(root['data'], 'summary.data');
    final results = <LiveLottery>[];
    final anchor = data['anchor'];
    if (anchor != null) {
      final value = _map(anchor, 'summary.anchor');
      if (number(value['id']) <= 0) throw FormatException('summary.anchor has no valid id');
      results.add(LiveLottery.anchor(value));
    }
    final popular = data['popularity_red_pocket'];
    if (popular != null) {
      for (final item in _list(popular, 'summary.popularity_red_pocket')) {
        final value = _map(item, 'summary.popularity_red_pocket item');
        final id = number(value['lot_id'] ?? value['lottery_id'] ?? value['lotteryId'] ?? value['id']);
        if (id <= 0) throw FormatException('summary.popularity_red_pocket item has no valid id');
        results.add(LiveLottery.redPocket(value));
      }
    }
    final red = data['red_pocket'];
    if (red != null) {
      final value = _map(red, 'summary.red_pocket');
      final id = number(value['lot_id'] ?? value['lottery_id'] ?? value['lotteryId'] ?? value['id']);
      if (id <= 0) throw FormatException('summary.red_pocket has no valid id');
      results.add(LiveLottery.redPocket(value));
    }
    return results;
  }

  static List<LiveLottery> parseRedPocketList(Object payload) {
    Object? data = payload;
    const viewerAliases = [
      'is_fansclub', '_viewer_is_fansclub', 'viewer_is_fansclub', 'viewerIsFansclub',
    ];
    final viewerHints = <Object?>[];
    void collectViewerHints(Map fields) {
      for (final key in viewerAliases) {
        if (fields.containsKey(key)) viewerHints.add(fields[key]);
      }
    }
    if (data is Map) collectViewerHints(data);
    if (data is Map && data.containsKey('data')) {
      data = data['data'];
      if (data is Map) collectViewerHints(data);
    }
    if (data is Map) {
      final map = data;
      const keys = ['list', 'lot_info', 'items'];
      final lists = keys.map((key) => map[key]).whereType<List>();
      if (lists.isNotEmpty) {
        data = lists.first;
      } else if (keys.any(map.containsKey) &&
          keys.every((key) => !map.containsKey(key) || map[key] == null)) {
        data = const [];
      } else {
        throw FormatException('red pocket list must be a list');
      }
    }
    final list = _list(data, 'red pocket list');
    final results = <LiveLottery>[];
    for (final item in list) {
      final value = _map(item, 'red pocket list item');
      if (number(value['lot_id'] ?? value['lottery_id'] ?? value['lotteryId'] ?? value['id']) <= 0) {
        throw FormatException('red pocket list item has no valid id');
      }
      // Viewer qualification belongs only to this response. Copy before adding
      // it so callers' payloads are unchanged, and never mask an item conflict.
      Map fields = value;
      final hints = [
        ...viewerHints,
        for (final key in viewerAliases)
          if (value.containsKey(key)) value[key],
      ];
      if (hints.isNotEmpty) {
        bool? viewer;
        for (final raw in hints) {
          final flag = _boolean(raw);
          if (flag == null || (viewer != null && viewer != flag)) {
            viewer = null;
            break;
          }
          viewer = flag;
        }
        fields = {...value, '_viewer_is_fansclub': viewer};
      }
      results.add(LiveLottery.redPocket(fields));
    }
    return results;
  }
}
