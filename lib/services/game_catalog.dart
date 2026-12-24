// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'game_archive.dart';
import 'game_titles.dart';

/// The libretro project's name for each system. Its lists of games and its
/// folders of covers both use it.
const Map<String, String> catalogNames = {
  'nes': 'Nintendo - Nintendo Entertainment System',
  'snes': 'Nintendo - Super Nintendo Entertainment System',
  'gb': 'Nintendo - Game Boy',
  'gbc': 'Nintendo - Game Boy Color',
  'gba': 'Nintendo - Game Boy Advance',
  'nds': 'Nintendo - Nintendo DS',
  'n64': 'Nintendo - Nintendo 64',
  'gc': 'Nintendo - GameCube',
  'wii': 'Nintendo - Wii',
  'psx': 'Sony - PlayStation',
  'ps2': 'Sony - PlayStation 2',
  'psp': 'Sony - PlayStation Portable',
  'genesis': 'Sega - Mega Drive - Genesis',
  'sms': 'Sega - Master System - Mark III',
  'gg': 'Sega - Game Gear',
  'dc': 'Sega - Dreamcast',
  'saturn': 'Sega - Saturn',
  'atari2600': 'Atari - 2600',
};

/// One game in a system's list.
class CatalogGame {
  const CatalogGame({required this.name, this.year, this.genre = ''});

  /// The full name with its region: `Lanterns of Vell (Europe)`.
  final String name;
  final int? year;
  final String genre;

  /// The name as the library shows it. The ending stands in for a file's, so
  /// a dot in the name itself stays.
  String get title => cleanFileName('${name.replaceAll(_slash, '-')}.game');

  static final _slash = RegExp(r'[\\/]');
}

/// Every entry of a list in the libretro database format: a header, then one
/// MessagePack map per game, then nil. The map's keys are the game's fields.
///
/// Throws a [FormatException] when [bytes] are anything else.
Iterable<Map<String, Object?>> readCatalog(Uint8List bytes) sync* {
  final reader = _Reader(bytes);
  try {
    if (ascii.decode(reader.take(8), allowInvalid: true) != 'RARCHDB\x00') {
      throw const FormatException('Not a list of games');
    }
    reader.take(8);
    while (true) {
      final entry = reader.value();
      if (entry == null) return;
      if (entry is! Map<String, Object?>) {
        throw const FormatException('Not a game');
      }
      yield entry;
    }
  } on RangeError {
    throw const FormatException('The list of games is cut short');
  }
}

/// The part of MessagePack the lists use: maps with text keys, text, bytes
/// and whole numbers.
class _Reader {
  _Reader(this._bytes) : _data = ByteData.sublistView(_bytes);

  final Uint8List _bytes;
  final ByteData _data;
  int _at = 0;

  Uint8List take(int length) {
    final part = Uint8List.sublistView(_bytes, _at, _at + length);
    _at += length;
    return part;
  }

  int _uint(int width) {
    var value = 0;
    for (final byte in take(width)) {
      value = value << 8 | byte;
    }
    return value;
  }

  String _text(int length) => utf8.decode(take(length), allowMalformed: true);

  Map<String, Object?> _map(int length) {
    final out = <String, Object?>{};
    for (var i = 0; i < length; i++) {
      final key = value();
      if (key is! String) throw const FormatException('Not a field name');
      final field = value();
      if (field is Map) throw const FormatException('A list in a list');
      out[key] = field;
    }
    return out;
  }

  Object? value() {
    final tag = _data.getUint8(_at++);
    return switch (tag) {
      <= 0x7f => tag,
      <= 0x8f => _map(tag & 0x0f),
      >= 0xa0 && <= 0xbf => _text(tag & 0x1f),
      0xc0 => null,
      0xc4 || 0xc5 || 0xc6 => take(_uint(1 << (tag - 0xc4))),
      0xcc || 0xcd || 0xce || 0xcf => _uint(1 << (tag - 0xcc)),
      0xd0 => _data.getInt8((_at += 1) - 1),
      0xd1 => _data.getInt16((_at += 2) - 2),
      0xd2 => _data.getInt32((_at += 4) - 4),
      0xd9 || 0xda || 0xdb => _text(_uint(1 << (tag - 0xd9))),
      0xde => _map(_uint(2)),
      0xdf => _map(_uint(4)),
      _ => throw FormatException('Unknown value $tag'),
    };
  }
}

CatalogGame? _game(Map<String, Object?> entry) {
  final name = entry['name'], year = entry['releaseyear'];
  if (name is! String || name.isEmpty) return null;
  return CatalogGame(
    name: name,
    year: year is int && year > 1900 && year < 2100 ? year : null,
    genre: switch (entry['genre']) {
      final String genre => genre,
      _ => '',
    },
  );
}

/// Finds games in the list at [path] by checksum: [wanted] gives the ones to
/// try for each library id, best first.
Future<Map<String, CatalogGame>> matchCatalog(
  String path,
  Map<String, List<int>> wanted,
) => Isolate.run(() async {
  final needed = {for (final list in wanted.values) ...list};
  final found = <int, CatalogGame>{};
  for (final entry in readCatalog(await File(path).readAsBytes())) {
    final crc = entry['crc'];
    if (crc is! Uint8List || crc.length != 4) continue;
    final value = ByteData.sublistView(crc).getUint32(0);
    if (!needed.contains(value)) continue;
    final game = _game(entry);
    if (game != null) found[value] ??= game;
  }
  return {
    for (final MapEntry(key: id, value: checksums) in wanted.entries)
      for (final hit in checksums.where(found.containsKey).take(1))
        id: found[hit]!,
  };
});

/// The games in the list at [path] whose name has every word of [query], the
/// ones that start with it first.
Future<List<CatalogGame>> searchCatalog(
  String path,
  String query, {
  int limit = 8,
}) => Isolate.run(() async {
  String plain(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ');
  final wanted = plain(query).trim();
  final words = wanted.split(' ');
  if (wanted.isEmpty) return const <CatalogGame>[];
  final hits = <String, CatalogGame>{};
  for (final entry in readCatalog(await File(path).readAsBytes())) {
    final name = entry['name'];
    if (name is! String) continue;
    final text = plain(name);
    if (!words.every(text.contains)) continue;
    if (_game(entry) case final game?) hits[name] ??= game;
  }
  int rank(CatalogGame g) => plain(g.title).trim() == wanted
      ? 0
      : plain(g.name).startsWith(wanted)
      ? 1
      : 2;
  final sorted = hits.values.toList()
    ..sort((a, b) {
      final by = rank(a).compareTo(rank(b));
      return by != 0 ? by : a.name.compareTo(b.name);
    });
  return sorted.take(limit).toList();
});

/// Other releases of each game in [names] that the list at [path] has under
/// the same title: another country's, or another version.
Future<Map<String, List<String>>> otherReleases(
  String path,
  Set<String> names, {
  int limit = 3,
}) => Isolate.run(() async {
  final byTitle = <String, List<String>>{
    for (final name in names) CatalogGame(name: name).title: [],
  };
  for (final entry in readCatalog(await File(path).readAsBytes())) {
    final game = _game(entry);
    if (game == null) continue;
    final list = byTitle[game.title];
    if (list != null && !list.contains(game.name)) list.add(game.name);
  }
  return {
    for (final name in names)
      name: [
        for (final other in byTitle[CatalogGame(name: name).title]!)
          if (other != name) other,
      ].take(limit).toList(),
  };
});

/// The checksums under which a list may hold the game at [path], best first.
///
/// The lists describe the cartridge. A copier's header in front of it is not
/// part of that, so a file that has one is tried without it too. Empty for a
/// file that is missing, damaged or larger than any cartridge.
Future<List<int>> gameChecksums(String path, String extension) async {
  Directory? temp;
  try {
    var file = File(path);
    if (GameArchive.holdsGame(path, extension)) {
      temp = await Directory.systemTemp.createTemp('ezcore-match-');
      file = await GameArchive.unpack(path, temp) ?? file;
    }
    if (await file.length() > GameArchive.maxGameBytes) return const [];
    final gamePath = file.path;
    return await Isolate.run(() async {
      final bytes = await File(gamePath).readAsBytes();
      final header = switch (bytes) {
        [0x4e, 0x45, 0x53, 0x1a, ...] when bytes.length > 16 => 16,
        _ when bytes.length > 512 && bytes.length % 1024 == 512 => 512,
        _ => 0,
      };
      return [
        GameArchive.crc32(bytes),
        if (header > 0) GameArchive.crc32(Uint8List.sublistView(bytes, header)),
      ];
    });
  } on Exception {
    return const [];
  } finally {
    try {
      await temp?.delete(recursive: true);
    } on FileSystemException {
      // The system clears its own temporary folder.
    }
  }
}
