// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// Dart-side handle for the runtime-owned run thread. The runtime advances the
// core on its own thread; this class starts and stops that thread, writes input
// into the atomics it reads before each frame, and samples its counters at a
// low rate for the display. None of the symbols here are required by older
// runtimes: when they are absent the caller keeps the original frame path.

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'core_session_backend.dart' show GamePicture;

/// The setting that hands frame pacing to the runtime-owned run thread. It has
/// no user interface: on Linux and Windows the loop is the default player path,
/// and the literal `timer` keeps the per-frame timer for one release.
const String kNativeFrameLoopSetting = 'player.frameLoop';
const String _loopValue = 'loop';
const String _timerValue = 'timer';

/// Targets where the player runs on the runtime-owned thread by default.
///
/// Linux and Windows have a desktop texture bridge that pulls the runtime's
/// latest frame on demand, and the runtime opens its own audio device for the
/// loop, so the picture and the sound both come from the run thread. Android
/// presents into a surface only when the player drives a frame itself, and iOS
/// and macOS have no publisher at all, so those three keep the per-frame timer.
const Set<String> kLoopTargets = {'linux', 'windows'};

/// The target whose platform channel owns video presentation.
String get currentLoopTarget => Platform.isIOS
    ? 'ios'
    : Platform.isAndroid
        ? 'android'
        : Platform.isMacOS
            ? 'macos'
            : Platform.isWindows
                ? 'windows'
                : 'linux';

/// A snapshot of the run thread's counters. Values are sampled, not live.
class NativeLoopStats {
  const NativeLoopStats({
    this.framesRun = 0,
    this.droppedFrames = 0,
    this.audioUnderruns = 0,
    this.controlPending = 0,
    this.frameMeanMs = 0,
    this.frameP95Ms = 0,
    this.stateSize = 0,
    this.audioOpen = false,
    this.rotation = 0,
    this.fps = 0,
    this.shutdownRequested = false,
  });

  final int framesRun;
  final int droppedFrames;
  final int audioUnderruns;
  final int controlPending;
  final double frameMeanMs;
  final double frameP95Ms;

  /// Bytes the core serialises to, sampled on the run thread.
  final int stateSize;

  /// Whether the loop is driving an audio device.
  final bool audioOpen;

  /// Quarter turns counter-clockwise the core asked the display for.
  final int rotation;

  /// The frame rate the loop is pacing at now, following the core's changes.
  final double fps;

  /// The core asked the frontend to end the session (RETRO_ENVIRONMENT_SHUTDOWN
  /// through the runtime, e.g. ScummVM's main loop returning). The player
  /// closes the game screen; the loop runs no further frame.
  final bool shutdownRequested;

  @override
  String toString() =>
      'frames=$framesRun dropped=$droppedFrames underruns=$audioUnderruns '
      'mean=${frameMeanMs.toStringAsFixed(2)}ms '
      'p95=${frameP95Ms.toStringAsFixed(2)}ms';
}

/// The small part of the native loop the player talks to. Implemented by the
/// optional runtime FFI surface and by fakes in tests.
abstract interface class NativeLoopBinding {
  bool get symbolsPresent;
  bool get videoBridgePresent;
  int start(int sessionAddress, {int fps = 60});

  /// Ends the loop. False when the core never came back from its frame: its
  /// thread is still in there, so nothing of that session may be touched.
  bool stop(int loop);
  void setButton(int loop, int port, int id, bool pressed);
  void clearButtons(int loop, int port);
  void setAnalog(int loop, int port, int stick, int axis, int value);
  NativeLoopStats? stats(int loop);
  bool pause(int loop, bool paused);
  bool fastForward(int loop, int factor);

  /// Runs one frame every [divisor] frame periods (1 = normal speed). The
  /// core is told the resulting rate through GET_THROTTLE_STATE.
  bool slowMotion(int loop, int divisor);

  /// Serialises the session through the loop's control queue. [size] comes from
  /// the loop's own statistics, so the core is never queried off its thread.
  /// Returns null when the core has no save states.
  Uint8List? saveState(int loop, int size);
  bool loadState(int loop, Uint8List data);

  /// The newest finished frame, or null when none is waiting to be read.
  GamePicture? picture(int loop);
  bool reset(int loop);

  /// Applies cheats through the loop's control queue and returns the indices
  /// the core did not accept.
  List<int> applyCheats(int loop, List<List<Object>> cheats);

  /// Volume (0..1) and mute for the device the loop drives.
  void setAudio(int loop, double volume, bool muted);
}

/// Whether [binding] can drive a visible session on [target]. Both parts must
/// be present: the loop alone has no way to show its frames, and a texture
/// bridge alone has nothing producing them.
bool nativeLoopReady(NativeLoopBinding binding, [String? target]) =>
    kLoopTargets.contains(target ?? currentLoopTarget) &&
    binding.symbolsPresent &&
    binding.videoBridgePresent;

/// The runtime has no run loop available for this session.
class NativeLoopUnavailable implements Exception {
  const NativeLoopUnavailable();

  @override
  String toString() => 'NativeLoopUnavailable: the runtime has no run loop';
}

/// Owns one runtime loop for one loaded session.
class NativeLoopSession {
  NativeLoopSession({
    required this.binding,
    required this.sessionAddress,
    this.fps = 60,
    this.statsInterval = const Duration(milliseconds: 500),
  }) : _stats = StreamController<NativeLoopStats>.broadcast();

  final NativeLoopBinding binding;
  final int sessionAddress;
  final double fps;
  final Duration statsInterval;
  final StreamController<NativeLoopStats> _stats;
  StreamSubscription<void>? _sampler;
  int? _loop;
  NativeLoopStats? lastStats;

  /// Whether the loaded runtime exposes the loop. Presentation is not part of
  /// this question: a caller that constructs a session has already decided the
  /// target can show what the loop renders, which is [nativeLoopReady]'s job.
  bool get supported => binding.symbolsPresent;
  bool get started => _loop != null;

  /// Two samples per second by default: enough for a display readout without
  /// turning the HUD into a per-frame caller.
  Stream<NativeLoopStats> get statsStream => _stats.stream;

  /// Throws when the loaded runtime was built without the loop or its video
  /// bridge. The caller then keeps the original path.
  void start() {
    if (_loop != null || !supported) throw const NativeLoopUnavailable();
    final loop = binding.start(sessionAddress, fps: fps.round());
    if (loop == 0) throw const NativeLoopUnavailable();
    _loop = loop;
    _sampler = Stream.periodic(statsInterval).listen((_) {
      final value = binding.stats(loop);
      if (value == null) return;
      lastStats = value;
      if (!_stats.isClosed) _stats.add(value);
    });
  }

  bool stop() {
    final loop = _loop;
    _loop = null;
    _sampler?.cancel();
    _sampler = null;
    return loop == null || binding.stop(loop);
  }

  /// False when the core is stuck; see [NativeLoopBinding.stop].
  bool dispose() {
    final stopped = stop();
    _stats.close();
    return stopped;
  }

  /// Writes the runtime's button atomic. No frame round trip is involved.
  void setButton(int port, int id, bool pressed) {
    final loop = _loop;
    if (loop != null) binding.setButton(loop, port, id, pressed);
  }

  void clearButtons(int port) {
    final loop = _loop;
    if (loop != null) binding.clearButtons(loop, port);
  }

  void setAnalog(int port, int stick, int axis, int value) {
    final loop = _loop;
    if (loop != null) binding.setAnalog(loop, port, stick, axis, value);
  }

  bool pause(bool paused) {
    final loop = _loop;
    return loop == null || binding.pause(loop, paused);
  }

  bool fastForward(int factor) {
    final loop = _loop;
    return loop == null || binding.fastForward(loop, factor);
  }

  bool slowMotion(int divisor) {
    final loop = _loop;
    return loop == null || binding.slowMotion(loop, divisor);
  }

  /// Snapshots the running core through the loop. Null when the core cannot
  /// save; the caller reports that instead of driving the session directly.
  Uint8List? saveState() {
    final loop = _loop;
    if (loop == null) return null;
    // The first statistics snapshot is published before the thread starts, so
    // the state size is available even before the first sample arrives.
    final stats = lastStats ?? binding.stats(loop);
    return binding.saveState(loop, stats?.stateSize ?? 0);
  }

  GamePicture? _picture;

  /// The picture on screen. A paused core makes no new frames, so the last one
  /// read is kept.
  GamePicture? picture() {
    final loop = _loop;
    return loop == null ? _picture : _picture = binding.picture(loop) ?? _picture;
  }

  bool loadState(Uint8List data) {
    final loop = _loop;
    return loop != null && binding.loadState(loop, data);
  }

  bool reset() {
    final loop = _loop;
    return loop != null && binding.reset(loop);
  }

  List<int> applyCheats(List<List<Object>> cheats) {
    final loop = _loop;
    if (loop == null) return [for (final cheat in cheats) cheat[0] as int];
    return binding.applyCheats(loop, cheats);
  }

  void setAudio({required int volume, required bool muted}) {
    final loop = _loop;
    if (loop != null) {
      binding.setAudio(loop, volume.clamp(0, 100) / 100.0, muted);
    }
  }
}

/// Creates the default session only when the loaded runtime can actually run
/// and present a loop. Returns null otherwise so the player keeps its timer.
typedef NativeLoopProbe =
    NativeLoopSession? Function({
  required Map<String, String?> runtimeRef,
  required int sessionAddress,
  required double fps,
});

NativeLoopSession? probeNativeLoop({
  required Map<String, String?> runtimeRef,
  required int sessionAddress,
  required double fps,
}) {
  if (sessionAddress == 0) return null;
  final binding = FfiNativeLoopBinding.fromRuntimeRef(runtimeRef);
  if (!nativeLoopReady(binding)) return null;
  return NativeLoopSession(
    binding: binding,
    sessionAddress: sessionAddress,
    fps: fps > 0 ? fps : 60,
  );
}

/// Whether a persisted value asks for the runtime-owned run thread.
///
/// Linux and Windows run on the loop unless the setting says `timer`; every
/// other target keeps the per-frame timer. The explicit `loop` spelling still
/// asks for the loop anywhere [kLoopTargets] allows it. An absent value means
/// the target's default.
bool nativeFrameLoopRequested(Map<String, dynamic> settings, {String? target}) {
  final value = settings[kNativeFrameLoopSetting];
  if (value == _timerValue) return false;
  if (value == _loopValue) return true;
  return kLoopTargets.contains(target ?? currentLoopTarget);
}

// --- optional native ABI -------------------------------------------------
// Kept in step with the loop statistics layout published by the runtime:
// five 64-bit counters, six doubles, a size_t count and a pointer.

final class _LoopConfig extends Struct {
  @Uint32()
  external int targetFps;
  @Uint32()
  external int buckets;
  @Double()
  external double maxMs;
}

final class _LoopStats extends Struct {
  @Uint64()
  external int framesRun;
  @Uint64()
  external int droppedFrames;
  @Uint64()
  external int controlApplied;
  @Uint64()
  external int controlPending;
  @Uint64()
  external int audioUnderruns;
  @Double()
  external double lastMs;
  @Double()
  external double meanMs;
  @Double()
  external double p50Ms;
  @Double()
  external double p95Ms;
  @Double()
  external double p99Ms;
  @Double()
  external double maxMs;
  @IntPtr()
  external int histogramLen;
  external Pointer<Uint32> histogram;
  @IntPtr()
  external int stateSize;
  @Uint32()
  external int audioOpen;
  @Uint32()
  external int rotation;
  @Double()
  external double fps;
  @Uint32()
  external int shutdownRequested;
}

typedef _StartNative = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<_LoopConfig>,
  Pointer<Uint8>,
  IntPtr,
);
typedef _StartDart = Pointer<Void> Function(
  Pointer<Void>,
  Pointer<_LoopConfig>,
  Pointer<Uint8>,
  int,
);
typedef _VoidNative = Void Function(Pointer<Void>);
typedef _VoidDart = void Function(Pointer<Void>);
typedef _ButtonNative = Void Function(Pointer<Void>, Uint32, Uint32, Bool);
typedef _ButtonDart = void Function(Pointer<Void>, int, int, bool);
typedef _ClearNative = Void Function(Pointer<Void>, Uint32);
typedef _ClearDart = void Function(Pointer<Void>, int);
typedef _AnalogNative = Void Function(
  Pointer<Void>,
  Uint32,
  Uint32,
  Uint32,
  Int16,
);
typedef _AnalogDart = void Function(
  Pointer<Void>,
  int,
  int,
  int,
  int,
);
typedef _ControlNative = Uint64 Function(Pointer<Void>, Bool);
typedef _ControlDart = int Function(Pointer<Void>, bool);
typedef _SpeedNative = Uint64 Function(Pointer<Void>, Uint32);
typedef _SpeedDart = int Function(Pointer<Void>, int);
typedef _WaitNative = Bool Function(Pointer<Void>, Uint64, Uint32, Pointer<Bool>);
typedef _StopWithinNative = Bool Function(Pointer<Void>, Uint32);
typedef _StopWithinDart = bool Function(Pointer<Void>, int);
typedef _FrameNative = Pointer<Uint8> Function(
  Pointer<Void>,
  Pointer<Uint32>,
  Pointer<Uint32>,
);
typedef _WaitDart = bool Function(Pointer<Void>, int, int, Pointer<Bool>);
typedef _StatsNative = Bool Function(Pointer<Void>, Pointer<_LoopStats>);
typedef _StatsDart = bool Function(Pointer<Void>, Pointer<_LoopStats>);
typedef _SaveNative = Uint64 Function(Pointer<Void>, Pointer<Void>, IntPtr);
typedef _SaveDart = int Function(Pointer<Void>, Pointer<Void>, int);
typedef _LoadNative = Uint64 Function(Pointer<Void>, Pointer<Void>, IntPtr);
typedef _LoadDart = int Function(Pointer<Void>, Pointer<Void>, int);
typedef _PlainNative = Uint64 Function(Pointer<Void>);
typedef _PlainDart = int Function(Pointer<Void>);
typedef _CheatNative = Uint64 Function(
  Pointer<Void>,
  Uint32,
  Bool,
  Pointer<Uint8>,
);
typedef _CheatDart = int Function(Pointer<Void>, int, bool, Pointer<Uint8>);
typedef _AudioNative = Void Function(Pointer<Void>, Float, Bool);
typedef _AudioDart = void Function(Pointer<Void>, double, bool);

/// FFI binding over an optional runtime extension. A runtime built before the
/// run loop simply reports [symbolsPresent] as false.
class FfiNativeLoopBinding implements NativeLoopBinding {
  FfiNativeLoopBinding(DynamicLibrary library) {
    _bind(library);
  }

  factory FfiNativeLoopBinding.fromRuntimeRef(Map<String, String?> ref) {
    if (ref['kind'] == 'process') {
      return FfiNativeLoopBinding(DynamicLibrary.process());
    }
    final path = ref['path'];
    if (path == null || path.isEmpty) {
      return FfiNativeLoopBinding(DynamicLibrary.process());
    }
    return FfiNativeLoopBinding(DynamicLibrary.open(path));
  }

  _StartDart? _start;
  _VoidDart? _stop;
  _StopWithinDart? _stopWithin;
  _ButtonDart? _button;
  _ClearDart? _clear;
  _AnalogDart? _analog;
  _ControlDart? _pause;
  _SpeedDart? _speed;
  _SpeedDart? _slow;
  _WaitDart? _wait;
  _FrameNative? _frame;
  _VoidDart? _frameRelease;
  _StatsDart? _statsFn;
  _SaveDart? _save;
  _LoadDart? _load;
  _PlainDart? _reset;
  _PlainDart? _cheatReset;
  _CheatDart? _cheatSet;
  _AudioDart? _audio;
  bool _video = false;

  void _bind(DynamicLibrary lib) {
    try {
      _start = lib
          .lookup<NativeFunction<_StartNative>>('ezcore_loop_start')
          .asFunction<_StartDart>();
      _stop = lib
          .lookup<NativeFunction<_VoidNative>>('ezcore_loop_stop')
          .asFunction<_VoidDart>();
      if (lib.providesSymbol('ezcore_loop_stop_within')) {
        _stopWithin = lib
            .lookup<NativeFunction<_StopWithinNative>>('ezcore_loop_stop_within')
            .asFunction<_StopWithinDart>();
      }
      _frame = lib
          .lookup<NativeFunction<_FrameNative>>('ezcore_loop_frame')
          .asFunction<_FrameNative>();
      _frameRelease = lib
          .lookup<NativeFunction<_VoidNative>>('ezcore_loop_frame_release')
          .asFunction<_VoidDart>();
      _button = lib
          .lookup<NativeFunction<_ButtonNative>>('ezcore_loop_set_button')
          .asFunction<_ButtonDart>();
      _clear = lib
          .lookup<NativeFunction<_ClearNative>>('ezcore_loop_clear_buttons')
          .asFunction<_ClearDart>();
      _analog = lib
          .lookup<NativeFunction<_AnalogNative>>('ezcore_loop_set_analog')
          .asFunction<_AnalogDart>();
      _pause = lib
          .lookup<NativeFunction<_ControlNative>>('ezcore_loop_control_pause')
          .asFunction<_ControlDart>();
      _speed = lib
          .lookup<NativeFunction<_SpeedNative>>('ezcore_loop_control_fast_forward')
          .asFunction<_SpeedDart>();
      // Optional like the other later controls: a runtime built before slow
      // motion still plays, only slow motion is unavailable.
      try {
        _slow = lib
            .lookup<NativeFunction<_SpeedNative>>('ezcore_loop_control_slow_motion')
            .asFunction<_SpeedDart>();
      } on Object {
        _slow = null;
      }
      _wait = lib
          .lookup<NativeFunction<_WaitNative>>('ezcore_loop_control_wait')
          .asFunction<_WaitDart>();
      _statsFn = lib
          .lookup<NativeFunction<_StatsNative>>('ezcore_loop_stats')
          .asFunction<_StatsDart>();
    } on Object {
      _start = null;
      return;
    }
    _bindOptional(lib);
    // A texture bridge is required before the run loop can own presentation.
    // Both published native bridges count; the remaining platform bridge is
    // installed by its runner and is therefore absent here.
    for (final name in const [
      'ezcore_video_attach',
      'ezcore_video_texture_publish_session',
    ]) {
      try {
        lib.lookup<NativeFunction<Bool Function(Pointer<Void>)>>(name);
        _video = true;
        break;
      } on Object {
        // Try the other bridge.
      }
    }
  }

  /// The controls added after the loop's first release. A runtime built before
  /// one of them still drives frames; only that feature is unavailable.
  void _bindOptional(DynamicLibrary lib) {
    try {
      _save = lib
          .lookup<NativeFunction<_SaveNative>>('ezcore_loop_control_save')
          .asFunction<_SaveDart>();
      _load = lib
          .lookup<NativeFunction<_LoadNative>>('ezcore_loop_control_load')
          .asFunction<_LoadDart>();
      _reset = lib
          .lookup<NativeFunction<_PlainNative>>('ezcore_loop_control_reset')
          .asFunction<_PlainDart>();
      _cheatReset = lib
          .lookup<NativeFunction<_PlainNative>>(
            'ezcore_loop_control_cheat_reset',
          )
          .asFunction<_PlainDart>();
      _cheatSet = lib
          .lookup<NativeFunction<_CheatNative>>('ezcore_loop_control_cheat_set')
          .asFunction<_CheatDart>();
      _audio = lib
          .lookup<NativeFunction<_AudioNative>>('ezcore_loop_set_audio')
          .asFunction<_AudioDart>();
    } on Object {
      // Keep whatever bound; the caller guards each optional path.
    }
  }

  @override
  bool get symbolsPresent => _start != null && _stop != null && _statsFn != null;

  @override
  bool get videoBridgePresent => _video;

  @override
  int start(int sessionAddress, {int fps = 60}) {
    final start = _start;
    if (start == null || sessionAddress == 0) return 0;
    final config = _alloc(sizeOf<_LoopConfig>()).cast<_LoopConfig>();
    final error = _alloc(256).cast<Uint8>();
    try {
      config.ref
        ..targetFps = fps < 1 ? 60 : fps.round()
        ..buckets = 0
        ..maxMs = 0;
      return start(
        Pointer<Void>.fromAddress(sessionAddress),
        config,
        error,
        256,
      ).address;
    } finally {
      _free(config.cast());
      _free(error.cast());
    }
  }

  @override
  bool stop(int loop) {
    final pointer = Pointer<Void>.fromAddress(loop);
    final within = _stopWithin;
    if (within != null) return within(pointer, 1500);
    _stop?.call(pointer);
    return true;
  }

  @override
  GamePicture? picture(int loop) {
    final frame = _frame;
    final release = _frameRelease;
    if (frame == null || release == null) return null;
    final pointer = Pointer<Void>.fromAddress(loop);
    final size = _alloc(8).cast<Uint32>();
    try {
      final pixels = frame(pointer, size, size + 1);
      if (pixels == nullptr) return null;
      try {
        final width = size[0];
        final height = size[1];
        final rgba = Uint8List(width * height * 4);
        final from = pixels.asTypedList(rgba.length);
        // The runtime keeps blue first and leaves the fourth byte unset.
        for (var i = 0; i < rgba.length; i += 4) {
          rgba[i] = from[i + 2];
          rgba[i + 1] = from[i + 1];
          rgba[i + 2] = from[i];
          rgba[i + 3] = 255;
        }
        return (width: width, height: height, rgba: rgba);
      } finally {
        release(pointer);
      }
    } finally {
      _free(size.cast());
    }
  }

  @override
  void setButton(int loop, int port, int id, bool pressed) => _button?.call(
        Pointer<Void>.fromAddress(loop),
        port,
        id,
        pressed,
      );

  @override
  void clearButtons(int loop, int port) =>
      _clear?.call(Pointer<Void>.fromAddress(loop), port);

  @override
  void setAnalog(int loop, int port, int stick, int axis, int value) =>
      _analog?.call(
        Pointer<Void>.fromAddress(loop),
        port,
        stick,
        axis,
        value.clamp(-32768, 32767),
      );

  @override
  NativeLoopStats? stats(int loop) {
    final read = _statsFn;
    if (read == null) return null;
    final value = _alloc(sizeOf<_LoopStats>()).cast<_LoopStats>();
    try {
      if (!read(Pointer<Void>.fromAddress(loop), value)) return null;
      return NativeLoopStats(
        framesRun: value.ref.framesRun,
        droppedFrames: value.ref.droppedFrames,
        audioUnderruns: value.ref.audioUnderruns,
        controlPending: value.ref.controlPending,
        frameMeanMs: value.ref.meanMs,
        frameP95Ms: value.ref.p95Ms,
        stateSize: value.ref.stateSize,
        audioOpen: value.ref.audioOpen != 0,
        rotation: value.ref.rotation,
        fps: value.ref.fps,
        shutdownRequested: value.ref.shutdownRequested != 0,
      );
    } finally {
      _free(value.cast());
    }
  }

  @override
  bool pause(int loop, bool paused) {
    final enqueue = _pause;
    final wait = _wait;
    if (enqueue == null || wait == null) return false;
    final ptr = Pointer<Void>.fromAddress(loop);
    final token = enqueue(ptr, paused);
    if (token == 0) return false;
    final result = _alloc(sizeOf<Bool>()).cast<Bool>();
    try {
      return wait(ptr, token, 50, result) && result.value;
    } finally {
      _free(result.cast());
    }
  }

  @override
  bool fastForward(int loop, int factor) {
    final enqueue = _speed;
    final wait = _wait;
    if (enqueue == null || wait == null) return false;
    final ptr = Pointer<Void>.fromAddress(loop);
    final token = enqueue(ptr, factor < 1 ? 1 : factor);
    if (token == 0) return false;
    final result = _alloc(sizeOf<Bool>()).cast<Bool>();
    try {
      return wait(ptr, token, 2000, result) && result.value;
    } finally {
      _free(result.cast());
    }
  }

  @override
  bool slowMotion(int loop, int divisor) {
    final enqueue = _slow;
    final wait = _wait;
    if (enqueue == null || wait == null) return false;
    final ptr = Pointer<Void>.fromAddress(loop);
    final token = enqueue(ptr, divisor < 1 ? 1 : divisor);
    if (token == 0) return false;
    final result = _alloc(sizeOf<Bool>()).cast<Bool>();
    try {
      return wait(ptr, token, 2000, result) && result.value;
    } finally {
      _free(result.cast());
    }
  }

  bool _applied(Pointer<Void> loop, int token) {
    final wait = _wait;
    if (wait == null || token == 0) return false;
    final result = _alloc(sizeOf<Bool>()).cast<Bool>();
    try {
      return wait(loop, token, 2000, result) && result.value;
    } finally {
      _free(result.cast());
    }
  }

  @override
  Uint8List? saveState(int loop, int size) {
    final save = _save;
    if (save == null || size <= 0) return null;
    final buffer = _alloc(size);
    try {
      if (!_applied(
        Pointer<Void>.fromAddress(loop),
        save(Pointer<Void>.fromAddress(loop), buffer, size),
      )) {
        return null;
      }
      return Uint8List.fromList(
        buffer.cast<Uint8>().asTypedList(size),
      );
    } finally {
      _free(buffer);
    }
  }

  @override
  bool loadState(int loop, Uint8List data) {
    final load = _load;
    if (load == null || data.isEmpty) return false;
    final buffer = _alloc(data.length);
    try {
      buffer.cast<Uint8>().asTypedList(data.length).setAll(0, data);
      final ptr = Pointer<Void>.fromAddress(loop);
      // The runtime copies these bytes when the control is queued.
      return _applied(ptr, load(ptr, buffer, data.length));
    } finally {
      _free(buffer);
    }
  }

  @override
  bool reset(int loop) {
    final reset = _reset;
    if (reset == null) return false;
    final ptr = Pointer<Void>.fromAddress(loop);
    return _applied(ptr, reset(ptr));
  }

  @override
  List<int> applyCheats(int loop, List<List<Object>> cheats) {
    final reset = _cheatReset;
    final set = _cheatSet;
    final unapplied = <int>[];
    if (reset == null || set == null) {
      return [for (final cheat in cheats) cheat[0] as int];
    }
    final ptr = Pointer<Void>.fromAddress(loop);
    _applied(ptr, reset(ptr));
    for (final cheat in cheats) {
      final index = cheat[0] as int;
      final enabled = cheat[1] as bool;
      final code = cheat[2] as String;
      final bytes = utf8.encode(code);
      final text = _alloc(bytes.length + 1);
      try {
        text.cast<Uint8>().asTypedList(bytes.length + 1)
          ..setAll(0, bytes)
          ..[bytes.length] = 0;
        if (!_applied(ptr, set(ptr, index, enabled, text.cast<Uint8>()))) {
          unapplied.add(index);
        }
      } finally {
        _free(text);
      }
    }
    return unapplied;
  }

  @override
  void setAudio(int loop, double volume, bool muted) {
    final audio = _audio;
    if (audio == null) return;
    audio(
      Pointer<Void>.fromAddress(loop),
      volume.clamp(0.0, 1.0),
      muted,
    );
  }
}

final _libcMalloc = DynamicLibrary.process()
    .lookupFunction<Pointer<Void> Function(IntPtr), Pointer<Void> Function(int)>(
      'malloc',
    );
final _libcFree = DynamicLibrary.process()
    .lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>(
      'free',
    );

Pointer<Void> _alloc(int bytes) {
  final ptr = _libcMalloc(bytes);
  for (var i = 0; i < bytes; i++) {
    ptr.cast<Uint8>()[i] = 0;
  }
  return ptr;
}

void _free(Pointer<Void> ptr) => _libcFree(ptr);
