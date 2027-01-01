// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:ezcore/adapters/adapters.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('readiness checks', () {
    test('ready when firmware present on a supported platform', () {
      final r = checkReadiness(
        descriptor: azaharDescriptor,
        platform: AdapterPlatform.macos,
        userFilePresence: {'firmware': true},
      );
      expect(r.ok, isTrue, reason: r.missing.join(','));
    });

    test('missing keys are reported by category', () {
      final r = checkReadiness(
        descriptor: edenDescriptor,
        platform: AdapterPlatform.linux,
        userFilePresence: {'firmware': true, 'keys': false},
      );
      expect(r.ok, isFalse);
      expect(r.missing, contains('keys'));
    });

    test('missing firmware is reported', () {
      final r = checkReadiness(
        descriptor: azaharDescriptor,
        platform: AdapterPlatform.windows,
        userFilePresence: {'firmware': false},
      );
      expect(r.missing, contains('firmware'));
    });

    test('unsupported platform gives a reason and is not ready', () {
      final r = checkReadiness(
        descriptor: edenDescriptor,
        platform: AdapterPlatform.ios,
        userFilePresence: {'firmware': true, 'keys': true},
      );
      expect(r.ok, isFalse);
      expect(
        r.warnings.any((w) => w.contains('unsupported')),
        isTrue,
        reason: r.warnings.join(';'),
      );
    });

    test('experimental platform warns but can be ready', () {
      final r = checkReadiness(
        descriptor: edenDescriptor,
        platform: AdapterPlatform.macos,
        userFilePresence: {'firmware': true, 'keys': true},
      );
      expect(
        r.warnings.any((w) => w.contains('experimental')),
        isTrue,
        reason: r.warnings.join(';'),
      );
      expect(r.ok, isTrue);
    });
  });
}
