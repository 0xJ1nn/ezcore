// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'local_data_dir.dart';

/// The player's own cheat files, kept as `.cht` files in the app's data
/// folder.
///
/// Nothing is downloaded and nothing ships with the app: the library is the
/// collection a player builds by importing and exporting codes, and it is
/// what makes "a cheat database" mean something honest here — the files on
/// this device, browsable per game. Files keep the format RetroArch and the
/// community `.cht` files use, so they move between tools unchanged.
class CheatLibrary {
  CheatLibrary({LocalDataDirProvider? dirProvider, this.folder = 'cheats'})
    : _dirProvider = dirProvider ?? PlatformLocalDataDirProvider();

  final LocalDataDirProvider _dirProvider;

  /// Folder under the app's data directory that holds the files.
  final String folder;

  Future<Directory> _directory() async {
    final base = await _dirProvider.localDataDir();
    final dir = Directory('${base.path}/$folder');
    if (!dir.existsSync()) await dir.create(recursive: true);
    return dir;
  }

  /// File names in the library, sorted, without the `.cht` suffix.
  Future<List<String>> list() async {
    final dir = await _directory();
    final names = <String>[];
    for (final entity in dir.listSync()) {
      if (entity is! File) continue;
      final name = entity.path.split(RegExp(r'[\\/]')).last;
      if (!name.toLowerCase().endsWith('.cht')) continue;
      names.add(name.substring(0, name.length - 4));
    }
    names.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return names;
  }

  /// Contents of [name], or null when the file is gone or unreadable.
  Future<String?> read(String name) async {
    final dir = await _directory();
    final file = File('${dir.path}/${fileName(name)}');
    try {
      return await file.readAsString();
    } on FileSystemException {
      return null;
    }
  }

  /// Writes [text] as [name].cht, replacing a file with the same name.
  Future<File> write(String name, String text) async {
    final dir = await _directory();
    final file = File('${dir.path}/${fileName(name)}');
    await file.writeAsString(text, flush: true);
    return file;
  }

  /// A safe file name for [wanted]: one path component, no characters a
  /// filesystem may refuse, ending in `.cht`.
  static String fileName(String wanted) {
    var base = wanted.split(RegExp(r'[\\/]')).last;
    if (base.toLowerCase().endsWith('.cht')) {
      base = base.substring(0, base.length - 4);
    }
    final cleaned = base
        .replaceAll(RegExp(r'[^A-Za-z0-9 _.-]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final trimmed = cleaned.length > 80 ? cleaned.substring(0, 80) : cleaned;
    final stem = trimmed.replaceAll(RegExp(r'^\.+'), '').trim();
    return stem.isEmpty ? 'cheats.cht' : '$stem.cht';
  }
}
