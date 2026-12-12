import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_eligibility.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  LiveLottery red([Map<String, Object?> fields = const {}]) =>
      LiveLottery.redPocket({
        'lot_id': 1, 'rp_type': 0, 'join_requirement': 0, 'receive_type': 0,
        ...fields,
      });
  LiveLottery anchor([Map<String, Object?> fields = const {}]) =>
      LiveLottery.anchor({
        'id': 1, 'join_type': 0, 'require_type': 0, ...fields,
      });

  test('supported action aliases never become free when snake fields are absent', () {
    for (final patch in <Map<String, Object?>>[
      {'needFollow': true}, {'needFollow': '1'}, {'needFollow': null},
      {'curGiftNum': 1}, {'curGiftNum': '1'}, {'curGiftNum': null},
      {'disableText': '需要大航海'}, {'disableText': null},
    ]) {
      expect(anchor(patch).joinSafety, isNot(true), reason: 'anchor $patch');
      expect(red(patch).joinSafety, isNot(true), reason: 'red $patch');
    }
  });
  test('supported action alias conflicts cannot hide restrictions', () {
    for (final patch in <Map<String, Object?>>[
      {'need_follow': false, 'needFollow': true},
      {'need_follow': true, 'needFollow': false},
      {'cur_gift_num': 0, 'curGiftNum': 1},
      {'cur_gift_num': 1, 'curGiftNum': 0},
      {'disable_text': '', 'disableText': '等级不足'},
    ]) {
      expect(anchor(patch).joinSafety, isNot(true), reason: 'anchor $patch');
      expect(red(patch).joinSafety, isNot(true), reason: 'red $patch');
    }
  });
  test('explicit empty action aliases preserve strict free classification', () {
    for (final patch in <Map<String, Object?>>[
      {'needFollow': false, 'curGiftNum': 0, 'disableText': ''},
      {'need_follow': false, 'needFollow': '0', 'cur_gift_num': 0, 'curGiftNum': '0', 'disable_text': '', 'disableText': ''},
    ]) {
      expect(anchor(patch).joinSafety, true);
      expect(red(patch).joinSafety, true);
    }
  });

  test('membership and payment aliases cannot bypass free classification', () {
    const aliases = {
      'needJoinFansClub': 'need_join_fans_club',
      'needJoinFanClub': 'need_join_fan_club',
      'needBuy': 'need_buy', 'needPay': 'need_pay',
    };
    for (final pair in aliases.entries) {
      for (final value in <Object?>[true, 1, '1', 'true', null, 'unknown']) {
        for (final patch in <Map<String, Object?>>[
          {pair.key: value}, {pair.value: false, pair.key: value},
        ]) {
          expect(anchor(patch).joinSafety, isNot(true), reason: 'anchor $patch');
          expect(red(patch).joinSafety, isNot(true), reason: 'red $patch');
        }
      }
      for (final value in <Object>[false, 0, '0', 'false']) {
        expect(anchor({pair.key: value}).joinSafety, true);
        expect(red({pair.key: value}).joinSafety, true);
      }
    }
  });

  group('saved response display evidence', () {
    // Minimized from the original project's saved responses. Identities, URLs,
    // names and winner rows are excluded; historical samples never authorize IO.
    test('saved guard and medal thresholds remain visible diagnostics only', () {
      for (final row in [
        {'id': 1, 'join_type': 0, 'require_type': 3, 'require_value': 3,
          'require_text': '大航海会员：舰长及以上', 'gift_id': 0, 'gift_num': 0},
        {'id': 2, 'join_type': 0, 'require_type': 2, 'require_value': 5,
          'require_text': '粉丝团成员：5级及以上', 'gift_id': 0, 'gift_num': 0},
      ]) {
        final item = LiveLottery.anchor(row);
        expect(item.requirement, contains(row['require_text']));
        expect(item.identityCondition!.requireValue.value, row['require_value']);
        expect(item.joinSafety, isNot(true));
        expect(item.visibleWithIdentityFilters(safeOnly: false), false);
        expect(item.visibleWithIdentityFilters(safeOnly: false,
          preferences: const LotteryEligibilityPreferences(ignoreMedal: false,
            ignoreGuard: false, ignoreLevel: false)), true);
        expect(item.identityDiagnosticText, contains('未核验'));
        expect(LotteryEligibilityDiagnosis.diagnose(item.identityCondition!).status,
          LotteryEligibilityStatus.unknown);
      }
    });
    test('saved type4 intimacy sample displays original description without authorizing', () {
      final items = LiveLottery.parseRedPocketList({'code': 0, 'data': {
        'is_guard': false, 'is_fansclub': false, 'list': [{
          'lot_id': 1, 'rp_type': 4, 'total_price': 0, 'receive_type': 0,
          'join_requirement': 0, 'intimacy_desc': '观众随机获得 1~100亲密度',
          'need_follow': false, 'awards': null, 'user_status': 2,
        }],
      }});
      final item = items.single;
      expect(item.kind, '旧礼物红包'); // Persisted kind is kept compatible.
      expect(item.prize, '观众随机获得 1~100亲密度');
      expect(item.requirement, contains('红包类型4，仅展示'));
      expect(item.joinSafetyReason, contains('费用与资格尚未核验'));
      expect(item.joinSafety, false);
      expect(item.identityCondition, isNull);
      expect(item.visibleWithIdentityFilters(safeOnly: true), false);
    });
  });

  group('LiveLottery identity display integration', () {
    const showAll = LotteryEligibilityPreferences(
      ignoreMedal: false, ignoreGuard: false, ignoreLevel: false,
    );

    test('manual const fixtures preserve absent identity and original safety', () {
      const unknown = LiveLottery(id: 1, kind: '天选', prize: '',
        requirement: '勋章等级5');
      const free = LiveLottery(id: 2, kind: '天选', prize: '',
        requirement: '', joinSafety: true);
      for (final item in [unknown, free]) {
        expect(item.identityCondition, isNull);
        expect(item.identityDiagnosticText, isNull);
        expect(item.visibleWithIdentityFilters(safeOnly: false), isTrue);
        expect(item.visibleWithIdentityFilters(safeOnly: true), item.joinSafety == true);
      }
    });

    test('anchor retains exact aliases, presence and immutable parsed snapshot', () {
      final raw = <String, Object?>{'id': 1, 'join_type': 0,
        'require_type': ' 5 ', 'requireType': 5.0,
        'require_value': '6', 'requireValue': 6};
      final item = LiveLottery.anchor(raw);
      final condition = item.identityCondition!;
      expect(condition.requireType.aliases,
        {'require_type': ' 5 ', 'requireType': 5.0});
      expect(condition.requireValue.aliases,
        {'require_value': '6', 'requireValue': 6});
      expect(condition.kind, LotteryEligibilityKind.level);
      raw['require_type'] = 0;
      raw['require_value'] = 0;
      expect(condition.requireType.value, 5);
      expect(condition.requireValue.value, 6);
      expect(() => condition.requireType.aliases['requireType'] = 0,
        throwsUnsupportedError);
      final camel = LiveLottery.anchor({'id': 1, 'joinType': 0,
        'requireType': 2, 'requireValue': 1}).identityCondition!;
      expect(camel.kind, LotteryEligibilityKind.medal);
      expect(camel.requireType.aliases.keys, ['requireType']);
      expect(camel.requireValue.aliases.keys, ['requireValue']);
      final missing = LiveLottery.anchor({'id': 1, 'require_text': '等级5'});
      expect(missing.identityCondition!.requireType.state,
        LotteryEligibilityFieldState.missing);
      expect(missing.identityCondition!.requireValue.isPresent, isFalse);
      expect(missing.identityCondition!.kind, LotteryEligibilityKind.unknown);
    });

    test('each preference changes visibility only for its explicit identity kind', () {
      for (final entry in {2: LotteryEligibilityKind.medal,
        3: LotteryEligibilityKind.guard, 5: LotteryEligibilityKind.level}.entries) {
        final item = anchor({'require_type': entry.key, 'require_value': 1});
        final condition = item.identityCondition!;
        final originalSafety = item.joinSafety;
        expect(item.visibleWithIdentityFilters(safeOnly: false), isFalse);
        expect(item.visibleWithIdentityFilters(safeOnly: false,
          preferences: showAll), isTrue);
        expect(item.visibleWithIdentityFilters(safeOnly: true,
          preferences: showAll), isFalse);
        for (final selected in [2, 3, 5]) {
          final preferences = LotteryEligibilityPreferences(
            ignoreMedal: selected != 2, ignoreGuard: selected != 3,
            ignoreLevel: selected != 5);
          expect(item.visibleWithIdentityFilters(safeOnly: false,
            preferences: preferences), selected == entry.key);
          expect(LotteryEligibilityDiagnosis.diagnose(condition,
            preferences: preferences).status, LotteryEligibilityStatus.unknown);
        }
        expect(item.identityDiagnosticText, contains('未核验'));
        expect(item.identityDiagnosticText, contains('不能参与'));
        expect(item.identityDiagnosticText, contains('类型${entry.key}'));
        expect(item.joinSafety, originalSafety);
        expect(item.joinSafety, isNot(true));
      }
    });

    test('safeOnly wins even for manually supplied structured conditions', () {
      for (final safety in <bool?>[null, false, true]) {
        final item = LiveLottery(id: 1, kind: '天选', prize: '', requirement: '',
          joinSafety: safety,
          identityCondition: LotteryEligibilityCondition.parse({'require_type': 5}));
        expect(item.visibleWithIdentityFilters(safeOnly: true), isFalse);
        expect(item.visibleWithIdentityFilters(safeOnly: true,
          preferences: showAll), safety == true);
        expect(item.joinSafety, safety);
      }
    });

    test('missing invalid conflicting and unsupported types are never inferred', () {
      for (final patch in <Map<String, Object?>>[
        {}, {'require_type': null}, {'require_type': true},
        {'require_type': -1}, {'require_type': 1.5},
        {'require_type': 9007199254740992}, {'require_type': 'bad'},
        {'require_type': 2, 'requireType': 3},
        {'require_type': 5, 'requireType': null},
        {'require_type': 4}, {'require_type': 99},
      ]) {
        final item = LiveLottery.anchor({'id': 1, 'join_type': 0,
          'require_text': '勋章 大航海 等级5', ...patch});
        expect(item.identityCondition!.kind, LotteryEligibilityKind.unknown);
        expect(item.visibleWithIdentityFilters(safeOnly: false), isTrue);
        expect(item.visibleWithIdentityFilters(safeOnly: true), isFalse);
        expect(item.identityDiagnosticText, contains('身份条件未知'));
        expect(item.joinSafety, isNot(true));
      }
    });

    test('bad thresholds keep explicit type filtering but never authorize', () {
      for (final type in [2, 3, 5]) {
        for (final patch in <Map<String, Object?>>[
          {}, {'require_value': null}, {'require_value': -1},
          {'require_value': 1, 'requireValue': 2},
          {'require_value': 1, 'requireValue': 'bad'},
        ]) {
          final item = anchor({'require_type': type, ...patch});
          expect(item.visibleWithIdentityFilters(safeOnly: false), isFalse);
          expect(item.visibleWithIdentityFilters(safeOnly: false,
            preferences: showAll), isTrue);
          expect(item.visibleWithIdentityFilters(safeOnly: true,
            preferences: showAll), isFalse);
          expect(LotteryEligibilityDiagnosis.diagnose(item.identityCondition!,
            preferences: showAll).status, LotteryEligibilityStatus.unknown);
          expect(item.identityDiagnosticText, contains('不能参与'));
          expect(item.joinSafety, isNot(true));
        }
      }
    });

    test('free and follow classification and preferences remain independent', () {
      final free = anchor();
      final follow = anchor({'require_type': 1});
      expect(free.visibleWithIdentityFilters(safeOnly: true), isTrue);
      expect(free.identityDiagnosticText, contains('不授予参与资格'));
      expect(follow.visibleWithIdentityFilters(safeOnly: false), isTrue);
      expect(follow.visibleWithIdentityFilters(safeOnly: true), isFalse);
      expect(follow.joinSafety, isFalse);
      expect(follow.identityDiagnosticText, contains('独立关注核验流程'));
      final inconsistentNone = anchor({'require_value': 1});
      expect(inconsistentNone.identityDiagnosticText, contains('身份条件未知'));
      expect(inconsistentNone.joinSafety, isNull);
    });

    test('red pocket protocol is isolated even with identity-looking fields', () {
      for (final patch in <Map<String, Object?>>[
        {}, {'join_requirement': 2, '_viewer_is_fansclub': true},
        {'join_requirement': 2, '_viewer_is_fansclub': false},
        {'rp_type': 4}, {'require_type': 2, 'require_value': 1},
        {'requireType': 5, 'requireValue': 6},
      ]) {
        final item = red(patch);
        expect(item.identityCondition, isNull);
        expect(item.identityDiagnosticText, isNull);
        expect(item.visibleWithIdentityFilters(safeOnly: false), isTrue);
        expect(item.visibleWithIdentityFilters(safeOnly: true), item.joinSafety == true);
      }
      final summary = LiveLottery.parseSummary({'anchor': {'id': 1,
        'requireType': 3}, 'red_pocket': {'lot_id': 2, 'join_requirement': 2}});
      expect(summary.first.identityCondition!.kind, LotteryEligibilityKind.guard);
      expect(summary.last.identityCondition, isNull);
      final list = LiveLottery.parseRedPocketList({'is_fansclub': true, 'list': [
        {'lot_id': 3, 'rp_type': 0, 'join_requirement': 2, 'receive_type': 0},
      ]});
      expect(list.single.identityCondition, isNull);
      expect(list.single.joinSafety, isTrue);
    });
  });

  group('LiveLottery.parseSummary', () {
    test('parses anchor, popularity pocket, and legacy pocket without id collision', () {
      final items = LiveLottery.parseSummary({
        'data': {
          'anchor': {
            'id': 7,
            'award_name': '奖品',
            'award_num': 2,
            'time': 30,
            'current_time': 100,
          },
          'popularity_red_pocket': [
            {
              'lot_id': 7,
              'rp_type': 0,
              'awards': [
                {'gift_name': '小花花', 'num': 3},
              ],
              'start_time': 100,
              'last_time': 60,
              'current_time': 110,
            },
            {'lot_id': 9, 'rp_type': 4, 'intimacy_desc': '旧类型'},
          ],
          'red_pocket': {'lot_id': 7, 'rp_type': 4, 'intimacy_desc': '亲密度'},
        },
      });
      expect(items.map((e) => e.kind), ['天选', '人气红包', '旧礼物红包', '旧礼物红包']);
      expect(items.map((e) => e.id), [7, 7, 9, 7]);
      expect(items.first.prize, '奖品 × 2');
      expect(items[1].prize, '小花花 × 3');
      expect(items[2].requirement, contains('不表示可参与'));
      expect(items[0].endsAt, isNotNull);
      expect(items[1].endsAt, isNotNull);
    });

    test('accepts empty response and rejects malformed shapes or items', () {
      expect(LiveLottery.parseSummary({'data': {}}), isEmpty);
      expect(() => LiveLottery.parseSummary([]), throwsFormatException);
      expect(() => LiveLottery.parseSummary({'data': {'anchor': []}}), throwsFormatException);
      expect(
        () => LiveLottery.parseSummary({'data': {'popularity_red_pocket': [{}]}}),
        throwsFormatException,
      );
    });

    test('keeps unknown or unreasonable end times null', () {
      final item = LiveLottery.anchor({
        'id': 1,
        'time': '999999999999999999999999999',
        'end_time': '999999999999999999999999999',
      });
      expect(item.endsAt, isNull);
      for (final value in ['invalid', -1, 1.5, '999999999999999999999999999']) {
        expect(LiveLottery.anchor({'id': 1, 'time': value}).endsAt, isNull);
      }
    });

    test('uses server time deltas and preserves elapsed end times', () {
      final now = DateTime.utc(2026, 12, 10);
      final anchor = LiveLottery.anchor({
        'id': 1, 'end_time': 130, 'current_time': 100,
      }, now: now);
      expect(anchor.endsAt, now.add(const Duration(seconds: 30)));
      final ended = LiveLottery.redPocket({
        'lot_id': 2, 'start_time': 100, 'last_time': 60, 'current_time': 170,
      }, now: now);
      expect(ended.endsAt, now.subtract(const Duration(seconds: 10)));
      expect(LiveLottery.anchor({'id': 1}, now: now).endsAt, isNull);
      expect(LiveLottery.anchor({'id': 1, 'time': 0}, now: now).endsAt, now);
      expect(LiveLottery.anchor({'id': 1, 'time': 0}, now: DateTime.utc(2000)).expired, isTrue);
    });
  });

  group('LiveLottery.parseRedPocketList', () {
    test('parses API list and preserves legacy type as display-only', () {
      final items = LiveLottery.parseRedPocketList({
        'code': 0,
        'data': {
          'list': [
            {'lot_id': 21, 'rp_type': 3, 'awards': [{'gift_name': '电池红包', 'num': 100}]},
            {'lot_id': 22, 'rp_type': 4, 'intimacy_desc': '亲密度'},
          ],
        },
      });
      expect(items.map((e) => e.kind), ['人气红包', '旧礼物红包']);
      expect(items.first.prize, '电池红包 × 100');
    });

    test('accepts raw arrays, wrapped arrays, and known list aliases', () {
      final entry = {'lot_id': 42, 'rp_type': 0};
      final payloads = <Object>[
        [entry],
        {'data': [entry]},
        {'list': [entry]},
        {'lot_info': [entry]},
        {'items': [entry]},
        {'data': {'lot_info': [entry]}},
        {'list': null, 'lot_info': [entry]},
      ];
      for (final payload in payloads) {
        expect(LiveLottery.parseRedPocketList(payload).single.id, 42);
      }
      expect(LiveLottery.parseRedPocketList([]), isEmpty);
      expect(LiveLottery.parseRedPocketList({'data': []}), isEmpty);
      expect(LiveLottery.parseRedPocketList({'list': null}), isEmpty);
      expect(
        () => LiveLottery.parseRedPocketList({'list': 'invalid'}),
        throwsFormatException,
      );
      expect(() => LiveLottery.parseRedPocketList({}), throwsFormatException);
    });

    test('accepts an empty list and rejects malformed entries', () {
      expect(LiveLottery.parseRedPocketList({'data': {'list': []}}), isEmpty);
      expect(
        () => LiveLottery.parseRedPocketList({'data': {'list': [null]}}),
        throwsFormatException,
      );
      expect(
        () => LiveLottery.parseRedPocketList({'data': {'list': [{}]}}),
        throwsFormatException,
      );
    });
  });

  group('LiveLottery conservative joinSafety', () {
    final invalidNumbers = <Object?>[
      null, '', 'invalid', 'NaN', double.nan, double.infinity,
      double.negativeInfinity, 0.5, '0.5', -1, '-1', true, false,
      [], {}, '0x0', '0e0', '999999999999999999999999999999',
    ];

    test('requires explicit primary fields and preserves the public API', () {
      expect(red().joinSafety, isTrue);
      expect(anchor().joinSafety, isTrue);
      expect(LiveLottery.anchor({'id': 1}).joinSafety, isNull);
      expect(LiveLottery.anchor({'id': 1, 'join_type': 0}).joinSafety, isNull);
      expect(LiveLottery.redPocket({'lot_id': 1}).joinSafety, isNull);
      for (final key in ['join_requirement', 'receive_type', 'rp_type']) {
        final payload = <String, Object?>{
          'lot_id': 1, 'join_requirement': 0, 'receive_type': 0, 'rp_type': 0,
        }..remove(key);
        expect(LiveLottery.redPocket(payload).joinSafety, isNull, reason: key);
      }
      const item = LiveLottery(id: 1, kind: 'test', prize: '', requirement: '');
      expect(item.joinSafety, isNull);
      expect(item.joinSafetyReason, isNull);
      expect(red().joinSafetyReason, contains('官方页面'));
      expect(red({'need_pay': true}).joinSafetyReason, contains('条件'));
      expect(red({'need_pay': 'bad'}).joinSafetyReason, contains('非法'));
    });

    for (final key in ['join_requirement', 'receive_type', 'rp_type']) {
      test('red primary $key rejects malformed values without zero fallback', () {
        for (final value in invalidNumbers) {
          expect(red({key: value}).joinSafety, isNull, reason: '$key=$value');
        }
      });
    }
    for (final key in ['join_type', 'require_type']) {
      test('anchor primary $key rejects malformed values', () {
        for (final value in invalidNumbers) {
          expect(anchor({key: value}).joinSafety, isNull, reason: '$key=$value');
        }
      });
    }

    test('supports explicit integer strings and finite integral numbers', () {
      for (final value in [0, 0.0, '0', ' 0 ']) {
        expect(red({
          'join_requirement': value, 'receive_type': value, 'rp_type': value,
          'gift_id': value, 'gift_num': value, 'gift_price': value,
        }).joinSafety, isTrue);
        expect(anchor({'join_type': value, 'require_type': value}).joinSafety, isTrue);
      }
      for (final type in [0, 1, 2, 3, '3']) {
        expect(red({'rp_type': type}).joinSafety, isTrue);
      }
      expect(red({'rp_type': 5}).joinSafety, isNull);
      expect(red({'join_requirement': 9}).joinSafety, isNull);
      expect(red({'receive_type': 9}).joinSafety, isNull);
      expect(anchor({'join_type': 9}).joinSafety, isNull);
      expect(anchor({'require_type': 9}).joinSafety, isNull);
    });

    for (final key in [
      'gift_id', 'giftId', 'gift_num', 'giftNum', 'gift_price', 'giftPrice',
      'cur_gift_num',
    ]) {
      test('gift field $key distinguishes zero, positive, and malformed', () {
        for (final value in [0, 0.0, '0']) {
          expect(red({key: value}).joinSafety, isTrue);
          expect(anchor({key: value}).joinSafety, isTrue);
        }
        for (final value in [1, 1.0, '1']) {
          expect(red({key: value}).joinSafety, isFalse);
          expect(anchor({key: value}).joinSafety, isFalse);
        }
        for (final value in invalidNumbers) {
          expect(red({key: value}).joinSafety, isNull, reason: '$key=$value');
          expect(anchor({key: value}).joinSafety, isNull, reason: '$key=$value');
        }
      });
    }

    for (final key in [
      'need_follow', 'need_join_fans_club', 'need_join_fan_club', 'need_buy', 'need_pay',
    ]) {
      test('action hint $key only accepts explicit boolean representations', () {
        for (final value in [false, 0, '0', 'false']) {
          expect(red({key: value}).joinSafety, isTrue);
          expect(anchor({key: value}).joinSafety, isTrue);
        }
        for (final value in [true, 1, '1', 'true']) {
          expect(red({key: value}).joinSafety, isFalse);
          expect(anchor({key: value}).joinSafety, isFalse);
        }
        for (final value in [null, '', 'yes', 2, -1, 0.5, double.nan, [], {}]) {
          expect(red({key: value}).joinSafety, isNull, reason: '$key=$value');
          expect(anchor({key: value}).joinSafety, isNull, reason: '$key=$value');
        }
      });
    }

    test('requirement values cannot hide malformed or contradictory thresholds', () {
      for (final key in ['require_value', 'requireValue']) {
        for (final value in invalidNumbers) {
          expect(anchor({key: value}).joinSafety, isNull);
          expect(red({key: value}).joinSafety, isNull);
        }
        expect(anchor({key: '0'}).joinSafety, isTrue);
        expect(anchor({key: 1}).joinSafety, isNull);
        expect(anchor({'require_type': 2, key: 1}).joinSafety, isFalse);
      }
      expect(anchor({'require_value': 0, 'requireValue': 1}).joinSafety, isNull);
      expect(red({'joinType': 9}).joinSafety, isNull);
      expect(red({'requireType': 9}).joinSafety, isNull);
    });

    test('following and sharing are conditions even with apparently free types', () {
      for (final value in [1, 1.0, '1']) {
        expect(red({'join_requirement': value}).joinSafety, isFalse);
        expect(red({'join_requirement': value, 'need_follow': false}).joinSafety, isFalse);
      }
      expect(red({'join_requirement': 1, 'require_text': '需要关注主播'}).joinSafety, isFalse);
      expect(red({'receive_type': 1}).joinSafety, isFalse);
      expect(anchor({'require_type': 1}).joinSafety, isFalse);
      expect(anchor({'join_type': 1}).joinSafety, isFalse);
      for (final value in [2, 3, 4, 5]) {
        expect(anchor({'require_type': value}).joinSafety, isFalse);
      }
    });

    for (final key in ['_viewer_is_fansclub', 'viewer_is_fansclub', 'viewerIsFansclub']) {
      test('fansclub alias $key must explicitly establish existing membership', () {
        expect(red({'join_requirement': 2}).joinSafety, isNull);
        for (final value in [true, 1, '1', 'true']) {
          expect(red({'join_requirement': 2, key: value}).joinSafety, isTrue);
          expect(red({'rp_type': 3, 'join_requirement': 2, key: value}).joinSafety, isTrue);
        }
        for (final value in [false, 0, '0', 'false']) {
          expect(red({'join_requirement': 2, key: value}).joinSafety, isFalse);
        }
        for (final value in [null, 'yes', 2, double.nan]) {
          expect(red({'join_requirement': 2, key: value}).joinSafety, isNull);
          expect(red({key: value}).joinSafety, isNull);
        }
        expect(red({'rp_type': 1, 'join_requirement': 2, key: true}).joinSafety, isNull);
        expect(red({'join_requirement': 2, key: true, 'need_join_fans_club': 1})
            .joinSafety, isFalse);
      });
    }

    test('all viewer alias pairs detect conflicts regardless of order', () {
      const keys = ['_viewer_is_fansclub', 'viewer_is_fansclub', 'viewerIsFansclub'];
      for (final first in keys) {
        for (final second in keys.where((key) => key != first)) {
          expect(red({'join_requirement': 2, first: true, second: true}).joinSafety, isTrue);
          expect(red({'join_requirement': 2, first: true, second: false}).joinSafety, isNull);
          expect(red({first: true, second: false}).joinSafety, isNull);
          expect(red({'join_requirement': 2, first: true, second: 'bad'}).joinSafety, isNull);
        }
      }
    });

    test('conflicting numeric aliases and unknown values stay unknown', () {
      for (final pair in [
        ['gift_id', 'giftId'], ['gift_num', 'giftNum'], ['gift_price', 'giftPrice'],
        ['join_type', 'joinType'], ['require_type', 'requireType'],
      ]) {
        expect(red({pair[0]: 0, pair[1]: 1}).joinSafety, isNull);
        expect(anchor({pair[0]: 0, pair[1]: 1}).joinSafety, isNull);
        expect(red({pair[0]: 0, pair[1]: 'bad'}).joinSafety, isNull);
      }
      expect(red({'need_follow': true, 'gift_id': 'bad'}).joinSafety, isNull);
      expect(red({'join_requirement': null, 'need_pay': true}).joinSafety, isNull);
    });

    test('danmu and condition text cannot be erased by text fallback', () {
      expect(red({'danmu': '抽奖'}).joinSafety, isFalse);
      expect(anchor({'danmu': '抽奖'}).joinSafety, isFalse);
      expect(red({'danmu': '  '}).joinSafety, isTrue);
      for (final value in [null, 0, false, []]) {
        expect(red({'danmu': value}).joinSafety, isNull);
        expect(anchor({'danmu': value}).joinSafety, isNull);
      }
      for (final key in ['require_text', 'requireText', 'join_requirement_text',
        'join_type_text', 'disable_text', 'disabled_text']) {
        expect(red({key: false}).joinSafety, isNull);
        expect(red({key: '需要关注主播'}).joinSafety, isNull);
        expect(red({key: '未知条件'}).joinSafety, isNull);
      }
      expect(red({'require_text': '无额外条件'}).joinSafety, isTrue);
      expect(red({'join_requirement': 1, 'require_text': '无条件'}).joinSafety, isNull);
      expect(red({'require_text': '粉丝团'}).joinSafety, isNull);
      expect(red({'join_requirement': 2, '_viewer_is_fansclub': true,
        'require_text': '需要加入粉丝团'}).joinSafety, isTrue);
    });

    test('legacy type four is always display-only including malformed conditions', () {
      for (final value in [4, 4.0, '4']) {
        final item = red({'rp_type': value, 'intimacy_desc': '亲密度',
          'total_price': 0, '_viewer_is_fansclub': true,
          'join_requirement': null, 'gift_id': 'bad'});
        expect(item.kind, '旧礼物红包');
        expect(item.joinSafety, isFalse);
      }
    });

    test('list qualification belongs to the current payload and never mutates items', () {
      final entry = <String, Object?>{
        'lot_id': 1, 'rp_type': 0, 'join_requirement': 2, 'receive_type': 0,
      };
      for (final value in [true, 1, '1', 'true']) {
        for (final payload in [
          {'is_fansclub': value, 'list': [entry]},
          {'data': {'is_fansclub': value, 'list': [entry]}},
          {'is_fansclub': value, 'data': [entry]},
        ]) {
          expect(LiveLottery.parseRedPocketList(payload).single.joinSafety, isTrue);
        }
      }
      for (final value in [false, 0, '0', 'false']) {
        expect(LiveLottery.parseRedPocketList({'is_fansclub': value,
          'list': [entry]}).single.joinSafety, isFalse);
      }
      for (final value in [null, 'yes', 2, double.nan]) {
        expect(LiveLottery.parseRedPocketList({'is_fansclub': value,
          'list': [entry]}).single.joinSafety, isNull);
      }
      expect(entry.containsKey('_viewer_is_fansclub'), isFalse);
      expect(LiveLottery.parseRedPocketList([entry]).single.joinSafety, isNull);
      expect(LiveLottery.parseRedPocketList({'is_fansclub': true,
        'data': {'is_fansclub': false, 'list': [entry]}}).single.joinSafety, isNull);
      for (final key in ['_viewer_is_fansclub', 'viewer_is_fansclub', 'viewerIsFansclub']) {
        expect(LiveLottery.parseRedPocketList({'is_fansclub': true,
          'list': [{...entry, key: false}]}).single.joinSafety, isNull);
        expect(LiveLottery.parseRedPocketList({'is_fansclub': false,
          'list': [{...entry, key: true}]}).single.joinSafety, isNull);
        expect(LiveLottery.parseRedPocketList({'is_fansclub': true,
          'list': [{...entry, key: 'bad'}]}).single.joinSafety, isNull);
      }
    });

    test('prize price and award gifts do not imply a participation cost', () {
      expect(red({'total_price': 100, 'awards': [
        {'gift_id': 1, 'gift_name': '礼物', 'num': 2},
      ]}).joinSafety, isTrue);
    });
  });

  group('LiveLottery time boundaries and parser compatibility', () {
    final now = DateTime.utc(2026, 12, 10);
    test('invalid explicit times and conflicting aliases never fall back to zero', () {
      for (final value in [null, 'bad', double.nan, double.infinity, 1.5, -1, true]) {
        expect(LiveLottery.anchor({'id': 1, 'end_time': value, 'time': 30}, now: now)
            .endsAt, isNull);
        expect(LiveLottery.redPocket({'lot_id': 1, 'end_time': 130,
          'current_time': value}, now: now).endsAt, isNull);
        expect(LiveLottery.anchor({'id': 1, 'time': value}, now: now).endsAt, isNull);
      }
      expect(LiveLottery.anchor({'id': 1, 'end_time': 130, 'endTime': 131}, now: now)
          .endsAt, isNull);
      expect(LiveLottery.anchor({'id': 1, 'end_time': 130, 'current_time': 100,
        'currentTime': 101}, now: now).endsAt, isNull);
      expect(LiveLottery.redPocket({'lot_id': 1, 'start_time': 100,
        'startTime': 101, 'last_time': 30}, now: now).endsAt, isNull);
      expect(LiveLottery.redPocket({'lot_id': 1, 'start_time': 100,
        'last_time': -1}, now: now).endsAt, isNull);
    });
    test('bounded timestamps, string aliases, and elapsed values remain supported', () {
      expect(LiveLottery.anchor({'id': 1, 'endTime': '130', 'currentTime': '100'},
        now: now).endsAt, now.add(const Duration(seconds: 30)));
      expect(LiveLottery.redPocket({'lot_id': 1, 'startTime': '100', 'lastTime': '60',
        'current_timestamp': '170'}, now: now).endsAt,
        now.subtract(const Duration(seconds: 10)));
      expect(LiveLottery.anchor({'id': 1, 'time': 3153600000}, now: now).endsAt, isNull);
      expect(LiveLottery.anchor({'id': 1, 'end_time': 253402300800,
        'current_time': 253402300799}, now: now).endsAt, isNull);
      expect(LiveLottery.anchor({'id': 1, 'end_time': 253402300799}, now: now).endsAt,
        DateTime.fromMillisecondsSinceEpoch(253402300799000));
    });
    test('keeps ID aliases, award aliases, display defaults, and input unchanged', () {
      for (final idKey in ['lot_id', 'lottery_id', 'lotteryId', 'id']) {
        for (final awardsKey in ['awards', 'award_list', 'awardList']) {
          final payload = <String, Object?>{idKey: '42', awardsKey: [
            {'gift_name': '奖品', 'count': '3'},
          ]};
          final item = LiveLottery.parseRedPocketList([payload]).single;
          expect(item.id, 42);
          expect(item.prize, '奖品 × 3');
          expect(item.joinSafety, isNull);
          expect(payload.keys, [idKey, awardsKey]);
        }
      }
      expect(LiveLottery.number('bad'), 0);
      expect(LiveLottery.text(false), '');
      expect(LiveLottery.redPocket({'lot_id': 1}).prize, '红包奖品待确认');
      for (final awards in ['bad', [false]]) {
        expect(() => red({'awards': awards}), throwsFormatException);
      }
    });
  });
}
