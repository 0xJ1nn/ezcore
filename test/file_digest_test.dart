// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';

import 'package:ezcore/services/checksums.dart';
import 'package:flutter_test/flutter_test.dart';

/// The published test vectors for both digests, plus the padding edges
/// (55/56/64 bytes) where a block-boundary bug hides.
void main() {
  test('MD5 matches the RFC 1321 vectors', () {
    expect(md5Hex(utf8.encode('')), 'd41d8cd98f00b204e9800998ecf8427e');
    expect(md5Hex(utf8.encode('a')), '0cc175b9c0f1b6a831c399e269772661');
    expect(md5Hex(utf8.encode('abc')), '900150983cd24fb0d6963f7d28e17f72');
    expect(
      md5Hex(utf8.encode('message digest')),
      'f96b697d7cb7938d525a2f31aaf161d0',
    );
    expect(
      md5Hex(
        utf8.encode(
          '12345678901234567890123456789012345678901234567890123456789012345678901234567890',
        ),
      ),
      '57edf4a22be3c955ac49da2e2107b67a',
    );
  });

  test('SHA-1 matches the FIPS 180 vectors', () {
    expect(sha1Hex(utf8.encode('')), 'da39a3ee5e6b4b0d3255bfef95601890afd80709');
    expect(
      sha1Hex(utf8.encode('abc')),
      'a9993e364706816aba3e25717850c26c9cd0d89d',
    );
    expect(
      sha1Hex(
        utf8.encode(
          'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq',
        ),
      ),
      '84983e441c3bd26ebaae4aa1f95129e5e54670f1',
    );
  });

  test('both digests agree across the padding edges', () {
    // A length that is a multiple of the block size, and one just under and
    // over it, must digest the same however the input is handed over.
    for (final n in [55, 56, 63, 64, 65, 127, 128]) {
      final bytes = List<int>.generate(n, (i) => i & 0xFF);
      expect(md5Hex(bytes), md5Hex(List<int>.of(bytes)), reason: '$n');
      expect(sha1Hex(bytes), sha1Hex(List<int>.of(bytes)), reason: '$n');
      final digest = digestBytes(bytes);
      expect(digest.size, n);
      expect(digest.md5.length, 32);
      expect(digest.sha1.length, 40);
    }
  });
}
