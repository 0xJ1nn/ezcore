// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:ezcore/emu/core_session_backend.dart';
import 'package:ezcore/emu/emulation_worker.dart';
import 'package:ezcore/emu/process_session_backend.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_paths.dart' as paths;

/// A phone may end a paused app without another word to it, so the save made
/// inside a game has to be on disk by then. The runtime's own loop has the
/// same check in runtime/test/test_battery_persist.c.
void main() {
  final bridge = paths.bridgeLib();
  final core = paths.synthBatteryLib();
  final build = paths.runtimeBuildDir();
  final host = '$build/ezcore_core_host${Platform.isWindows ? '.exe' : ''}';

  final ways = <String, CoreSessionBackend Function()>{
    'in the app': EmulationWorker.new,
    'in a process of its own': () => ProcessSessionBackend(hostPath: host),
  };
  for (final MapEntry(key: way, value: start) in ways.entries) {
    for (final snapshot in [false, true]) {
      test(
        'a game run $way saves on ${snapshot ? 'a snapshot' : 'a pause'}',
        skip: bridge == null || core == null || !File(host).existsSync()
            ? 'runtime/synth core not built'
            : null,
        () async {
          final dir = Directory.systemTemp.createTempSync('ezcore-battery-');
          final game = File('${dir.path}/lanterns.gb')
            ..writeAsStringSync('no game content');
          final backend = start();
          try {
            await backend.open(
              runtimeRef: {'kind': 'path', 'path': File(bridge!).absolute.path},
              corePath: File(core!).absolute.path,
              contentPath: game.path,
              systemDir: dir.path,
              saveDir: dir.path,
            );
            await backend.frame();
            final battery = File('${dir.path}/lanterns.srm');
            expect(battery.existsSync(), isFalse);
            await (snapshot ? backend.save() : backend.pause(true));
            expect(battery.lengthSync(), greaterThan(0));
          } finally {
            await backend.close();
            dir.deleteSync(recursive: true);
          }
        },
      );
    }
  }
}
