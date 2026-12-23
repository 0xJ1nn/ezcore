// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import '../models/game_entry.dart';

/// What a zip holds, seen from the player's side.
class ArchiveGame {
  const ArchiveGame({this.name, this.size = 0, this.refusal});

  /// The base name of the one cartridge game inside, or null when the zip is
  /// not a zipped cartridge game (an arcade or DOS set, say).
  final String? name;

  /// Size of the unpacked game in bytes.
  final int size;

  /// A sentence for the player when the zip cannot be used at all.
  final String? refusal;

  String get extension => name == null ? '' : _extensionOf(name!);
}

/// Unpacks a zipped cartridge game.
///
/// No core opens an archive itself, so the app hands it the game inside. The
/// zip stays the player's own file and is never changed.
abstract final class GameArchive {
  /// The largest cartridge any offered system has (Nintendo 64), so a zip
  /// cannot claim gigabytes and fill the memory of a phone.
  static const maxGameBytes = 64 * 1024 * 1024;

  static const damaged = 'This zip file is damaged. Download or copy it again.';
  static const missing =
      'This zip file cannot be opened. It may have been moved or deleted.';
  static const several =
      'This zip holds several games. Unpack it and add the games one by one.';
  static const locked = 'This zip has a password. Unpack it first.';
  static const tooLarge = 'This zip is too large. Unpack it first.';
  static const unsupported =
      'This zip uses a compression ezCORE cannot read. Unpack it first.';

  static const _cartridges = {
    'nes', 'fds', 'unf', 'gb', 'gbc', 'gba', 'smc', 'sfc', 'md', 'gen', //
    'sms', 'gg', 'sg', 'pce', 'sgx', 'a26', 'n64', 'z64', 'v64', 'nds',
  };

  /// Whether a library entry with this path and ending is a game in a zip.
  static bool holdsGame(String path, String extension) =>
      _extensionOf(path) == 'zip' && extension.toLowerCase() != 'zip';

  /// Reads only the list of files, not their contents.
  static Future<ArchiveGame> inspect(String zipPath) async {
    try {
      return _describe(await _directory(File(zipPath)));
    } on _Refused catch (e) {
      return ArchiveGame(refusal: e.reason);
    }
  }

  /// Writes the game inside [zipPath] into [into] and returns the new file,
  /// or null when the zip is not a zipped cartridge game.
  ///
  /// Throws an [ArchiveException] with a sentence for the player when the zip
  /// is damaged or cannot be used.
  static Future<File?> unpack(String zipPath, Directory into) async {
    final intoPath = into.path;
    // Off the UI thread: a large game takes long enough to drop frames.
    final (path, refusal) = await Isolate.run(() => _unpack(zipPath, intoPath));
    if (refusal != null) throw ArchiveException(refusal);
    return path == null ? null : File(path);
  }

  static Future<(String?, String?)> _unpack(String zip, String into) async {
    try {
      final file = File(zip);
      final entries = await _directory(file);
      final game = _describe(entries);
      if (game.refusal != null) return (null, game.refusal);
      if (game.name == null) return (null, null);
      final bytes = await _read(file, _pick(entries)!);
      final dir = await Directory(into).create(recursive: true);
      final out = File('${dir.path}${Platform.pathSeparator}${game.name}');
      await out.writeAsBytes(bytes, flush: true);
      return (out.path, null);
    } on _Refused catch (e) {
      return (null, e.reason);
    }
  }

  static ArchiveGame _describe(List<_Entry> entries) {
    final games = entries.where(_isCartridge).toList();
    if (games.length > 1) return const ArchiveGame(refusal: several);
    final game = _pick(entries);
    if (game == null) return const ArchiveGame();
    if (game.encrypted) return const ArchiveGame(refusal: locked);
    if (game.size > maxGameBytes || game.packed > maxGameBytes) {
      return const ArchiveGame(refusal: tooLarge);
    }
    if (game.method != 0 && game.method != 8) {
      return const ArchiveGame(refusal: unsupported);
    }
    return ArchiveGame(name: _safeName(game.name), size: game.size);
  }

  static bool _isCartridge(_Entry e) {
    final ext = _extensionOf(e.name);
    // README.md is a note, not a Mega Drive game: no game is that small.
    if (ext == 'md' && e.size < 32 * 1024) return false;
    return _cartridges.contains(ext);
  }

  static _Entry? _pick(List<_Entry> entries) {
    final games = entries.where(_isCartridge).toList();
    if (games.length == 1) return games.single;
    // A lone .bin is a cartridge dump; several are an arcade or disc set.
    final chips = entries
        .where((e) => !_notes.contains(_extensionOf(e.name)))
        .toList();
    final lone = games.isEmpty && chips.length == 1 ? chips.single : null;
    return lone != null && _extensionOf(lone.name) == 'bin' ? lone : null;
  }

  static const _notes = {
    'txt', 'nfo', 'diz', 'pdf', 'png', 'jpg', 'jpeg', 'gif', 'htm', 'html', //
    'md', 'url', 'xml', '',
  };

  static Future<RandomAccessFile> _open(File file) async {
    try {
      return await file.open();
    } on FileSystemException {
      throw const _Refused(missing);
    }
  }

  /// The files listed in the zip's directory, without folders and the hidden
  /// copies macOS adds.
  static Future<List<_Entry>> _directory(File file) async {
    final handle = await _open(file);
    try {
      final size = await handle.length();
      final tailSize = size < 22 + 65535 ? size : 22 + 65535;
      await handle.setPosition(size - tailSize);
      final tail = await handle.read(tailSize);
      var end = tail.length - 22;
      while (end >= 0 && _u32(tail, end) != 0x06054b50) {
        end--;
      }
      if (end < 0) throw const _Refused(damaged);
      final count = _u16(tail, end + 10);
      final length = _u32(tail, end + 12);
      final offset = _u32(tail, end + 16);
      if (count == 0xFFFF || offset == 0xFFFFFFFF) {
        throw const _Refused(tooLarge);
      }
      // The directory lies before its end record; a cut or forged zip lies.
      if (offset + length > size - tailSize + end || length > 16 << 20) {
        throw const _Refused(damaged);
      }
      await handle.setPosition(offset);
      final dir = await handle.read(length);
      final entries = <_Entry>[];
      var at = 0;
      for (var i = 0; i < count; i++) {
        if (at + 46 > dir.length || _u32(dir, at) != 0x02014b50) {
          throw const _Refused(damaged);
        }
        final nameLength = _u16(dir, at + 28);
        final next = at +
            46 +
            nameLength +
            _u16(dir, at + 30) +
            _u16(dir, at + 32);
        if (next > dir.length) throw const _Refused(damaged);
        final name = utf8.decode(
          Uint8List.sublistView(dir, at + 46, at + 46 + nameLength),
          allowMalformed: true,
        );
        final base = name.split(RegExp(r'[\\/]')).last;
        if (base.isNotEmpty &&
            !base.startsWith('.') &&
            !name.startsWith('__MACOSX/')) {
          entries.add(_Entry(
            name: base,
            encrypted: _u16(dir, at + 8) & 1 != 0,
            method: _u16(dir, at + 10),
            crc: _u32(dir, at + 16),
            packed: _u32(dir, at + 20),
            size: _u32(dir, at + 24),
            offset: _u32(dir, at + 42),
          ));
        }
        at = next;
      }
      return entries;
    } on FileSystemException {
      throw const _Refused(damaged);
    } finally {
      await handle.close();
    }
  }

  static Future<Uint8List> _read(File file, _Entry e) async {
    final handle = await _open(file);
    try {
      await handle.setPosition(e.offset);
      final local = await handle.read(30);
      if (local.length < 30 || _u32(local, 0) != 0x04034b50) {
        throw const _Refused(damaged);
      }
      await handle.setPosition(
        e.offset + 30 + _u16(local, 26) + _u16(local, 28),
      );
      final packed = await handle.read(e.packed);
      if (packed.length != e.packed) throw const _Refused(damaged);
      final Uint8List bytes;
      if (e.method == 0) {
        bytes = packed;
      } else {
        final out = _Bounded(e.size);
        final inflate = ZLibDecoder(raw: true).startChunkedConversion(out);
        const step = 64 * 1024;
        for (var i = 0; i < packed.length; i += step) {
          final to = i + step < packed.length ? i + step : packed.length;
          inflate.add(Uint8List.sublistView(packed, i, to));
        }
        inflate.close();
        bytes = out.take();
      }
      if (bytes.length != e.size || crc32(bytes) != e.crc) {
        throw const _Refused(damaged);
      }
      return bytes;
    } on FormatException {
      throw const _Refused(damaged);
    } on FileSystemException {
      throw const _Refused(damaged);
    } finally {
      await handle.close();
    }
  }

  /// A name that is safe on every platform and cannot leave its folder.
  static String _safeName(String name) {
    final clean = name
        .replaceAll(RegExp(r'[\x00-\x1F<>:"/\\|?*]'), '_')
        .replaceAll(RegExp(r'[. ]+$'), '');
    if (clean.length <= 120) return clean;
    final ext = _extensionOf(clean);
    return '${clean.substring(0, 120 - ext.length - 1)}.$ext';
  }

  /// CRC-32 as zip files use it.
  static int crc32(List<int> bytes) {
    var c = 0xFFFFFFFF;
    for (final b in bytes) {
      c = _crcTable[(c ^ b) & 0xFF] ^ (c >>> 8);
    }
    return c ^ 0xFFFFFFFF;
  }

  static final Uint32List _crcTable = () {
    final table = Uint32List(256);
    for (var n = 0; n < 256; n++) {
      var c = n;
      for (var k = 0; k < 8; k++) {
        c = c & 1 != 0 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
      }
      table[n] = c;
    }
    return table;
  }();
}

/// The file the core gets for [game]: the player's own file, or the game from
/// inside a zip, unpacked into the app's folder. Only the last one is kept.
Future<File> openContent(GameEntry game, Directory data) async {
  if (!GameArchive.holdsGame(game.filePath, game.extension)) {
    return File(game.filePath);
  }
  final folder = Directory('${data.path}${Platform.pathSeparator}unpacked');
  try {
    if (await folder.exists()) await folder.delete(recursive: true);
  } on FileSystemException {
    // Windows keeps a file that a closing game still holds; next time.
  }
  final own = Directory('${folder.path}${Platform.pathSeparator}${game.id}');
  final file = await GameArchive.unpack(game.filePath, own);
  if (file == null) throw const ArchiveException(GameArchive.damaged);
  return file;
}

/// A zip that cannot be used, with a sentence for the player.
class ArchiveException implements Exception {
  const ArchiveException(this.message);
  final String message;

  @override
  String toString() => message;
}

class _Refused implements Exception {
  const _Refused(this.reason);
  final String reason;
}

class _Entry {
  const _Entry({
    required this.name,
    required this.encrypted,
    required this.method,
    required this.crc,
    required this.packed,
    required this.size,
    required this.offset,
  });

  final String name;
  final bool encrypted;
  final int method;
  final int crc;
  final int packed;
  final int size;
  final int offset;
}

/// Collects unpacked bytes and stops as soon as there are more than the zip
/// promised, so a small file cannot unpack into gigabytes.
class _Bounded implements Sink<List<int>> {
  _Bounded(this.limit);
  final int limit;
  final _out = BytesBuilder(copy: false);

  @override
  void add(List<int> data) {
    if (_out.length + data.length > limit) {
      throw const _Refused(GameArchive.damaged);
    }
    _out.add(data);
  }

  @override
  void close() {}

  Uint8List take() => _out.takeBytes();
}

int _u16(List<int> b, int at) => b[at] | (b[at + 1] << 8);
int _u32(List<int> b, int at) =>
    b[at] | (b[at + 1] << 8) | (b[at + 2] << 16) | (b[at + 3] << 24);

String _extensionOf(String name) {
  final dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
}
