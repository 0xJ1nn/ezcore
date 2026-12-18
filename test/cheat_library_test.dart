// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:ezcore/services/cheat_library.dart';
import 'package:ezcore/services/local_data_dir.dart';
import 'package:flutter_test/flutter_test.dart';

class _TempDirProvider implements LocalDataDirProvider {
  _TempDirProvider(this.dir);
  final Directory dir;
  @override
  Future<Directory> localDataDir() async => dir;
  @override
  String localDataDirPath() => dir.path;
}

void main() {
  late Directory root;
  late CheatLibrary library;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('ezcore_cheat_library');
    library = CheatLibrary(dirProvider: _TempDirProvider(root));
  });

  tearDown(() async {
    if (root.existsSync()) await root.delete(recursive: true);
  });

  test('a saved file is listed and reads back unchanged', () async {
    const text =
        'cheats = 1\ncheat0_desc = "Lives"\ncheat0_code = "0101ABCD"\n';
    await library.write('Lanterns of Vell', text);
    expect(await library.list(), ['Lanterns of Vell']);
    expect(await library.read('Lanterns of Vell'), text);
  });

  test('the .cht suffix is added once', () async {
    await library.write('Codes.cht', 'cheats = 0\n');
    expect(await library.list(), ['Codes']);
  });

  test('a path is flattened into the library folder', () async {
    await library.write('../../escape', 'cheats = 0\n');
    final files = Directory('${root.path}/cheats').listSync().whereType<File>();
    expect(files.length, 1);
    expect(files.single.path, endsWith('escape.cht'));
    expect(files.single.path, isNot(contains('..')));
  });

  test('only .cht files are listed', () async {
    await library.write('Real', 'cheats = 0\n');
    await File('${root.path}/cheats/notes.txt').writeAsString('x');
    expect(await library.list(), ['Real']);
  });

  test('a missing file reads as null', () async {
    expect(await library.read('nope'), isNull);
  });

  test('names keep letters, digits, spaces, dashes and underscores', () {
    expect(
      CheatLibrary.fileName('Starfall Courier (USA) v1!'),
      'Starfall Courier _USA_ v1_.cht',
    );
    expect(CheatLibrary.fileName(''), 'cheats.cht');
  });
}
