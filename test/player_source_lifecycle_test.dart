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
  final playingEvents = StreamController<bool>.broadcast(sync: true);
  final completedEvents = StreamController<bool>.broadcast(sync: true);
  final positionEvents = StreamController<Duration>.broadcast(sync: true);
  final bufferingEvents = StreamController<bool>.broadcast(sync: true);
  final opens = <bool>[];
  int plays = 0;
  bool failOpen = false;
  bool emitPlayingOnOpen = false;
  Completer<void>? openGate;
  Completer<void>? playGate;

  @override
  late final stream = PlayerStream(
    const Stream.empty(),
    playingEvents.stream,
    completedEvents.stream,
    positionEvents.stream,
    const Stream.empty(),
    bufferingEvents.stream,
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
    await openGate?.future;
    state.playing = play;
    state.completed = false;
    if (emitPlayingOnOpen) playingEvents.add(play);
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
  var controllerInitialized = false;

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
    controllerInitialized = false;
    audioSessionHandler = focus;
  });
  tearDown(() async {
    if (controllerInitialized) await controller.pause();
    PlPlayerController.setInstanceForTesting(null);
    audioSessionHandler = null;
    PlPlayerController.setPlayCallBack(null);
    await player.playingEvents.close();
    await player.completedEvents.close();
    await player.positionEvents.close();
    await player.bufferingEvents.close();
    if (!player.errors.isClosed) await player.errors.close();
  });
  tearDownAll(Hive.close);

  Future<void> open(
    int id, {
    bool live = false,
    bool autoplay = true,
    bool Function()? current,
    VoidCallback? onInit,
  }) async {
    controller = player.controller;
    controllerInitialized = true;
    await controller.setDataSource(
      NetworkSource(videoSource: 'test://video/$id', audioSource: null),
      roomId: live ? id : null,
      isLive: live,
      autoplay: autoplay,
      isSourceCurrent: current,
      onInit: onInit,
    );
    final openedController = controller;
    addTearDown(openedController.pause);
  }

  void playerTestWidgets(
    String description,
    Future<void> Function(WidgetTester tester) body,
  ) {
    testWidgets(description, (tester) async {
      try {
        await body(tester);
      } finally {
        if (controllerInitialized) await controller.pause();
      }
    });
  }

  void mockWakeLock(WidgetTester tester) {
    const channel =
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
    final messenger = tester.binding.defaultBinaryMessenger
      ..setMockMessageHandler(
        channel,
        (_) async => const StandardMessageCodec().encodeMessage([null]),
      );
    addTearDown(() => messenger.setMockMessageHandler(channel, null));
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

  playerTestWidgets('cancellation during open cannot commit or autoplay', (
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

  playerTestWidgets('late open failure cannot clear newer processing or success', (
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

  playerTestWidgets('room losing ownership during autoplay releases its player', (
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

  playerTestWidgets('late play cannot reactivate a paused replacement', (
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

  playerTestWidgets('video retry cancels on switch, pause and loss of owner', (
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

  playerTestWidgets('video retry keeps zero-buffer check and source-local throttle', (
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

  playerTestWidgets('live retry merges errors and caps asynchronous open failures', (
    tester,
  ) async {
    await tester.pumpWidget(
      GetMaterialApp(
        builder: FlutterSmartDialog.init(),
        home: const SizedBox(),
      ),
    );
    await open(1, live: true);
    controller.liveStatusProbe = () async => 1;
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

  playerTestWidgets('a popped live room keeps retries while in PiP', (tester) async {
    const owner = (tag: 'pip', type: null);
    PlPlayerController.setPlayCallBack(null, playOwner: owner);
    await open(1, live: true);
    controller.liveStatusProbe = () async => 1;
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

  playerTestWidgets('only the loaded room can adopt PiP retries across page tags', (
    tester,
  ) async {
    PlPlayerController.setPlayCallBack(
      null,
      playOwner: (tag: 'pip', type: null),
    );
    await open(1, live: true);
    controller.liveStatusProbe = () async => 1;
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

  playerTestWidgets('dispose cancels the pending live retry', (tester) async {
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

  playerTestWidgets('live false playing gets a cancellable stall grace period', (
    tester,
  ) async {
    mockWakeLock(tester);
    await open(1, live: true);
    controller.liveStatusProbe = () async => 1;
    player.state.playing = false;
    player.playingEvents.add(false);
    await tester.pump(const Duration(seconds: 15));
    player.state.playing = true;
    player.playingEvents.add(true);
    await tester.pump(retryDelay);
    expect(player.opens, [false]);
  });

  playerTestWidgets('natural recovery invalidates an in-flight live status probe', (
    tester,
  ) async {
    mockWakeLock(tester);
    await open(1, live: true);
    final probe = Completer<int?>();
    var probeCalls = 0;
    controller.liveStatusProbe = () {
      probeCalls++;
      return probe.future;
    };
    player.state.playing = false;
    player.playingEvents.add(false);
    await tester.pump(const Duration(seconds: 15));
    await tester.pump(retryDelay);
    expect(probeCalls, 1);

    player.state.playing = true;
    player.playingEvents.add(true);
    probe.complete(1);
    await tester.pump();
    await tester.pump(retryDelay);

    expect(player.opens, [false]);
    expect(player.state.playing, isTrue);
    expect(probeCalls, 1);
  });

  playerTestWidgets('live completion alone uses a fresh successful status probe', (
    tester,
  ) async {
    mockWakeLock(tester);
    await tester.pumpWidget(
      GetMaterialApp(
        builder: FlutterSmartDialog.init(),
        home: const SizedBox(),
      ),
    );
    await open(1, live: true);
    controller.liveStatusProbe = () async => 1;
    player.emitPlayingOnOpen = true;
    player.state.completed = true;
    player.completedEvents.add(true);

    await tester.pump(retryDelay);

    expect(player.opens, [false, true]);
    expect(controller.playerStatus.isPlaying, isTrue);
    unawaited(SmartDialog.dismiss(status: SmartStatus.allToast));
    await tester.pumpAndSettle();
  });

  for (final status in [0, 2]) {
    playerTestWidgets('live status $status does not reopen the source', (
      tester,
    ) async {
      await open(1, live: true);
      controller.liveStatusProbe = () async => status;
      player.errors.add(connection);

      await tester.pump(retryDelay);

      expect(player.opens, [false]);
      expect(controller.playerStatus.isPaused, isTrue);
    });
  }

  for (final failedProbe in [false, true]) {
    playerTestWidgets(
      failedProbe
          ? 'failed live probes exhaust the retry bound without reopening'
          : 'unknown live probes exhaust the retry bound without reopening',
      (tester) async {
        mockWakeLock(tester);
        await tester.pumpWidget(
          GetMaterialApp(
            builder: FlutterSmartDialog.init(),
            home: const SizedBox(),
          ),
        );
        await open(1, live: true);
        var probeCalls = 0;
        controller.liveStatusProbe = () {
          probeCalls++;
          if (failedProbe) return Future.error(StateError('probe failed'));
          return Future.value(null);
        };
        player.errors.add(connection);

        for (var attempt = 1; attempt <= 3; attempt++) {
          await tester.pump(retryDelay);
          await tester.pump();
        }

        expect(probeCalls, 3);
        expect(player.opens, [false]);
        unawaited(SmartDialog.dismiss(status: SmartStatus.allToast));
        await tester.pumpAndSettle();
      },
    );
  }

  playerTestWidgets('timed out live probe retries before reopening', (
    tester,
  ) async {
    await open(1, live: true);
    final firstProbe = Completer<int?>();
    var probeCalls = 0;
    controller.liveStatusProbe = () {
      probeCalls++;
      return probeCalls == 1 ? firstProbe.future : Future.value(1);
    };
    player.errors.add(connection);

    await tester.pump(retryDelay);
    expect(probeCalls, 1);
    expect(player.opens, [false]);

    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(probeCalls, 1);
    expect(player.opens, [false]);

    await tester.pump(retryDelay);
    await tester.pump();
    expect(probeCalls, 2);
    expect(player.opens, [false, true]);
  });

  for (final invalidation in ['source', 'owner', 'dispose']) {
    playerTestWidgets('pending live probe is invalidated by $invalidation', (
      tester,
    ) async {
      await open(1, live: true);
      final probe = Completer<int?>();
      controller.liveStatusProbe = () => probe.future;
      player.errors.add(connection);
      await tester.pump(retryDelay);

      if (invalidation == 'source') {
        await open(2, live: true);
      } else if (invalidation == 'owner') {
        PlPlayerController.setPlayCallBack(
          null,
          playOwner: (tag: 'replacement', type: null),
        );
      } else {
        controller.dispose();
      }
      probe.complete(1);
      await tester.pump();
      await tester.pump(retryDelay);

      expect(player.opens, invalidation == 'source' ? [false, false] : [false]);
    });
  }

  playerTestWidgets('retry open playing events preserve the bounded retry budget', (
    tester,
  ) async {
    mockWakeLock(tester);
    await tester.pumpWidget(
      GetMaterialApp(
        builder: FlutterSmartDialog.init(),
        home: const SizedBox(),
      ),
    );
    await open(1, live: true);
    controller.liveStatusProbe = () async => 1;
    player
      ..emitPlayingOnOpen = true
      ..failOpen = true;
    player.errors.add(connection);
    for (var attempt = 1; attempt <= 3; attempt++) {
      await tester.pump(retryDelay);
      expect(player.opens, hasLength(attempt + 1));
    }
    player.errors.add(connection);
    await tester.pump(const Duration(seconds: 12));
    expect(player.opens, [false, true, true, true]);
    unawaited(SmartDialog.dismiss(status: SmartStatus.allToast));
    await tester.pumpAndSettle();
  });

  playerTestWidgets('fault arriving during status probe is retried once later', (
    tester,
  ) async {
    await open(1, live: true);
    final probe = Completer<int?>();
    var probeCalls = 0;
    controller.liveStatusProbe = () {
      probeCalls++;
      return probeCalls == 1 ? probe.future : Future.value(0);
    };
    player.errors.add(connection);
    await tester.pump(retryDelay);
    expect(probeCalls, 1);
    player.state.completed = true;
    player.completedEvents.add(true);
    probe.complete(1);
    await tester.pump();
    expect(player.opens, [false, true]);
    await tester.pump(retryDelay);
    await tester.pump();
    expect(probeCalls, 2);
    expect(player.opens, [false, true]);
    expect(controller.playerStatus.isPaused, isTrue);
  });

  playerTestWidgets('duplicate live positions do not keep extending stall deadline', (
    tester,
  ) async {
    await open(1, live: true);
    controller.liveStatusProbe = () async => 1;
    player.state.position = const Duration(seconds: 7);
    player.positionEvents.add(const Duration(seconds: 7));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(seconds: 1));
      player.positionEvents.add(const Duration(seconds: 7));
    }
    await tester.pump(const Duration(seconds: 5));
    expect(player.opens, [false, true]);
  });

  playerTestWidgets('large live position jump does not establish stability', (
    tester,
  ) async {
    await tester.pumpWidget(
      GetMaterialApp(
        builder: FlutterSmartDialog.init(),
        home: const SizedBox(),
      ),
    );
    await open(1, live: true);
    controller.liveStatusProbe = () async => 1;
    player.failOpen = true;
    player.errors.add(connection);
    for (var attempt = 1; attempt <= 3; attempt++) {
      await tester.pump(retryDelay);
      expect(player.opens, hasLength(attempt + 1));
    }
    player.failOpen = false;
    player.state.position = Duration.zero;
    player.positionEvents.add(Duration.zero);
    player.state.position = const Duration(seconds: 100);
    player.positionEvents.add(const Duration(seconds: 100));
    await tester.pump(const Duration(seconds: 11));
    player.errors.add(connection);
    await tester.pump(retryDelay);
    expect(player.opens, [false, true, true, true]);
    unawaited(SmartDialog.dismiss(status: SmartStatus.allToast));
    await tester.pumpAndSettle();
  });

  playerTestWidgets('stable live playback restores an exhausted retry budget', (
    tester,
  ) async {
    mockWakeLock(tester);
    await tester.pumpWidget(
      GetMaterialApp(
        builder: FlutterSmartDialog.init(),
        home: const SizedBox(),
      ),
    );
    await open(1, live: true);
    controller.liveStatusProbe = () async => 1;
    player.failOpen = true;
    player.errors.add(connection);
    for (var attempt = 1; attempt <= 3; attempt++) {
      await tester.pump(retryDelay);
      expect(player.opens, hasLength(attempt + 1));
    }

    player.failOpen = false;
    player.state.position = Duration.zero;
    player.positionEvents.add(Duration.zero);
    player.state.position = const Duration(seconds: 1);
    player.positionEvents.add(const Duration(seconds: 1));
    for (var position = 2; position <= 10; position++) {
      await tester.pump(const Duration(seconds: 1));
      final nextPosition = Duration(seconds: position);
      player.state.position = nextPosition;
      player.positionEvents.add(nextPosition);
    }
    await tester.pump(const Duration(milliseconds: 900));
    player.state.position = const Duration(seconds: 11);
    player.positionEvents.add(const Duration(seconds: 11));
    await tester.pump(const Duration(milliseconds: 200));

    player.failOpen = true;
    player.errors.add(connection);
    for (var attempt = 1; attempt <= 3; attempt++) {
      await tester.pump(retryDelay);
      expect(player.opens, hasLength(attempt + 4));
    }
    player.errors.add(connection);
    await tester.pump(retryDelay);
    expect(player.opens, [false, true, true, true, true, true, true]);
    unawaited(SmartDialog.dismiss(status: SmartStatus.allToast));
    await tester.pumpAndSettle();
  });

  playerTestWidgets(
    'owner transfer does not reset budget from an older stable window',
    (tester) async {
      mockWakeLock(tester);
      await tester.pumpWidget(
        GetMaterialApp(
          builder: FlutterSmartDialog.init(),
          home: const SizedBox(),
        ),
      );
      const ownerA = (tag: 'owner-a', type: null);
      const ownerB = (tag: 'owner-b', type: null);
      PlPlayerController.setPlayCallBack(null, playOwner: ownerA);
      await open(1, live: true);
      controller.liveStatusProbe = () async => 1;
      player.failOpen = true;
      player.errors.add(connection);
      for (var attempt = 1; attempt <= 3; attempt++) {
        await tester.pump(retryDelay);
        expect(player.opens, hasLength(attempt + 1));
      }

      // The stability window is created while owner A owns the media.
      player.failOpen = false;
      player.state.position = Duration.zero;
      player.positionEvents.add(Duration.zero);
      player.state.position = const Duration(seconds: 1);
      player.positionEvents.add(const Duration(seconds: 1));

      // Adopt the same source under owner B before the old window expires.
      PlPlayerController.setPlayCallBack(null, playOwner: ownerB);
      controller.adoptLiveSource(1);
      await tester.pump(const Duration(seconds: 11));

      // The old A window must not forgive B's exhausted retry budget.
      player.failOpen = true;
      player.errors.add(connection);
      await tester.pump(retryDelay);
      expect(player.opens, [false, true, true, true]);
      unawaited(SmartDialog.dismiss(status: SmartStatus.allToast));
      await tester.pumpAndSettle();
    },
  );

  playerTestWidgets('pause while live playback is already stopped cancels retry', (
    tester,
  ) async {
    await open(1, live: true);
    PlPlayerController.setInstanceForTesting(controller);
    player.errors.add(connection);
    player.state.playing = false;
    player.playingEvents.add(false);

    await PlPlayerController.pauseIfExists();
    await tester.pump(retryDelay);

    expect(player.opens, [false]);
    expect(controller.playerStatus.isPaused, isTrue);
    expect(focus.requests, [true, false]);
  });

  playerTestWidgets('interrupt pause while stopped keeps focus and cancels retry', (
    tester,
  ) async {
    await open(1, live: true);
    player.errors.add(connection);
    player.state.playing = false;
    player.playingEvents.add(false);

    await controller.pause(isInterrupt: true);
    await tester.pump(const Duration(seconds: 20));

    expect(player.opens, [false]);
    expect(controller.playerStatus.isPaused, isTrue);
    expect(focus.requests, [true]);
  });

  playerTestWidgets('late live retry open cannot resume after pause', (tester) async {
    await open(1, live: true);
    controller.liveStatusProbe = () async => 1;
    final gate = player.openGate = Completer<void>();
    player.errors.add(connection);
    await tester.pump(retryDelay);
    expect(player.opens, [false, true]);

    await controller.pause();
    gate.complete();
    await tester.pump();

    expect(player.state.playing, isFalse);
    expect(controller.playerStatus.isPaused, isTrue);
    expect(player.plays, 1);
  });

  playerTestWidgets('late live retry open failure cannot resume after pause', (
    tester,
  ) async {
    await open(1, live: true);
    controller.liveStatusProbe = () async => 1;
    final gate = player.openGate = Completer<void>();
    player.failOpen = true;
    player.errors.add(connection);
    await tester.pump(retryDelay);
    expect(player.opens, [false, true]);

    await controller.pause();
    gate.complete();
    await tester.pump();

    expect(player.state.playing, isFalse);
    expect(controller.playerStatus.isPaused, isTrue);
    expect(player.plays, 1);
  });

  playerTestWidgets('a late retry open cannot block a newer live source', (
    tester,
  ) async {
    await open(1, live: true);
    controller.liveStatusProbe = () async => 1;
    final firstGate = player.openGate = Completer<void>();
    player.errors.add(connection);
    await tester.pump(retryDelay);
    expect(player.opens, [false, true]);

    // The old native open remains pending, while the replacement source uses
    // an independent open path and recovery operation.
    player.openGate = null;
    await open(2, live: true);
    expect(player.opens, [false, true, false]);

    final secondGate = player.openGate = Completer<void>();
    player.errors.add(connection);
    await tester.pump(retryDelay);
    expect(player.opens, [false, true, false, true]);
    // A second fault while B's open is pending is retained for handoff.
    player.errors.add(connection);

    // A's late completion must not clear B's still-pending recovery slot.
    firstGate.complete();
    await tester.pump();
    expect(player.opens, [false, true, false, true]);

    secondGate.complete();
    await tester.pump();
    await tester.pump(retryDelay);
    expect(player.opens, [false, true, false, true, true]);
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
