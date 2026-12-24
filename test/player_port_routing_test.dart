// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The player routes each pad to its own core port. A second controller is
// player two, not a copy of player one: its buttons arrive on port 1, its
// stick on port 1, and the on-screen pad and keyboard stay on port 0.
import 'dart:typed_data';

import 'package:ezcore/emu/core_session_backend.dart';
import 'package:ezcore/emu/pcm_output.dart';
import 'package:ezcore/emu/player_controller.dart';
import 'package:ezcore/models/memory_region.dart';
import 'package:flutter_test/flutter_test.dart';

class _SilentAudio implements PcmOutput {
  @override
  String get sinkName => 'test sink';
  @override
  Future<void> start(double rate) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> write(Uint8List pcm) async {}
}

class _RecordingBackend implements CoreSessionBackend {
  final buttons = <(int, int, bool)>[];
  final analogs = <(int, int, int, int)>[];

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
  }) async => {
    'name': 'fake',
    'width': 2,
    'height': 2,
    'fps': 60.0,
    'sampleRate': 44100.0,
    'canSave': false,
  };

  @override
  Future<Map<String, dynamic>?> frame({int count = 1}) async => {
    'width': 2,
    'height': 2,
    'rgba': Uint8List.fromList(List<int>.filled(16, 255)),
    'pcm': Uint8List(0),
  };

  @override
  Future<bool> attachVideo(int window, int width, int height) async => false;

  @override
  Future<List<MemoryRegion>?> memoryRegions() async => const [];

  @override
  Future<void> pause(bool value) async {}

  @override
  Future<void> button(int id, bool pressed, {int port = 0}) async =>
      buttons.add((port, id, pressed));

  @override
  Future<void> analog(int port, int stick, int axis, int value) async =>
      analogs.add((port, stick, axis, value));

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
  Future<void> reset() async {}
  @override
  Future<List<Map<String, String>>> coreOptions() async => const [];
  @override
  Future<bool> setCoreOption(String key, String value) async => false;
  @override
  Future<void> close() async {}
}

Future<PlayerController> _open(_RecordingBackend backend) async {
  final player = PlayerController(audio: _SilentAudio())
    ..useBackend(backend);
  await player.open(
    runtimeRef: const {'kind': 'process'},
    corePath: 'synthetic',
    contentPath: 'synthetic',
    systemDir: '',
    saveDir: '',
  );
  return player;
}

void main() {
  test('a button addressed to a port reaches that port', () async {
    final backend = _RecordingBackend();
    final player = await _open(backend);
    try {
      await player.button(8, true, port: 0);
      await player.button(8, true, port: 1);
      await player.button(8, false, port: 3);
      expect(backend.buttons, [(0, 8, true), (1, 8, true), (3, 8, false)]);
    } finally {
      await player.close();
      player.dispose();
    }
  });

  test('a stick addressed to a port reaches that port', () async {
    final backend = _RecordingBackend();
    final player = await _open(backend);
    try {
      await player.analog(2, 0, 0, 12000);
      expect(backend.analogs, [(2, 0, 0, 12000)]);
    } finally {
      await player.close();
      player.dispose();
    }
  });

  test('an out-of-range port is refused before it reaches the core', () async {
    final backend = _RecordingBackend();
    final player = await _open(backend);
    try {
      await expectLater(() => player.button(0, true, port: 4), throwsRangeError);
      await expectLater(() => player.button(0, true, port: -1), throwsRangeError);
      expect(backend.buttons, isEmpty);
    } finally {
      await player.close();
      player.dispose();
    }
  });
}
