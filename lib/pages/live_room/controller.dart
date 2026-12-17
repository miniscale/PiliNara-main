import 'dart:async' show Timer, StreamSubscription;
import 'dart:convert' show jsonDecode;
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:PiliPlus/common/widgets/dialog/report.dart';
import 'package:PiliPlus/common/widgets/flutter/text_field/controller.dart';
import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/http/live.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models/common/super_chat_type.dart';
import 'package:PiliPlus/models/common/video/base_quality.dart';
import 'package:PiliPlus/models/model_owner.dart';
import 'package:PiliPlus/models_new/live/live_danmaku/danmaku_msg.dart';
import 'package:PiliPlus/models_new/live/live_danmaku/live_emote.dart';
import 'package:PiliPlus/models_new/live/live_dm_info/data.dart';
import 'package:PiliPlus/models_new/live/live_info_by_user/medal.dart';
import 'package:PiliPlus/models_new/live/live_medal_wall/uinfo_medal.dart';
import 'package:PiliPlus/models_new/live/live_room_info_h5/data.dart';
import 'package:PiliPlus/models_new/live/live_room_play_info/data.dart';
import 'package:PiliPlus/models_new/live/live_room_play_info/stream.dart';
import 'package:PiliPlus/models_new/live/live_superchat/item.dart';
import 'package:PiliPlus/models_new/live/live_trace/data.dart';
import 'package:PiliPlus/pages/common/publish/publish_route.dart';
import 'package:PiliPlus/pages/danmaku/danmaku_model.dart';
import 'package:PiliPlus/pages/fans_medal/controller.dart';
import 'package:PiliPlus/pages/live_room/live_chat_buffer.dart';
import 'package:PiliPlus/pages/live_room/live_source_request.dart';
import 'package:PiliPlus/pages/live_room/send_danmaku/view.dart';
import 'package:PiliPlus/pages/live_room/superchat/superchat_buffer.dart';
import 'package:PiliPlus/pages/video/widgets/header_control.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_source.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_status.dart';
import 'package:PiliPlus/plugin/pl_player/utils/danmaku_options.dart';
import 'package:PiliPlus/services/logger.dart' show logger;
import 'package:PiliPlus/services/service_locator.dart';
import 'package:PiliPlus/tcp/live.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:PiliPlus/utils/android/bindings.g.dart';
import 'package:PiliPlus/utils/connectivity_utils.dart';
import 'package:PiliPlus/utils/danmaku_utils.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:PiliPlus/utils/extension/get_ext.dart';
import 'package:PiliPlus/utils/extension/iterable_ext.dart';
import 'package:PiliPlus/utils/global_data.dart';
import 'package:PiliPlus/utils/num_utils.dart';
import 'package:PiliPlus/utils/platform_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/theme_utils.dart';
import 'package:PiliPlus/utils/utils.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart' show kDebugMode, kReleaseMode;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

part 'package:PiliPlus/pages/live_room/controller_mixin/block.dart';
part 'package:PiliPlus/pages/live_room/controller_mixin/data.dart';
part 'package:PiliPlus/pages/live_room/controller_mixin/dm.dart';
part 'package:PiliPlus/pages/live_room/controller_mixin/dm_stream.dart';
part 'package:PiliPlus/pages/live_room/controller_mixin/like.dart';
part 'package:PiliPlus/pages/live_room/controller_mixin/medal.dart';
part 'package:PiliPlus/pages/live_room/controller_mixin/sc.dart';
part 'package:PiliPlus/pages/live_room/controller_mixin/size.dart';
part 'package:PiliPlus/pages/live_room/controller_mixin/time.dart';
part 'package:PiliPlus/pages/live_room/controller_mixin/trace.dart';

class LiveRoomController extends GetxController
    with
        _LiveDataMixin,
        _LiveSCMixin,
        _LiveTimeMixin,
        _LiveTraceMixin,
        _LiveMedalMixin,
        _LiveBlockMixin,
        _LiveDMMixin,
        _LiveDMStreamMixin,
        _LiveSizeMixin,
        _LiveLikeMixin {
  LiveRoomController(
    this.heroTag, {
    this.fromPip = false,
    PlPlayerController? inheritedPlayer,
  }) {
    if (inheritedPlayer != null) plPlayerController = inheritedPlayer;
  }
  @override
  final String heroTag;
  final bool fromPip;

  @override
  late int roomId;
  bool _pageAttached = false;
  bool get hasLivePage => _pageAttached && !isClosed;
  // A popped page left its player reference with the overlay. A covered page
  // still needs its own reference when it comes back into view.
  PlPlayerController? get detachedPipPlayer =>
      !_retired &&
          !_pageAttached &&
          isInPipMode.value &&
          identical(plPlayerController, PlPlayerController.instance)
      ? plPlayerController
      : null;
  PlayOwner get playOwner => (tag: heroTag, type: null);
  bool get ownsPlayback =>
      !isControllerClosed &&
      PlPlayerController.playOwner == playOwner &&
      identical(plPlayerController, PlPlayerController.instance);
  late final _sources = LiveSourceRequests(() => ownsPlayback);

  void attachPage() {
    _pageAttached = true;
    claimPlayback();
  }

  void claimPlayback() {
    if (isControllerClosed) return;
    if (!identical(plPlayerController, PlPlayerController.instance)) {
      plPlayerController = PlPlayerController.getInstance(isLive: true);
    }
    plPlayerController.onNeedsPlayerInit = queryLiveUrl;
    plPlayerController.liveStatusProbe = _probeLiveStatus;
    PlPlayerController.setPlayCallBack(
      plPlayerController.play,
      playOwner: playOwner,
    );
    plPlayerController.adoptLiveSource(roomId);
  }

  void releasePlayback() {
    _sources.invalidate();
    _stopSizeSub();
    if (plPlayerController.onNeedsPlayerInit == queryLiveUrl) {
      plPlayerController.onNeedsPlayerInit = null;
    }
    if (plPlayerController.liveStatusProbe == _probeLiveStatus) {
      plPlayerController.liveStatusProbe = null;
    }
    if (PlPlayerController.playOwner == playOwner) {
      PlPlayerController.setPlayCallBack(null);
    }
  }

  void detachPage() {
    _pageAttached = false;
    onRequestInAppPip = null;
    if (!isInPipMode.value) releasePlayback();
  }

  bool get hasLiveSource =>
      identical(plPlayerController, PlPlayerController.instance) &&
      plPlayerController.videoPlayerController != null &&
      plPlayerController.isLive &&
      plPlayerController.roomId == roomId &&
      plPlayerController.cid == null &&
      plPlayerController.dataStatus.value == DataStatus.loaded;
  int? liveStatus;
  @override
  late PlPlayerController plPlayerController = PlPlayerController.getInstance(
    isLive: true,
  );

  // 三点菜单「应用内画中画」的触发入口，由直播页 State 绑定：
  // 小窗流程依赖页面的路由生命周期（pop 收起），controller 自身无法发起
  VoidCallback? onRequestInAppPip;

  /// 直播页能否被 pop：页面 popScope 的 canPop 与三点菜单小窗入口共用
  bool get canPopPage =>
      !plPlayerController.isFullScreen.value &&
      !plPlayerController.isDesktopPip;

  void startService({bool startDM = true}) {
    _startLiveTimeTimer();
    _startLiveTraceTimer();
    if (startDM) startLiveMsgStream();
  }

  void stopService({bool stopDM = true}) {
    _stopLiveTimeTimer();
    _stopLiveTraceTimer();
    if (stopDM) stopLiveMsgStream();
  }

  /// 退休小窗保活的旧直播 controller：清理定时器、弹幕流、点赞防抖与粉丝牌 controller
  void disposeAfterPip() {
    if (_retired) return;
    releasePlayback();
    isInPipMode.value = false;
    stopService();
    _stopLiveLikeTimer();
    // didPushNext also enters PiP. A still-mounted room reuses its controllers
    // when the covering page pops, even if another player took over the PiP.
    if (hasLivePage) return;
    _retired = true;
    _disposeChat();
    _disposeSuperChat();
    danmakuController = null;
    Get.delete<FansMedalController>(tag: heroTag);
  }

  @override
  void onInit() {
    super.onInit();

    // 从参数中提取 roomId（支持 int 或 Map 格式）
    final args = Get.arguments;
    if (args is Map) {
      roomId = (args['roomId'] as int?) ?? (args['id'] as int? ?? 0);
    } else {
      roomId = args as int;
    }

    attachPage();
    final reuseSource = fromPip && hasLiveSource;
    if (reuseSource) {
      isPortrait.value = plPlayerController.isVertical;
      isLoaded.value = true;
    }
    // 仅本次请求可以沿用小窗播放源。失败、被覆盖或主动刷新都不会继承。
    Future.wait([
      _queryLiveUrl(reuseSource: reuseSource, autoFullScreenFlag: !fromPip),
      queryLiveInfoH5(),
    ]).then((_) {
      if (ownsPlayback && ruid != null) _initLiveTraceIfNeeded();
    });
    if (heartbeat.isLogin && !Pref.historyPause) {
      VideoHttp.roomEntryAction(roomId: roomId);
    }
  }

  Future<void> restorePlayback({required bool autoplay}) {
    final url = videoUrl;
    if (url == null) return _queryLiveUrl(autoplay: autoplay);
    return _sources.run((isCurrent) async {
      if (await _openSource(url, isCurrent, autoplay: autoplay) &&
          isCurrent()) {
        _startSizeSub();
        isLoaded.value = true;
      }
    });
  }

  Future<bool> _openSource(
    String url,
    bool Function() isCurrent, {
    required bool autoplay,
    bool? portrait,
    bool autoFullScreenFlag = false,
  }) async {
    if (!isCurrent()) return false;
    _stopSizeSub();
    var initialized = false;
    await plPlayerController.setDataSource(
      NetworkSource(videoSource: url, audioSource: null),
      isLive: true,
      autoplay: autoplay,
      isVertical: portrait ?? isPortrait.value,
      autoFullScreenFlag: autoFullScreenFlag,
      roomId: roomId,
      isSourceCurrent: isCurrent,
      onInit: () => initialized = true,
    );
    if (!isCurrent()) return false;
    if (initialized && hasLiveSource) return true;
    isLoaded.value = false;
    _showDialog('直播播放失败，请重试');
    return false;
  }

  Future<void> queryLiveUrl() => _queryLiveUrl();

  Future<int?> _probeLiveStatus() async {
    if (!ownsPlayback || !hasLiveSource) return null;
    final sourceRoom = roomId;
    final res = await LiveHttp.liveRoomInfo(
      roomId: sourceRoom,
      qn: currentQn.value?.code ?? Pref.liveQuality,
      onlyAudio: plPlayerController.onlyPlayAudio.value,
    );
    if (!ownsPlayback || !hasLiveSource || roomId != sourceRoom) return null;
    if (res case Success(:final response)) return response.liveStatus;
    return null;
  }

  Future<void> _queryLiveUrl({
    LiveQuality? quality,
    bool reuseSource = false,
    bool autoFullScreenFlag = false,
    bool autoplay = true,
  }) => _sources.run((isCurrent) async {
    final qn =
        quality?.code ??
        currentQn.value?.code ??
        ((PlatformUtils.isMobile || Platform.isLinux) &&
                !await ConnectivityUtils.isWiFi
            ? Pref.liveQualityCellular
            : Pref.liveQuality);
    if (!isCurrent()) return;
    final res = await LiveHttp.liveRoomInfo(
      roomId: roomId,
      qn: qn,
      onlyAudio: plPlayerController.onlyPlayAudio.value,
    );
    if (!isCurrent()) return;
    if (res case Success(:final response)) {
      if (response.liveStatus != 1) {
        if (response.liveStatus == 0 || response.liveStatus == 2) {
          _initUnstartedRoom(response);
        } else {
          _showDialog('当前直播间未开播');
        }
        return;
      }
      final streams = response.playurlInfo?.playurl?.stream;
      final choice = streams?.selectStream(Pref.liveStream, liveUrlIndex);
      if (streams == null || choice == null) {
        _showDialog('无法获取播放地址');
        return;
      }

      // uid
      ruid = response.uid;

      // roomId
      if (response.roomId case final roomId?) {
        this.roomId = roomId;
      }

      final firstLoad = !isLoaded.value;
      final applied = await _applyStream(
        streams,
        choice,
        isCurrent,
        reuseSource: reuseSource && hasLiveSource,
        portrait: response.isPortrait ?? false,
        autoplay: autoplay,
        autoFullScreenFlag: autoFullScreenFlag,
      );
      if (!applied || !isCurrent()) return;
      liveStatus = response.liveStatus;
      liveTime.value = response.liveTime;
      _startLiveTimeTimer();
      isUnstartedRoom.value = false;
      isLoaded.value = true;
      if (firstLoad && isMainLogin) await _fetchBlockRules();
    } else {
      _showDialog(res.toString());
    }
  });

  // live_status == 2 是 B 站侧的「轮播中」（轮播 UP 的投稿），同样没有 playurl_info；
  // 本应用不解析轮播视频，只拿它当未开播聊天室，仅在文案上区分。
  bool get isRoundRoom => liveStatus == 2;

  void _initUnstartedRoom(RoomPlayInfoData response) {
    if (isUnstartedRoom.value) {
      return;
    }
    liveStatus = response.liveStatus;
    isUnstartedRoom.value = true;
    ruid = response.uid;
    if (response.roomId case final roomId?) {
      this.roomId = roomId;
    }
    if (!isLoaded.value && isMainLogin) {
      _fetchBlockRules();
    }
    startLiveMsgStream();
    isLoaded.value = true;
  }

  // 拉取成功前为 null（含小窗恢复后的重拉窗口期），使用处需判空
  List<Stream>? stream;
  int streamIndex = 0;
  int formatIndex = 0;
  int codecIndex = 0;
  int liveUrlIndex = 0;

  Future<void> initLiveUrl({
    int streamIndex = 0,
    int formatIndex = 0,
    int codecIndex = 0,
    int liveUrlIndex = 0,
  }) => _sources.run((isCurrent) async {
    final streams = stream;
    if (streams == null) return;
    final choice = (
      stream: streamIndex,
      format: formatIndex,
      codec: codecIndex,
      url: liveUrlIndex,
    );
    if (!await _applyStream(streams, choice, isCurrent) || !isCurrent()) return;
    final selected = streams[streamIndex];
    final format = selected.format[formatIndex];
    final names = [
      selected.protocolName,
      format.formatName,
      format.codec[codecIndex].codecName,
    ];
    if (!names.contains(null)) {
      GStorage.setting.put(
        SettingBoxKey.liveStream,
        names.cast<String>().toList(),
      );
    }
  });

  Future<bool> _applyStream(
    List<Stream> streams,
    LiveStreamChoice choice,
    bool Function() isCurrent, {
    bool reuseSource = false,
    bool autoplay = true,
    bool autoFullScreenFlag = false,
    bool? portrait,
  }) async {
    final item = streams.codecAt(choice);
    if (item == null) {
      _showDialog('无法获取播放地址');
      return false;
    }
    final url = VideoUtils.getLiveCdnUrl(item, index: choice.url);
    if (!reuseSource &&
        !await _openSource(
          url,
          isCurrent,
          autoplay: autoplay,
          portrait: portrait,
          autoFullScreenFlag: autoFullScreenFlag,
        )) {
      return false;
    }
    if (!isCurrent()) return false;
    stream = streams;
    streamIndex = choice.stream;
    formatIndex = choice.format;
    codecIndex = choice.codec;
    liveUrlIndex = choice.url;
    videoUrl = url;
    acceptQnList = item.acceptQn;
    currentQn.value = item.currentQn;
    if (!reuseSource && portrait != null) isPortrait.value = portrait;
    _startSizeSub();
    return true;
  }

  // 直播投屏时，优先选择 HLS 协议的播放地址，且不使用 AV1 编码
  // 实测发现http_stream协议在投屏时会报版权问题，导致无法播放，HLS协议则没有这个问题
  String? _preferredCastUrl() {
    final stream = this.stream;
    if (stream == null) {
      return null;
    }
    final currentCastUrl = _currentCastUrl();
    if (currentCastUrl != null) {
      return currentCastUrl;
    }

    final candidates = <({String url, int score})>[];
    for (final streamItem in stream) {
      final protocolName = streamItem.protocolName?.toLowerCase() ?? '';
      for (final formatItem in streamItem.format) {
        final formatName = formatItem.formatName?.toLowerCase() ?? '';
        for (final codecItem in formatItem.codec) {
          final codecName = codecItem.codecName?.toLowerCase() ?? '';
          for (final urlInfo in codecItem.urlInfo.indexed) {
            final url = VideoUtils.getLiveCdnUrl(codecItem, index: urlInfo.$1);
            final lowerUrl = url.toLowerCase();
            final isHls =
                protocolName.contains('hls') || lowerUrl.contains('.m3u8');
            if (!isHls) {
              continue;
            }
            var score = 0;
            if (formatName.contains('ts')) {
              score += 40;
            }
            if (formatName.contains('fmp4')) {
              score += 20;
            }
            if (codecName.contains('avc') || codecName.contains('h264')) {
              score += 30;
            }
            if (codecName.contains('hevc') || codecName.contains('h265')) {
              score -= 20;
            }
            if (codecName.contains('av1')) {
              score -= 30;
            }
            if (codecItem.currentQn == currentQn.value) {
              score += 10;
            }
            if (urlInfo.$1 == liveUrlIndex) {
              score += 5;
            }
            candidates.add((url: url, score: score));
          }
        }
      }
    }
    if (candidates.isEmpty) {
      return null;
    }
    candidates.sort((a, b) => b.score.compareTo(a.score));
    return candidates.first.url;
  }

  String? _currentCastUrl() {
    final streamItem = stream!.getOrFirst(streamIndex);
    final formatItem = streamItem.format.getOrFirst(formatIndex);
    final codecItem = formatItem.codec.getOrFirst(codecIndex);
    final url = VideoUtils.getLiveCdnUrl(codecItem, index: liveUrlIndex);
    final protocolName = streamItem.protocolName?.toLowerCase() ?? '';
    final codecName = codecItem.codecName?.toLowerCase() ?? '';
    final lowerUrl = url.toLowerCase();
    final isHls = protocolName.contains('hls') || lowerUrl.contains('.m3u8');
    if (!isHls || codecName.contains('av1')) {
      return null;
    }
    return url;
  }

  Future<void> queryLiveInfoH5() async {
    final res = await LiveHttp.liveRoomInfoH5(roomId: roomId);
    if (isControllerClosed) return;
    if (res case Success(:final response)) {
      roomInfoH5.value = response;
      title.value = response.roomInfo?.title ?? '';
      watchedShow.value = response.watchedShow?.textLarge;
      if (ownsPlayback) {
        videoPlayerServiceHandler?.onVideoDetailChange(
          response,
          roomId,
          heroTag,
        );
      }
    } else {
      res.toast();
    }
  }

  Future<void> onCast() async {
    final currentUrl = videoUrl;
    final url = _preferredCastUrl() ?? currentUrl;
    if (url == null || url.isEmpty) {
      SmartDialog.showToast('播放地址未就绪');
      return;
    }
    final castTitle = title.value.isNotEmpty ? title.value : null;
    await Get.toNamed(
      '/dlna',
      parameters: {
        'url': url,
        'title': ?castTitle,
      },
    );
  }

  void _showDialog(String title) {
    if (isInPipMode.value || !hasLivePage) {
      SmartDialog.showToast(title);
      return;
    }
    showDialog(
      context: Get.context!,
      builder: (_) => AlertDialog(
        title: Text(title),
        actions: [
          if (!isLoaded.value)
            TextButton(
              onPressed: () {
                Get.back();
                queryLiveUrl();
              },
              child: const Text('重试'),
            ),
          TextButton(
            onPressed: Get.back,
            child: Text(
              '关闭',
              style: TextStyle(color: ThemeUtils.theme.colorScheme.outline),
            ),
          ),
          TextButton(
            onPressed: () {
              if (plPlayerController.isDesktopPip) {
                plPlayerController.exitDesktopPip();
              }
              Get
                ..back()
                ..back();
            },
            child: const Text('退出'),
          ),
        ],
      ),
    );
  }

  @override
  void onClose() {
    if (!isInPipMode.value) {
      releasePlayback();
      stopService();
    }
    super.onClose();
  }

  // 修改画质
  Future<void>? changeQn(LiveQuality qn) {
    if (currentQn.value == qn && hasLiveSource) {
      return null;
    }
    return _queryLiveUrl(quality: qn);
  }

  void toastNotLogin() {
    SmartDialog.showToast('账号未登录');
  }

  void onSendDanmaku([bool fromEmote = false]) {
    if (kReleaseMode && !isMainLogin) {
      toastNotLogin();
      return;
    }
    getUserMedal();
    Get.key.currentState!.push(
      PublishRoute(
        barrierColor: Colors.transparent,
        pageBuilder: (context, animation, secondaryAnimation) {
          return Theme(
            data: ThemeUtils.darkTheme,
            child: LiveSendDmPanel(
              liveRoomController: this,
              items: savedDanmaku,
              autofocus: !fromEmote,
              panelType: fromEmote ? .emoji : .none,
              onSave: (msg) {
                if (msg.isEmpty) {
                  savedDanmaku?.clear();
                  savedDanmaku = null;
                } else {
                  savedDanmaku = msg.toList();
                }
              },
            ),
          );
        },
        transitionDuration: fromEmote
            ? const Duration(milliseconds: 400)
            : PlatformUtils.isDesktop
            ? const Duration(milliseconds: 350)
            : const Duration(milliseconds: 400),
      ),
    );
  }

  void onAtUser(DanmakuMsg item) {
    savedDanmaku = [
      RichTextItem.fromStart(
        '@${item.name} ',
        rawText: item.extra.mid.toString(),
        type: .at,
        id: item.extra.id.toString(),
      ),
    ];
    onSendDanmaku();
  }

  void reportSC(SuperChatItem item) {
    if (!isMainLogin) {
      toastNotLogin();
      return;
    }
    autoWrapReportDialog(
      Get.context!,
      ReportOptions.liveDanmakuReport,
      withContent: ReportOptions.liveDanmakuReportCheck,
      contentRequired: ReportOptions.liveDanmakuReportCheck,
      (reasonType, reasonDesc, banUid) {
        return LiveHttp.superChatReport(
          id: item.id,
          roomId: roomId,
          uid: item.uid,
          msg: item.message,
          reason: ReportOptions.liveDanmakuReport['']![reasonType]!,
          ts: item.ts,
          token: item.token,
        );
      },
    );
  }

  void toggleDanmaku() {
    final newVal = !plPlayerController.enableShowLiveDanmaku.rawValue;
    plPlayerController.enableShowLiveDanmaku.value = newVal;
    if (!plPlayerController.tempPlayerConf) {
      GStorage.setting.put(
        SettingBoxKey.enableShowLiveDanmaku,
        newVal,
      );
    }
  }
}
