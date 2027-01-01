// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';

import 'package:ezcore/adapters/adapters.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('adapter descriptors', () {
    test('azahar descriptor validates', () {
      expect(
        azaharDescriptor.validate(),
        isEmpty,
        reason: azaharDescriptor.validate().join('; '),
      );
      expect(azaharDescriptor.id, 'azahar');
      expect(azaharDescriptor.delivery, DeliveryMode.externalRequired);
    });

    test('eden descriptor validates and requires firmware and keys', () {
      expect(
        edenDescriptor.validate(),
        isEmpty,
        reason: edenDescriptor.validate().join('; '),
      );
      expect(
        edenDescriptor.userFiles.required.map((r) => r.category).toList(),
        ['firmware', 'keys'],
      );
    });

    test('wine and proton are separate PC compatibility tools', () {
      expect(protonDescriptor.delivery, DeliveryMode.system);
      expect(protonDescriptor.system, 'windows');
      expect(
        wineDescriptor.validate(),
        isEmpty,
        reason: wineDescriptor.validate().join('; '),
      );
      expect(
        protonDescriptor.validate(),
        isEmpty,
        reason: protonDescriptor.validate().join('; '),
      );
    });

    test('extension matching is case-insensitive', () {
      expect(azaharDescriptor.handlesExtension('STARLIGHT.3DS'), isTrue);
      expect(edenDescriptor.handlesExtension('cinder_spire.NSP'), isTrue);
    });

    test('all built-in descriptors carry a concrete licence string', () {
      for (final d in [
        azaharDescriptor,
        edenDescriptor,
        protonDescriptor,
        wineDescriptor,
      ]) {
        expect(d.license.trim(), isNotEmpty, reason: '${d.id} has licence');
      }
      expect(azaharDescriptor.license, 'GPL-3.0');
      expect(edenDescriptor.license, 'GPL-3.0-or-later');
    });

    test('eden Android is experimental with a documented reason', () {
      expect(
        edenDescriptor.platforms[AdapterPlatform.android],
        AdapterSupport.experimental,
      );
      expect(
        edenDescriptor.platformReasons[AdapterPlatform.android],
        isNotEmpty,
      );
    });

    test('unsupported platforms carry a reason', () {
      final errors = azaharDescriptor.validate();
      expect(errors, isEmpty, reason: errors.join('; '));
      expect(azaharDescriptor.platformReasons[AdapterPlatform.ios], isNotEmpty);
    });

    test('advisory compatibility advice defaults to unknown offline', () {
      final cache = {
        'proton': {'iron_mesa': 'runs', 'broken_demo': 'broken'},
      };
      expect(adviceFor('proton', 'iron_mesa', cache), CompatibilityAdvice.runs);
      expect(
        adviceFor('proton', 'broken_demo', cache),
        CompatibilityAdvice.broken,
      );
      expect(
        adviceFor('proton', 'unlisted_game', cache),
        CompatibilityAdvice.unknown,
      );
    });
  });

  group('JSON descriptor parsing and validation', () {
    const sampleManifestJson = '''
{
  "id": "aurora_emu",
  "name": "Aurora",
  "system": "handheld_x",
  "upstream": "https://example.org/aurora-emu",
  "license": "GPL-3.0-or-later",
  "delivery": "external-required",
  "extensions": [".aur", ".arc"],
  "platforms": {
    "windows": "supported",
    "linux": "supported",
    "macos": "experimental",
    "android": { "support": "unsupported", "reason": "No upstream Android build." },
    "ios": { "support": "unsupported", "reason": "No upstream iOS build." }
  },
  "capabilities": ["launch", "per-game-config", "save-states"],
  "user_files": {
    "firmware": { "required": true, "notes": "User-supplied system software." },
    "keys": { "required": false, "notes": "Optional user keys." }
  },
  "upstream_version": { "min": "1.2.0", "tested": "1.4.0" },
  "notes": ["User-supplied build only."],
  "command": {
    "tokens": ["{content}", "{configDir}", "{systemDir}", "{shader}"],
    "config_dir_flag": "--config",
    "system_dir_flag": "--system",
    "fullscreen_flag": "--fullscreen",
    "shader_flag": "--shader"
  },
  "probe": {
    "arguments": ["--version"],
    "version_pattern": "v?\\\\d+(?:\\\\.\\\\d+){1,3}"
  }
}
''';

    test('parses valid JSON manifest and round-trips through toJson', () {
      final raw = jsonDecode(sampleManifestJson) as Map<String, dynamic>;
      final descriptor = AdapterDescriptor.fromJson(raw);

      expect(descriptor.validate(), isEmpty);
      expect(descriptor.id, 'aurora_emu');
      expect(descriptor.system, 'handheld_x');
      expect(descriptor.delivery, DeliveryMode.externalRequired);
      expect(descriptor.extensions, {'.aur', '.arc'});
      expect(
        descriptor.platforms[AdapterPlatform.macos],
        AdapterSupport.experimental,
      );
      expect(
        descriptor.platforms[AdapterPlatform.ios],
        AdapterSupport.unsupported,
      );
      expect(
        descriptor.platformReasons[AdapterPlatform.ios],
        'No upstream iOS build.',
      );
      expect(descriptor.capabilities, {
        AdapterCapability.launch,
        AdapterCapability.perGameConfig,
        AdapterCapability.saveStates,
      });
      expect(
        descriptor.userFiles.required.map((r) => r.category).toList(),
        ['firmware'],
      );
      expect(descriptor.minUpstreamVersion, '1.2.0');
      expect(descriptor.testedUpstreamVersion, '1.4.0');

      final roundTripped = AdapterDescriptor.fromJson(descriptor.toJson());
      expect(roundTripped.validate(), isEmpty);
      expect(roundTripped.id, descriptor.id);
      expect(roundTripped.extensions, descriptor.extensions);
      expect(roundTripped.minUpstreamVersion, descriptor.minUpstreamVersion);
    });

    test('rejects invalid descriptor fields during validation', () {
      const invalid = AdapterDescriptor(
        id: 'Bad-Id!',
        name: '',
        system: '',
        extensions: {'no_dot'},
        platforms: {AdapterPlatform.ios: AdapterSupport.unsupported},
        capabilities: {},
        userFiles: UserFilePolicy([]),
        delivery: DeliveryMode.externalRequired,
        upstream: '',
        license: '',
        minUpstreamVersion: '2.0.0',
        testedUpstreamVersion: '1.5.0',
      );
      final errors = invalid.validate();
      expect(errors, isNotEmpty);
      expect(errors.any((e) => e.contains('id')), isTrue);
      expect(errors.any((e) => e.contains('extension')), isTrue);
      expect(errors.any((e) => e.contains('unsupported ios')), isTrue);
      expect(errors.any((e) => e.contains('testedUpstreamVersion')), isTrue);
    });

    test('ExternalAdapter.fromManifestJson throws FormatException on invalid manifest', () {
      final broken = <String, dynamic>{
        'id': 'INVALID ID',
        'name': 'Broken',
        'system': 'demo',
        'upstream': 'https://example.org/broken',
        'license': 'MIT',
        'delivery': 'external-required',
        'extensions': ['.rom'],
        'platforms': {'ios': 'unsupported'},
      };
      expect(
        () => ExternalAdapter.fromManifestJson(broken),
        throwsA(isA<FormatException>()),
      );
    });
  });
}
