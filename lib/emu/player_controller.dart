// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import '../models/cheat.dart';
import '../models/memory_region.dart';
import '../state/save_sync.dart';
import 'core_session_backend.dart';
import 'emulation_worker.dart';
import 'native_loop_session.dart';
import 'pcm_output.dart';
import 'process_session_backend.dart';
import 'stuck_game.dart';
import 'video_texture.dart';

/// Frame scheduling/presentation only; native sessions belong to the worker.
/// One outstanding frame bounds memory even when rendering is slower than emulation.
class PlayerController extends ChangeNotifier {
  PlayerController({
    PcmOutput? audio,
    VideoTextureController? video,
    DesktopVideoTexture? videoTexture,
    NativeLoopProbe? nativeLoopProbe,
    Map<String, dynamic> settings = const {},
  })  : audio = audio ?? createPlatformPcm(),
        video = video ?? VideoTextureController(),
        videoTexture = videoTexture ?? DesktopVideoTexture(),
        _loopProbe = nativeLoopProbe ?? probeNativeLoop,
        _settings = Map<String, dynamic>.from(settings);
  final PcmOutput audio;

  /// Android presents frames into a Flutter surface; other targets keep the
  /// decoded-image path until the native loop takes over.
  final VideoTextureController video;
  final FrameStats frameStats = FrameStats();
  bool get usingTexture => video.active;

  /// Native desktop texture; null until a session attaches to it.
  final DesktopVideoTexture videoTexture;

  int? get textureId => videoTexture.textureId;

  /// Runtime-owned emulation for a build being checked against the loop. It is
  /// only ever adopted on a target that can present what the loop renders;
  /// every other target keeps the per-frame timer below.
  final NativeLoopProbe _loopProbe;
  Map<String, dynamic> _settings;

  /// Applies the persisted hidden setting before [open]. No screen exposes it;
  /// it is a release-time escape hatch, not a user preference.
  void applyFrameLoopSetting(Map<String, dynamic> settings) {
    if (running) throw StateError('Cannot change the frame loop of a live session');
    _settings = settings;
  }
  NativeLoopSession? _loop;
  StreamSubscription<NativeLoopStats>? _loopStatsSub;
  bool _usingNativeLoop = false;

  bool get usingNativeLoop => _usingNativeLoop;

  /// Pushes the player's volume and mute preference to the device the loop
  /// owns. Crosses an atomic, so it is safe while the loop runs.
  void _applyLoopAudio() {
    _loop?.setAudio(volume: _volume, muted: _muted);
  }
  NativeLoopStats? get loopStats => _loop?.lastStats;
  Stream<NativeLoopStats> get loopStatsStream =>
      _loop?.statsStream ?? const Stream<NativeLoopStats>.empty();
  /// Keeps the composited textures current while the runtime owns frame
  /// pacing: the Android surface producer and the desktop bridge both need a
  /// nudge at display rate, while the timer path marks them in [_tick].
  /// A [Ticker] runs once per display refresh, in step with the display
  /// rather than with the game's rate, so a display at least as fast as the
  /// game shows every frame.
  Ticker? _videoTicker;
  void _startVideoPump() {
    _stopVideoPump();
    if (!_usingNativeLoop || !running || paused ||
        (!usingTexture && videoTexture.textureId == null)) {
      return;
    }
    _videoTicker = Ticker(_onVideoTick, debugLabel: 'ezcore video pump');
    _videoTicker!.start();
  }

  void _stopVideoPump() {
    _videoTicker?.stop();
    _videoTicker?.dispose();
    _videoTicker = null;
  }

  void _onVideoTick(Duration _) {
    if (_closed || paused || _disposed || !running || !_usingNativeLoop) return;
    // An unfocused desktop window is "inactive" and still visible.
    switch (SchedulerBinding.instance.lifecycleState) {
      case ui.AppLifecycleState.hidden ||
            ui.AppLifecycleState.paused ||
            ui.AppLifecycleState.detached:
        return;
      case null || ui.AppLifecycleState.resumed || ui.AppLifecycleState.inactive:
        break;
    }
    if (usingTexture) unawaited(video.markFrame());
    if (videoTexture.textureId != null) {
      unawaited(videoTexture.frameReady());
    }
  }


  /// Runs the core session. In-process by default; [useBackend] swaps in a
  /// separate-process backend (P6) before [open].
  CoreSessionBackend worker = EmulationWorker();

  /// Selects what runs the session. Only valid before [open].
  void useBackend(CoreSessionBackend backend) {
    if (running) throw StateError('Cannot change backend of a live session');
    worker = backend;
  }

  ui.Image? frame;
  String? error;
  String? audioError;
  bool paused = false, running = false;

  /// The core asked the frontend to end the session. Set once per session;
  /// the game screen closes on [onCoreShutdown].
  bool coreShutdownRequested = false;

  /// Called when the core asks to shut down, from the loop's statistics
  /// stream. The player screen hooks it to leave the game the way its own
  /// exit does (autosave, close, pop), so a core that ends its main loop --
  /// ScummVM does when a game is left -- does not leave a frozen picture.
  VoidCallback? _onCoreShutdown;

  /// Subscribes to the core's shutdown request; null unsubscribes.
  set onCoreShutdown(VoidCallback? callback) => _onCoreShutdown = callback;

  /// Quarter turns counter-clockwise the core asked for (SET_ROTATION), as the
  /// last frame packet reported them. The stage lays the picture out with
  /// width and height swapped for an odd count, so a vertical arcade game is
  /// upright.
  int rotation = 0;
  bool _fastForward = false;

  /// The speeds the player offers side by side, as multiples of normal.
  static const speeds = <int>[1, 2, 4];

  /// The fast speed the hold/toggle bindings use: the last one chosen, so a
  /// player who picked 2x gets 2x from the button too. A speed from Settings
  /// that the row does not offer (8x) is kept as it is.
  int _fastSpeed = 4;
  int get fastSpeed => _fastSpeed;
  set fastSpeed(int value) {
    final speed = value.clamp(2, 8);
    if (_fastSpeed == speed) return;
    _fastSpeed = speed;
    // A running fast-forward follows the new choice at once.
    if (_fastForward) _applyFastForward();
  }

  /// The speed the session runs at: 1 normally, the chosen speed while
  /// fast-forward is on.
  int get speed => _fastForward ? _fastSpeed : 1;

  /// The speed the core actually reached, in multiples of normal, measured
  /// from the frames it ran over the time that passed. Fast-forward can only
  /// skip frames it has time for, so a heavy core reaches less than asked.
  /// Null while nothing has been measured.
  double? _reached;
  double? get reachedSpeed => _reached;

  /// Test seam: sets the measured speed, which a test cannot get from real
  /// frames under its fake clock.
  @visibleForTesting
  set reachedForTest(double? value) {
    _reached = value;
    _notify();
  }
  int _reachedBase = 0;
  int _reachedAt = 0;

  /// Frames the session has run, as the loop or the timer path last reported.
  int _framesRun = 0;

  /// Records how many frames the session has run, to measure the speed it
  /// reaches. Called with the loop's or the timer path's frame count.
  void noteFrames(int frames) {
    _framesRun = frames;
    if (!_fastForward) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final elapsed = now - _reachedAt;
    if (elapsed < 1200) return;
    final ran = frames - _reachedBase;
    if (ran <= 0) return;
    // Frames per second against the core's own rate: 2 means twice as fast.
    final rate = ran * 1000 / elapsed;
    _reached = (rate / _fps).clamp(0.0, _fastSpeed.toDouble());
    _reachedBase = frames;
    _reachedAt = now;
    _notify();
  }

  /// Fast-forward runs the native loop at the chosen speed, or asks the timer
  /// path for that many frames per request.
  bool get fastForward => _fastForward;
  set fastForward(bool value) {
    if (_fastForward == value) return;
    _fastForward = value;
    if (value) {
      _slowMotion = false;
      _reached = null;
      _reachedBase = _framesRun;
      _reachedAt = DateTime.now().millisecondsSinceEpoch;
    } else {
      _reached = null;
    }
    _applyFastForward();
    _notify();
  }

  void _applyFastForward() {
    if (_usingNativeLoop) _loop?.fastForward(_fastForward ? _fastSpeed : 1);
  }

  /// Slow motion runs the native loop at one frame every [slowDivisor] frame
  /// periods and turns fast-forward off. The timer path has no slow motion.
  bool _slowMotion = false;
  bool get slowMotion => _slowMotion;
  set slowMotion(bool value) {
    if (_slowMotion == value) return;
    _slowMotion = value;
    if (value) _fastForward = false;
    if (_usingNativeLoop) {
      _loop?.slowMotion(value ? slowDivisor : 1);
      if (!value) _loop?.fastForward(1);
    }
  }

  /// How many frame periods one frame takes in slow motion (2-8).
  int slowDivisor = 4;

  /// False when the core has no save states at all (the LCD-handheld core
  /// reports a zero serialize size). The pause menu then hides the snapshot
  /// affordance instead of offering a button that can only fail.
  bool canSaveStates = true;

  /// Session-start audio/image pacing prefs (set by the player before `open`
  /// returns frames): [muted] silences sound, [volume] is a 0-100 gain.
  /// With the runtime loop these reach the device through `ezcore_loop_set_audio`
  /// instead of scaling PCM in Dart.
  bool get muted => _muted;
  set muted(bool value) {
    if (_muted == value) return;
    _muted = value;
    _applyLoopAudio();
  }

  int get volume => _volume;
  set volume(int value) {
    final clamped = value.clamp(0, 100);
    if (_volume == clamped) return;
    _volume = clamped;
    _applyLoopAudio();
  }

  bool _muted = false;
  int _volume = 80;
  bool _closed = false, _disposed = false, _audioReady = false;
  double _fps = 60, _rate = 44100;

  /// Frames per second the core asks for at normal speed.
  double get frameRate => _fps;
  Timer? _timer;
  Future<void>? _inFlight;
  Future<void>? _closeFuture;

  /// A stuck core still runs in this process; see [StuckGameException].
  static bool _stuckGame = false;

  @visibleForTesting
  static void forgetStuckGame() => _stuckGame = false;
  DateTime? _lastFrameAt;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> open({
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
    if (_stuckGame && worker is! ProcessSessionBackend) {
      throw const StuckGameException();
    }
    final info = await worker.open(
      runtimeRef: runtimeRef,
      corePath: corePath,
      contentPath: contentPath,
      systemDir: systemDir,
      saveDir: saveDir,
      coreOptions: coreOptions,
      saveCarryOver: saveCarryOver,
      language: language,
      username: username,
    );
    if (_closed) {
      await worker.close();
      return;
    }
    _fps = (info['fps'] as num).toDouble();
    if (!_fps.isFinite || _fps <= 0) _fps = 60;
    _rate = (info['sampleRate'] as num).toDouble();
    canSaveStates = info['canSave'] as bool? ?? true;
    await _attachVideo((info['width'] as num?)?.toInt() ?? 0,
        (info['height'] as num?)?.toInt() ?? 0);
    final address = info['sessionAddress'] as int? ?? 0;
    if (address != 0) await videoTexture.open(address);

    // Linux, Windows and Android run on the runtime-owned thread by default:
    // it paces itself, presents through the desktop texture or the Android
    // surface, and owns the audio device, so the player neither reads frames
    // per tick nor plays PCM. The explicit `timer` setting keeps the per-frame
    // timer as an escape hatch; iOS and macOS have no publisher and keep the
    // timer. The loop shows its picture only through a texture, so without one
    // the timer has to deliver the frames.
    final hasTexture = usingTexture || videoTexture.textureId != null;
    if (hasTexture && nativeFrameLoopRequested(_settings)) {
      NativeLoopSession? candidate;
      try {
        candidate = _loopProbe(
          runtimeRef: runtimeRef,
          sessionAddress: address,
          fps: _fps,
        );
      } on Object {
        // A runtime that cannot be opened for the optional symbols is not a
        // failed game: keep the timer path.
        candidate = null;
      }
      if (candidate != null) {
        try {
          candidate.start();
          _loop = candidate;
          _usingNativeLoop = true;
          _loopStatsSub = candidate.statsStream.listen((stats) {
            // The loop's picture is the runtime's texture: the core's
            // rotation and current rate only reach the player through the
            // loop's statistics, never through a frame packet.
            rotation = stats.rotation;
            if (stats.fps > 0) _fps = stats.fps;
            // The frames the loop has really run say what speed it reaches:
            // a core too heavy for 4x shows the speed it kept up.
            noteFrames(stats.framesRun);
            // The core asked the frontend to end the session (its main loop
            // returned, as ScummVM's does). Nothing more will render, so the
            // game screen closes the way leaving it does, keeping the save.
            if (stats.shutdownRequested && !coreShutdownRequested) {
              coreShutdownRequested = true;
              _onCoreShutdown?.call();
            }
            _notify();
          });
          if (_fastForward) candidate.fastForward(_fastSpeed);
          if (_slowMotion) candidate.slowMotion(slowDivisor);
          _applyLoopAudio();
        } on Object {
          // A loop that cannot start is not a failed game: keep the timer.
          candidate.dispose();
        }
      }
    }

    // A loop-driven desktop session shows the runtime's texture; the stage
    // still needs an image for layout, so a black frame at the core's geometry
    // stands in and the texture supplies every visible pixel.
    if (_usingNativeLoop && frame == null) {
      await _setTexturePlaceholder(
        (info['width'] as num?)?.toInt() ?? 0,
        (info['height'] as num?)?.toInt() ?? 0,
      );
    }

    // Video is attached once above. A loop-driven session is nudged by the
    // video pump rather than by the frame timer, which is not running.

    // The loop's device is the only sink for this session; starting the Dart
    // PCM sink as well would play every sample twice.
    await _startAudio();
    running = true;
    // Frame times start at session start, so the first presented frame is
    // measured like every other one and stats keep pace with presentations.
    _lastFrameAt = DateTime.now();
    _notify();
    if (!_usingNativeLoop) {
      _schedule(Duration.zero);
    } else {
      _startVideoPump();
    }
  }

  /// Creates the Android surface and hands its native window to the session.
  /// A failure leaves the decoded-image path in place; the player never stops
  /// showing frames because a texture could not be registered.
  Future<void> _attachVideo(int width, int height) async {
    if (width <= 0 || height <= 0) return;
    await video.create(width, height);
    final window = video.window;
    if (window == null || !await worker.attachVideo(window, width, height)) {
      await video.release();
      return;
    }
    // The stage still needs a frame object for layout; the visible picture is
    // the surface itself.
    await _setTexturePlaceholder(width, height);
  }

  /// A black image at the core's geometry. The stage needs a frame for layout;
  /// the platform texture supplies the visible pixels.
  Future<void> _setTexturePlaceholder(int width, int height) async {
    if (frame != null || width <= 0 || height <= 0) return;
    final pixels = Uint8List(width * height * 4);
    for (var i = 3; i < pixels.length; i += 4) {
      pixels[i] = 255;
    }
    final placeholder = await _decode(pixels, width, height);
    if (_closed) {
      placeholder.dispose();
      return;
    }
    frame = placeholder;
  }

  static Future<ui.Image> _decode(Uint8List rgba, int width, int height) {
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      rgba,
      width,
      height,
      ui.PixelFormat.rgba8888,
      done.complete,
    );
    return done.future;
  }

  /// A copy of the picture on screen; the caller disposes it. Where the frames
  /// go straight to the screen, [frame] is only a black image of their size.
  Future<ui.Image?> still() async {
    if (!_usingNativeLoop && !usingTexture) return frame?.clone();
    final picture = _usingNativeLoop
        ? _loop?.picture()
        : await worker.picture();
    if (picture == null) return null;
    return _decode(picture.rgba, picture.width, picture.height);
  }

  Future<void> _startAudio() async {
    // The runtime's own device plays this session; a second sink in Dart would
    // duplicate every sample.
    if (_usingNativeLoop) {
      _audioReady = false;
      audioError = null;
      return;
    }
    try {
      await audio.start(_rate);
      _audioReady = true;
      audioError = null;
    } catch (e) {
      audioError = 'Audio unavailable: $e';
      _audioReady = false;
    }
  }

  void _schedule(Duration delay) {
    if (_closed || paused || !running || _usingNativeLoop) return;
    _timer = Timer(delay, () {
      _inFlight = _tick();
    });
  }

  Future<void> _tick() async {
    final clock = Stopwatch()..start();
    try {
      final packet = await worker.frame(count: speed);
      _framesRun += speed;
      noteFrames(_framesRun);
      if (packet != null && !_closed && !paused) {
        final now = DateTime.now();
        final last = _lastFrameAt;
        if (last != null) frameStats.sample(now.difference(last));
        _lastFrameAt = now;

        // The core may have changed its frame rate, rotation or picture size
        // mid-frame (a resolution switch, a vertical arcade game). Follow it
        // here so the next tick is paced at the new rate and the picture is
        // fitted to the new shape instead of cropped or sideways.
        final rate = (packet['fps'] as num?)?.toDouble() ?? 0;
        if (rate.isFinite && rate > 0 && rate != _fps) _fps = rate;
        rotation = (packet['rotation'] as int?) ?? rotation;

        if (videoTexture.textureId != null) {
          await videoTexture.frameReady();
        }
        if (usingTexture && packet['presented'] == true) {
          // The runtime wrote the frame into the surface. Flutter only needs a
          // nudge to composite it; no pixel copy crosses into Dart.
          await video.markFrame();
          if (frameStats.count > 0 && frameStats.count % 120 == 0) {
            debugPrint('ezcore/video frame-time: $frameStats');
          }
          _notify();
        } else {
          final data = packet['rgba'] as Uint8List?;
          if (data != null) {
            final next = await _decode(
              data,
              packet['width'] as int,
              packet['height'] as int,
            );
            if (_closed || paused) {
              next.dispose();
              return;
            }
            final previous = frame;
            frame = next;
            _notify();
            previous?.dispose();
          }
        }
        if (_audioReady && !muted) {
          try {
            await audio.write(_applyGain(packet['pcm'] as Uint8List));
          } catch (e) {
            audioError = 'Audio unavailable: $e';
            _audioReady = false;
            _notify();
          }
        }
      }
    } catch (e) {
      error = e.toString();
      running = false;
      _notify();
    } finally {
      final remaining = (1000000 / _fps).round() - clock.elapsedMicroseconds;
      _schedule(Duration(microseconds: remaining.clamp(0, 1000000)));
    }
  }

  Future<void> setPaused(bool value) async {
    if (_closed || !running) return;
    paused = value;
    _timer?.cancel();
    if (value) _stopVideoPump();
    await _inFlight;
    if (_usingNativeLoop) {
      final loop = _loop!;
      if (value) {
        for (var port = 0; port < kControllerPorts; port++) {
          loop.clearButtons(port);
        }
      }
      loop.pause(value);
    } else {
      await worker.pause(value);
    }
    if (value) {
      if (_audioReady) await audio.stop();
      _audioReady = false;
      _lastFrameAt = null;
    } else {
      await _startAudio();
      _lastFrameAt = DateTime.now();
      if (!_usingNativeLoop) {
        _schedule(Duration.zero);
      } else {
        _startVideoPump();
      }
    }
    _notify();
  }

  /// Sends a RetroPad transition for controller [port] (0-3, port 0 is
  /// player one). Defaults to 0 so the on-screen pad and keyboard are
  /// unchanged; a second gamepad routes through `port: 1`. An out-of-range
  /// port is refused here, before anything reaches the backend.
  Future<void> button(int id, bool pressed, {int port = 0}) async {
    if (port < 0 || port >= kControllerPorts) {
      throw RangeError.range(port, 0, kControllerPorts - 1, 'port');
    }
    if (running && !paused && !_closed) {
      if (_usingNativeLoop) {
        _loop!.setButton(port, id, pressed);
      } else {
        await worker.button(id, pressed, port: port);
      }
    }
  }

  bool get _live => running && !paused && !_closed;

  /// Analog stick axis for [port]: [stick] 0 left / 1 right, [axis] 0 x / 1 y.
  Future<void> analog(int port, int stick, int axis, int value) async {
    if (!_live) return;
    if (_usingNativeLoop) {
      _loop!.setAnalog(port, stick, axis, value);
    } else {
      await worker.analog(port, stick, axis, value);
    }
  }

  Future<void> mouseMove(int dx, int dy) async {
    if (_live && (dx != 0 || dy != 0)) await worker.mouseMove(dx, dy);
  }

  Future<void> mouseButton(int id, bool pressed) async {
    if (_live) await worker.mouseButton(id, pressed);
  }

  Future<void> key(
    int keycode,
    bool pressed, {
    int character = 0,
    int modifiers = 0,
  }) async {
    if (_live) {
      await worker.key(
        keycode,
        pressed,
        character: character,
        modifiers: modifiers,
      );
    }
  }

  Future<void> pointer(int x, int y, bool pressed) async {
    if (_live) await worker.pointer(x, y, pressed);
  }

  /// Serialisation goes through the loop's control queue when it runs, so the
  /// core is only ever entered by its own thread.
  Future<void> save(SaveSyncProvider saves, String game, String slot) async {
    final bytes = _usingNativeLoop ? _loop!.saveState() : await worker.save();
    if (bytes == null) throw StateError('This core has no save states');
    await saves.upload(game, slot, bytes);
  }

  Future<void> restore(SaveSyncProvider saves, String game, String slot) async {
    final bytes = await saves.download(game, slot);
    if (bytes == null) throw StateError('No state in this slot');
    if (_usingNativeLoop) {
      if (!_loop!.loadState(bytes)) throw StateError('Could not load the state');
      return;
    }
    await worker.restore(bytes);
  }

  /// The running session's state as bytes, or null when the core has no save
  /// states. Kept in the app, not written anywhere, so loading a snapshot can
  /// be undone.
  Future<Uint8List?> captureState() async {
    if (!running || _closed) return null;
    return _usingNativeLoop ? _loop!.saveState() : await worker.save();
  }

  /// Puts back bytes from [captureState].
  Future<void> restoreState(Uint8List bytes) async {
    if (!running || _closed) return;
    if (_usingNativeLoop) {
      if (!_loop!.loadState(bytes)) throw StateError('Could not load the state');
      return;
    }
    await worker.restore(bytes);
  }

  /// Applies [entries] to the live session (reset-first). Returns the
  /// indices the runtime could not dispatch to a core hook. No-op when no
  /// session is running.
  Future<List<int>> applyCheats(List<CheatEntry> entries) async {
    if (!running || _closed) return [];
    final payload = [
      for (final e in entries) [e.index, e.enabled, joinCheatCode(e.code)],
    ];
    if (_usingNativeLoop) return _loop!.applyCheats(payload);
    return worker.applyCheats(payload);
  }

  /// A snapshot of the running core's writable memory maps for a cheat
  /// search. Null when this session cannot read them (crash containment runs
  /// the core in its own process); empty when the core publishes no map.
  /// Call with the session paused: a search compares snapshots taken between
  /// frames, never during one.
  Future<List<MemoryRegion>?> captureMemory() async {
    if (!running || _closed) return null;
    return worker.memoryRegions();
  }

  /// The option set the running core declared, for the options screen. Each
  /// entry is the runtime's own read-back: key, default, current value and
  /// whether the core wants it shown. Empty when no session runs.
  Future<List<Map<String, String>>> coreOptions() async {
    if (!running || _closed) return const [];
    return worker.coreOptions();
  }

  /// Saves one option into the live core and lets it re-compute which
  /// options it hides. Returns the core's list read back afterwards, or null
  /// when no session runs.
  Future<List<Map<String, String>>?> setCoreOption(String key, String value) async {
    if (!running || _closed) return null;
    await worker.setCoreOption(key, value);
    return worker.coreOptions();
  }

  /// Soft-resets the running core. The loop applies it between frames, so the
  /// session never runs a reset concurrently with a frame.
  Future<void> reset() async {
    if (!running || _closed) return;
    if (_usingNativeLoop) {
      if (!_loop!.reset()) throw StateError('Could not reset the core');
      return;
    }
    await worker.reset();
  }

  /// Scales stereo s16 [pcm] by [volume] (0-100). 100+ passes through.
  Uint8List _applyGain(Uint8List pcm) {
    final v = volume.clamp(0, 100);
    if (v >= 100 || pcm.isEmpty) return pcm;
    if (v <= 0) return Uint8List(pcm.length);
    final out = Uint8List(pcm.length);
    final src = ByteData.sublistView(pcm);
    final dst = ByteData.sublistView(out);
    final g = v / 100;
    for (var i = 0; i + 1 < pcm.length; i += 2) {
      final s = src.getInt16(i, Endian.little);
      dst.setInt16(i, (s * g).round().clamp(-32768, 32767), Endian.little);
    }
    return out;
  }

  Future<void> close() => _closeFuture ??= _close();
  Future<void> _close() async {
    _closed = true;
    running = false;
    coreShutdownRequested = false;
    _onCoreShutdown = null;
    _timer?.cancel();
    _stopVideoPump();
    // A stuck core never answers; the worker's own limit deals with it.
    await _inFlight?.timeout(const Duration(seconds: 2), onTimeout: () {});
    final loop = _loop;
    _loop = null;
    _usingNativeLoop = false;
    await _loopStatsSub?.cancel();
    _loopStatsSub = null;
    // The loop is joined before the worker detaches the surface and the
    // platform texture is released, so no present can still be using the
    // window when the surface goes away.
    final stopped = loop?.dispose() ?? true;
    await videoTexture.settle();
    try {
      // Closing the session under a thread that is still in the core would
      // crash the app, so a stuck one is left as it is.
      if (!stopped) throw const StuckGameException();
      await worker.close();
    } on StuckGameException {
      _stuckGame = true;
      rethrow;
    } finally {
      if (_audioReady) await audio.stop();
      _audioReady = false;
      await video.release();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    close().ignore();
    frame?.dispose();
    frame = null;
    super.dispose();
  }
}
