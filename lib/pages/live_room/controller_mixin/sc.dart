part of 'package:PiliPlus/pages/live_room/controller.dart';

mixin _LiveSCMixin on GetxController, _LiveDataMixin {
  late final fsSC = Rxn<SuperChatItem>();
  late final enableFSSC = Pref.enableFullScreenSC;
  late final fsSCScale = Pref.fullScreenSCScale;
  late final fsSCOpacity = Pref.fullScreenSCOpacity;

  final superChatType = Pref.superChatType;
  late final showSuperChat = superChatType != SuperChatType.disable;
  final superChatTimeType = Pref.superChatTimeType;
  final _scRevision = 0.obs;
  SuperChatBuffer? _scBuffer;

  SuperChatBuffer get _superChat {
    // Room metadata can replace a short room number with the canonical ID.
    final current = _scBuffer;
    if (current != null && current.roomId == roomId) return current;
    current?.dispose();
    return _scBuffer = SuperChatBuffer(
      roomId: roomId,
      persistent: superChatType == SuperChatType.persist,
      onChanged: () => _scRevision.value++,
    );
  }

  List<SuperChatItem> get superChatMsg {
    // At capacity, the newest item changes without changing the count.
    _scRevision.value;
    return _superChat.items;
  }

  late final RxInt pageIndex = 0.obs;
  PageController? pageController;

  @override
  void onInit() {
    if (showSuperChat) pageController = PageController();
    super.onInit();
  }

  Future<void> getSuperChatMsg(bool Function() isCurrent) async {
    final requestRoomId = roomId;
    final res = await LiveHttp.superChatMsg(requestRoomId);
    if (!isCurrent() || requestRoomId != roomId) return;
    if (res.dataOrNull?.list case final list? when list.isNotEmpty) {
      _superChat.addHistory(list);
    }
  }

  void mergeSuperChat(SuperChatItem item) {
    if (showSuperChat && !isControllerClosed) _superChat.addLive(item);
  }

  void removeOldestSuperChat() => _scBuffer?.removeOldest();

  void _disposeSuperChat() {
    pageController?.dispose();
    pageController = null;
    if (showSuperChat) {
      _scBuffer?.dispose();
      if (enableFSSC) fsSC.value = null;
    }
  }

  @override
  void onClose() {
    if (!isInPipMode.value) _disposeSuperChat();
    super.onClose();
  }
}
