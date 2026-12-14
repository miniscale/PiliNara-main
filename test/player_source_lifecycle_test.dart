import 'dart:async';

import 'package:PiliPlus/http/loading_state.dart' show Success;
import 'package:PiliPlus/models_new/video/video_shot/data.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_source.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_status.dart';
import 'package:PiliPlus/services/audio_session.dart';
import 'package:PiliPlus/services/service_locator.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

class _Focus extends Fake implements AudioSessionHandler {
  final requests = <bool>[];

  @override
  Future<bool> setActive(bool active) async {
    requests.add(active);
    return true;
  }
}

class _Player extends Fake implements NativePlayer {
  // Listen in the widget test's fake clock zone, not the setUp zone.
  late final controller = PlPlayerController.forTesting(this);

  @override
  final state = PlayerState();
  @override
  final current = <Media>[];
  final errors = StreamController<String>.broadcast(sync: true);
  final opens = <bool>[];
  int plays = 0;
  bool failOpen = false;
  Completer<void>? openGate;
  Completer<void>? playGate;

  @override
  late final stream = PlayerStream(
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    errors.stream,
  );

  @override
  Future<void> open(
    Playable playable, {
    bool play = true,
    bool synchronized = true,
  }) async {
    opens.add(play);
    current
      ..clear()
      ..add(playable as Media);
    state.playing = play;
    await openGate?.future;
    if (failOpen) throw StateError('open failed');
  }

  @override
  Future<void> play({bool synchronized = true}) async {
    plays++;
    state.playing = true;
    await playGate?.future;
  }

  @override
  Future<void> pause({bool synchronized = true}) async => state.playing = false;

  @override
  void setProperty(String property, String value) {}

  @override
  Future<void> dispose() => errors.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const connection = 'Failed to open https://example.invalid/stream';
  const retryDelay = Duration(seconds: 3);
  late _Player player;
  late _Focus focus;
  late PlPlayerController controller;

  setUpAll(() async {
    // Widget tests use a fake clock. Keep preference writes in the same zone.
    GStorage.setting = await Hive.openBox('setting', bytes: Uint8List(0));
    GStorage.video = await Hive.openBox('video', bytes: Uint8List(0));
    GStorage.localCache = await Hive.openBox('localCache', bytes: Uint8List(0));
    await GStorage.setting.put(SettingBoxKey.showSeekPreview, true);
    await GStorage.setting.put(SettingBoxKey.tempPlayerConf, true);
  });
  setUp(() {
    player = _Player();
    focus = _Focus();
    audioSessionHandler = focus;
  });
  tearDown(() async {
    audioSessionHandler = null;
    PlPlayerController.setPlayCallBack(null);
    if (!player.errors.isClosed) await player.errors.close();
  });
  tearDownAll(Hive.close);

  Future<void> open(
    int id, {
    bool live = false,
    bool autoplay = true,
    bool Function()? current,
    VoidCallback? onInit,
  }) {
    controller = player.controller;
    return controller.setDataSource(
      NetworkSource(videoSource: 'test://video/$id', audioSource: null),
      roomId: live ? id : null,
      isLive: live,
      autoplay: autoplay,
      isSourceCurrent: current,
      onInit: onInit,
    );
  }

  test('null or failed player never signals success or takes focus', () async {
    final empty = PlPlayerController.forTesting(null);
    await empty.play();
    expect(empty.playerStatus.isPlaying, isFalse);
    player.failOpen = true;
    var initialized = false;
    await open(1, live: true, onInit: () => initialized = true);
    await controller.play();
    expect(controller.dataStatus.error, isTrue);
    expect(initialized, isFalse);
    expect(player.plays, 0);
    expect(focus.requests, isEmpty);
  });

  testWidgets('cancellation during open cannot commit or autoplay', (
    tester,
  ) async {
    var current = true;
    var initialized = false;
    final gate = player.openGate = Completer<void>();
    final opening = open(
      1,
      live: true,
      current: () => current,
      onInit: () => initialized = true,
    );
    await tester.pump();
    expect(player.opens, [false]);
    current = false;
    gate.complete();
    await opening;
    expect(controller.processing, isFalse);
    expect(controller.dataStatus.loaded, isFalse);
    expect(initialized, isFalse);
    expect(player.plays, 0);
    expect(focus.requests, isEmpty);
  });

  testWidgets('late open failure cannot clear newer processing or success', (
    tester,
  ) async {
    final initialized = <int>[];
    final firstGate = player.openGate = Completer<void>();
    final first = open(1, live: true, onInit: () => initialized.add(1));
    await tester.pump();
    final secondGate = player.openGate = Completer<void>();
    final second = open(2, live: true, onInit: () => initialized.add(2));
    await tester.pump();
    firstGate.completeError(StateError('late failure'));
    await first;
    expect(controller.processing, isTrue);
    expect(controller.dataStatus.loading, isTrue);
    secondGate.complete();
    await second;
    await open(3, current: () => false);
    expect(controller.roomId, 2);
    expect(controller.dataStatus.loaded, isTrue);
    expect(initialized, [2]);
    expect(player.plays, 1);
    expect(focus.requests, [true]);
  });

  testWidgets('room losing ownership during autoplay releases its player', (
    tester,
  ) async {
    final gate = player.playGate = Completer<void>();
    var current = true;
    var initialized = false;
    final opening = open(
      1,
      live: true,
      current: () => current,
      onInit: () => initialized = true,
    );
    await tester.pump();
    expect(player.state.playing, isTrue);
    current = false;
    gate.complete();
    await opening;
    expect(initialized, isFalse);
    expect(player.state.playing, isFalse);
    expect(controller.dataStatus.loaded, isFalse);
    expect(focus.requests, isNot(contains(true)));
  });

  testWidgets('late play cannot reactivate a paused replacement', (
    tester,
  ) async {
    final gate = player.playGate = Completer<void>();
    var initialized = false;
    final first = open(1, live: true, onInit: () => initialized = true);
    await tester.pump();
    expect(player.plays, 1);
    await open(2, live: true, autoplay: false);
    gate.complete();
    await first;
    expect(initialized, isFalse);
    expect(controller.roomId, 2);
    expect(controller.dataStatus.loaded, isTrue);
    expect(controller.playerStatus.isPaused, isTrue);
    expect(focus.requests, isNot(contains(true)));
  });

  testWidgets('video retry cancels on switch, pause and loss of owner', (
    tester,
  ) async {
    await open(1);
    controller.isBuffering.value = true;
    player.errors.add(connection);
    await open(2, autoplay: false);
    controller.isBuffering.value = true;
    await tester.pump(retryDelay);
    expect(player.opens, [false, false]);
    await controller.play();
    player.errors.add('tcp: ffurl_read returned 0xffffff99');
    await controller.pause();
    await controller.play();
    await tester.pump(retryDelay);
    expect(player.opens, [false, false]);
    player.errors.add('Can not open external file https://example.invalid/');
    PlPlayerController.setPlayCallBack(
      null,
      playOwner: (tag: 'next', type: null),
    );
    await tester.pump(const Duration(seconds: 11));
    expect(player.opens, [false, false]);
  });

  testWidgets('video retry keeps zero-buffer check and source-local throttle', (
    tester,
  ) async {
    await tester.pumpWidget(
      GetMaterialApp(
        builder: FlutterSmartDialog.init(),
        home: const SizedBox(),
      ),
    );
    await open(1);
    controller.isBuffering.value = true;
    player.errors.add(connection);
    controller.buffered.value = 1;
    await tester.pump(retryDelay);
    expect(player.opens, [false]);
    await open(2);
    controller.isBuffering.value = true;
    player.errors.add('Can not open external file https://example.invalid/');
    await tester.pump(retryDelay);
    expect(player.opens, [false, false, true]);
    player.errors.add(connection);
    await tester.pump(retryDelay);
    expect(player.opens, [false, false, true]);
    await controller.pause();
    unawaited(SmartDialog.dismiss(status: SmartStatus.allToast));
    await tester.pumpAndSettle();
  });

  testWidgets('live retry merges errors and caps asynchronous open failures', (
    tester,
  ) async {
    await tester.pumpWidget(
      GetMaterialApp(
        builder: FlutterSmartDialog.init(),
        home: const SizedBox(),
      ),
    );
    await open(1, live: true);
    player.failOpen = true;
    player.errors
      ..add(connection)
      ..add('tcp: ffurl_read returned 0xffffff99');
    for (var attempt = 1; attempt <= 3; attempt++) {
      await tester.pump(retryDelay);
      expect(player.opens, hasLength(attempt + 1));
    }
    await tester.pump();
    expect(find.textContaining('已停止自动重试'), findsOneWidget);
    player.errors.add(connection);
    await tester.pump(const Duration(seconds: 12));
    expect(player.opens, [false, true, true, true]);
    player.failOpen = false;
    await open(2, live: true);
    player.errors.add(connection);
    await tester.pump(retryDelay);
    expect(player.opens, [false, true, true, true, false, true]);
    unawaited(SmartDialog.dismiss(status: SmartStatus.allToast));
    await tester.pumpAndSettle();
  });

  testWidgets('a popped live room keeps retries while in PiP', (tester) async {
    const owner = (tag: 'pip', type: null);
    PlPlayerController.setPlayCallBack(null, playOwner: owner);
    await open(1, live: true);
    controller.onPopInvokedWithResult(
      true,
      null,
      pauseOnPop: false,
      keepPlayOwner: true,
    );
    expect(PlPlayerController.playOwner, owner);
    player.errors.add(connection);
    await tester.pump(retryDelay);
    expect(player.opens, [false, true]);
    controller.onPopInvokedWithResult(true, null);
    expect(PlPlayerController.playOwner, isNull);
  });

  testWidgets('only the loaded room can adopt PiP retries across page tags', (
    tester,
  ) async {
    PlPlayerController.setPlayCallBack(
      null,
      playOwner: (tag: 'pip', type: null),
    );
    await open(1, live: true);
    player.errors.add(connection);
    PlPlayerController.setPlayCallBack(
      null,
      playOwner: (tag: 'next', type: null),
    );
    controller.adoptLiveSource(2);
    await tester.pump(retryDelay);
    expect(player.opens, [false]);
    controller.adoptLiveSource(1);
    player.errors.add(connection);
    await tester.pump(retryDelay);
    expect(player.opens, [false, true]);
  });

  testWidgets('dispose cancels the pending live retry', (tester) async {
    const channel =
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
    final messenger = tester.binding.defaultBinaryMessenger
      ..setMockMessageHandler(
        channel,
        (_) async => const StandardMessageCodec().encodeMessage([null]),
      );
    addTearDown(() => messenger.setMockMessageHandler(channel, null));
    await open(1, live: true);
    player.errors.add(connection);
    controller.dispose();
    await tester.pump(retryDelay);
    expect(player.errors.hasListener, isFalse);
    expect(player.errors.isClosed, isTrue);
    expect(player.opens, [false]);
  });

  test(
    'hover entry and update handle locking, re-entry and index replacement',
    () async {
      await open(1, autoplay: false);
      controller
        ..cid = 1
        ..updateDuration(const Duration(seconds: 10));
      final shot = VideoShotData(
        imgXLen: 5,
        imgYLen: 1,
        imgXSize: 20,
        imgYSize: 20,
        image: ['test'],
        index: [0, 0, 1, 3, 6],
      );
      controller.videoShot = Success(shot);
      const point = Duration(seconds: 3);
      controller.controlsLock.value = true;
      controller.onDesktopProgressHoverStart(point);
      expect(controller.previewIndex.value, isNull);
      controller.controlsLock.value = false;
      controller
        ..requireDesktopProgressHoverReenter = true
        ..onDesktopProgressHoverUpdate(point);
      expect(controller.previewIndex.value, isNull);
      controller
        ..requireDesktopProgressHoverReenter = false
        ..onDesktopProgressHoverStart(point);
      expect(controller.previewIndex.value, 2);
      shot.index = [0, 0, 2, 6];
      controller.onDesktopProgressHoverUpdate(
        const Duration(milliseconds: 3500),
      );
      expect(controller.previewIndex.value, 1);
      expect(controller.desktopProgressHoverValue.value, 0.35);
    },
  );
}
