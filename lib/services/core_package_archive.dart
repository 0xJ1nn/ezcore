// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'game_archive.dart';

/// A refused `.ezcore` / `.zip` core package archive, with a stable [code] and
/// a plain-language [problem] phrase safe to display to players.
class CorePackageArchiveException implements Exception {
  const CorePackageArchiveException(this.code, this.problem);

  final String code;
  final String problem;

  @override
  String toString() => problem;
}

/// Pure-Dart, safe zip reader for single-file `.ezcore` and `.zip` core
/// packages.
///
/// Enforces archive integrity and path confinement before writing any byte to
/// disk: rejects corrupt headers, CRC mismatches, encrypted entries,
/// unsupported compression methods, symlinks, absolute paths, `..` traversal,
/// duplicate entries, and archives exceeding the byte or entry caps.
abstract final class CorePackageArchive {
  static const int defaultMaxBytes = 512 * 1024 * 1024; // 512 MiB
  static const int defaultMaxEntries = 20000;
  static const int defaultMaxManifestBytes = 1 * 1024 * 1024; // 1 MiB

  static final RegExp _drivePrefix = RegExp(r'^[A-Za-z]:');

  /// Whether [path] has a supported single-file package extension.
  static bool isArchivePath(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.ezcore') || lower.endsWith('.zip');
  }

  /// Extracts [archiveFile] safely into [targetDir].
  ///
  /// When the archive has no root `manifest.json` and every file lives inside
  /// one shared top-level folder (for example `<id>/manifest.json`), that
  /// wrapper folder is stripped so the extracted root contains `manifest.json`
  /// directly.
  static Future<Directory> extract(
    File archiveFile,
    Directory targetDir, {
    int maxBytes = defaultMaxBytes,
    int maxEntries = defaultMaxEntries,
  }) async {
    final entries = await _readEntries(
      archiveFile,
      maxBytes: maxBytes,
      maxEntries: maxEntries,
    );
    await targetDir.create(recursive: true);
    final rootPrefix =
        '${targetDir.absolute.path}${Platform.pathSeparator}';
    var totalExtracted = 0;

    final handle = await _open(archiveFile);
    try {
      for (final entry in entries) {
        final remaining = maxBytes - totalExtracted;
        if (entry.size > remaining) {
          throw const CorePackageArchiveException(
            'too_large',
            'the package is too large',
          );
        }
        final bytes = await _readEntryBytes(handle, entry, remaining);
        totalExtracted += bytes.length;
        final dest = File(
          '${targetDir.path}${Platform.pathSeparator}'
          '${entry.segments.join(Platform.pathSeparator)}',
        );
        if (!dest.absolute.path.startsWith(rootPrefix)) {
          throw const CorePackageArchiveException(
            'unsafe_archive',
            'the package contains unsafe file paths',
          );
        }
        await dest.parent.create(recursive: true);
        await dest.writeAsBytes(bytes, flush: true);
      }
    } finally {
      await handle.close();
    }
    return targetDir;
  }

  /// Best-effort read of `manifest.json` inside [archiveFile] without
  /// extracting the archive. Returns null if the archive is unreadable or has
  /// no readable JSON object manifest.
  static Future<Map<String, dynamic>?> peekManifest(
    File archiveFile, {
    int maxManifestBytes = defaultMaxManifestBytes,
  }) async {
    try {
      final entries = await _readEntries(
        archiveFile,
        maxBytes: defaultMaxBytes,
        maxEntries: defaultMaxEntries,
      );
      _ZipEntry? manifestEntry;
      for (final e in entries) {
        if (e.segments.length == 1 && e.segments.single == 'manifest.json') {
          manifestEntry = e;
          break;
        }
      }
      if (manifestEntry == null || manifestEntry.size > maxManifestBytes) {
        return null;
      }
      final handle = await _open(archiveFile);
      try {
        final bytes = await _readEntryBytes(
          handle,
          manifestEntry,
          maxManifestBytes,
        );
        final decoded = jsonDecode(utf8.decode(bytes));
        return decoded is Map<String, dynamic> ? decoded : null;
      } finally {
        await handle.close();
      }
    } catch (_) {
      return null;
    }
  }

  static Future<RandomAccessFile> _open(File file) async {
    try {
      return await file.open();
    } on FileSystemException {
      throw const CorePackageArchiveException(
        'unreadable_archive',
        'the package file could not be opened',
      );
    }
  }

  static Future<List<_ZipEntry>> _readEntries(
    File file, {
    required int maxBytes,
    required int maxEntries,
  }) async {
    final handle = await _open(file);
    try {
      final size = await handle.length();
      if (size < 22) {
        throw const CorePackageArchiveException(
          'corrupt_archive',
          'the package file is damaged and cannot be opened',
        );
      }
      final tailSize = size < 22 + 65535 ? size : 22 + 65535;
      await handle.setPosition(size - tailSize);
      final tail = await handle.read(tailSize);
      var end = tail.length - 22;
      while (end >= 0 && _u32(tail, end) != 0x06054b50) {
        end--;
      }
      if (end < 0) {
        throw const CorePackageArchiveException(
          'corrupt_archive',
          'the package file is damaged and cannot be opened',
        );
      }
      final count = _u16(tail, end + 10);
      final length = _u32(tail, end + 12);
      final offset = _u32(tail, end + 16);
      if (count == 0xFFFF || offset == 0xFFFFFFFF) {
        throw const CorePackageArchiveException(
          'too_large',
          'the package is too large',
        );
      }
      if (count > maxEntries) {
        throw const CorePackageArchiveException(
          'too_large',
          'the package contains too many files',
        );
      }
      if (offset + length > size - tailSize + end || length > 16 << 20) {
        throw const CorePackageArchiveException(
          'corrupt_archive',
          'the package file is damaged and cannot be opened',
        );
      }
      await handle.setPosition(offset);
      final dir = await handle.read(length);
      if (dir.length != length) {
        throw const CorePackageArchiveException(
          'corrupt_archive',
          'the package file is damaged and cannot be opened',
        );
      }

      final rawEntries = <_ZipEntry>[];
      var at = 0;
      for (var i = 0; i < count; i++) {
        if (at + 46 > dir.length || _u32(dir, at) != 0x02014b50) {
          throw const CorePackageArchiveException(
            'corrupt_archive',
            'the package file is damaged and cannot be opened',
          );
        }
        final versionMadeBy = _u16(dir, at + 4);
        final flags = _u16(dir, at + 8);
        final method = _u16(dir, at + 10);
        final crc = _u32(dir, at + 16);
        final packed = _u32(dir, at + 20);
        final uncompressed = _u32(dir, at + 24);
        final nameLength = _u16(dir, at + 28);
        final extraLength = _u16(dir, at + 30);
        final commentLength = _u16(dir, at + 32);
        final externalAttr = _u32(dir, at + 38);
        final localOffset = _u32(dir, at + 42);
        final next = at + 46 + nameLength + extraLength + commentLength;
        if (next > dir.length) {
          throw const CorePackageArchiveException(
            'corrupt_archive',
            'the package file is damaged and cannot be opened',
          );
        }
        if (packed == 0xFFFFFFFF ||
            uncompressed == 0xFFFFFFFF ||
            localOffset == 0xFFFFFFFF) {
          throw const CorePackageArchiveException(
            'too_large',
            'the package is too large',
          );
        }

        final rawName = utf8.decode(
          Uint8List.sublistView(dir, at + 46, at + 46 + nameLength),
          allowMalformed: true,
        );
        at = next;

        final creatorOs = versionMadeBy >> 8;
        final unixMode = (externalAttr >>> 16) & 0xF000;
        if ((creatorOs == 3 || creatorOs == 19) && unixMode == 0xA000) {
          throw const CorePackageArchiveException(
            'unsafe_archive',
            'the package contains unsafe links',
          );
        }

        final segments = _validateAndSplitPath(rawName);
        if (segments.isEmpty) continue;
        if (segments.first == '__MACOSX' || segments.last == '.DS_Store') {
          continue;
        }
        // Directory entry.
        if (rawName.endsWith('/') || rawName.endsWith(r'\')) {
          continue;
        }
        if (flags & 1 != 0) {
          throw const CorePackageArchiveException(
            'encrypted_archive',
            'the package is password-protected and cannot be installed',
          );
        }
        if (method != 0 && method != 8) {
          throw const CorePackageArchiveException(
            'unsupported_compression',
            'the package uses a compression format ezCORE cannot read',
          );
        }
        rawEntries.add(
          _ZipEntry(
            segments: segments,
            method: method,
            crc: crc,
            packed: packed,
            size: uncompressed,
            offset: localOffset,
          ),
        );
      }

      final normalized = _unwrapSingleTopFolder(rawEntries);
      final seen = <String>{};
      var declaredTotal = 0;
      for (final entry in normalized) {
        final key = entry.segments.join('/');
        if (!seen.add(key)) {
          throw const CorePackageArchiveException(
            'corrupt_archive',
            'the package file is damaged and contains duplicate files',
          );
        }
        if (entry.size > maxBytes || entry.packed > maxBytes) {
          throw const CorePackageArchiveException(
            'too_large',
            'the package is too large',
          );
        }
        declaredTotal += entry.size;
        if (declaredTotal > maxBytes) {
          throw const CorePackageArchiveException(
            'too_large',
            'the package is too large',
          );
        }
      }
      return normalized;
    } on FileSystemException {
      throw const CorePackageArchiveException(
        'corrupt_archive',
        'the package file is damaged and cannot be opened',
      );
    } finally {
      await handle.close();
    }
  }

  static List<String> _validateAndSplitPath(String rawName) {
    if (rawName.contains('\x00') ||
        rawName.startsWith('/') ||
        rawName.startsWith(r'\') ||
        _drivePrefix.hasMatch(rawName)) {
      throw const CorePackageArchiveException(
        'unsafe_archive',
        'the package contains unsafe file paths',
      );
    }
    final parts = rawName.split(RegExp(r'[/\\]'));
    final clean = <String>[];
    for (final part in parts) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        throw const CorePackageArchiveException(
          'unsafe_archive',
          'the package contains unsafe file paths',
        );
      }
      clean.add(part);
    }
    return clean;
  }

  static List<_ZipEntry> _unwrapSingleTopFolder(List<_ZipEntry> entries) {
    if (entries.isEmpty) return entries;
    final hasRootManifest = entries.any(
      (e) => e.segments.length == 1 && e.segments.single == 'manifest.json',
    );
    if (hasRootManifest) return entries;
    final first = entries.first.segments.first;
    final allWrapped = entries.every(
      (e) => e.segments.length >= 2 && e.segments.first == first,
    );
    if (!allWrapped) return entries;
    return [
      for (final e in entries)
        _ZipEntry(
          segments: e.segments.sublist(1),
          method: e.method,
          crc: e.crc,
          packed: e.packed,
          size: e.size,
          offset: e.offset,
        ),
    ];
  }

  static Future<Uint8List> _readEntryBytes(
    RandomAccessFile handle,
    _ZipEntry entry,
    int maxBytes,
  ) async {
    try {
      await handle.setPosition(entry.offset);
      final local = await handle.read(30);
      if (local.length < 30 || _u32(local, 0) != 0x04034b50) {
        throw const CorePackageArchiveException(
          'corrupt_archive',
          'the package file is damaged and cannot be opened',
        );
      }
      final dataOffset = entry.offset + 30 + _u16(local, 26) + _u16(local, 28);
      await handle.setPosition(dataOffset);
      final packed = await handle.read(entry.packed);
      if (packed.length != entry.packed) {
        throw const CorePackageArchiveException(
          'corrupt_archive',
          'the package file is damaged and cannot be opened',
        );
      }
      final Uint8List bytes;
      if (entry.method == 0) {
        if (packed.length > maxBytes) {
          throw const CorePackageArchiveException(
            'too_large',
            'the package is too large',
          );
        }
        bytes = packed;
      } else {
        final limit = entry.size < maxBytes ? entry.size : maxBytes;
        final out = _BoundedSink(limit, exceededCode: entry.size > maxBytes);
        final inflate = ZLibDecoder(raw: true).startChunkedConversion(out);
        const step = 64 * 1024;
        for (var i = 0; i < packed.length; i += step) {
          final to = i + step < packed.length ? i + step : packed.length;
          inflate.add(Uint8List.sublistView(packed, i, to));
        }
        inflate.close();
        bytes = out.take();
      }
      if (bytes.length != entry.size || GameArchive.crc32(bytes) != entry.crc) {
        throw const CorePackageArchiveException(
          'corrupt_archive',
          'the package file is damaged and cannot be opened',
        );
      }
      return bytes;
    } on CorePackageArchiveException {
      rethrow;
    } on FormatException {
      throw const CorePackageArchiveException(
        'corrupt_archive',
        'the package file is damaged and cannot be opened',
      );
    } on FileSystemException {
      throw const CorePackageArchiveException(
        'corrupt_archive',
        'the package file is damaged and cannot be opened',
      );
    }
  }
}

class _ZipEntry {
  const _ZipEntry({
    required this.segments,
    required this.method,
    required this.crc,
    required this.packed,
    required this.size,
    required this.offset,
  });

  final List<String> segments;
  final int method;
  final int crc;
  final int packed;
  final int size;
  final int offset;
}

class _BoundedSink implements Sink<List<int>> {
  _BoundedSink(this.limit, {required this.exceededCode});

  final int limit;
  final bool exceededCode;
  final _out = BytesBuilder(copy: false);

  @override
  void add(List<int> data) {
    if (_out.length + data.length > limit) {
      if (exceededCode) {
        throw const CorePackageArchiveException(
          'too_large',
          'the package is too large',
        );
      }
      throw const CorePackageArchiveException(
        'corrupt_archive',
        'the package file is damaged and cannot be opened',
      );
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
