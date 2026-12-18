// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:ezcore/cores/cheat_code_builder.dart';
import 'package:ezcore/emu/emulation_worker.dart';
import 'package:ezcore/services/memory_search.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_paths.dart' as paths;

/// The whole promise of the issue in one run: find a value in the core's own
/// memory, build the code for the address it lives at, apply it through the
/// runtime's cheat entry point, and read the memory back to prove the write
/// happened.
void main() {
  test(
    'a code from a memory search changes the value through the cheat gate',
    () async {
      final bridge = paths.bridgeLib();
      final core = paths.synthMemoryLib();
      if (bridge == null || core == null) {
        markTestSkipped('runtime and synthetic memory core are not built');
        return;
      }
      final worker = EmulationWorker();
      final dir = await Directory.systemTemp.createTemp('ezcore_memory_search');
      // A placeholder file, not /dev/null: the worker reads the content path
      // on every platform, and Windows has no /dev/null.
      final content = File('${dir.path}/content.mem');
      await content.writeAsBytes(const [0]);
      try {
        await worker.open(
          runtimeRef: {'kind': 'path', 'path': File(bridge).absolute.path},
          corePath: File(core).absolute.path,
          contentPath: content.path,
          systemDir: dir.path,
          saveDir: dir.path,
        );
        final before = await worker.memoryRegions();
        expect(before, isNotNull);
        expect(before!.length, 1, reason: 'read-only regions are not searched');
        final wram = before.single;
        expect(wram.name, 'WRAM');
        expect(wram.start, 0x03000000);

        final search = MemorySearchSession();
        final matches = search.scan(
          before,
          width: MemoryWidth.dword,
          comparison: MemoryComparison.equal,
          value: 0x42,
        );
        expect(matches, isNotEmpty);
        final found = matches.first;
        expect(found.address, 0x03000010);

        final code = buildCheatCode(
          family: 'nds_actionreplay',
          address: found.address,
          value: 0x63,
          width: MemoryWidth.dword,
        );
        expect(code, '03000010 00000063');
        expect(
          await worker.applyCheats([
            [0, true, code!],
          ]),
          isEmpty,
        );

        final after = await worker.memoryRegions();
        final region = after!.single;
        final offset = found.address - region.start;
        expect(
          MemorySearchSession.readValue(region, offset, MemoryWidth.dword),
          0x63,
          reason: 'the cheat wrote the value a search found the address of',
        );
      } finally {
        await worker.close();
        await dir.delete(recursive: true);
      }
    },
  );
}
