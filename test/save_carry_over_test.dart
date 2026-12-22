// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ezcore/models/core_manifest.dart';
import 'package:ezcore/services/save_carry_over.dart';

/// A manifest with one carry-over entry, as the Dreamcast core has.
CoreManifest _manifest() => CoreManifest.fromJson({
  'id': 'demo',
  'name': 'Demo',
  'version': '1.0',
  'license': 'GPL-3.0-only',
  'systems': ['dc'],
  'extensions': ['elf'],
  'cheat_families': <String>[],
  'cheats_supported': false,
  'delivery': {'linux': 'download'},
  'artifacts': {'linux-x64': 'a' * 64},
  'save_carry_over': [
    {'dir': 'dc', 'file': 'vmu_save_A1.bin', 'to': '%s.A1.bin'},
  ],
});

void main() {
  late Directory tmp;
  late Directory system;
  late Directory gameSave;
  late File shared;
  late File own;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('ezcore_carry');
    system = Directory('${tmp.path}/system/dc')..createSync(recursive: true);
    gameSave = Directory('${tmp.path}/sram/game1')..createSync(recursive: true);
    shared = File('${system.path}/vmu_save_A1.bin')
      ..writeAsBytesSync(List<int>.generate(4096, (i) => (i * 7) & 0xFF));
    own = File('${gameSave.path}/game1.A1.bin');
  });

  tearDown(() async {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  final service = const SaveCarryOverService();

  test('copies the shared card once, into the game folder', () async {
    final copied = await service.carry(
      manifest: _manifest(),
      systemDir: Directory('${tmp.path}/system'),
      gameSaveDir: gameSave,
      contentStem: 'game1',
    );
    expect(copied.map((f) => f.path), [own.path]);
    expect(own.readAsBytesSync(), shared.readAsBytesSync());
  });

  test('does not overwrite a card the game already has', () async {
    final mine = List<int>.filled(4096, 0x42);
    own.writeAsBytesSync(mine);
    final copied = await service.carry(
      manifest: _manifest(),
      systemDir: Directory('${tmp.path}/system'),
      gameSaveDir: gameSave,
      contentStem: 'game1',
    );
    expect(copied, isEmpty);
    expect(own.readAsBytesSync(), mine);
  });

  test('leaves the old shared card untouched', () async {
    final before = shared.readAsBytesSync();
    final modified = shared.lastModifiedSync();
    await service.carry(
      manifest: _manifest(),
      systemDir: Directory('${tmp.path}/system'),
      gameSaveDir: gameSave,
      contentStem: 'game1',
    );
    expect(shared.existsSync(), isTrue);
    expect(shared.readAsBytesSync(), before);
    expect(shared.lastModifiedSync(), modified);
  });

  test('does nothing when there is no old shared card', () async {
    shared.deleteSync();
    final copied = await service.carry(
      manifest: _manifest(),
      systemDir: Directory('${tmp.path}/system'),
      gameSaveDir: gameSave,
      contentStem: 'game1',
    );
    expect(copied, isEmpty);
    expect(own.existsSync(), isFalse);
    expect(gameSave.listSync(), isEmpty);
  });

  test('a failure is reported, never thrown', () async {
    final reasons = <String>[];
    // A save folder path whose parent is a file cannot be created.
    File('${tmp.path}/blocked').writeAsStringSync('x');
    final copied = await service.carry(
      manifest: _manifest(),
      systemDir: Directory('${tmp.path}/system'),
      gameSaveDir: Directory('${tmp.path}/blocked/sram'),
      contentStem: 'game1',
      onError: reasons.add,
    );
    expect(copied, isEmpty);
    expect(reasons, hasLength(1));
  });
}
