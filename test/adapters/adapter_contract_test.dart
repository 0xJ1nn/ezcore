// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:ezcore/adapters/adapters.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_process.dart';

const _request = LaunchRequest(
  contentPath: '/games/starlight_drift.3ds',
  systemDir: '/user/firmware',
  saveDir: '/user/saves',
  configDir: '/ezcore/config/azahar',
);

void main() {
  group('adapter contract (fake emulator)', () {
    test('launch builds argv and drives pause/input/config/save', () async {
      final fake = FakeProcess();
      final adapter = ExternalAdapter(
        descriptor: azaharDescriptor,
        commandSpec: azaharCommandSpec,
        probeArguments: const ['--version'],
        versionPattern: RegExp(r'\d+'),
        processStarter: fake.starter,
      );
      final install = _FakeInstall(version: '2126.2');
      AdapterExit? observedExit;
      final session = await adapter.launch(
        install: install,
        request: _request,
        onExit: (exit) => observedExit = exit,
      );

      await session.pause(true);
      await session.sendInput(const InputEvent(0, AdapterButton.a, true));
      await session.applyConfig(const PerGameConfig(renderScale: 2.0));
      final state = await session.saveState();
      expect(String.fromCharCodes(state), 'fake-state');
      await session.loadState(state);
      await session.reset();
      await session.close();
      final exit = await session.waitForExit();

      expect(fake.launches.length, 1);
      expect(fake.launches.first, contains('/games/starlight_drift.3ds'));
      expect(fake.requests.first['op'], 'pause');
      expect(fake.requests.any((r) => r['op'] == 'input'), isTrue);
      expect(fake.requests.any((r) => r['op'] == 'saveState'), isTrue);
      expect(fake.requests.any((r) => r['op'] == 'close'), isTrue);
      expect(exit.outcome, SessionOutcome.clean);
      expect(observedExit?.outcome, SessionOutcome.clean);
    });

    test('a failed command raises an error', () async {
      final fake = FakeProcess(failCommands: {'pause'});
      final session = SupervisedAdapterSession(process: fake);
      await expectLater(
        () => session.pause(true),
        throwsA(isA<StateError>()),
      );
    });

    test('watchdog kills hung session and classifies exit as hung', () async {
      final fake = FakeProcess(hangCommands: {'pause'});
      final session = SupervisedAdapterSession(
        process: fake,
        watchdog: const Duration(milliseconds: 50),
      );
      await expectLater(
        () => session.pause(true),
        throwsA(isA<StateError>()),
      );
      final exit = await session.waitForExit();
      expect(exit.outcome, SessionOutcome.hung);
      expect(exit.watchdogAfter, const Duration(milliseconds: 50));
    });

    test('stderr tail is captured on crash exit', () async {
      final fake = FakeProcess(
        crashOnCommands: {'reset'},
        stderrLines: ['fatal: shader init failed'],
      );
      final session = SupervisedAdapterSession(process: fake);
      await expectLater(
        () => session.reset(),
        throwsA(isA<StateError>()),
      );
      final exit = await session.waitForExit();
      expect(exit.outcome, SessionOutcome.crashed);
      expect(exit.stderrTail, contains('fatal: shader init failed'));
    });

    test('registry picks the first ready adapter', () async {
      final fake = FakeProcess();
      final azahar = ExternalAdapter(
        descriptor: azaharDescriptor,
        commandSpec: azaharCommandSpec,
        probeArguments: const [],
        versionPattern: RegExp(r'\d+'),
        processStarter: fake.starter,
      );
      final registry = AdapterRegistry([azahar]);
      final picked = await registry.resolve(
        fileName: 'starlight_drift.3ds',
        platform: AdapterPlatform.macos,
        presence: {
          'azahar': {'firmware': true},
        },
        installs: (_) => [_FakeInstall(version: '2126.2')],
      );
      expect(picked?.descriptor.id, 'azahar');
    });

    test('registry returns null when firmware is missing', () async {
      final fake = FakeProcess();
      final azahar = ExternalAdapter(
        descriptor: azaharDescriptor,
        commandSpec: azaharCommandSpec,
        probeArguments: const [],
        versionPattern: RegExp(r'\d+'),
        processStarter: fake.starter,
      );
      final picked = await AdapterRegistry([azahar]).resolve(
        fileName: 'starlight_drift.3ds',
        platform: AdapterPlatform.macos,
        presence: {
          'azahar': {'firmware': false},
        },
        installs: (_) => [_FakeInstall(version: '2126.2')],
      );
      expect(picked, isNull);
    });
  });
}

class _FakeInstall implements AdapterInstallation {
  _FakeInstall({this.version = '1.0.0'});

  @override
  final String? version;

  @override
  String get executablePath => '/opt/fake/emulator';

  @override
  Future<AdapterProbe> probe() async => AdapterProbe(
    version: version,
    platform: AdapterPlatform.macos,
    status: AdapterStatus.ready,
  );
}
