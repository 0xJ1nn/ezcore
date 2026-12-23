// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/// Zipped games: no core opens an archive, so the app adds and starts the
/// game inside. Every archive here is built by the test.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ezcore/models/core_manifest.dart';
import 'package:ezcore/services/content_importer.dart';
import 'package:ezcore/services/game_archive.dart';
import 'package:ezcore/services/hash_verifier.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/zip_builder.dart';

Uint8List _rom(int size, int at, List<int> mark) {
  final b = Uint8List(size);
  for (var i = 0; i < size; i++) {
    b[i] = (i * 37 + (i >> 8)) & 0xFF;
  }
  b.setRange(at, at + mark.length, mark);
  return b;
}

final _gb = _rom(32768, 0x104, [0xCE, 0xED, 0x66, 0x66, 0xCC, 0x0D, 0x00, 0x0B])
  ..[0x143] = 0;
final _gbc = Uint8List.fromList(_gb)..[0x143] = 0x80;
final _gba = _rom(65536, 4, [0x24, 0xFF, 0xAE, 0x51, 0x69, 0x9A, 0xA2, 0x21]);
final _nes = _rom(40976, 0, [0x4E, 0x45, 0x53, 0x1A]);
final _sega = _rom(32768, 0x7FF0, ascii.encode('TMR SEGA'));
final _atari = _rom(4096, 0, [0x78]);

void main() {
  late Directory tmp;
  final catalog = {
    for (final e
        in (json.decode(File('cores/catalog.json').readAsStringSync()) as Map)
            .entries)
      e.key as String: CoreManifest.fromJson(e.value as Map<String, dynamic>),
  };
  final importer = ContentImporter(const DartHashVerifier());

  setUp(() async => tmp = await Directory.systemTemp.createTemp('ez_zip'));
  tearDown(() => tmp.delete(recursive: true));

  Future<String> write(String name, List<int> bytes) async {
    final f = File('${tmp.path}/$name');
    await f.writeAsBytes(bytes);
    return f.path;
  }

  Future<ImportResult> add(String path, [Set<String> known = const {}]) =>
      importer.importFile(path, knownShas: known, catalog: catalog);

  for (final (file, bytes, system) in [
    ('a.gb', _gb, 'gb'),
    ('a.gbc', _gbc, 'gbc'),
    ('a.gba', _gba, 'gba'),
    ('a.nes', _nes, 'nes'),
    ('a.sms', _sega, 'sms'),
    ('a.gg', _sega, 'gg'),
    ('a.a26', _atari, 'atari2600'),
    ('a.bin', _atari, 'atari2600'),
  ]) {
    for (final deflate in [true, false]) {
      test('$file in a ${deflate ? 'packed' : 'stored'} zip is that game',
          () async {
        final plain = await add(await write(file, bytes));
        final path = await write(
          'Lanterns of Vell.zip',
          zipOf({file: bytes, 'readme.md': utf8.encode('hello')},
              deflate: deflate),
        );
        final r = await add(path);
        expect(r.isSuccess, isTrue, reason: r.skippedReason ?? r.error);
        final game = r.game!;
        expect(game.system, system);
        expect(game.system, plain.game!.system);
        expect(game.coreId, plain.game!.coreId);
        expect(game.id, plain.game!.id, reason: 'one game, one set of saves');
        expect(game.filePath, path);
        expect(game.extension, file.split('.').last);
        expect(game.fileSize, bytes.length);
        expect(game.title, 'Lanterns of Vell');

        final content = await openContent(game, tmp);
        expect(content.path, endsWith(file));
        expect(await content.readAsBytes(), bytes);
        expect((await importer.identifyFile(path, game.extension)).rejected,
            isFalse);
      });
    }
  }

  test('a zipped copy of a game already there is a duplicate', () async {
    final plain = await add(await write('a.gb', _gb));
    final r = await add(await write('b.zip', zipOf({'x.gb': _gb})),
        {plain.game!.sha1});
    expect(r.skippedReason, contains('Duplicate'));
    expect(r.refused, isFalse);
    expect(r.system, 'gb');
  });

  test('a known zip is not unpacked again by a rescan', () async {
    final path = await write('a.zip', zipOf({'a.gb': _gb}));
    final scan = await importer.scanDirectory(tmp.path,
        knownShas: {}, catalog: catalog, knownArchives: {path});
    expect(scan.results.single.skippedReason, contains('Duplicate'));
  });

  Future<void> refused(List<int> zip, String reason) async {
    final r = await add(await write('bad.zip', zip));
    expect(r.game, isNull);
    expect(r.refused, isTrue);
    expect(r.skippedReason, reason);
  }

  test('unusable zips are refused with a reason', () async {
    final good = zipOf({'a.gb': _gb});
    await refused(zipOf({'a.gb': _gb, 'b.gba': _gba}), GameArchive.several);
    await refused(zipOf({'a.gb': _gb}, crc: 1), GameArchive.damaged);
    await refused(zipOf({'a.gb': _gb}, size: 100), GameArchive.damaged);
    await refused(zipOf({'a.gb': _gb}, size: 40000), GameArchive.damaged);
    await refused(zipOf({'a.gb': _gb}, size: 1 << 30), GameArchive.tooLarge);
    await refused(zipOf({'a.gb': _gb}, flags: 1), GameArchive.locked);
    await refused(zipOf({'a.gb': _gb}, method: 14), GameArchive.unsupported);
    await refused(good.sublist(0, good.length ~/ 2), GameArchive.damaged);
    await refused(good.sublist(0, good.length - 8), GameArchive.damaged);
    await refused(zipOf({'inner.zip': good}),
        'This zip holds no game that ezCORE plays.');
    await refused(zipOf({'notes.txt': utf8.encode('x' * 900)}),
        'This zip holds no game that ezCORE plays.');
  });

  test('a zip that is gone says so when the game starts', () async {
    final r = await add(await write('a.zip', zipOf({'a.gb': _gb})));
    await File(r.game!.filePath).delete();
    await expectLater(
      openContent(r.game!, tmp),
      throwsA(isA<ArchiveException>()
          .having((e) => e.message, 'message', GameArchive.missing)),
    );
  });

  test('a path inside the zip never leaves its folder', () async {
    final path = await write(
        'a.zip', zipOf({'../../up/..\\con:evil?.gb': _gb}));
    final into = Directory('${tmp.path}/in/side');
    final out = await GameArchive.unpack(path, into);
    expect(out!.parent.path, into.path);
    expect(out.path.split('/').last, 'con_evil_.gb');
    expect(await File('${tmp.path}/up').exists(), isFalse);
  });

  test('the next game replaces the unpacked one', () async {
    final a = await add(await write('a.zip', zipOf({'a.gb': _gb})));
    final b = await add(await write('b.zip', zipOf({'b.gba': _gba})));
    final first = await openContent(a.game!, tmp);
    final second = await openContent(b.game!, tmp);
    expect(await first.exists(), isFalse);
    expect(await second.exists(), isTrue);
  });

  test('CRC-32 follows the published check value', () {
    expect(GameArchive.crc32(ascii.encode('123456789')), 0xCBF43926);
  });
}
