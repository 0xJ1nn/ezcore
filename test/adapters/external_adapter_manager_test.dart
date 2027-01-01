// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:ezcore/adapters/adapters.dart';
import 'package:ezcore/emu/external_session_backend.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_process.dart';

void main() {
  group('ExternalAdapterManager readiness & probe lifecycle', () {
    test('reports missingExecutable when no path is configured or missing on disk', () async {
      final fake = FakeProcess();
      final manager = ExternalAdapterManager(
        registry: AdapterRegistry([
          createAzaharAdapter(processStarter: fake.starter),
        ]),
        pathExists: (_) => false,
      );

      final unconfigured = await manager.inspect(
        'azahar',
        platform: AdapterPlatform.linux,
      );
      expect(unconfigured.ok, isFalse);
      expect(unconfigured.issues, contains(ReadinessIssueKind.missingExecutable));

      manager.configure(
        'azahar',
        const ExternalAdapterConfig(
          executablePath: '/opt/azahar/missing',
          userFilePaths: {'firmware': '/user/3ds/sys'},
        ),
      );
      final missingExe = await manager.inspect(
        'azahar',
        platform: AdapterPlatform.linux,
      );
      expect(missingExe.ok, isFalse);
      expect(missingExe.issues, contains(ReadinessIssueKind.missingExecutable));
      expect(missingExe.missingUserFiles, contains('firmware'));
    });

    test('reports unsupportedVersion when probed version is below minimum', () async {
      final fake = FakeProcess();
      final probeRunner = FakeProbeRunner({
        '/opt/azahar/azahar': const ProbeProcessResult(
          exitCode: 0,
          stdoutLines: ['Azahar version: 2000.1'],
        ),
      });
      final manager = ExternalAdapterManager(
        registry: AdapterRegistry([
          createAzaharAdapter(
            processStarter: fake.starter,
            probeRunner: probeRunner.call,
          ),
        ]),
        pathExists: (p) =>
            p == '/opt/azahar/azahar' || p == '/user/3ds/firmware_dir',
      );
      manager.configure(
        'azahar',
        const ExternalAdapterConfig(
          executablePath: '/opt/azahar/azahar',
          userFilePaths: {'firmware': '/user/3ds/firmware_dir'},
        ),
      );

      final report = await manager.inspect(
        'azahar',
        platform: AdapterPlatform.linux,
      );
      expect(report.ok, isFalse);
      expect(report.probe?.status, AdapterStatus.unsupportedVersion);
      expect(report.issues, contains(ReadinessIssueKind.unsupportedVersion));
    });

    test('reports missing user files by category without reading file bytes', () async {
      final fake = FakeProcess();
      final probeRunner = FakeProbeRunner({
        '/opt/eden/eden': const ProbeProcessResult(
          exitCode: 0,
          stdoutLines: ['Eden v0.2.5'],
        ),
      });
      final checkedPaths = <String>[];
      final manager = ExternalAdapterManager(
        registry: AdapterRegistry([
          createEdenAdapter(
            processStarter: fake.starter,
            probeRunner: probeRunner.call,
          ),
        ]),
        pathExists: (p) {
          checkedPaths.add(p);
          return p == '/opt/eden/eden' || p == '/user/switch/fw';
        },
      );
      manager.configure(
        'eden',
        const ExternalAdapterConfig(
          executablePath: '/opt/eden/eden',
          userFilePaths: {
            'firmware': '/user/switch/fw',
            'keys': '/user/switch/missing_keys',
          },
        ),
      );

      final report = await manager.inspect(
        'eden',
        platform: AdapterPlatform.linux,
      );
      expect(report.ok, isFalse);
      expect(report.missingUserFiles, ['keys']);
      expect(report.issues, contains(ReadinessIssueKind.missingUserFiles));
      expect(report.warnings.any((w) => w.contains('missing_keys')), isFalse);
      expect(checkedPaths, contains('/user/switch/missing_keys'));
    });

    test('experimental platform warns but remains launchable when ready', () async {
      final fake = FakeProcess();
      final probeRunner = FakeProbeRunner({
        '/opt/eden/eden': const ProbeProcessResult(
          exitCode: 0,
          stdoutLines: ['Eden 0.3.0'],
        ),
      });
      final manager = ExternalAdapterManager(
        registry: AdapterRegistry([
          createEdenAdapter(
            processStarter: fake.starter,
            probeRunner: probeRunner.call,
          ),
        ]),
        pathExists: (_) => true,
      );
      manager.configure(
        'eden',
        const ExternalAdapterConfig(
          executablePath: '/opt/eden/eden',
          userFilePaths: {
            'firmware': '/user/switch/fw',
            'keys': '/user/switch/keys',
          },
        ),
      );

      final report = await manager.inspect(
        'eden',
        platform: AdapterPlatform.macos,
      );
      expect(report.ok, isTrue);
      expect(report.isExperimental, isTrue);
      expect(report.issues, contains(ReadinessIssueKind.experimentalPlatform));
    });

    test('loads custom external adapter from JSON manifest and resolves games', () async {
      final fake = FakeProcess();
      final probeRunner = FakeProbeRunner({
        '/opt/aurora/aurora': const ProbeProcessResult(
          exitCode: 0,
          stdoutLines: ['Aurora version: 2.1.0'],
        ),
      });
      final registry = AdapterRegistry([]);
      final manager = ExternalAdapterManager(
        registry: registry,
        pathExists: (_) => true,
      );

      const customManifest = '''
{
  "id": "aurora_emu",
  "name": "Aurora",
  "system": "handheld_x",
  "upstream": "https://example.org/aurora",
  "license": "GPL-3.0-or-later",
  "delivery": "external-required",
  "extensions": [".aur"],
  "platforms": {
    "linux": "supported",
    "windows": "supported",
    "macos": "supported",
    "android": { "support": "unsupported", "reason": "Desktop only." },
    "ios": { "support": "unsupported", "reason": "Desktop only." }
  },
  "capabilities": ["launch", "per-game-config"],
  "user_files": {},
  "upstream_version": { "min": "2.0.0" },
  "command": {
    "tokens": ["{content}", "{configDir}"],
    "config_dir_flag": "--cfg",
    "fullscreen_flag": "--full"
  }
}
''';

      manager.registerAdapterJson(
        customManifest,
        processStarter: fake.starter,
        probeRunner: probeRunner.call,
      );
      manager.configure(
        'aurora_emu',
        const ExternalAdapterConfig(executablePath: '/opt/aurora/aurora'),
      );

      final resolved = await manager.resolveReady(
        fileName: 'veridian_quest.aur',
        platform: AdapterPlatform.linux,
      );
      expect(resolved?.descriptor.id, 'aurora_emu');

      final session = await manager.launch(
        adapterId: 'aurora_emu',
        platform: AdapterPlatform.linux,
        request: const LaunchRequest(
          contentPath: '/games/veridian_quest.aur',
          systemDir: '/user/sys',
          saveDir: '/user/saves',
          configDir: '/ezcore/config/aurora',
        ),
      );
      await session.close();
      expect(fake.launches.single, [
        '/opt/aurora/aurora',
        '/games/veridian_quest.aur',
        '--cfg',
        '/ezcore/config/aurora',
        '--full',
      ]);
    });
  });

  group('ExternalSessionBackend seam', () {
    test('refuses to open when adapter readiness fails', () async {
      final fake = FakeProcess();
      final manager = ExternalAdapterManager(
        registry: AdapterRegistry([
          createAzaharAdapter(processStarter: fake.starter),
        ]),
        pathExists: (_) => false,
      );
      final backend = ExternalSessionBackend(manager: manager);

      await expectLater(
        () => backend.open(
          adapterId: 'azahar',
          platform: AdapterPlatform.linux,
          request: const LaunchRequest(
            contentPath: '/games/starlight_drift.3ds',
            systemDir: '/user/fw',
            saveDir: '/user/saves',
            configDir: '/ezcore/config/azahar',
          ),
        ),
        throwsA(isA<ExternalAdapterNotReadyException>()),
      );
      expect(backend.state, ExternalSessionState.idle);
    });

    test('drives lifecycle cleanly and classifies clean exit', () async {
      final fake = FakeProcess();
      final probeRunner = FakeProbeRunner({
        '/opt/azahar/azahar': const ProbeProcessResult(
          exitCode: 0,
          stdoutLines: ['Azahar 2126.3'],
        ),
      });
      final manager = ExternalAdapterManager(
        registry: AdapterRegistry([
          createAzaharAdapter(
            processStarter: fake.starter,
            probeRunner: probeRunner.call,
          ),
        ]),
        pathExists: (_) => true,
      );
      manager.configure(
        'azahar',
        const ExternalAdapterConfig(
          executablePath: '/opt/azahar/azahar',
          userFilePaths: {'firmware': '/user/3ds/fw'},
        ),
      );

      final backend = ExternalSessionBackend(manager: manager);
      await backend.open(
        adapterId: 'azahar',
        platform: AdapterPlatform.linux,
        request: const LaunchRequest(
          contentPath: '/games/starlight_drift.3ds',
          systemDir: '/user/3ds/fw',
          saveDir: '/user/saves',
          configDir: '/ezcore/config/azahar',
        ),
      );
      expect(backend.state, ExternalSessionState.running);

      await backend.pause(true);
      expect(backend.state, ExternalSessionState.paused);
      await backend.pause(false);
      expect(backend.state, ExternalSessionState.running);

      await backend.sendInput(const InputEvent(0, AdapterButton.a, true));
      final bytes = await backend.saveState();
      await backend.loadState(bytes);
      await backend.reset();
      await backend.close();

      final exit = await backend.waitForExit();
      expect(exit.outcome, SessionOutcome.clean);
      expect(backend.state, ExternalSessionState.ended);
      expect(backend.lastExit?.outcome, SessionOutcome.clean);
    });

    test('reports crashed child via ExternalSessionEndedException', () async {
      final fake = FakeProcess(
        crashOnCommands: {'reset'},
        stderrLines: ['segmentation fault in guest GPU'],
      );
      final probeRunner = FakeProbeRunner({
        '/opt/azahar/azahar': const ProbeProcessResult(
          exitCode: 0,
          stdoutLines: ['Azahar 2126.3'],
        ),
      });
      final manager = ExternalAdapterManager(
        registry: AdapterRegistry([
          createAzaharAdapter(
            processStarter: fake.starter,
            probeRunner: probeRunner.call,
          ),
        ]),
        pathExists: (_) => true,
      );
      manager.configure(
        'azahar',
        const ExternalAdapterConfig(
          executablePath: '/opt/azahar/azahar',
          userFilePaths: {'firmware': '/user/3ds/fw'},
        ),
      );

      final backend = ExternalSessionBackend(manager: manager);
      await backend.open(
        adapterId: 'azahar',
        platform: AdapterPlatform.linux,
        request: const LaunchRequest(
          contentPath: '/games/starlight_drift.3ds',
          systemDir: '/user/3ds/fw',
          saveDir: '/user/saves',
          configDir: '/ezcore/config/azahar',
        ),
      );

      await expectLater(
        () => backend.reset(),
        throwsA(
          isA<ExternalSessionEndedException>()
              .having((e) => e.classification.outcome, 'outcome', SessionOutcome.crashed)
              .having((e) => e.stderrTail, 'stderrTail', contains('segmentation fault')),
        ),
      );
      expect(backend.state, ExternalSessionState.ended);
      expect(backend.lastExit?.outcome, SessionOutcome.crashed);
    });

    test('reports hung child via ExternalSessionEndedException', () async {
      final fake = FakeProcess(hangCommands: {'pause'});
      final probeRunner = FakeProbeRunner({
        '/opt/azahar/azahar': const ProbeProcessResult(
          exitCode: 0,
          stdoutLines: ['Azahar 2126.3'],
        ),
      });
      final manager = ExternalAdapterManager(
        registry: AdapterRegistry([
          createAzaharAdapter(
            processStarter: fake.starter,
            probeRunner: probeRunner.call,
            watchdog: const Duration(milliseconds: 50),
          ),
        ]),
        pathExists: (_) => true,
      );
      manager.configure(
        'azahar',
        const ExternalAdapterConfig(
          executablePath: '/opt/azahar/azahar',
          userFilePaths: {'firmware': '/user/3ds/fw'},
        ),
      );

      final backend = ExternalSessionBackend(manager: manager);
      await backend.open(
        adapterId: 'azahar',
        platform: AdapterPlatform.linux,
        request: const LaunchRequest(
          contentPath: '/games/starlight_drift.3ds',
          systemDir: '/user/3ds/fw',
          saveDir: '/user/saves',
          configDir: '/ezcore/config/azahar',
        ),
      );

      await expectLater(
        () => backend.pause(true),
        throwsA(
          isA<ExternalSessionEndedException>().having(
            (e) => e.classification.outcome,
            'outcome',
            SessionOutcome.hung,
          ),
        ),
      );
      expect(backend.state, ExternalSessionState.ended);
      expect(backend.lastExit?.outcome, SessionOutcome.hung);
    });

    test('withBuiltIns registers azahar, eden, proton, and wine and inspects candidates', () async {
      final fake = FakeProcess();
      final registry = AdapterRegistry.withBuiltIns(
        processStarter: fake.starter,
      );
      expect(
        registry.adapters.map((a) => a.descriptor.id).toSet(),
        {'azahar', 'eden', 'proton', 'wine'},
      );
      for (final adapter in registry.adapters) {
        expect(adapter.descriptor.validate(), isEmpty);
      }

      final manager = ExternalAdapterManager(
        registry: registry,
        pathExists: (_) => false,
      );
      final reports = await manager.inspectForContent(
        'iron_mesa.exe',
        platform: AdapterPlatform.linux,
      );
      expect(reports.map((r) => r.descriptor.id).toSet(), {'proton', 'wine'});
      expect(
        reports.every(
          (r) => r.issues.contains(ReadinessIssueKind.missingExecutable),
        ),
        isTrue,
      );
    });
  });
}
