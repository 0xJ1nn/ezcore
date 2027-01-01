// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';
import 'dart:io';

import 'package:ezcore/adapters/adapters.dart';
import 'package:ezcore/services/content_importer.dart';
import 'package:ezcore/services/external_runner_store.dart';
import 'package:ezcore/services/hash_verifier.dart';
import 'package:ezcore/services/local_data_dir.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_process.dart';

class _TestDataDir implements LocalDataDirProvider {
  _TestDataDir(this.path);
  final String path;

  @override
  Future<Directory> localDataDir() async => Directory(path);

  @override
  String localDataDirPath() => path;
}

const _customManifestJson = '''
{
  "id": "orbit_custom",
  "name": "Orbit Custom Runner",
  "system": "homebrew",
  "extensions": [".crom"],
  "platforms": {
    "linux": "supported",
    "windows": "supported",
    "macos": "experimental",
    "android": {"support": "unsupported", "reason": "Desktop binary only."},
    "ios": {"support": "unsupported", "reason": "Desktop binary only."}
  },
  "capabilities": ["launch"],
  "user_files": {
    "firmware": {
      "required": true,
      "notes": "User-supplied system image."
    }
  },
  "delivery": "external-required",
  "upstream": "https://example.invalid/orbit-custom",
  "license": "MIT",
  "upstream_version": {"min": "1.2.0", "tested": "1.4.0"},
  "command": {
    "tokens": ["{content}", "{configDir}"],
    "config_dir_flag": "--config"
  }
}
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late _TestDataDir dataDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('ezcore-ext-store-');
    dataDir = _TestDataDir(tempDir.path);
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('ExternalRunnerStore persistence & AppState integration', () {
    test('loads built-in adapters by default on AppState', () {
      final state = AppState.ephemeral();
      final ids = state.externalAdapters.registry.adapters
          .map((a) => a.descriptor.id)
          .toList();
      expect(ids, containsAll(['azahar', 'eden', 'proton', 'wine']));
    });

    test('persists executable, user-file paths, enabled flag, and custom JSON across reload',
        () async {
      final existingPaths = <String>{
        '/usr/local/bin/azahar',
        '/user/dumps/3ds-firmware',
        '/usr/local/bin/orbit-custom',
        '/user/dumps/custom-fw.bin',
      };
      final probe = FakeProbeRunner({
        '/usr/local/bin/azahar': const ProbeProcessResult(
          exitCode: 0,
          stdoutLines: ['Azahar 2126.3'],
          stderrLines: [],
        ),
        '/usr/local/bin/orbit-custom': const ProbeProcessResult(
          exitCode: 0,
          stdoutLines: ['Orbit Custom 1.4.0'],
          stderrLines: [],
        ),
      });

      ExternalRunnerStore makeStore() => ExternalRunnerStore(
        probeRunner: probe.call,
        pathExists: existingPaths.contains,
        platform: AdapterPlatform.linux,
      );

      final state1 = AppState(
        dirProvider: dataDir,
        externalRunners: makeStore(),
      );
      await state1.load();

      await state1.setExternalRunnerExecutable('azahar', '/usr/local/bin/azahar');
      await state1.setExternalRunnerUserFile(
        'azahar',
        'firmware',
        '/user/dumps/3ds-firmware',
      );
      await state1.setExternalRunnerEnabled('eden', false);
      final added = await state1.addCustomExternalAdapterJson(_customManifestJson);
      expect(added.descriptor.id, 'orbit_custom');
      await state1.setExternalRunnerExecutable(
        'orbit_custom',
        '/usr/local/bin/orbit-custom',
      );
      await state1.setExternalRunnerUserFile(
        'orbit_custom',
        'firmware',
        '/user/dumps/custom-fw.bin',
      );

      // Reload from disk in a fresh AppState instance.
      final state2 = AppState(
        dirProvider: dataDir,
        externalRunners: makeStore(),
      );
      await state2.load();

      final azaharConfig = state2.externalRunners.configFor('azahar');
      expect(azaharConfig.executablePath, '/usr/local/bin/azahar');
      expect(azaharConfig.userFilePaths['firmware'], '/user/dumps/3ds-firmware');
      expect(azaharConfig.enabled, isTrue);
      expect(state2.externalRunners.isEnabled('eden'), isFalse);
      expect(state2.externalRunners.isCustom('orbit_custom'), isTrue);

      final azaharReport = await state2.externalRunners.inspect('azahar');
      expect(azaharReport.ok, isTrue);
      expect(azaharReport.probe?.version, '2126.3');

      final customReports = await state2.externalRunners.inspectForContent(
        '/games/amber_relay.crom',
      );
      expect(customReports, hasLength(1));
      expect(customReports.single.descriptor.id, 'orbit_custom');
      expect(customReports.single.ok, isTrue);

      // Clearing paths and removing custom adapter persists cleanly.
      await state2.setExternalRunnerExecutable('azahar', null);
      await state2.setExternalRunnerUserFile('azahar', 'firmware', null);
      expect(await state2.removeCustomExternalAdapter('orbit_custom'), isTrue);
      expect(await state2.removeCustomExternalAdapter('azahar'), isFalse);

      final state3 = AppState(
        dirProvider: dataDir,
        externalRunners: makeStore(),
      );
      await state3.load();
      expect(state3.externalRunners.configFor('azahar').executablePath, isNull);
      expect(state3.externalRunners.configFor('azahar').userFilePaths, isEmpty);
      expect(state3.externalAdapters.registry.byId('orbit_custom'), isNull);
      expect(state3.externalAdapters.registry.byId('azahar'), isNotNull);
    });

    test('rejects invalid custom JSON and built-in id overrides without mutating state',
        () async {
      final state = AppState.ephemeral();
      final beforeCount = state.externalAdapters.registry.adapters.length;

      expect(
        () => state.addCustomExternalAdapterJson('{not valid json'),
        throwsFormatException,
      );
      expect(
        () => state.addCustomExternalAdapterJson(
          jsonEncode({'id': 'bad-id!', 'name': ''}),
        ),
        throwsFormatException,
      );
      expect(
        () => state.addCustomExternalAdapterJson(
          _customManifestJson.replaceFirst('"orbit_custom"', '"azahar"'),
        ),
        throwsFormatException,
      );

      expect(state.externalAdapters.registry.adapters.length, beforeCount);
    });

    test('ContentImporter accepts external adapter content without touching libretro holds',
        () async {
      final romFile = File('${tempDir.path}/Starlight Drift.3ds')
        ..writeAsBytesSync(List<int>.generate(1024, (i) => (i * 7) & 0xFF));
      final store = ExternalRunnerStore(platform: AdapterPlatform.linux);
      final importer = ContentImporter(const DartHashVerifier());

      final result = await importer.importFile(
        romFile.path,
        knownShas: {},
        catalog: const {},
        externalAdapters: store.importableDescriptors(),
      );
      expect(result.isSuccess, isTrue, reason: result.skippedReason ?? result.error);
      expect(result.game?.system, '3ds');
      expect(result.game?.coreId, isEmpty);
      expect(result.game?.title, 'Starlight Drift');
    });
  });
}
