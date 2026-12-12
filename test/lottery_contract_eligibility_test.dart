import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_eligibility.dart';
import 'package:PiliPlus/models_new/live/lottery_payload.dart';
import 'package:flutter_test/flutter_test.dart';

// Synthetic contract counterexamples, not observations of a current account.
Map<String, Object?> _red(int type) => {
  'lot_id': 20, 'rp_type': type, 'join_requirement': 2, 'receive_type': 0,
};

void main() {
  for (final type in [0, 3]) {
    test('type $type list must retain item is_fansclub contradiction', () {
      final item = {..._red(type), 'is_fansclub': false};
      final payload = {'is_fansclub': true, 'list': [item]};
      final detail = lotteryPayloadWithId(payload, 20)!;
      expect(LiveLottery.redPocket(detail).joinSafety, isNull);
      expect(LiveLottery.parseRedPocketList(payload).single.joinSafety, isNull);
      expect(item, {..._red(type), 'is_fansclub': false});
    });
    test('type $type list must retain invalid item is_fansclub', () {
      for (final invalid in <Object?>[null, 'yes', 2, [], {}]) {
        final payload = {'is_fansclub': true, 'list': [
          {..._red(type), 'is_fansclub': invalid},
        ]};
        expect(LiveLottery.redPocket(lotteryPayloadWithId(payload, 20)!)
            .joinSafety, isNull);
        expect(LiveLottery.parseRedPocketList(payload).single.joinSafety,
            isNull, reason: 'item raw alias: $invalid');
      }
    });
    test('type $type list agrees with detail for consistent raw viewer hints', () {
      for (final member in [true, false]) {
        final payload = {'is_fansclub': member, 'list': [
          {..._red(type), 'is_fansclub': member},
        ]};
        expect(LiveLottery.redPocket(lotteryPayloadWithId(payload, 20)!)
            .joinSafety, member);
        expect(LiveLottery.parseRedPocketList(payload).single.joinSafety, member);
      }
    });
    test('type $type list must retain same-item raw and viewer alias conflicts', () {
      for (final alias in ['_viewer_is_fansclub', 'viewer_is_fansclub',
        'viewerIsFansclub']) {
        final payload = {'is_fansclub': true, 'list': [
          {..._red(type), 'is_fansclub': false, alias: true},
        ]};
        expect(LiveLottery.redPocket(lotteryPayloadWithId(payload, 20)!)
            .joinSafety, isNull);
        expect(LiveLottery.parseRedPocketList(payload).single.joinSafety,
            isNull, reason: alias);
      }
    });
    test('type $type list must retain outer viewer alias contradiction', () {
      for (final alias in ['_viewer_is_fansclub', 'viewer_is_fansclub',
        'viewerIsFansclub']) {
        final payload = {'is_fansclub': true, alias: false,
          'list': [_red(type)]};
        expect(LiveLottery.redPocket(lotteryPayloadWithId(payload, 20)!)
            .joinSafety, isNull);
        expect(LiveLottery.parseRedPocketList(payload).single.joinSafety,
            isNull, reason: alias);
      }
    });
    test('type $type equivalent aliases work in envelope data and item scopes', () {
      const aliases = ['is_fansclub', '_viewer_is_fansclub',
        'viewer_is_fansclub', 'viewerIsFansclub'];
      for (final alias in aliases) {
        for (final member in [true, false]) {
          final encodings = member ? <Object>[true, 1, '1', 'true'] :
            <Object>[false, 0, '0', 'false'];
          for (final encoded in encodings) {
            for (final payload in <Object>[
              {alias: encoded, 'data': {'list': [_red(type)]}},
              {'data': {alias: encoded, 'list': [_red(type)]}},
              [{..._red(type), alias: encoded}],
            ]) {
              expect(LiveLottery.parseRedPocketList(payload).single.joinSafety,
                member, reason: '$alias=$encoded');
              expect(LiveLottery.redPocket(lotteryPayloadWithId(payload, 20)!)
                .joinSafety, member);
            }
          }
        }
      }
    });
    test('type $type unknown cannot revive across the three scopes', () {
      const aliases = ['is_fansclub', '_viewer_is_fansclub',
        'viewer_is_fansclub', 'viewerIsFansclub'];
      for (final alias in aliases) {
        for (final bad in <Object?>[false, null, 'bad', 2, [], {}]) {
          for (final payload in [
            {alias: bad, 'data': {'is_fansclub': true, 'list': [
              {..._red(type), 'is_fansclub': true},
            ]}},
            {'is_fansclub': true, 'data': {alias: bad, 'list': [
              {..._red(type), 'is_fansclub': true},
            ]}},
            {'is_fansclub': true, 'data': {'is_fansclub': true, 'list': [
              {..._red(type), alias: bad},
            ]}},
          ]) {
            expect(LiveLottery.parseRedPocketList(payload).single.joinSafety,
              isNull, reason: '$alias=$bad');
            expect(LiveLottery.redPocket(lotteryPayloadWithId(payload, 20)!)
              .joinSafety, isNull);
          }
        }
      }
    });
    test('type $type item-only aliases detect conflict without a parent hint', () {
      for (final alias in ['_viewer_is_fansclub', 'viewer_is_fansclub',
        'viewerIsFansclub']) {
        for (final value in <Object?>[false, null, 'bad']) {
          final payload = [{..._red(type), 'is_fansclub': value, alias: true}];
          expect(LiveLottery.parseRedPocketList(payload).single.joinSafety,
            isNull);
          expect(LiveLottery.redPocket(lotteryPayloadWithId(payload, 20)!)
            .joinSafety, isNull);
        }
      }
    });
    test('type $type sibling viewer hints stay isolated and payload unchanged', () {
      final first = {..._red(type), 'is_fansclub': false};
      final second = {..._red(type), 'lot_id': 21, 'is_fansclub': true};
      final root = {'data': {'list': [first, second]}};
      final parsed = LiveLottery.parseRedPocketList(root);
      expect(parsed.map((item) => item.joinSafety).toList(), [false, true]);
      expect(first, {..._red(type), 'is_fansclub': false});
      expect(second, {..._red(type), 'lot_id': 21, 'is_fansclub': true});
      expect(root, {'data': {'list': [
        {..._red(type), 'is_fansclub': false},
        {..._red(type), 'lot_id': 21, 'is_fansclub': true},
      ]}});
    });
  }

  test('identity contracts 2/3/5 stay unknown with filters disabled', () {
    const preferences = LotteryEligibilityPreferences(ignoreMedal: false,
      ignoreGuard: false, ignoreLevel: false);
    for (final type in [2, 3, 5]) {
      for (final threshold in [0, 1, 3, 5]) {
        final lottery = LiveLottery.anchor({'id': 20, 'join_type': 0,
          'require_type': type, 'require_value': threshold});
        expect(lottery.joinSafety, isNot(true));
        expect(lottery.visibleWithIdentityFilters(safeOnly: false,
          preferences: preferences), isTrue);
        final diagnosis = LotteryEligibilityDiagnosis.diagnose(
          lottery.identityCondition!, preferences: preferences);
        expect(diagnosis.status, LotteryEligibilityStatus.unknown);
        expect(diagnosis.filteredOut, isFalse);
      }
    }
  });

  test('type 4 and unknown pockets cannot inherit fansclub permission', () {
    for (final type in [4, 5, 99]) {
      final payload = {'is_fansclub': true, 'list': [_red(type)]};
      final lottery = LiveLottery.parseRedPocketList(payload).single;
      expect(lottery.joinSafety, isNot(true));
      expect(LiveLottery.redPocket(lotteryPayloadWithId(payload, 20)!)
          .joinSafety, isNot(true));
    }
  });
}
