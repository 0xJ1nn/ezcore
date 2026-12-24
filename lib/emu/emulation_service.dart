// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import '../models/memory_region.dart';
import '../runtime/ezcore_runtime.dart';

/// RETRO_MEMDESC_CONST: the region is read-only. A memory search looks for
/// values it can change, and no cheat code can write there.
const int _kMemoryDescriptorConst = 1 << 0;

/// Largest region a snapshot keeps. Matches the runtime's own ceiling for
/// believable save memory; a core that announces more is not trusted.
const int kMaxMemoryRegionBytes = 16 * 1024 * 1024;

/// Largest content read into memory when it cannot be mapped: the same 512 MiB
/// ceiling the runtime has for one content payload. Bigger content is disc
/// images, which are mapped from their file instead.
const int maxInMemoryContentBytes = 512 * 1024 * 1024;

class EmulationException implements Exception {
  const EmulationException(this.message);
  final String message;
  @override
  String toString() => 'EmulationException: $message';
}

/// Single-owner session adapter over the existing native ABI.
///
/// Call only from one execution context. This adapter does not schedule frames,
/// play PCM, resolve artifacts, or persist bytes: those belong to the host.
/// Callers must verify a core's manifest pin before passing its path here.
class EmulationService {
  EmulationService({required this.runtime});
  final EzCoreRuntime runtime;
  Pointer<Void>? _session;

  bool get isRunning => _session != null;

  Pointer<Void> get _active =>
      _session ?? (throw StateError('No active emulation session'));

  /// Native address of the live session. Desktop textures read the latest
  /// frame on the render thread without copying pixels through Dart, and the
  /// runtime-owned loop binds here instead of opening a second session.
  int get sessionAddress => _active.address;

  String get coreName => runtime.coreName(_active);
  ({int w, int h, double fps}) get geometry => runtime.geometry(_active);
  double get sampleRate => runtime.sampleRate(_active);
  int get frameWidth => geometry.w;
  int get frameHeight => geometry.h;

  /// The frame rate the core is running at now; it follows a core that
  /// switches rate mid-session, where [geometry]'s `fps` is whatever the
  /// runtime recorded.
  double get frameRate => geometry.fps;

  /// Quarter turns counter-clockwise the core asked the display for.
  int get rotation => runtime.rotation(_active);
  int get audioPending => runtime.audioPending(_active);

  /// Keys from the last [start]'s `coreOptions` that the core did not
  /// declare — typically a setting saved for an older version of the core.
  /// Reported rather than thrown: a stale preference must never stop a game.
  List<String> rejectedCoreOptions = const [];

  /// Loads the core, applies [coreOptions], then loads the content.
  ///
  /// The options are set between init and load_game on purpose: many cores
  /// read their options only inside `retro_load_game` (the renderer choice
  /// is the usual case), so a value applied after the game loads would not
  /// take effect until the core happened to re-read it.
  ///
  /// Content reaches the core without being read whole into the app: a
  /// `need_fullpath` core gets [romPath] and no bytes, and every other core
  /// gets the file mapped from [romPath] when the runtime can map (falling
  /// back to [rom] otherwise).
  Future<void> start({
    required String corePath,
    required String romPath,
    Uint8List? rom,
    Map<String, String> coreOptions = const {},
    int language = 0,
    String username = '',
  }) async {
    if (isRunning) {
      throw StateError('Close the current session before starting');
    }
    Pointer<Void>? candidate;
    try {
      candidate = runtime.loadSession(corePath);
      if (!runtime.init(candidate)) {
        throw const EmulationException('Core initialization failed');
      }
      // Identity before the game loads: a core asks for its text language and
      // the player's name inside retro_load_game.
      runtime.setLanguage(language);
      runtime.setUsername(username);
      final rejected = <String>[];
      for (final option in coreOptions.entries) {
        if (!runtime.setCoreOption(candidate, option.key, option.value)) {
          rejected.add(option.key);
        }
      }
      rejectedCoreOptions = List.unmodifiable(rejected);
      // The mapping is the memory-safe path for real content. When there is
      // nothing to map (a pseudo-file such as /dev/null, or an older
      // runtime), a small file is read instead; a large one is refused
      // rather than loaded whole into the heap.
      final mapped = runtime.loadGameFromFile(candidate, romPath);
      var loaded = mapped;
      if (loaded == null || !loaded) {
        final small = File(romPath).lengthSync() <= maxInMemoryContentBytes;
        final bytes = rom ?? (small ? await File(romPath).readAsBytes() : null);
        if (bytes != null) {
          loaded = runtime.loadGame(candidate, romPath, bytes);
        } else if (File(romPath).lengthSync() == 0) {
          // A pseudo-file with no bytes: the core gets the path alone, as a
          // need_fullpath core would.
          loaded = runtime.loadGame(candidate, romPath, Uint8List(0));
        } else {
          throw EmulationException(
            '$romPath is too large to load without mapping it, '
            'and this runtime cannot map it',
          );
        }
      }
      if (!loaded) {
        throw const EmulationException('Core rejected the content');
      }
      _session = candidate;
    } catch (error) {
      if (candidate != null) runtime.unload(candidate);
      if (error is EmulationException) rethrow;
      throw EmulationException(error.toString());
    }
  }

  void runFrame() => runtime.runFrame(_active);
  Uint8List? frameBytes() => runtime.frameBytes(_active);

  /// Attaches the Flutter surface's ANativeWindow and presents frames into it.
  /// The runtime owns the window handle until [detachVideo].
  bool attachVideo(int window, int width, int height) =>
      runtime.videoAttach(_active, window, width, height);

  bool presentVideo() => runtime.videoPresent(_active);

  void detachVideo() {
    final session = _session;
    if (session != null) runtime.videoDetach(session);
  }

  void setButton(int port, int button, bool pressed) =>
      runtime.setButton(_active, port, button, pressed);

  /// Selects the device one controller port runs as, from the ids the core
  /// publishes. Returns false when nothing could take it (no runtime support,
  /// a core without the setter, or a port out of range).
  bool setControllerPortDevice(int port, int device) =>
      runtime.setControllerPortDevice(_active, port, device);
  void setAnalog(int port, int stick, int axis, int value) =>
      runtime.setAnalog(_active, port, stick, axis, value);
  void mouseMove(int dx, int dy) => runtime.mouseMove(_active, dx, dy);
  void setMouseButton(int id, bool pressed) =>
      runtime.setMouseButton(_active, id, pressed);
  void setKey(
    int keycode,
    bool pressed, {
    int character = 0,
    int modifiers = 0,
  }) => runtime.setKey(
    _active,
    keycode,
    pressed,
    character: character,
    modifiers: modifiers,
  );
  void setPointer(int x, int y, bool pressed) =>
      runtime.setPointer(_active, x, y, pressed);

  /// Applies [cheats] to the live session (reset-first, mirroring
  /// RetroArch). Each entry is `(index, enabled, code)`. Returns the
  /// indices the runtime could not dispatch to a core hook.
  List<int> applyCheats(List<({int index, bool enabled, String code})> cheats) {
    final session = _active;
    runtime.cheatReset(session);
    final notDispatched = <int>[];
    for (final c in cheats) {
      if (c.code.trim().isEmpty) continue;
      if (!runtime.cheatSet(session, c.index, c.enabled, c.code)) {
        notDispatched.add(c.index);
      }
    }
    return notDispatched;
  }

  /// A copy of every writable region the core publishes through
  /// RETRO_ENVIRONMENT_SET_MEMORY_MAPS. The bytes are copied out of core
  /// memory, so a later scan compares against what the core held now rather
  /// than whatever it holds whenever the panel next looks.
  ///
  /// Read-only (CONST) regions are left out: a search exists to find values a
  /// code can write, and a code cannot write to ROM.
  List<MemoryRegion> memoryRegions() {
    final session = _active;
    final regions = <MemoryRegion>[];
    final count = runtime.memoryDescriptorCount(session);
    for (var i = 0; i < count; i++) {
      final descriptor = runtime.memoryDescriptor(session, i);
      if (descriptor == null) continue;
      if (descriptor.flags & _kMemoryDescriptorConst != 0) continue;
      final ptr = descriptor.ptr;
      if (ptr == null || ptr.address == 0) continue;
      if (descriptor.len <= 0 || descriptor.len > kMaxMemoryRegionBytes) {
        continue;
      }
      final first = ptr.cast<Uint8>() + descriptor.offset;
      regions.add(
        MemoryRegion(
          name: descriptor.addrspace.isEmpty ? 'RAM' : descriptor.addrspace,
          start: descriptor.start,
          bytes: Uint8List.fromList(first.asTypedList(descriptor.len)),
        ),
      );
    }
    return regions;
  }

  void reset() => runtime.reset(_active);

  /// Reads back the option set the loaded core registered. Returns
  /// `(key, defaultValue, value, visible)` per index, or null when the index
  /// is out of range. Values live until the core re-registers or the session
  /// ends; [visible] is false for an option the core hides by context.
  List<({String key, String defaultValue, String value, bool visible})>
  coreOptions() {
    final count = runtime.coreOptionCount(_active);
    return [for (var i = 0; i < count; i++) ?runtime.coreOption(_active, i)];
  }

  /// Runs the core's visibility callback after a value changed, so options it
  /// hides by context are re-evaluated. Returns true on a visibility change.
  bool updateCoreOptionDisplay() => runtime.updateCoreOptionDisplay(_active);

  /// Sets one core option on the live session. Returns false when the
  /// key matches no registered option (the caller reports it; nothing
  /// throws — an unknown option is user-data, not a program fault).
  bool setCoreOption(String key, String value) =>
      runtime.setCoreOption(_active, key, value);

  Uint8List? saveState() {
    flushBattery();
    return runtime.saveState(_active);
  }

  /// Puts a save made inside the game on disk while it is still open.
  void flushBattery() => runtime.flushBattery(_active);

  /// Whether the loaded core can serialize at all. False for a core whose
  /// `retro_serialize_size` is 0: offering it a snapshot can only fail, so
  /// the player hides the affordance instead.
  ///
  /// Also false for a core whose state cannot leave this session -- one that
  /// declared SINGLE_SESSION, ENDIAN_DEPENDENT or PLATFORM_DEPENDENT through
  /// SET_SERIALIZATION_QUIRKS. Those bytes would be written to disk and
  /// loaded by a later session, possibly on another machine, where they are
  /// corruption rather than a save. The runtime clears those flags when it
  /// cannot honour them, so the check is on what it kept.
  bool get canSaveState =>
      runtime.serializeSize(_active) > 0 &&
      SaveStateQuirk.exportable(runtime.serializationFlags(_active));

  bool loadState(Uint8List bytes) => runtime.loadState(_active, bytes);

  /// Adds only produced stereo signed-16 PCM bytes, never unused capacity.
  int drainAudio(int frames, BytesBuilder output) {
    final session = _active;
    if (frames < 0 || frames > 65536) {
      throw RangeError.range(frames, 0, 65536, 'frames');
    }
    if (frames == 0) return 0;
    final bytes = Uint8List(frames * 4);
    final count = runtime.drainAudio(session, frames, bytes.buffer);
    output.add(Uint8List.sublistView(bytes, 0, count * 4));
    return count;
  }

  void close() {
    final session = _session;
    _session = null;
    if (session != null) runtime.unload(session);
  }
}
