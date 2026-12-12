import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:PiliPlus/models_new/live/lottery_payload.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('finds matching detail across known containers and numeric ID strings', () {
    for (final key in ['data', 'anchor', 'lottery', 'lottery_info', 'info',
      'lot_info', 'list', 'items']) {
      for (final idKey in ['id', 'lot_id', 'lottery_id', 'lotteryId']) {
        final detail = {idKey: '20', 'joined': true};
        expect(lotteryPayloadWithId({key: [null, {'id': 21}, detail]}, 20), detail);
      }
    }
  });

  test('wrong and malformed activity identities never match', () {
    for (final id in <Object?>[null, -20, 0, 20.0, 20.5, true, '20x', ' 20']) {
      expect(lotteryPayloadWithId({'id': id}, 20), isNull, reason: '$id');
    }
    expect(lotteryPayloadWithId({'anchor': {'id': 21}}, 20), isNull);
    expect(lotteryPayloadWithId({'id': 20, 'lot_id': 21}, 20), isNull);
    expect(lotteryPayloadWithId({'id': 20, 'lot_id': null}, 20), isNull);
    expect(lotteryPayloadWithId({'id': 20, 'lot_id': '20'}, 20)?['id'], 20);
  });

  test('selects only requested activity winner list from nested anchor detail', () {
    final result = lotteryPayloadWithId({'data': {'anchor': {
      'id': 20, 'award_users': [{'uid': 123}], 'joined': true,
    }}}, 20);
    expect(result?['id'], 20);
    expect(result?['award_users'], [{'uid': 123}]);
    expect(lotteryPayloadWithId({'anchor': {'id': 21,
      'award_users': [{'uid': 123}]}}, 20), isNull);
  });

  test('inherits viewer hints without mutating response objects', () {
    final item = {'lot_id': 20};
    final root = {'is_fansclub': true, 'list': [item]};
    final result = lotteryPayloadWithId(root, 20)!;
    expect(result['_viewer_is_fansclub'], isTrue);
    expect(item, {'lot_id': 20});
    expect(root['list'], [item]);
  });

  const aliases = ['is_fansclub', '_viewer_is_fansclub',
    'viewer_is_fansclub', 'viewerIsFansclub'];
  Map<String, Object?> detail() => {'lot_id': 20, 'rp_type': 0,
    'join_requirement': 2, 'receive_type': 0};

  for (final outer in aliases) {
    for (final inner in aliases) {
      test('conflicting viewer hints $outer / $inner stay unknown both ways', () {
        for (final value in [true, false]) {
          final item = {...detail(), inner: !value};
          final root = {outer: value, 'list': [item]};
          final result = lotteryPayloadWithId(root, 20)!;
          expect(result['_viewer_is_fansclub'], isNull);
          expect(LiveLottery.redPocket(result).joinSafety, isNull);
          expect(item, {...detail(), inner: !value});
          expect(root, {outer: value, 'list': [item]});
        }
      });
    }
  }

  test('same-object aliases conflict and invalid outer hints cannot be hidden', () {
    for (final outer in aliases) {
      for (final inner in aliases) {
        for (final bad in <Object?>[null, 'yes', 2, [], {}]) {
          final result = lotteryPayloadWithId({outer: bad,
            'data': {'info': {...detail(), inner: true}}}, 20)!;
          expect(result['_viewer_is_fansclub'], isNull);
          expect(LiveLottery.redPocket(result).joinSafety, isNull);
        }
        if (inner != outer) {
          final result = lotteryPayloadWithId({...detail(), outer: true,
            inner: false}, 20)!;
          expect(result['_viewer_is_fansclub'], isNull);
          expect(LiveLottery.redPocket(result).joinSafety, isNull);
        }
      }
    }
  });

  test('multi-level unknown remains unknown despite agreeing outer hints', () {
    final result = lotteryPayloadWithId({'is_fansclub': true, 'data': {
      'viewerIsFansclub': true, 'info': {'viewer_is_fansclub': false,
        'list': [{...detail(), '_viewer_is_fansclub': true}]},
    }}, 20)!;
    expect(result['_viewer_is_fansclub'], isNull);
    expect(LiveLottery.redPocket(result).joinSafety, isNull);
  });

  test('equivalent encodings inherit as normalized booleans', () {
    for (final values in [<Object>[true, 1, '1', 'true'],
      <Object>[false, 0, '0', 'false']]) {
      for (final outer in aliases) {
        for (final inner in aliases) {
          for (final value in values) {
            final result = lotteryPayloadWithId({outer: value,
              'data': {...detail(), inner: values.first}}, 20)!;
            expect(result['_viewer_is_fansclub'], values.first);
            expect(LiveLottery.redPocket(result).joinSafety, values.first);
          }
        }
      }
    }
  });

  test('normalization does not broaden activity selection or consume sibling hints', () {
    final result = lotteryPayloadWithId({'list': [
      {...detail(), 'lot_id': 21, 'is_fansclub': false},
      {...detail(), 'viewerIsFansclub': true},
    ]}, 20)!;
    expect(result['_viewer_is_fansclub'], isTrue);
    expect(lotteryPayloadWithId({'is_fansclub': true,
      'info': {'lot_id': 21}}, 20), isNull);
    expect(lotteryPayloadWithId({'is_fansclub': true,
      'lot_id': 20, 'id': 21}, 20), isNull);
    final absent = lotteryPayloadWithId(detail(), 20)!;
    expect(absent.containsKey('_viewer_is_fansclub'), isFalse);
    expect(LiveLottery.redPocket(absent).joinSafety, isNull);
  });
}
