// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The native run thread owns emulation. The player only starts and stops it,
// writes input into its atomics, and reads a slow statistics stream for the
// display. These tests use fakes so they run without a built runtime.

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show AppLifecycleState;

import 'package:ezcore/emu/core_session_backend.dart';
import 'package:ezcore/emu/native_loop_session.dart';
import 'package:ezcore/emu/pcm_output.dart';
import 'package:ezcore/emu/player_controller.dart';
import 'package:ezcore/emu/stuck_game.dart';
import 'package:ezcore/emu/video_texture.dart';
import 'package:ezcore/models/cheat.dart';
import 'package:ezcore/models/memory_region.dart';
import 'package:ezcore/state/save_sync.dart';
import 'package:flutter_test/flutter_test.dart';

const Map<String, String?> _runtimeRef = {'kind': 'path', 'path': 'runtime'};

class _SilentAudio implements PcmOutput {
  int written = 0;
  int started = 0;
  int stopped = 0;
  @override
  String get sinkName => 'silent';
  @override
  Future<void> start(double rate) async => started++;
  @override
  Future<void> stop() async => stopped++;
  @override
  Future<void> write(Uint8List pcm) async => written += pcm.length;
}

class _FakeBackend implements CoreSessionBackend {
  @override
  Future<bool> attachVideo(int window, int width, int height) async =>
      attachVideoOk;
  bool attachVideoOk = false;
  int frames = 0;
  int buttons = 0;
  bool paused = false;

  @override
  Future<Map<String, dynamic>> open({
    required Map<String, String?> runtimeRef,
    required String corePath,
    required String contentPath,
    required String systemDir,
    required String saveDir,
    Map<String, String> coreOptions = const {},
    List<({String dir, String file, String to})> saveCarryOver = const [],
    int language = 0,
    String username = '',
  }) async {
    return {
      'name': 'fake',
      'width': 2,
      'height': 2,
      'fps': 60.0,
      'sampleRate': 48000.0,
      'canSave': true,
      'sessionAddress': 4242,
    };
  }

  @override
  Future<Map<String, dynamic>?> frame({int count = 1}) async {
    frames++;
    // A core that changes its rate and orientation after the second frame, the
    // way a PAL switch or a vertical arcade game does.
    final changing = frames > 2;
    return {
      'width': 2,
      'height': 2,
      'fps': changing ? 50.0 : 60.0,
      'rotation': changing ? 1 : 0,
      'rgba': Uint8List.fromList(List<int>.filled(16, 255)),
      'pcm': Uint8List.fromList(const [0, 0, 0, 0]),
    };
  }

  @override
  Future<void> pause(bool value) async => paused = value;
  @override
  Future<void> button(int id, bool pressed, {int port = 0}) async => buttons++;
  @override
  Future<void> analog(int port, int stick, int axis, int value) async {}
  @override
  Future<void> mouseMove(int dx, int dy) async {}
  @override
  Future<void> mouseButton(int id, bool pressed) async {}
  @override
  Future<void> key(
    int keycode,
    bool pressed, {
    int character = 0,
    int modifiers = 0,
  }) async {}
  @override
  Future<void> pointer(int x, int y, bool pressed) async {}
  @override
  Future<GamePicture?> picture() async => null;
  @override
  Future<Uint8List> save() async => Uint8List(0);
  @override
  Future<void> restore(Uint8List bytes) async {}
  @override
  Future<List<int>> applyCheats(List<List<Object>> cheats) async => const [];
  @override
  Future<List<MemoryRegion>?> memoryRegions() async => const [];

  @override
  Future<void> reset() async {}
  @override
  Future<List<Map<String, String>>> coreOptions() async => const [];
  @override
  Future<bool> setCoreOption(String key, String value) async => true;
  int closes = 0;
  @override
  Future<void> close() async => closes++;
}

class _FakeBinding implements NativeLoopBinding {
  _FakeBinding({List<String>? events}) : events = events ?? [];
  final List<String> events;
  bool symbols = true;

  /// Set for a core that never finishes its frame.
  bool stuck = false;
  GamePicture? newest;
  @override
  GamePicture? picture(int loop) => newest;
  bool video = true;
  int starts = 0;
  int stops = 0;
  int resets = 0;
  int _frames = 0;
  Uint8List? loadedState;
  List<List<Object>>? cheats;
  final buttonsWritten = <String>[];
  final pauseCalls = <bool>[];
  final speedCalls = <int>[];
  final slowCalls = <int>[];
  final audioCalls = <String>[];
  /// Set when the fake core asks the frontend to shut down.
  bool shutdown = false;

  @override
  bool get symbolsPresent => symbols;
  @override
  bool get videoBridgePresent => video;
  @override
  int start(int sessionAddress, {int fps = 60}) {
    starts++;
    return 99;
  }

  @override
  bool stop(int loop) {
    stops++;
    events.add('loop.stop');
    return !stuck;
  }

  @override
  void setButton(int loop, int port, int id, bool pressed) =>
      buttonsWritten.add('$port:$id:$pressed');
  @override
  void clearButtons(int loop, int port) => buttonsWritten.add('$port:clear');
  @override
  void setAnalog(int loop, int port, int stick, int axis, int value) =>
      buttonsWritten.add('$port:$stick:$axis:$value');
  @override
  NativeLoopStats stats(int loop) => NativeLoopStats(
        framesRun: ++_frames,
        droppedFrames: 0,
        audioUnderruns: 0,
        frameMeanMs: 8.0,
        frameP95Ms: 9.0,
        stateSize: 4,
        audioOpen: true,
        rotation: 1,
        fps: 50.0,
        shutdownRequested: shutdown,
      );
  @override
  bool pause(int loop, bool paused) {
    pauseCalls.add(paused);
    return true;
  }

  @override
  bool fastForward(int loop, int factor) {
    speedCalls.add(factor);
    return true;
  }

  @override
  bool slowMotion(int loop, int divisor) {
    slowCalls.add(divisor);
    return true;
  }

  @override
  Uint8List? saveState(int loop, int size) =>
      size <= 0 ? null : Uint8List.fromList(const [1, 2, 3, 4]);

  @override
  bool loadState(int loop, Uint8List data) {
    loadedState = data;
    return true;
  }

  @override
  bool reset(int loop) {
    resets++;
    return true;
  }

  @override
  List<int> applyCheats(int loop, List<List<Object>> cheats) {
    this.cheats = cheats;
    return const [];
  }

  @override
  void setAudio(int loop, double volume, bool muted) =>
      audioCalls.add('$volume:$muted');
}

Future<void> _pump(int milliseconds) =>
    Future<void>.delayed(Duration(milliseconds: milliseconds));

/// The desktop texture the runner provides in the real app.
class _RunnerTexture extends DesktopVideoTexture {
  @override
  int? get textureId => 7;
  @override
  Future<int?> open(int sessionAddress) async => 7;
  @override
  Future<bool> frameReady() async => true;
}

/// Counts how many display refreshes asked the runner for a frame.
class _CountingRunnerTexture extends _RunnerTexture {
  int ready = 0;
  @override
  Future<bool> frameReady() async {
    ready++;
    return true;
  }
}

/// A runner that is still copying the last picture out of the session.
class _BusyRunnerTexture extends DesktopVideoTexture {
  final answer = Completer<bool>();
  @override
  int? get textureId => 7;
  @override
  Future<int?> open(int sessionAddress) async => 7;
  @override
  Future<void> settle() async => answer.future;
}

/// The Android surface texture, without a platform channel.
class _FakeVideo extends VideoTextureController {
  _FakeVideo({this.failCreate = false, List<String>? events})
      : events = events ?? [],
        super(enabled: true);
  final bool failCreate;
  final List<String> events;
  int? _id;
  int? _handle;

  @override
  int? get textureId => _id;
  @override
  int? get window => _handle;
  @override
  bool get active => _id != null;

  @override
  Future<void> create(int width, int height) async {
    if (failCreate) {
      error = 'Video texture unavailable';
      return;
    }
    _id = 11;
    _handle = 0x1000;
    error = null;
  }

  @override
  Future<void> markFrame() async => events.add('markFrame');

  @override
  Future<void> release() async {
    events.add('release');
    _id = null;
    _handle = null;
  }
}

PlayerController _player({
  required _FakeBackend backend,
  required NativeLoopProbe probe,
  Map<String, dynamic> settings = const {},
  PcmOutput? audio,
  DesktopVideoTexture? texture,
}) {
  final player = PlayerController(
    videoTexture: texture ?? _RunnerTexture(),
    audio: audio ?? _SilentAudio(),
    nativeLoopProbe: probe,
    settings: settings,
  );
  player.useBackend(backend);
  return player;
}

Future<void> _open(PlayerController player) => player.open(
      runtimeRef: _runtimeRef,
      corePath: 'core',
      contentPath: 'content',
      systemDir: '.',
      saveDir: '.',
    );

void main() {
  test('leaving a stuck game ends it without touching its session', () async {
    PlayerController.forgetStuckGame();
    addTearDown(PlayerController.forgetStuckGame);
    final binding = _FakeBinding()..stuck = true;
    final backend = _FakeBackend();
    NativeLoopSession probe({
      required Map<String, String?> runtimeRef,
      required int sessionAddress,
      required double fps,
    }) => NativeLoopSession(binding: binding, sessionAddress: sessionAddress);
    final player = _player(backend: backend, probe: probe);
    await _open(player);
    await expectLater(player.close(), throwsA(isA<StuckGameException>()));
    expect(backend.closes, 0);
    player.dispose();

    // The next game would share the process with the stuck one.
    final next = _player(backend: _FakeBackend(), probe: probe);
    addTearDown(next.dispose);
    await expectLater(_open(next), throwsA(isA<StuckGameException>()));
  });

  test('a still is the picture on screen, not the black stand-in', () async {
    final binding = _FakeBinding()
      ..newest = (
        width: 1,
        height: 1,
        rgba: Uint8List.fromList(const [200, 100, 50, 255]),
      );
    final player = _player(
      backend: _FakeBackend(),
      settings: const {kNativeFrameLoopSetting: 'loop'},
      probe: ({required runtimeRef, required sessionAddress, required fps}) =>
          NativeLoopSession(binding: binding, sessionAddress: sessionAddress),
    );
    addTearDown(player.dispose);
    await _open(player);
    expect(player.usingNativeLoop, isTrue);
    // Paused, the core makes no new frame: the second still is the same one.
    for (var i = 0; i < 2; i++) {
      final still = (await player.still())!;
      final bytes = await still.toByteData();
      expect(bytes!.buffer.asUint8List(), [200, 100, 50, 255]);
      still.dispose();
      binding.newest = null;
    }
    await player.close();
  });

  test('the loop session reads input without waiting for a frame', () async {
    final binding = _FakeBinding();
    final session = NativeLoopSession(
      binding: binding,
      sessionAddress: 4242,
      statsInterval: const Duration(milliseconds: 20),
    );
    expect(session.supported, isTrue);
    session.start();
    expect(binding.starts, 1);
    session.setButton(1, 3, true);
    session.setAnalog(0, 1, 0, 12000);
    expect(binding.buttonsWritten, ['1:3:true', '0:1:0:12000']);

    final first = await session.statsStream.first.timeout(
      const Duration(seconds: 1),
    );
    expect(first.framesRun, 1);
    expect(session.lastStats?.framesRun, 1);
    session.stop();
    expect(binding.stops, 1);
    session.setButton(0, 0, true);
    expect(binding.buttonsWritten, hasLength(2));
  });

  test('without a texture the player draws the frames itself', () async {
    final backend = _FakeBackend();
    final binding = _FakeBinding();
    final player = _player(
      backend: backend,
      texture: DesktopVideoTexture(isDesktop: false),
      settings: const {kNativeFrameLoopSetting: 'loop'},
      probe: ({required runtimeRef, required sessionAddress, required fps}) =>
          NativeLoopSession(
        binding: binding,
        sessionAddress: sessionAddress,
        fps: fps,
      ),
    );
    try {
      await _open(player);
      await _pump(80);
      expect(player.usingNativeLoop, isFalse);
      expect(binding.starts, 0);
      expect(backend.frames, greaterThan(0));
    } finally {
      await player.close();
      player.dispose();
    }
  });

  test('the player runs on the loop when it is asked for', () async {
    final backend = _FakeBackend();
    final binding = _FakeBinding();
    NativeLoopSession? session;
    final player = _player(
      backend: backend,
      settings: const {kNativeFrameLoopSetting: 'loop'},
      probe: ({required runtimeRef, required sessionAddress, required fps}) {
        session = NativeLoopSession(
          binding: binding,
          sessionAddress: sessionAddress,
          fps: fps,
          statsInterval: const Duration(milliseconds: 20),
        );
        return session;
      },
    );
    try {
      await _open(player);
      await _pump(80);
      expect(player.usingNativeLoop, isTrue);
      expect(binding.starts, 1);
      expect(backend.frames, 0);

      await player.button(3, true, port: 1);
      expect(binding.buttonsWritten, ['1:3:true']);
      expect(backend.buttons, 0);

      await player.setPaused(true);
      expect(binding.pauseCalls, [true]);
      expect(backend.paused, isFalse);
      await player.setPaused(false);
      expect(binding.pauseCalls, [true, false]);

      player.fastForward = true;
      // The default fast speed is 4x; a chosen speed applies at once.
      expect(binding.speedCalls, [4]);
      player.fastSpeed = 2;
      expect(binding.speedCalls, [4, 2]);
      expect(player.speed, 2);
      player.fastSpeed = 4;
      expect(binding.speedCalls, [4, 2, 4]);

      // Slow motion is a real speed change on the loop, and the two speeds
      // are exclusive: turning one on turns the other off, so a core is
      // never told two rates at once.
      player.slowMotion = true;
      expect(player.fastForward, isFalse);
      expect(player.slowMotion, isTrue);
      expect(binding.slowCalls, [player.slowDivisor]);
      // Back to normal: the loop is told both the slow-motion reset and the
      // normal fast-forward factor, so no stale speed survives.
      player.slowMotion = false;
      expect(binding.slowCalls, [player.slowDivisor, 1]);
      expect(binding.speedCalls, [4, 2, 4, 1]);
      player.fastForward = true;
      expect(player.slowMotion, isFalse);
      expect(binding.speedCalls, [4, 2, 4, 1, 4]);

      final stats = await player.loopStatsStream.first.timeout(
        const Duration(seconds: 1),
      );
      expect(stats.framesRun, greaterThan(0));
      expect(player.loopStats, isNotNull);
      // The loop's statistics are the only source of the core's rotation and
      // rate when the picture is the runtime's texture.
      expect(player.rotation, 1);
      expect(stats.fps, 50.0);
    } finally {
      await player.close();
      player.dispose();
    }
    expect(binding.stops, 1);
  });

  test('a session shows frames and sound on the timer when it is asked for',
      () async {
    final backend = _FakeBackend();
    final audio = _SilentAudio();
    var probed = false;
    final player = _player(
      backend: backend,
      audio: audio,
      settings: const {kNativeFrameLoopSetting: 'timer'},
      probe: ({required runtimeRef, required sessionAddress, required fps}) {
        probed = true;
        return null;
      },
    );
    try {
      await _open(player);
      await _pump(80);
      expect(probed, isFalse);
      expect(player.usingNativeLoop, isFalse);
      expect(backend.frames, greaterThan(0));
      expect(audio.started, 1);
      expect(audio.written, greaterThan(0));
    } finally {
      await player.close();
      player.dispose();
    }
  });

  test('the loop owns the sound, so Dart starts no PCM sink', () async {
    final backend = _FakeBackend();
    final binding = _FakeBinding();
    final audio = _SilentAudio();
    final player = _player(
      backend: backend,
      audio: audio,
      settings: const {kNativeFrameLoopSetting: 'loop'},
      probe: ({required runtimeRef, required sessionAddress, required fps}) =>
          NativeLoopSession(
            binding: binding,
            sessionAddress: sessionAddress,
            fps: fps,
          ),
    );
    try {
      await _open(player);
      await _pump(120);
      expect(player.usingNativeLoop, isTrue);
      expect(backend.frames, 0, reason: 'the timer must not also run frames');
      expect(audio.started, 0, reason: 'the runtime device is the only sink');
      expect(audio.written, 0, reason: 'the loop plays, Dart sends no PCM');

      player.volume = 35;
      player.muted = true;
      expect(binding.audioCalls.last, '0.35:true');
      await player.setPaused(true);
      await player.setPaused(false);
      expect(audio.started, 0, reason: 'pause must not open a second sink');
    } finally {
      await player.close();
      player.dispose();
    }
  });

  test('the loop applies state, cheats and reset through its control queue',
      () async {
    final binding = _FakeBinding();
    final player = _player(
      backend: _FakeBackend(),
      settings: const {kNativeFrameLoopSetting: 'loop'},
      probe: ({required runtimeRef, required sessionAddress, required fps}) =>
          NativeLoopSession(
            binding: binding,
            sessionAddress: sessionAddress,
            statsInterval: const Duration(milliseconds: 20),
          ),
    );
    final saves = MemorySaveSyncProvider();
    try {
      await _open(player);
      await _pump(60);
      await player.save(saves, 'game', 'slot0');
      expect(await saves.download('game', 'slot0'), [1, 2, 3, 4]);

      await player.restore(saves, 'game', 'slot0');
      expect(binding.loadedState, [1, 2, 3, 4]);

      await player.reset();
      expect(binding.resets, 1);

      final unapplied = await player.applyCheats([
        const CheatEntry(
          index: 2,
          desc: 'fixture',
          code: 'AAAA',
          enabled: true,
        ),
      ]);
      expect(unapplied, isEmpty);
      expect(binding.cheats, [
        [2, true, 'AAAA'],
      ]);
    } finally {
      await player.close();
      player.dispose();
    }
  });

  test('the earlier timer spelling also keeps the timer path', () async {
    final backend = _FakeBackend();
    var probed = false;
    final player = _player(
      backend: backend,
      settings: const {kNativeFrameLoopSetting: 'timer'},
      probe: ({required runtimeRef, required sessionAddress, required fps}) {
        probed = true;
        return null;
      },
    );
    try {
      await _open(player);
      await _pump(80);
      expect(probed, isFalse);
      expect(player.usingNativeLoop, isFalse);
      expect(backend.frames, greaterThan(0));
    } finally {
      await player.close();
      player.dispose();
    }
  });

  test('a core that asks to shut down closes the session once', () async {
    final backend = _FakeBackend();
    final binding = _FakeBinding();
    var shutdowns = 0;
    final player = _player(
      backend: backend,
      settings: const {kNativeFrameLoopSetting: 'loop'},
      probe: ({required runtimeRef, required sessionAddress, required fps}) =>
          NativeLoopSession(
        binding: binding,
        sessionAddress: sessionAddress,
        fps: fps,
        statsInterval: const Duration(milliseconds: 20),
      ),
    );
    try {
      await _open(player);
      await _pump(80);
      expect(player.usingNativeLoop, isTrue);
      player.onCoreShutdown = () => shutdowns++;
      expect(player.coreShutdownRequested, isFalse);

      binding.shutdown = true;
      await _pump(100);
      expect(player.coreShutdownRequested, isTrue,
          reason: 'the request is visible to the screen');
      expect(shutdowns, 1, reason: 'the screen is told once, not every sample');

      // Later samples repeat the same request: nothing new is reported.
      await _pump(100);
      expect(shutdowns, 1);
    } finally {
      await player.close();
      player.dispose();
    }
  });

  test('the picture follows a core that changes its rate and rotation',
      () async {
    final backend = _FakeBackend();
    final player = _player(
      backend: backend,
      settings: const {kNativeFrameLoopSetting: 'timer'},
      probe: ({required runtimeRef, required sessionAddress, required fps}) =>
          null,
    );
    try {
      await _open(player);
      await _pump(20);
      expect(player.rotation, 0, reason: 'upright before the core asks');
      await _pump(200);
      expect(player.rotation, 1, reason: 'the core turned the picture');
      final image = player.frame;
      expect(image, isNotNull);
      // A 2x2 frame turned a quarter turn is still 2x2; a 90-degree turn of a
      // wider frame would swap the dimensions. The point checked here is that
      // the turned picture reached the stage at all, at the core's size.
      expect(image!.width, 2);
      expect(image.height, 2);
    } finally {
      await player.close();
      player.dispose();
    }
  });

  test('the loop is the default on Linux, Windows and Android', () {
    for (final target in const ['linux', 'windows', 'android']) {
      expect(nativeFrameLoopRequested(const {}, target: target), isTrue);
      expect(
        nativeFrameLoopRequested(
          const {kNativeFrameLoopSetting: 'loop'},
          target: target,
        ),
        isTrue,
      );
    }
    for (final target in const ['ios', 'macos']) {
      expect(nativeFrameLoopRequested(const {}, target: target), isFalse);
      expect(
        nativeFrameLoopRequested(
          const {kNativeFrameLoopSetting: 'loop'},
          target: target,
        ),
        isTrue,
        reason: 'the explicit spelling is still requested; the target gate '
            'keeps these targets on the timer',
      );
    }
  });

  test('an explicit timer setting keeps the timer on every target', () {
    for (final target in const [
      'ios',
      'android',
      'macos',
      'linux',
      'windows',
    ]) {
      expect(
        nativeFrameLoopRequested(
          const {kNativeFrameLoopSetting: 'timer'},
          target: target,
        ),
        isFalse,
      );
    }
  });

  test('the loop gate needs a target that can present its frames', () {
    final binding = _FakeBinding();
    expect(nativeLoopReady(binding, 'linux'), isTrue);
    expect(nativeLoopReady(binding, 'windows'), isTrue);
    expect(nativeLoopReady(binding, 'android'), isTrue);
    // iOS and macOS have no on-demand publisher, so the loop would render
    // frames that nothing can show.
    expect(nativeLoopReady(binding, 'ios'), isFalse);
    expect(nativeLoopReady(binding, 'macos'), isFalse);
  });

  test('Android runs on the loop by default and keeps the Dart sink off',
      () async {
    final backend = _FakeBackend()..attachVideoOk = true;
    final binding = _FakeBinding();
    final audio = _SilentAudio();
    final video = _FakeVideo();
    expect(nativeLoopReady(binding, 'android'), isTrue);
    expect(nativeFrameLoopRequested(const {}, target: 'android'), isTrue);
    final player = PlayerController(
      audio: audio,
      video: video,
      videoTexture: DesktopVideoTexture(isDesktop: false),
      nativeLoopProbe: ({
        required runtimeRef,
        required sessionAddress,
        required fps,
      }) =>
          nativeLoopReady(binding, 'android')
              ? NativeLoopSession(
                  binding: binding,
                  sessionAddress: sessionAddress,
                  fps: fps,
                )
              : null,
    )..useBackend(backend);
    try {
      await _open(player);
      await _pump(60);
      expect(player.usingTexture, isTrue);
      expect(player.usingNativeLoop, isTrue);
      expect(binding.starts, 1);
      expect(backend.frames, 0, reason: 'the timer must not also run frames');
      expect(audio.started, 0, reason: 'the runtime device is the only sink');
      expect(audio.written, 0);
      player.volume = 40;
      player.muted = true;
      expect(binding.audioCalls.last, '0.4:true',
          reason: 'Android volume and mute reach the loop');
    } finally {
      await player.close();
      player.dispose();
    }
  });

  test('Android falls back to the timer when the surface fails', () async {
    final backend = _FakeBackend();
    final binding = _FakeBinding();
    final audio = _SilentAudio();
    final video = _FakeVideo(failCreate: true);
    var probed = false;
    final player = PlayerController(
      audio: audio,
      video: video,
      videoTexture: DesktopVideoTexture(isDesktop: false),
      settings: const {kNativeFrameLoopSetting: 'loop'},
      nativeLoopProbe: ({
        required runtimeRef,
        required sessionAddress,
        required fps,
      }) {
        probed = true;
        return NativeLoopSession(
          binding: binding,
          sessionAddress: sessionAddress,
          fps: fps,
        );
      },
    )..useBackend(backend);
    try {
      await _open(player);
      await _pump(80);
      expect(video.active, isFalse);
      expect(player.usingNativeLoop, isFalse);
      expect(probed, isFalse, reason: 'no surface means no loop to show');
      expect(binding.starts, 0);
      expect(backend.frames, greaterThan(0));
      expect(audio.started, 1, reason: 'the timer path keeps its Dart sink');
    } finally {
      await player.close();
      player.dispose();
    }
  });

  testWidgets('the video pump follows the display and stops when idle',
      (tester) async {
    final binding = _FakeBinding();
    final texture = _CountingRunnerTexture();
    final player = _player(
      backend: _FakeBackend(),
      texture: texture,
      settings: const {kNativeFrameLoopSetting: 'loop'},
      probe: ({required runtimeRef, required sessionAddress, required fps}) =>
          NativeLoopSession(
        binding: binding,
        sessionAddress: sessionAddress,
        fps: fps,
      ),
    );
    try {
      await tester.runAsync(() => _open(player));
      expect(player.usingNativeLoop, isTrue);
      // One request per display refresh, not one per game frame.
      final start = texture.ready;
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(texture.ready - start, 6);

      // Another window has the focus: the game is still on screen.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      final unfocusedAt = texture.ready;
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(texture.ready - unfocusedAt, 3);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      // Paused: the display keeps refreshing, the pump is quiet.
      await tester.runAsync(() => player.setPaused(true));
      final pausedAt = texture.ready;
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(texture.ready, pausedAt);

      // Resumed: it runs again at the display rate.
      await tester.runAsync(() => player.setPaused(false));
      final resumedAt = texture.ready;
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(texture.ready - resumedAt, 4);

      // Closed: no request after the session is gone.
      await tester.runAsync(player.close);
      final closedAt = texture.ready;
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(texture.ready, closedAt);
    } finally {
      await tester.runAsync(player.close);
      player.dispose();
    }
  });

  test('a session is closed only after the runner has let go of it', () async {
    final backend = _FakeBackend();
    final texture = _BusyRunnerTexture();
    final player = _player(
      backend: backend,
      texture: texture,
      settings: const {kNativeFrameLoopSetting: 'loop'},
      probe: ({required runtimeRef, required sessionAddress, required fps}) =>
          NativeLoopSession(
        binding: _FakeBinding(),
        sessionAddress: sessionAddress,
        fps: fps,
      ),
    );
    await _open(player);
    final closing = player.close();
    await _pump(80);
    expect(backend.closes, 0);
    texture.answer.complete(true);
    await closing;
    expect(backend.closes, 1);
    player.dispose();
  });

  test('closing stops the loop before the surface is released', () async {
    final events = <String>[];
    final backend = _FakeBackend()..attachVideoOk = true;
    final binding = _FakeBinding(events: events);
    final video = _FakeVideo(events: events);
    final player = PlayerController(
      audio: _SilentAudio(),
      video: video,
      videoTexture: DesktopVideoTexture(isDesktop: false),
      nativeLoopProbe: ({
        required runtimeRef,
        required sessionAddress,
        required fps,
      }) =>
          NativeLoopSession(
        binding: binding,
        sessionAddress: sessionAddress,
        fps: fps,
      ),
    )..useBackend(backend);
    await _open(player);
    expect(player.usingNativeLoop, isTrue);
    await player.close();
    expect(events, containsAll(['loop.stop', 'release']));
    expect(events.indexOf('loop.stop'), lessThan(events.indexOf('release')),
        reason: 'no present may run after the surface is released');
    player.dispose();
  });

  for (final target in const [
    'ios',
    'android',
    'macos',
    'linux',
    'windows',
  ]) {
    test('$target stays on the timer path without a video bridge', () async {
      final binding = _FakeBinding()..video = false;
      expect(nativeLoopReady(binding, target), isFalse);

      final backend = _FakeBackend();
      final player = _player(
        backend: backend,
        settings: const {kNativeFrameLoopSetting: 'loop'},
        probe: ({required runtimeRef, required sessionAddress, required fps}) =>
            nativeLoopReady(binding, target)
                ? NativeLoopSession(
                    binding: binding,
                    sessionAddress: sessionAddress,
                  )
                : null,
      );
      try {
        await _open(player);
        await _pump(80);
        expect(binding.starts, 0);
        expect(player.usingNativeLoop, isFalse);
        expect(backend.frames, greaterThan(0));
      } finally {
        await player.close();
        player.dispose();
      }
    });
  }

  test('symbols missing in the loaded runtime keep the timer path', () async {
    final binding = _FakeBinding()..symbols = false;
    for (final target in const [
      'ios',
      'android',
      'macos',
      'linux',
      'windows',
    ]) {
      expect(nativeLoopReady(binding, target), isFalse);
    }
  });
}
