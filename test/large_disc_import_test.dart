// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/// Large disc images: a 4 GiB image imports, and nothing reads it whole.
///
/// The 4 GiB image is a *sparse* file (`truncate`), so it costs no disk and
/// no RAM: only the head and the stamped magic are ever written. Memory is
/// asserted to stay bounded by hashing a file larger than the bound with the
/// pure-Dart streamer (the path mobile takes) and checking the process's
/// resident memory does not grow by anything near the file size.
///
/// This file is a permanent test.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ezcore/models/core_manifest.dart';
import 'package:ezcore/services/content_importer.dart';
import 'package:ezcore/services/hash_verifier.dart';
import 'package:ezcore/services/rom_validator.dart';
import 'package:ezcore/services/sha256.dart';
import 'package:ezcore/state/app_state.dart';

/// 4 GiB: the size of a full disc image the old 512 MiB cap refused.
const int fourGiB = 4 * 1024 * 1024 * 1024;

/// The bound a streaming hash must stay under. 640 MiB is hashed below; a
/// verifier that held the file would need at least that much.
const int boundedBytes = 640 * 1024 * 1024;

CoreManifest _powercube() => const CoreManifest(
      id: 'powercube',
      name: 'PowerCube',
      version: '1.0',
      license: 'GPL-2.0-or-later',
      systems: ['gc'],
      extensions: ['iso'],
      cheatFamilies: [],
      cheatsSupported: false,
      delivery: {},
      artifacts: {},
    );

/// A sparse file of [size] bytes: ISO9660 primary volume descriptor at
/// 0x8000, so the validator sees real disc content without allocating
/// anything.
File sparseDisc(Directory dir, String name, int size) {
  final f = File('${dir.path}${Platform.pathSeparator}$name');
  final raf = f.openSync(mode: FileMode.write);
  try {
    raf.truncateSync(size);
    raf.setPositionSync(0x8000);
    raf.writeFromSync(const [0x01, 0x43, 0x44, 0x30, 0x30, 0x31]);
  } finally {
    raf.closeSync();
  }
  return f;
}

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('ezcore_large_content');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  group('per-format limits', () {
    test('a 4 GiB disc image is accepted, a 4 GiB cartridge is not',
        () async {
      const validator = RomValidator();
      final disc = sparseDisc(dir, 'disc.iso', fourGiB);
      final cart = sparseDisc(dir, 'cart.nes', fourGiB);

      expect(await validator.validate(disc.path, 'iso'), isTrue,
          reason: 'a full GameCube/PS2-sized image must import');
      expect(await validator.validate(cart.path, 'nes'), isFalse,
          reason: 'a cartridge format keeps its small limit');
    });

    test('the limit is per format and names the cap in the reason',
        () async {
      expect(RomValidator.maxContentBytes('iso'), greaterThanOrEqualTo(fourGiB));
      expect(RomValidator.maxContentBytes('ISO'), greaterThanOrEqualTo(fourGiB));
      expect(RomValidator.maxContentBytes('nes'), RomValidator.maxRomSize);
      expect(RomValidator.maxContentBytes('nope'), RomValidator.maxRomSize);

      final cart = sparseDisc(dir, 'huge.gba', RomValidator.maxRomSize + 1);
      final identity = await const RomValidator().identify(cart.path, 'gba');
      expect(identity.rejected, isTrue);
      expect(identity.rejectReason, contains('too large'));
    });
  });

  group('4 GiB import', () {
    test('a 4 GiB image imports through the importer', () async {
      final disc = sparseDisc(dir, 'disc.iso', fourGiB);
      final importer = ContentImporter(const PlatformHashVerifier());

      final result = await importer.importFile(
        disc.path,
        knownShas: {},
        catalog: {'powercube': _powercube()},
      );

      expect(result.isSuccess, isTrue, reason: result.skippedReason);
      expect(result.game!.fileSize, fourGiB);
      expect(result.game!.sha1, hasLength(64));
      expect(result.game!.coreId, 'powercube');
    }, timeout: const Timeout(Duration(minutes: 5)));
  });

  group('streaming keeps memory bounded', () {
    test('hashing a large file does not hold it in memory', () async {
      final big = sparseDisc(dir, 'big.iso', boundedBytes);
      final before = ProcessInfo.currentRss;

      final digest = await sha256File(big.path);

      final after = ProcessInfo.currentRss;
      expect(digest, hasLength(64));
      expect(after - before, lessThan(boundedBytes ~/ 4),
          reason: 'a whole-file read would add at least the file size '
              '(${boundedBytes ~/ (1 << 20)} MiB) to resident memory');
    }, timeout: const Timeout(Duration(minutes: 5)));
  });

  group('large content stays where it is', () {
    test('a large file is not copied into the managed ROMs folder',
        () async {
      final docs = Directory.systemTemp.createTempSync('ezcore_docs');
      addTearDown(() {
        if (docs.existsSync()) docs.deleteSync(recursive: true);
      });
      final state = AppState.ephemeral(documentsProvider: () async => docs);
      final folder = await state.createEzcoreRomsFolder();
      final disc = sparseDisc(dir, 'disc.iso', fourGiB);

      final out = await state.copyGamesIntoRomsFolder([disc.path]);

      expect(out, [disc.path], reason: 'the source path is scanned in place');
      expect(
        Directory(folder).listSync().whereType<File>(),
        isEmpty,
        reason: 'no 4 GiB copy lands in the managed folder',
      );
    }, timeout: const Timeout(Duration(minutes: 5)));
  });
}
