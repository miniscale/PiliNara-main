import 'dart:convert';
import 'package:PiliPlus/models_new/live/lottery_diagnostics.dart';

import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/lottery_dispatch_guard.dart';
import 'package:PiliPlus/models_new/live/lottery_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_action_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_gift_gateway.dart';
import 'package:PiliPlus/models_new/live/lottery_response.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:PiliPlus/utils/wbi_sign.dart';
import 'package:dio/dio.dart';

export 'package:PiliPlus/models_new/live/lottery_response.dart'
    show LiveLotteryException;

/// Injectable transport keeps request-contract tests entirely offline.
typedef LiveLotteryRequest = Future<Response<dynamic>> Function(
  String method,
  String url, {
  Map<String, dynamic>? queryParameters,
  Map<String, dynamic>? data,
  required Options options,
});

class LiveLotteryHttp implements LotteryTransport, LotteryActionTransport, LotteryGiftTransport {
  static const _base = 'https://api.live.bilibili.com';
  static const _lottery = '/xlive/lottery-interface/v1';
  final Account account;
  final int _accountRevision;
  bool get isCurrent => identical(Accounts.main, account) &&
      Accounts.mainRevision == _accountRevision;
  final LotteryDiagnostics? diagnostics;
  final LotteryRequestKind readKind;
  final bool Function()? diagnosticAllowed;
  final void Function(String, String?)? onDiagnostic;
  final LiveLotteryRequest _request;
  final Future<Map<String, Object>> Function(Map<String, Object>) _sign;

  LiveLotteryHttp({
    required this.account,
    this.diagnostics, this.readKind = LotteryRequestKind.discovery,
    this.diagnosticAllowed, this.onDiagnostic,
    LiveLotteryRequest? request,
    Future<Map<String, Object>> Function(Map<String, Object>)? sign,
  }) : _accountRevision = Accounts.mainRevision,
       _request = request ?? _defaultRequest,
       _sign = sign ?? WbiSign.makSign;

  static Future<Response<dynamic>> _defaultRequest(
    String method,
    String url, {
    Map<String, dynamic>? queryParameters,
    Map<String, dynamic>? data,
    required Options options,
  }) {
    final request = Request();
    if (options.extra?[LotteryDispatchGuard.extraKey] is LotteryDispatchGuard) {
      return lotteryDispatchRequest(Request.dio, method, url,
        queryParameters: queryParameters, data: data, options: options);
    }
    return method == 'POST'
      ? request.post(
          url,
          queryParameters: queryParameters,
          data: data,
          options: options,
        )
      : request.get(url, queryParameters: queryParameters, options: options);
  }

  Options _options({bool post = false, bool Function()? allowed}) => Options(
    extra: {
      'account': account, 'skipRetry': true,
      if (allowed != null)
        LotteryDispatchGuard.extraKey: LotteryDispatchGuard(() {
          _checkAccount();
          if (!allowed()) {
            throw const LiveLotteryException('操作已取消，未发送请求');
          }
        }),
    },
    followRedirects: false,
    maxRedirects: 0,
    contentType: post ? Headers.formUrlEncodedContentType : null,
  );

  Future<T> _diagnose<T>(LotteryRequestKind kind, String path, Map<String, dynamic> identity,
      Future<T> Function() request) {
    final trace = diagnostics;
    if (trace == null) return request();
    int? positive(Object? value) => value is int && value > 0 ? value : null;
    return trace.run(kind, path.split('/').last, request,
      allowed: () => isCurrent && (diagnosticAllowed?.call() ?? true),
      emit: (text, key) => onDiagnostic?.call(text, key),
      accountId: account.mid,
      roomId: positive(identity['roomid'] ?? identity['room_id'] ??
          (path.endsWith('room_init') ? identity['id'] : null)),
      lotteryId: positive(identity['lot_id'] ?? (kind == LotteryRequestKind.participation ? identity['id'] : null)),
      page: positive(identity['page']));
  }

  Future<Object> _read(String path, Map<String, dynamic> query, {
    bool Function()? allowed,
  }) => _diagnose(
    path.endsWith('RedPocketGetWinners') || path.endsWith('AwardRecord')
        ? LotteryRequestKind.result : readKind, path, query, () async {
    final Response<dynamic> response;
    try {
      response = await _request(
        'GET',
        '$_base$path',
        queryParameters: query,
        options: _options(allowed: allowed),
      );
    } catch (_) {
      throw const LiveLotteryException('查询失败，请稍后重试');
    }
    return LotteryResponse.read(response.data);
  });

  Future<Map<String, dynamic>> _readMap(
    String path,
    Map<String, dynamic> query,
  ) async => LotteryResponse.asMap(await _read(path, query));

  Future<Map<String, dynamic>> anchorCheck(int roomId) => _readMap(
    '$_lottery/Anchor/Check',
    {'roomid': roomId, '_': DateTime.now().millisecondsSinceEpoch},
  );

  Future<Object> redPocketInfo(int roomId, int lotId) => _read(
    '$_lottery/popularityRedPocket/RedPocketGetInfo',
    {'room_id': roomId, 'lot_id': lotId},
  );

  Future<Map<String, dynamic>> roomInit(int roomId) =>
      _readMap('/room/v1/Room/room_init', {'id': roomId});

  Future<Map<String, dynamic>> redPocketWinners(int lotId) => _readMap(
    '$_lottery/popularityRedPocket/RedPocketGetWinners',
    {'lot_id': lotId, 'write_off_only': false},
  );

  Future<Map<String, dynamic>> anchorAwardRecord({int page = 1}) =>
      _readMap('$_lottery/Anchor/AwardRecord', {'page': page});

  void _checkAccount() {
    if (!isCurrent) {
      throw const LiveLotteryException('登录账号已变化，已取消请求');
    }
    try {
      if (account.isLogin && account.mid > 0 && account.csrf.isNotEmpty) return;
    } catch (_) {
      throw const LiveLotteryException('登录信息不完整，已取消请求');
    }
    throw const LiveLotteryException('请先登录，已取消请求');
  }

  Future<int> _post(
    String path,
    Map<String, dynamic> data, {
    bool signed = false,
    required bool Function() allowed,
  }) => _postDecoded(path, data, signed: signed, allowed: allowed,
    decode: LotteryResponse.participation);

  Future<T> _postDecoded<T>(
    String path,
    Map<String, dynamic> data, {
    bool signed = false,
    required bool Function() allowed,
    required T Function(Object?) decode,
  }) async {
    _checkAccount();
    if (!allowed()) throw const LiveLotteryException('操作已取消，未发送请求');
    final query = signed ? await _sign(<String, Object>{}) : null;
    // Signing may await a key refresh: never send for a superseded account.
    _checkAccount();
    if (!allowed()) throw const LiveLotteryException('操作已取消，未发送请求');
    final csrf = account.csrf;
    return _diagnose(LotteryRequestKind.participation, path, data, () async {
    final Response<dynamic> response;
    try {
      response = await _request(
        'POST',
        '$_base$path',
        queryParameters: query,
        data: {...data, 'csrf': csrf, 'csrf_token': csrf, 'visit_id': ''},
        options: _options(post: true, allowed: allowed),
      );
    } catch (_) {
      throw const LiveLotteryException('操作结果待确认');
    }
    return decode(response.data);
    });
  }

  void _checkRelation(int targetUid, bool Function() allowed) {
    _checkAccount();
    if (targetUid <= 0 || targetUid > 9007199254740991 || !allowed()) {
      throw const LiveLotteryException('关系目标无效或操作已取消');
    }
  }

  @override
  Future<Map<String, dynamic>> readRelation(int targetUid, {required bool Function() allowed}) async {
    _checkRelation(targetUid, allowed);
    final Response<dynamic> response;
    try {
      response = await _request('GET', 'https://api.bilibili.com/x/relation',
        queryParameters: {'fid': targetUid}, options: _options(allowed: allowed));
    } catch (_) { throw const LiveLotteryException('关系查询失败'); }
    _checkRelation(targetUid, allowed);
    return LotteryResponse.asMap(LotteryResponse.read(response.data));
  }

  @override
  Future<Object?> modifyRelation(int targetUid, {required bool follow, required bool Function() allowed}) async {
    _checkRelation(targetUid, allowed);
    final csrf = account.csrf;
    // Do not reuse participation's 9100001 acceptance rule for relationships.
    // Preserve late responses for the original durable intent, even on cancel.
    try {
      _checkRelation(targetUid, allowed);
      final response = await _request('POST', 'https://api.bilibili.com/x/relation/modify',
        data: {'fid': targetUid, 'act': follow ? 1 : 2, 're_src': 11,
          'csrf': csrf, 'csrf_token': csrf, 'visit_id': ''}, options: _options(post: true, allowed: allowed));
      return response.data;
    } catch (_) { throw const LiveLotteryException('关系操作结果待确认'); }
  }

  static Map<String, dynamic> _anchorForm(int roomId, int lotteryId) => {
      'id': lotteryId,
      'platform': 'pc',
      'room_id': roomId,
      'jump_from_str': '',
      'session_id': '',
      'spm_id': '444.8.interaction.anchor_draw_auto',
      'live_statistics': jsonEncode({
        'pc_client': 'pink',
        'jumpfrom': '-99998',
        'room_category': '0',
        'lottery_id': lotteryId,
        'lottery_type': 1,
        'trackid': '-99998',
      }),
    };

  Future<int> joinAnchor(int roomId, int lotteryId, {
    required bool Function() allowed,
  }) => _post('$_lottery/Anchor/Join', _anchorForm(roomId, lotteryId),
    signed: true, allowed: allowed);

  @override
  Future<Map<String, dynamic>> readGiftWallet({required bool Function() allowed}) async {
    _checkAccount();
    if (!allowed()) throw const LiveLotteryException('钱包查询已取消');
    final data = LotteryResponse.asMap(await _read(
      '/pay/v1/Exchange/getStatus', {}, allowed: allowed));
    _checkAccount();
    if (!allowed()) throw const LiveLotteryException('钱包查询已取消');
    return data;
  }

  @override
  Future<Object?> joinAnchorGift(LotteryActionPlan plan, {required bool Function() allowed}) async {
    plan.validate();
    _checkAccount();
    if (plan.accountId != account.mid || plan.action != LotteryActionKind.gift) {
      throw const LiveLotteryException('付费计划身份无效');
    }
    bool current() => allowed() && plan.endsAt.isAfter(DateTime.now().add(const Duration(seconds: 3)));
    return _postDecoded<Object?>('$_lottery/Anchor/Join', {
      ..._anchorForm(plan.roomId, plan.lotteryId),
      'gift_id': plan.giftId, 'gift_num': plan.quantity,
    }, signed: true, allowed: current, decode: (body) => body);
  }

  Future<int> drawRedPocket(
    int roomId,
    int lotteryId,
    int anchorUid, {
    required bool Function() allowed,
  }) async {
    _checkAccount();
    if (!allowed()) throw const LiveLotteryException('操作已取消，未发送请求');
    return _post('$_lottery/popularityRedPocket/RedPocketDraw', {
      'uid': account.mid,
      'ruid': anchorUid,
      'room_id': roomId,
      'lot_id': lotteryId,
      'spm_id': 'live.live-room-detail.red-envelope.extract',
      'jump_from': '',
      'session_id': '',
      'statistics': jsonEncode({
        'appId': 0,
        'platform': 3,
        'version': '',
        'abtest': '',
      }),
    }, allowed: allowed);
  }
}
