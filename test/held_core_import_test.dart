// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/// A file is refused for "on hold" only when the system its content belongs
/// to has no core that can run it. Driven by the real committed catalog
/// (`cores/catalog.json`): a held core lists extensions it shares with live
/// cores, and an extension alone used to refuse every one of those files.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:ezcore/models/core_manifest.dart';
import 'package:ezcore/services/content_importer.dart';
import 'package:ezcore/services/hash_verifier.dart';

class _Hash implements HashVerifier {
  @override
  Future<String> sha256File(String path) async => 'sha-${path.hashCode}';
}

Map<String, CoreManifest> loadCatalog() {
  final raw = json.decode(File('cores/catalog.json').readAsStringSync())
      as Map<String, dynamic>;
  return {
    for (final e in raw.entries)
      e.key: CoreManifest.fromJson(e.value as Map<String, dynamic>),
  };
}

/// A 4 KB Atari 2600 cart: no header, a power-of-two size.
Uint8List atariCart(int size) {
  final bytes = Uint8List(size);
  for (var i = 0; i < size; i++) {
    bytes[i] = (i * 31) & 0xFF;
  }
  return bytes;
}

/// A Master System image with its "TMR SEGA" header at 0x7FF0.
Uint8List smsRom() {
  final bytes = Uint8List(32 * 1024);
  const tmr = [0x54, 0x4D, 0x52, 0x20, 0x53, 0x45, 0x47, 0x41];
  for (var i = 0; i < tmr.length; i++) {
    bytes[0x7FF0 + i] = tmr[i];
  }
  return bytes;
}

/// A Game Boy image: the Nintendo logo at 0x104.
Uint8List gbRom() {
  final bytes = Uint8List(32 * 1024);
  const logo = [0xCE, 0xED, 0x66, 0x66, 0xCC, 0x0D, 0x00, 0x0B];
  for (var i = 0; i < logo.length; i++) {
    bytes[0x104 + i] = logo[i];
  }
  return bytes;
}

/// A real Mega Drive image: "SEGA" at 0x100.
Uint8List genesisRom() {
  final bytes = Uint8List(512 * 1024);
  const sega = [0x53, 0x45, 0x47, 0x41];
  for (var i = 0; i < sega.length; i++) {
    bytes[0x100 + i] = sega[i];
  }
  return bytes;
}

void main() {
  late Directory tmp;
  late Map<String, CoreManifest> catalog;
  final importer = ContentImporter(_Hash());

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('ezcore_held_import');
    catalog = loadCatalog();
  });
  tearDown(() async {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  Future<ImportResult> importBytes(String name, List<int> bytes) async {
    final file = File('${tmp.path}/$name');
    await file.writeAsBytes(bytes);
    return importer.importFile(file.path, knownShas: {}, catalog: catalog);
  }

  test('the catalog really does have a held core listing bin and zip', () {
    final held = catalog.values.where((m) => m.blocked).toList();
    expect(held, isNotEmpty);
    expect(held.any((m) => m.extensions.contains('bin')), isTrue,
        reason: 'the scenario this test protects needs a held core on .bin');
    expect(held.any((m) => m.extensions.contains('zip')), isTrue);
  });

  test('a 4 KB Atari 2600 .bin is accepted', () async {
    final result = await importBytes('cart4k.bin', atariCart(4096));
    expect(result.isSuccess, isTrue,
        reason: result.skippedReason ?? result.error);
    expect(result.game!.system, 'atari2600');
    expect(result.game!.coreId, 'joystick');
  });

  test('a 16 KB Atari 2600 .bin is accepted', () async {
    final result = await importBytes('cart16k.bin', atariCart(16384));
    expect(result.isSuccess, isTrue,
        reason: result.skippedReason ?? result.error);
    expect(result.game!.system, 'atari2600');
  });

  test('a Master System .bin with its header is accepted', () async {
    final result = await importBytes('waternet.bin', smsRom());
    expect(result.isSuccess, isTrue,
        reason: result.skippedReason ?? result.error);
    expect(result.game!.system, 'sms');
    expect(result.game!.coreId, 'zigzag');
  });

  test('a zipped Game Boy game is accepted', () async {
    final result = await importBytes('game.zip', zipOf('game.gb', gbRom()));
    expect(result.isSuccess, isTrue,
        reason: result.skippedReason ?? result.error);
    expect(result.game!.system, 'gb');
  });

  test('a real Mega Drive file is still refused with a plain reason', () async {
    final result = await importBytes('game.md', genesisRom());
    expect(result.isSkipped, isTrue);
    expect(result.skippedReason, contains('on hold'));
  });
}

/// A stored (uncompressed) ZIP holding one entry, enough for the importer's
/// central-directory reader. Built here so no archive is committed.
List<int> zipOf(String entryName, List<int> data) {
  final name = entryName.codeUnits;
  final out = <int>[];
  List<int> le16(int v) => [v & 0xFF, (v >> 8) & 0xFF];
  List<int> le32(int v) =>
      [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];

  out.addAll([0x50, 0x4B, 0x03, 0x04]);
  out.addAll(le16(20));
  out.addAll(le16(0));
  out.addAll(le16(0)); // store
  out.addAll(le16(0));
  out.addAll(le16(0));
  out.addAll(le32(0)); // crc
  out.addAll(le32(data.length));
  out.addAll(le32(data.length));
  out.addAll(le16(name.length));
  out.addAll(le16(0));
  out.addAll(name);
  out.addAll(data);

  final cdOffset = out.length;
  out.addAll([0x50, 0x4B, 0x01, 0x02]);
  out.addAll(le16(20));
  out.addAll(le16(20));
  out.addAll(le16(0));
  out.addAll(le16(0));
  out.addAll(le16(0));
  out.addAll(le16(0));
  out.addAll(le32(0));
  out.addAll(le32(data.length));
  out.addAll(le32(data.length));
  out.addAll(le16(name.length));
  out.addAll(le16(0));
  out.addAll(le16(0));
  out.addAll(le16(0));
  out.addAll(le16(0));
  out.addAll(le32(0));
  out.addAll(le32(0));
  out.addAll(name);
  final cdSize = out.length - cdOffset;

  out.addAll([0x50, 0x4B, 0x05, 0x06]);
  out.addAll(le16(0));
  out.addAll(le16(0));
  out.addAll(le16(1));
  out.addAll(le16(1));
  out.addAll(le32(cdSize));
  out.addAll(le32(cdOffset));
  out.addAll(le16(0));
  return out;
}
