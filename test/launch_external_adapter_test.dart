// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:ezcore/adapters/adapters.dart';
import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/screens/launch.dart';
import 'package:ezcore/screens/settings_screen.dart';
import 'package:ezcore/services/external_runner_store.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/theme/tokens.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'adapters/fake_process.dart';

void main() {
  const game3ds = GameEntry(
    id: 'starlight-drift',
    title: 'Starlight Drift',
    system: '3ds',
    extension: '3ds',
    coreId: '',
    filePath: '/games/Starlight Drift.3ds',
  );

  const gameSwitch = GameEntry(
    id: 'cinder-trail',
    title: 'Cinder Trail',
    system: 'switch',
    extension: 'nsp',
    coreId: '',
    filePath: '/games/Cinder Trail.nsp',
  );

  Future<BuildContext> pumpHost(
    WidgetTester tester, {
    Size size = const Size(1280, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              ctx = context;
              return const Center(child: Text('Library Root'));
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return ctx;
  }

  testWidgets('launches ready external adapter via ExternalSessionBackend and returns cleanly on close',
      (tester) async {
    final process = FakeProcess();
    final probe = FakeProbeRunner({
      '/usr/local/bin/azahar': const ProbeProcessResult(
        exitCode: 0,
        stdoutLines: ['Azahar 2126.3'],
        stderrLines: [],
      ),
    });
    final store = ExternalRunnerStore(
      processStarter: process.starter,
      probeRunner: probe.call,
      pathExists: {'/usr/local/bin/azahar', '/user/3ds/fw'}.contains,
      platform: AdapterPlatform.linux,
    );
    final state = AppState.ephemeral(externalRunners: store)..games = [game3ds];
    await state.setExternalRunnerExecutable('azahar', '/usr/local/bin/azahar');
    await state.setExternalRunnerUserFile('azahar', 'firmware', '/user/3ds/fw');

    final ctx = await pumpHost(tester);
    final launchFuture = launchGame(ctx, state, game3ds);
    await tester.pumpAndSettle();

    expect(process.launches, hasLength(1));
    expect(process.launches.single.first, '/usr/local/bin/azahar');
    expect(process.launches.single, contains('/games/Starlight Drift.3ds'));
    expect(find.text('Starlight Drift'), findsOneWidget);
    expect(find.textContaining('Azahar'), findsWidgets);

    // Close cleanly -> returns smoothly to the library with no crash dialog.
    await process.closeStdin();
    await tester.pumpAndSettle();
    await launchFuture;

    expect(find.text('Library Root'), findsOneWidget);
    expect(find.textContaining('stopped unexpectedly'), findsNothing);
    expect(state.games.single.lastPlayedMs, greaterThan(0));
  });

  testWidgets('reports classified crash exit and returns smoothly to library',
      (tester) async {
    final process = FakeProcess(
      crashExitCode: -11,
      stderrLines: const ['graphics backend fault'],
    );
    final probe = FakeProbeRunner({
      '/usr/local/bin/azahar': const ProbeProcessResult(
        exitCode: 0,
        stdoutLines: ['Azahar 2126.3'],
        stderrLines: [],
      ),
    });
    final store = ExternalRunnerStore(
      processStarter: process.starter,
      probeRunner: probe.call,
      pathExists: {'/usr/local/bin/azahar', '/user/3ds/fw'}.contains,
      platform: AdapterPlatform.linux,
    );
    final state = AppState.ephemeral(externalRunners: store)..games = [game3ds];
    await state.setExternalRunnerExecutable('azahar', '/usr/local/bin/azahar');
    await state.setExternalRunnerUserFile('azahar', 'firmware', '/user/3ds/fw');

    final ctx = await pumpHost(tester);
    final launchFuture = launchGame(ctx, state, game3ds);
    await tester.pumpAndSettle();

    process.simulateCrash(-11);
    await tester.pumpAndSettle();

    expect(find.text('Starlight Drift stopped unexpectedly'), findsOneWidget);
    expect(find.textContaining('-11'), findsOneWidget);
    expect(find.textContaining('ezCORE is fine'), findsOneWidget);

    await tester.tap(find.text('Back to library'));
    await tester.pumpAndSettle();
    await launchFuture;

    expect(find.text('Library Root'), findsOneWidget);
  });

  testWidgets('not-ready adapter shows one clear dialog listing requirements and opens External runners',
      (tester) async {
    final store = ExternalRunnerStore(
      pathExists: (_) => false,
      platform: AdapterPlatform.linux,
    );
    final state = AppState.ephemeral(externalRunners: store)..games = [gameSwitch];
    var openedSettings = false;

    final ctx = await pumpHost(tester);
    final launchFuture = launchGame(
      ctx,
      state,
      gameSwitch,
      onOpenExternalRunners: () => openedSettings = true,
    );
    await tester.pumpAndSettle();

    expect(find.text('Eden setup needed'), findsOneWidget);
    expect(find.textContaining('executable'), findsWidgets);
    expect(find.textContaining('firmware'), findsWidgets);
    expect(find.textContaining('keys'), findsWidgets);
    expect(find.text('Open External runners'), findsOneWidget);

    await tester.tap(find.text('Open External runners'));
    await tester.pumpAndSettle();
    await launchFuture;

    expect(openedSettings, isTrue);
  });

  testWidgets('not-ready dialog opens SettingsScreen on External runners tab when callback omitted',
      (tester) async {
    final probe = FakeProbeRunner({
      '/usr/local/bin/azahar': const ProbeProcessResult(
        exitCode: 0,
        stdoutLines: ['Azahar 2120.0'],
        stderrLines: [],
      ),
    });
    final store = ExternalRunnerStore(
      probeRunner: probe.call,
      pathExists: {'/usr/local/bin/azahar', '/user/3ds/fw'}.contains,
      platform: AdapterPlatform.linux,
    );
    final state = AppState.ephemeral(externalRunners: store)..games = [game3ds];
    await state.setExternalRunnerExecutable('azahar', '/usr/local/bin/azahar');
    await state.setExternalRunnerUserFile('azahar', 'firmware', '/user/3ds/fw');

    final ctx = await pumpHost(tester);
    final launchFuture = launchGame(ctx, state, game3ds);
    await tester.pumpAndSettle();

    expect(find.text('Azahar setup needed'), findsOneWidget);
    expect(find.textContaining('2120.0'), findsOneWidget);
    expect(find.textContaining('2126.2'), findsOneWidget);

    await tester.tap(find.text('Open External runners'));
    await tester.pumpAndSettle();

    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.text('Azahar'), findsOneWidget);

    Navigator.of(tester.element(find.byType(SettingsScreen))).pop();
    await tester.pumpAndSettle();
    await launchFuture;
  });

  testWidgets('unsupported platform reports plain-language reason', (tester) async {
    final store = ExternalRunnerStore(
      pathExists: (_) => false,
      platform: AdapterPlatform.ios,
    );
    final state = AppState.ephemeral(externalRunners: store)..games = [game3ds];

    final ctx = await pumpHost(tester);
    final launchFuture = launchGame(ctx, state, game3ds);
    await tester.pumpAndSettle();

    expect(find.textContaining('not available'), findsWidgets);
    expect(find.textContaining('No standalone upstream iOS build'), findsOneWidget);

    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    await launchFuture;
  });

  testWidgets('disabled runner shows disabled notice and opens External runners',
      (tester) async {
    final store = ExternalRunnerStore(
      pathExists: {'/usr/local/bin/azahar', '/user/3ds/fw'}.contains,
      platform: AdapterPlatform.linux,
    );
    final state = AppState.ephemeral(externalRunners: store)..games = [game3ds];
    await state.setExternalRunnerExecutable('azahar', '/usr/local/bin/azahar');
    await state.setExternalRunnerUserFile('azahar', 'firmware', '/user/3ds/fw');
    await state.setExternalRunnerEnabled('azahar', false);

    var opened = false;
    final ctx = await pumpHost(tester);
    final launchFuture = launchGame(
      ctx,
      state,
      game3ds,
      onOpenExternalRunners: () => opened = true,
    );
    await tester.pumpAndSettle();

    expect(find.text('Azahar is disabled'), findsOneWidget);
    await tester.tap(find.text('Open External runners'));
    await tester.pumpAndSettle();
    await launchFuture;
    expect(opened, isTrue);
  });

  testWidgets('launches custom JSON adapter and routes Windows PC games past DOS core',
      (tester) async {
    final process = FakeProcess();
    final probe = FakeProbeRunner({
      '/usr/local/bin/proton': const ProbeProcessResult(
        exitCode: 0,
        stdoutLines: ['Proton 9.0'],
        stderrLines: [],
      ),
    });
    final store = ExternalRunnerStore(
      processStarter: process.starter,
      probeRunner: probe.call,
      pathExists: {'/usr/local/bin/proton'}.contains,
      platform: AdapterPlatform.linux,
    );
    final state = AppState.ephemeral(externalRunners: store);
    // Even with a DOS core installed claiming .exe, a Windows PC game launches
    // through the configured Proton external adapter.
    state.registry.loadCatalog({
      'realmode':
          '{"id":"realmode","name":"RealMode","version":"1","license":"GPL-2.0",'
          '"systems":["dos"],"extensions":["exe","bat"],"delivery":{},"artifacts":{}}',
    });
    state.registry.install(
      state.registry.catalog.single,
      expectedSha256: 'fixture',
    );
    const pcGame = GameEntry(
      id: 'amber-relay',
      title: 'Amber Relay',
      system: 'pc',
      extension: 'exe',
      coreId: '',
      filePath: '/games/Amber Relay.exe',
    );
    state.games = [pcGame];
    await state.setExternalRunnerExecutable('proton', '/usr/local/bin/proton');

    final ctx = await pumpHost(tester);
    final launchFuture = launchGame(ctx, state, pcGame);
    await tester.pumpAndSettle();

    expect(process.launches, hasLength(1));
    expect(process.launches.single.first, '/usr/local/bin/proton');
    expect(process.launches.single, contains('/games/Amber Relay.exe'));

    await tester.tap(find.text('Stop session'));
    await tester.pumpAndSettle();
    await launchFuture;
    expect(find.text('Library Root'), findsOneWidget);
  });
}
