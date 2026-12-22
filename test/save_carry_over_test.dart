// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The carry-over list goes from Dart to the runtime as a block of string
// pointers. The C tests cannot see a wrong layout on the Dart side, so this
// drives the real runtime and a synthetic memory-card core through the
// bindings the app uses. Skips when the runtime or the core is not built.
import 'dart:io';

import 'package:ezcore/runtime/ezcore_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_paths.dart' as paths;

void main() {
  final bridgeLib = paths.bridgeLib();
  final core = File('runtime/build-linux/libsynth_vmu_card_libretro.so');

  test(
    'a shared card from an older version reaches the folder the core reads',
    skip: bridgeLib != null && core.existsSync()
        ? null
        : 'needs built runtime + synth_vmu_card core',
    () {
      final work = Directory.systemTemp.createTempSync('ezcore-carry');
      addTearDown(() => work.deleteSync(recursive: true));
      final system = Directory('${work.path}/system/dc')
        ..createSync(recursive: true);
      final saves = Directory('${work.path}/sram/7')
        ..createSync(recursive: true);
      final old = File('${system.path}/vmu_save_A1.bin')
        ..writeAsBytesSync([...'EZFS'.codeUnits, 41, ...List.filled(59, 0)]);
      final content = File('${work.path}/fixture.synth')
        ..writeAsStringSync('Synthetic harness fixture. Not game content.\n');

      final runtime = EzCoreRuntime.load(runtimePath: bridgeLib!)
        ..setDirs('${work.path}/system', saves.path);
      expect(
        runtime.setSaveCarryOver([
          (dir: 'none', file: 'missing.bin', to: '%s.B1.bin'),
          (dir: 'dc', file: 'vmu_save_A1.bin', to: '%s.A1.bin'),
        ]),
        isTrue,
      );
      final session = runtime.loadSession(core.path);
      expect(runtime.init(session), isTrue);
      expect(
        runtime.loadGame(session, content.path, content.readAsBytesSync()),
        isTrue,
      );
      runtime.runFrame(session);
      runtime.unload(session);

      final card = File('${saves.path}/fixture/fixture.A1.bin');
      expect(card.existsSync(), isTrue);
      // The core writes its card back with a count whose bit 22 says it
      // found a card at load: set only when the carried card reached it.
      final bytes = card.readAsBytesSync();
      expect(bytes.sublist(0, 4), 'EZFS'.codeUnits);
      final count = bytes[4] | bytes[5] << 8 | bytes[6] << 16 | bytes[7] << 24;
      expect(count & (1 << 22), isNot(0), reason: 'the core read the card');
      expect(old.readAsBytesSync()[4], 41, reason: 'the old card is untouched');
    },
  );
}
