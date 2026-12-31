// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ezcore/services/game_archive.dart';

/// Builds a zip in memory. The optional values replace the true ones, to make
/// archives that lie about their contents.
Uint8List zipOf(
  Map<String, List<int>> files, {
  bool deflate = true,
  int? crc,
  int? size,
  int? method,
  int flags = 0,
  int versionMadeBy = 20,
  int externalAttr = 0,
}) {
  final out = BytesBuilder();
  final directory = BytesBuilder();
  Uint8List le(List<(int, int)> fields) {
    final b = BytesBuilder();
    for (final (value, width) in fields) {
      for (var i = 0; i < width; i++) {
        b.addByte((value >> (8 * i)) & 0xFF);
      }
    }
    return b.takeBytes();
  }

  for (final MapEntry(key: path, value: data) in files.entries) {
    final name = utf8.encode(path);
    final packed = deflate ? ZLibEncoder(raw: true).convert(data) : data;
    final common = le([
      (20, 2),
      (flags, 2),
      (method ?? (deflate ? 8 : 0), 2),
      (0, 4),
      (crc ?? GameArchive.crc32(data), 4),
      (packed.length, 4),
      (size ?? data.length, 4),
      (name.length, 2),
      (0, 2),
    ]);
    directory
      ..add(le([(0x02014b50, 4), (versionMadeBy, 2)]))
      ..add(common)
      ..add(le([(0, 2), (0, 2), (0, 2), (externalAttr, 4), (out.length, 4)]))
      ..add(name);
    out
      ..add(le([(0x04034b50, 4)]))
      ..add(common)
      ..add(name)
      ..add(packed);
  }
  final at = out.length;
  final list = directory.takeBytes();
  out
    ..add(list)
    ..add(le([
      (0x06054b50, 4),
      (0, 4),
      (files.length, 2),
      (files.length, 2),
      (list.length, 4),
      (at, 4),
      (0, 2),
    ]));
  return out.takeBytes();
}
