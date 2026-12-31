// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:ezcore/adapters/adapters.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('version probe', () {
    test('parses a labelled version', () {
      final p = parseProbeOutput(
        stdoutLines: ['Azahar emulator', 'version: 1.2.3'],
        exitCode: 0,
        minVersion: '1.0.0',
      );
      expect(p.status, AdapterStatus.ready);
      expect(p.version, '1.2.3');
    });

    test('normalises a leading v from tags', () {
      final p = parseProbeOutput(
        stdoutLines: ['v2.0.1'],
        exitCode: 0,
        minVersion: '1.0.0',
      );
      expect(p.version, '2.0.1');
      expect(p.status, AdapterStatus.ready);
    });

    test('non-zero exit is unknown, never ready', () {
      final p = parseProbeOutput(stdoutLines: ['error'], exitCode: 2);
      expect(p.status, AdapterStatus.unknown);
      expect(p.version, isNull);
    });

    test('garbage output is unknown', () {
      final p = parseProbeOutput(
        stdoutLines: ['no numbers here'],
        exitCode: 0,
      );
      expect(p.status, AdapterStatus.unknown);
    });

    test('below-minimum version is unsupported', () {
      final p = parseProbeOutput(
        stdoutLines: ['version: 0.9.0'],
        exitCode: 0,
        minVersion: '1.0.0',
      );
      expect(p.status, AdapterStatus.unsupportedVersion);
    });

    test('compares two-part and three-part dotted versions consistently', () {
      expect(versionAtLeast('2126.2.1', '2126.2'), isTrue);
      expect(versionAtLeast('2126.2', '2126.2.0'), isTrue);
      expect(versionAtLeast('2126.1.9', '2126.2'), isFalse);
      expect(versionAtLeast('not-a-version', '1.0.0'), isFalse);
    });

    test('runVersionProbe returns unknown when runner throws ProcessException', () async {
      final p = await runVersionProbe(
        executablePath: '/opt/missing/emu',
        arguments: const ['--version'],
        minVersion: '1.0.0',
        platform: AdapterPlatform.linux,
        runner: (exe, args) async {
          throw ProcessException(exe, args, 'No such file or directory', 2);
        },
      );
      expect(p.status, AdapterStatus.unknown);
      expect(p.version, isNull);
      expect(p.notes, isNotEmpty);
    });
  });
}
