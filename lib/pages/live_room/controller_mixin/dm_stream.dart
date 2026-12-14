part of 'package:PiliPlus/pages/live_room/controller.dart';

mixin _LiveDMStreamMixin
    on
        GetxController,
        _LiveDataMixin,
        _LiveSCMixin,
        _LiveDMMixin,
        _LiveBlockMixin {
  LiveMessageStream? _msgStream;
  LiveMessageStream? get msgStream => _msgStream;
  int _streamEpoch = 0;
  bool _loadingStream = false;

  late final headerKey = GlobalKey<TimeBatteryMixin>();
  late final RxString title = ''.obs;
  late final RxnString onlineCount = RxnString();
  late final RxnString watchedShow = RxnString();
  Widget get watchedWidget => Obx(() {
    if (isUnstartedRoom.value) {
      return const SizedBox.shrink();
    }
    if (watchedShow.value case final watchedShow?) {
      return Text(
        watchedShow,
        style: const TextStyle(
          fontSize: 12,
          color: Colors.white,
        ),
      );
    }
    return const SizedBox.shrink();
  });

  Future<void> startLiveMsgStream() async {
    if (isControllerClosed || _loadingStream || _msgStream?.isActive == true) {
      return;
    }
    final epoch = ++_streamEpoch;
    bool isCurrent() => epoch == _streamEpoch && !isControllerClosed;
    _loadingStream = true;
    try {
      if (messages.isEmpty) prefetchDM(isCurrent);
      if (showSuperChat && superChatMsg.isEmpty) getSuperChatMsg(isCurrent);
      var info = dmInfo;
      if (info == null) {
        try {
          final res = await LiveHttp.liveRoomGetDanmakuToken(roomId: roomId);
          if (!isCurrent()) return;
          info = dmInfo = res.dataOrNull;
        } catch (_) {
          if (!isCurrent()) return;
        }
      }
      if (info == null || info.hostList.isEmpty) {
        logger.w('LiveMessageStream: missing connection info');
        _streamStatus(.failed);
      } else {
        if (!isCurrent()) return;
        _initDm(info, isCurrent);
      }
    } finally {
      if (epoch == _streamEpoch) _loadingStream = false;
    }
  }

  void _streamStatus(LiveStreamStatus status) {
    if (status == .failed) dmInfo = null;
    if (isInPipMode.value) return;
    SmartDialog.showToast(switch (status) {
      .reconnecting => '弹幕连接中断，正在重试',
      .failed => '弹幕地址连接失败，请检查网络后重新进入直播间',
    });
  }

  void _initDm(LiveDmInfoData info, bool Function() isCurrent) {
    _msgStream = LiveMessageStream(
      streamToken: info.token,
      roomId: roomId,
      uid: Accounts.heartbeat.mid,
      servers: info.hostList
          .map((host) => 'wss://${host.host}:${host.wssPort}/sub')
          .toList(),
      onStatus: (status) {
        if (isCurrent()) _streamStatus(status);
      },
      onDiagnostic: (message) => logger.w('LiveMessageStream: $message'),
    )..addEventListener(_danmakuListener);
    _msgStream!.init();
  }

  void addDm(Object msg) => messages.add(msg);

  void _danmakuListener(dynamic obj) {
    if (obj is Map && !isControllerClosed) {
      switch (obj['cmd']) {
        case 'DANMU_MSG':
          final info = obj['info'];
          final first = info[0];
          final content = first[15];
          final user = content['user'];
          // final midHash = first[7];
          final uid = user['uid'] as int;
          final msg = info[1];
          if (isBlocked(msg, uid)) {
            return;
          }
          final Map<String, dynamic> extra = jsonDecode(content['extra']);
          final name = user['base']['name'];
          BaseEmote? uemote;
          if (first[13] case Map<String, dynamic> map) {
            uemote = BaseEmote.fromJson(map);
          }
          final checkInfo = info[9];
          final liveExtra = LiveDanmaku(
            id: extra['id_str'],
            mid: uid,
            dmType: extra['dm_type'],
            ts: checkInfo['ts'],
            ct: checkInfo['ct'],
          );
          Owner? reply;
          final replyMid = extra['reply_mid'];
          if (replyMid != null && replyMid != 0) {
            reply = Owner(
              mid: replyMid,
              name: extra['reply_uname'],
            );
          }
          addDm(
            DanmakuMsg(
              name: name,
              text: msg,
              emots: (extra['emots'] as Map<String, dynamic>?)?.map(
                (k, v) => MapEntry(k, BaseEmote.fromJson(v)),
              ),
              uemote: uemote,
              extra: liveExtra,
              reply: reply,
              medalInfo: GlobalData().showMedal
                  ? UinfoMedal.lightMedal(user['medal'])
                  : null,
            ),
          );
          if (plPlayerController.showDanmaku &&
              plPlayerController.enableShowLiveDanmaku.value) {
            danmakuController?.addDanmaku(
              DanmakuContentItem(
                msg,
                color: DanmakuOptions.blockColorful
                    ? Colors.white
                    : DmUtils.decimalToColor(extra['color']),
                type: DmUtils.getPosition(extra['mode']),
                selfSend: isMainLogin && uid == mid,
                extra: liveExtra,
              ),
            );
          }
          break;
        case 'SUPER_CHAT_MESSAGE' when showSuperChat:
          final item = SuperChatItem.fromJson(obj['data'], roomId);
          mergeSuperChat(item);
          addDm(item);
          if (!enableFSSC) return;
          if (Platform.isAndroid && AndroidHelper.isPipMode) return;
          if (plPlayerController.showDanmaku &&
              (isFullScreen || plPlayerController.isDesktopPip)) {
            fsSC.value = item.copyWith(
              endTime: math.min(
                item.endTime,
                DateTime.now().millisecondsSinceEpoch ~/ 1000 + 10,
              ),
            );
          }
          break;
        // case 'SUPER_CHAT_MESSAGE_DELETE' when showSuperChat:
        //   if (obj['roomid'] == roomId) {
        //     final ids = obj['data']?['ids'] as List?;
        //     if (ids != null && ids.isNotEmpty) {
        //       if (superChatType == .valid) {
        //         superChatMsg.removeWhere((e) => ids.contains(e.id));
        //       } else {
        //         bool? refresh;
        //         for (final id in ids) {
        //           if (superChatMsg.firstWhereOrNull((e) => e.id == id)
        //               case final item?) {
        //             item.deleted = true;
        //             refresh ??= true;
        //           }
        //         }
        //         if (refresh ?? false) {
        //           superChatMsg.refresh();
        //         }
        //       }
        //     }
        //   }
        case 'WATCHED_CHANGE':
          watchedShow.value = obj['data']['text_large'];
          break;
        case 'ONLINE_RANK_COUNT':
          onlineCount.value = NumUtils.numFormat(obj['data']['count']);
          break;
        case 'ROOM_CHANGE':
          title.value = obj['data']['title'];
          break;
        case 'MESSAGEBOX_USER_MEDAL_CHANGE':
          if (isMainLogin) {
            final json = obj['data']['uinfo_medal'];
            final updateRuid = json['ruid'];
            final medalRuid = medal.rawValue?.ruid;
            if (medalRuid == updateRuid ||
                (medalRuid == null && updateRuid == ruid)) {
              medal.value = .fromJson(json);
            }
          }
          break;
      }
    }
  }

  void stopLiveMsgStream() {
    _streamEpoch++;
    _loadingStream = false;
    _msgStream?.close();
    _msgStream = null;
  }
}
