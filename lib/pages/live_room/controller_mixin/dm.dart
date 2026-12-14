part of 'package:PiliPlus/pages/live_room/controller.dart';

mixin _LiveDMMixin
    on GetxController, _LiveDataMixin, _LiveSCMixin, _LiveBlockMixin {
  LiveDmInfoData? dmInfo;
  List<RichTextItem>? savedDanmaku;

  final _chatRevision = 0.obs;
  late final messages = LiveChatBuffer<Object>(
    canPublish: () => _canScroll,
    onPublish: () {
      _chatRevision.value++;
      WidgetsBinding.instance.addPostFrameCallback(_scrollToBottom);
    },
  );

  int get chatLength {
    // The length stays constant once the rolling history reaches capacity.
    _chatRevision.value;
    return messages.length;
  }

  bool _chatDisposed = false;
  bool _scrollingToLatest = false;
  bool get _canScroll =>
      !_chatDisposed &&
      !isFullScreen &&
      !isInPipMode.rawValue &&
      pageIndex.rawValue == 0 &&
      plPlayerController.showDanmaku &&
      scrollController.positions.length == 1 &&
      autoScroll &&
      !disableAutoScroll.rawValue;

  bool autoScroll = true;
  late final disableAutoScroll = false.obs;
  late final ScrollController scrollController;

  @override
  void onInit() {
    scrollController = ScrollController(
      onAttach: (_) => refreshMsgIfNeeded(),
    )..addListener(_scrollListener);
    super.onInit();
  }

  Future<void> prefetchDM(bool Function() isCurrent) async {
    final res = await LiveHttp.liveRoomDmPrefetch(roomId: roomId);
    if (!isCurrent()) return;
    if (res case Success(:final response)) {
      if (response != null && response.isNotEmpty) {
        for (final item in response) {
          if (!isBlocked(item.text, item.extra.mid)) messages.add(item);
        }
      }
    } else {
      if (kDebugMode) {
        Utils.reportError(res.toString());
      }
    }
  }

  void refreshMsgIfNeeded() {
    WidgetsBinding.instance.addPostFrameCallback((_) => messages.flush());
  }

  void _scrollToBottom([_]) {
    if (_canScroll && scrollController.position.extentAfter > 0) {
      scrollController.animateTo(
        scrollController.position.maxScrollExtent,
        duration: LiveChatBuffer.interval,
        curve: Curves.linearToEaseOut,
      );
    }
  }

  void handleJumpToBottom() {
    disableAutoScroll.value = false;
    messages.flush();
    WidgetsBinding.instance.addPostFrameCallback(_jumpToBottom);
  }

  void _jumpToBottom([_]) {
    if (_canScroll) {
      scrollController.jumpTo(scrollController.position.maxScrollExtent);
      WidgetsBinding.instance.addPostFrameCallback(_scrollToBottom);
    }
  }

  void _scrollListener() {
    if (scrollController.positions.length != 1) return;
    final userScrollDirection = scrollController.position.userScrollDirection;
    if (userScrollDirection == .forward) {
      _scrollingToLatest = false;
      disableAutoScroll.value = true;
    } else if (userScrollDirection == .reverse) {
      _scrollingToLatest = true;
    }
  }

  bool onChatScrollEnd(ScrollEndNotification notification) {
    if (notification.depth == 0 &&
        _scrollingToLatest &&
        disableAutoScroll.value &&
        notification.metrics.extentAfter <= 100) {
      disableAutoScroll.value = false;
      refreshMsgIfNeeded();
    }
    return false;
  }

  void _disposeChat() {
    if (_chatDisposed) return;
    _chatDisposed = true;
    messages.dispose();
    savedDanmaku = null;
    scrollController
      ..removeListener(_scrollListener)
      ..dispose();
  }

  @override
  void onClose() {
    if (!isInPipMode.value) _disposeChat();
    super.onClose();
  }
}
