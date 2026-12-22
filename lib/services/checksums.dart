// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:math' as math;
import 'dart:typed_data';

/// MD5 and SHA-1 over small files, in pure Dart so they work on every target.
///
/// A core publishes the checksums of the firmware it accepts (libretro's
/// `.info` documentation uses MD5, some upstream docs use SHA-1), so the app
/// can tell a player whether the dump they have is the right one. Only BIOS and
/// firmware files are hashed with these, never a disc image: they are at most a
/// few MiB, so the whole file is read once. Core artifacts and game content use
/// SHA-256 instead (`hash_verifier.dart`, `sha256.dart`).
class FileDigest {
  const FileDigest({required this.size, required this.md5, required this.sha1});

  final int size;

  /// Lowercase hex, 32 characters.
  final String md5;

  /// Lowercase hex, 40 characters.
  final String sha1;
}

/// Digest of [bytes]. Exposed so a caller that already holds the bytes (the
/// add-files flow, tests) does not read them twice.
FileDigest digestBytes(List<int> bytes) {
  final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  return FileDigest(size: data.length, md5: md5Hex(data), sha1: sha1Hex(data));
}


String _hex(List<int> words) =>
    words.map((w) => w.toRadixString(16).padLeft(8, '0')).join();

int _rotl(int x, int n) => ((x << n) | (x >> (32 - n))) & 0xFFFFFFFF;

/// [bytes] with the 0x80 marker and the length field, as one buffer.
Uint8List _padded(List<int> bytes, {required bool bigEndianLength}) {
  final total = ((bytes.length + 1 + 8 + 63) ~/ 64) * 64;
  final msg = Uint8List(total);
  msg.setRange(0, bytes.length, bytes);
  msg[bytes.length] = 0x80;
  final bitLength = bytes.length * 8;
  for (var i = 0; i < 8; i++) {
    final byte = (bitLength >> (i * 8)) & 0xFF;
    // MD5 writes the length little-endian, SHA-1 big-endian.
    msg[bigEndianLength ? total - 1 - i : ((total - 8) + i)] = byte;
  }
  return msg;
}

/// Lowercase hex MD5 (RFC 1321).
String md5Hex(List<int> bytes) {
  final msg = _padded(bytes, bigEndianLength: false);

  var a0 = 0x67452301, b0 = 0xefcdab89, c0 = 0x98badcfe, d0 = 0x10325476;
  // K[i] = floor(2^32 * |sin(i + 1)|), the RFC's own definition.
  final k = List<int>.generate(
    64,
    (i) => (math.sin(i + 1).abs() * 4294967296).floor() & 0xFFFFFFFF,
  );
  const shifts = [
    7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21,
  ];
  final m = List<int>.filled(16, 0);

  for (var off = 0; off < msg.length; off += 64) {
    for (var i = 0; i < 16; i++) {
      final j = off + i * 4;
      m[i] = msg[j] | (msg[j + 1] << 8) | (msg[j + 2] << 16) | (msg[j + 3] << 24);
    }
    var a = a0, b = b0, c = c0, d = d0;
    for (var i = 0; i < 64; i++) {
      int f, g;
      if (i < 16) {
        f = (b & c) | (~b & d);
        g = i;
      } else if (i < 32) {
        f = (d & b) | (~d & c);
        g = (5 * i + 1) % 16;
      } else if (i < 48) {
        f = b ^ c ^ d;
        g = (3 * i + 5) % 16;
      } else {
        f = c ^ (b | ~d);
        g = (7 * i) % 16;
      }
      final tmp = d;
      d = c;
      c = b;
      b = (b + _rotl((a + f + k[i] + m[g]) & 0xFFFFFFFF, shifts[(i ~/ 16) * 4 + i % 4])) &
          0xFFFFFFFF;
      a = tmp;
    }
    a0 = (a0 + a) & 0xFFFFFFFF;
    b0 = (b0 + b) & 0xFFFFFFFF;
    c0 = (c0 + c) & 0xFFFFFFFF;
    d0 = (d0 + d) & 0xFFFFFFFF;
  }
  // MD5 words are little-endian.
  final words = <int>[
    for (final w in [a0, b0, c0, d0])
      (w & 0xFF) << 24 |
          ((w >> 8) & 0xFF) << 16 |
          ((w >> 16) & 0xFF) << 8 |
          ((w >> 24) & 0xFF),
  ];
  return _hex(words);
}

/// Lowercase hex SHA-1 (FIPS 180-1).
String sha1Hex(List<int> bytes) {
  final msg = _padded(bytes, bigEndianLength: true);

  var h0 = 0x67452301, h1 = 0xEFCDAB89, h2 = 0x98BADCFE;
  var h3 = 0x10325476, h4 = 0xC3D2E1F0;
  final w = List<int>.filled(80, 0);

  for (var off = 0; off < msg.length; off += 64) {
    for (var i = 0; i < 16; i++) {
      final j = off + i * 4;
      w[i] = (msg[j] << 24) | (msg[j + 1] << 16) | (msg[j + 2] << 8) | msg[j + 3];
    }
    for (var i = 16; i < 80; i++) {
      w[i] = _rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
    }
    var a = h0, b = h1, c = h2, d = h3, e = h4;
    for (var i = 0; i < 80; i++) {
      int f, k;
      if (i < 20) {
        f = (b & c) | (~b & d);
        k = 0x5A827999;
      } else if (i < 40) {
        f = b ^ c ^ d;
        k = 0x6ED9EBA1;
      } else if (i < 60) {
        f = (b & c) | (b & d) | (c & d);
        k = 0x8F1BBCDC;
      } else {
        f = b ^ c ^ d;
        k = 0xCA62C1D6;
      }
      final tmp = (_rotl(a, 5) + f + e + k + w[i]) & 0xFFFFFFFF;
      e = d;
      d = c;
      c = _rotl(b, 30);
      b = a;
      a = tmp;
    }
    h0 = (h0 + a) & 0xFFFFFFFF;
    h1 = (h1 + b) & 0xFFFFFFFF;
    h2 = (h2 + c) & 0xFFFFFFFF;
    h3 = (h3 + d) & 0xFFFFFFFF;
    h4 = (h4 + e) & 0xFFFFFFFF;
  }
  return _hex([h0, h1, h2, h3, h4]);
}
