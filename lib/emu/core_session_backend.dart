// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:typed_data';

import '../models/memory_region.dart';

/// One frame's pixels, four bytes each.
typedef GamePicture = ({int width, int height, Uint8List rgba});

/// What the player needs from whatever runs a core session.
///
/// Two implementations: [EmulationWorker] runs the core in this process (a
/// Dart isolate — fast, but a native crash kills the app), and
/// `ProcessSessionBackend` runs it in a separate `ezcore_core_host` process,
/// so a crash ends only the session (crash containment). The player talks to this
/// surface and does not care which one it has.
abstract interface class CoreSessionBackend {
  Future<Map<String, dynamic>> open({
    required Map<String, String?> runtimeRef,
    required String corePath,
    required String contentPath,
    required String systemDir,
    required String saveDir,

    /// Option values applied after the core loads and before the game does.
    Map<String, String> coreOptions = const {},

    /// Shared saves an older version kept in the system folder, carried into
    /// the game's own save folder by the runtime when the game starts.
    List<({String dir, String file, String to})> saveCarryOver = const [],

    /// The player's identity, answered to the core through GET_LANGUAGE and
    /// GET_USERNAME while the game loads. [language] is libretro's
    /// RETRO_LANGUAGE_*; the name may be empty.
    int language = 0,
    String username = '',
  });

  /// Runs [count] frames (1-8); null when paused or no frame exists yet.
  /// Keys: `width`, `height`, `rgba` (Uint8List), `pcm` (Uint8List), and
  /// `presented` (true when the runtime wrote the frame into an attached
  /// surface, in which case `rgba` is null).
  Future<Map<String, dynamic>?> frame({int count = 1});

  /// Attaches the ANativeWindow behind a Flutter texture to the session.
  /// No-op on backends that cannot present into a surface.
  Future<bool> attachVideo(int window, int width, int height) async => false;

  Future<void> pause(bool value);

  Future<void> button(int id, bool pressed, {int port = 0});

  /// Analog stick axis: [stick] 0 left / 1 right, [axis] 0 x / 1 y.
  Future<void> analog(int port, int stick, int axis, int value);

  /// Relative mouse motion (delivered to the core once per frame).
  Future<void> mouseMove(int dx, int dy);

  /// A mouse button (RETRO_DEVICE_ID_MOUSE_*).
  Future<void> mouseButton(int id, bool pressed);

  /// A key (RETROK_*), with the typed character and RETROKMOD_* modifiers.
  Future<void> key(
    int keycode,
    bool pressed, {
    int character = 0,
    int modifiers = 0,
  });

  /// The pointer/touchscreen across the whole output, -32767..32767.
  Future<void> pointer(int x, int y, bool pressed);

  Future<Uint8List> save();

  /// The newest picture as RGBA, for a session whose frames go straight to
  /// the screen. Null when there is none yet.
  Future<GamePicture?> picture();

  Future<void> restore(Uint8List bytes);

  /// Each entry is `[index, enabled, code]`; returns indices the core could
  /// not take.
  Future<List<int>> applyCheats(List<List<Object>> cheats);

  Future<void> reset();

  /// A snapshot of every writable region the core publishes through
  /// RETRO_ENVIRONMENT_SET_MEMORY_MAPS, or null when this backend cannot read
  /// the core's memory at all (the crash-containment helper runs the core in
  /// its own process). Empty when the core publishes no memory map.
  Future<List<MemoryRegion>?> memoryRegions();

  Future<List<Map<String, String>>> coreOptions();

  Future<bool> setCoreOption(String key, String value);

  Future<void> close();
}
