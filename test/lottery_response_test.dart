import 'package:PiliPlus/models_new/live/lottery_response.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('query accepts numeric zero and retains object or list payloads', () {
    for (final code in [0, 0.0, -0.0]) {
      for (final data in <Object>[
        <String, dynamic>{'id': '20'},
        <Object>[{'id': '20'}],
        <Object>[],
      ]) {
        expect(LotteryResponse.read({'code': code, 'data': data}), same(data));
      }
    }
  });

  test('query rejects malformed envelopes, codes and payloads', () {
    for (final body in <Object?>[
      null, [], 'unknown',
      {'data': {}},
      for (final code in <Object?>[null, '0', true, 0.5, double.nan, double.infinity])
        {'code': code, 'data': {}},
      for (final data in <Object?>[null, '', 0, true])
        {'code': 0, 'data': data},
    ]) {
      expect(() => LotteryResponse.read(body), throwsA(isA<LiveLotteryException>()));
    }
  });

  test('query errors preserve remote code and message with a safe fallback', () {
    for (final entry in <({Map<String, Object> body, String message})>[
      (body: {'code': -101, 'message': '登录失效'}, message: '登录失效'),
      (body: {'code': -101.0, 'msg': '请登录'}, message: '请登录'),
      (body: {'code': -101, 'message': ''}, message: '查询失败'),
      (body: {'code': -101, 'message': 1}, message: '查询失败'),
    ]) {
      expect(() => LotteryResponse.read(entry.body), throwsA(
        isA<LiveLotteryException>()
            .having((error) => error.code, 'code', -101)
            .having((error) => error.message, 'message', entry.message)
            .having((error) => error.toString(), 'display message', entry.message),
      ));
    }
  });

  test('map endpoints reject lists and non-string keys without changing source', () {
    final source = <String, dynamic>{'id': 20};
    final copy = LotteryResponse.asMap(source);
    copy['id'] = 30;
    expect(source, {'id': 20});
    for (final data in <Object>[
      <Object>[],
      <Object, Object>{1: 'bad key'},
      <Object, Object>{'id': 20, 1: 'bad key'},
    ]) {
      expect(() => LotteryResponse.asMap(data), throwsA(isA<LiveLotteryException>()));
    }
  });

  test('participation preserves only recognized successful response codes', () {
    for (final code in [0, 0.0, 9100001, 9100001.0]) {
      expect(LotteryResponse.participation({'code': code}), code.toInt());
    }
    expect(() => LotteryResponse.participation({'code': -101, 'msg': '请登录'}),
      throwsA(isA<LiveLotteryException>()
        .having((error) => error.code, 'code', -101)
        .having((error) => error.message, 'message', '请登录')));
    expect(() => LotteryResponse.participation({'code': 7, 'message': null}),
      throwsA(isA<LiveLotteryException>()
        .having((error) => error.code, 'code', 7)
        .having((error) => error.message, 'message', '参与失败')));
  });

  test('ambiguous participation responses remain unknown, never successful', () {
    for (final body in <Object?>[
      null, [], '', {'status': 0}, {'message': 'network error'},
      for (final code in <Object?>[null, '0', '9100001', true, 0.5, double.nan, double.infinity])
        {'code': code},
    ]) {
      expect(() => LotteryResponse.participation(body), throwsA(
        isA<LiveLotteryException>()
            .having((error) => error.code, 'code', isNull)
            .having((error) => error.message, 'message', '操作结果待确认'),
      ));
    }
  });
}
