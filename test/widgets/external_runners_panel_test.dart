// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:ezcore/adapters/adapters.dart';
import 'package:ezcore/screens/settings_screen.dart';
import 'package:ezcore/services/external_runner_store.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:ezcore/widgets/external_runners_panel.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../adapters/fake_process.dart';

const _validCustomJson = '''
{
  "id": "skyline_custom",
  "name": "Skyline Custom",
  "system": "homebrew",
  "extensions": [".srom"],
  "platforms": {
    "linux": "supported",
    "windows": "supported",
    "macos": "supported",
    "android": {"support": "unsupported", "reason": "Desktop build only."},
    "ios": {"support": "unsupported", "reason": "Desktop build only."}
  },
  "capabilities": ["launch"],
  "user_files": {},
  "delivery": "external-required",
  "upstream": "https://example.invalid/skyline-custom",
  "license": "Apache-2.0",
  "upstream_version": {"min": "2.0.0"}
}
''';

void main() {
  Future<void> pumpPanel(
    WidgetTester tester,
    AppState state, {
    Future<String?> Function(AdapterDescriptor)? pickExecutable,
    Future<String?> Function(AdapterDescriptor, UserFileRequirement)? pickUserFile,
    Future<String?> Function(AdapterDescriptor, UserFileRequirement)? pickUserFolder,
    Future<String?> Function()? pickDescriptorJson,
    Size size = const Size(1280, 900),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ExternalRunnersPanel(
              state: state,
              pickExecutable: pickExecutable,
              pickUserFile: pickUserFile,
              pickUserFolder: pickUserFolder,
              pickDescriptorJson: pickDescriptorJson,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('SettingsScreen exposes External runners tab cleanly', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final state = AppState.ephemeral(
      externalRunners: ExternalRunnerStore(platform: AdapterPlatform.linux),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: SettingsScreen(
            state: state,
            initialTab: externalRunnersSettingsTab,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(externalRunnersSettingsTab), findsWidgets);
    expect(find.text('Azahar'), findsOneWidget);
    expect(find.text('Eden'), findsOneWidget);
    expect(find.text('Proton'), findsOneWidget);
    expect(find.text('Wine'), findsOneWidget);
    expect(find.textContaining('GPL-3.0'), findsWidgets);
  });

  testWidgets('shows unsupported platform reason clearly without misleading controls',
      (tester) async {
    final state = AppState.ephemeral(
      externalRunners: ExternalRunnerStore(platform: AdapterPlatform.ios),
    );
    await pumpPanel(tester, state);

    expect(find.text('Azahar'), findsOneWidget);
    expect(find.textContaining('Not supported on iOS'), findsWidgets);
    expect(
      find.textContaining('No standalone upstream iOS build'),
      findsOneWidget,
    );
    expect(find.text('Choose executable'), findsNothing);
  });

  testWidgets('configures executable and firmware paths and reports readiness states',
      (tester) async {
    final existing = <String>{};
    var azaharVersion = '2125.0';
    final probe = FakeProbeRunner({});
    Future<ProbeProcessResult> runner(String exe, List<String> args) async {
      probe.calls.add([exe, ...args]);
      return ProbeProcessResult(
        exitCode: 0,
        stdoutLines: ['Azahar $azaharVersion'],
        stderrLines: const [],
      );
    }

    final store = ExternalRunnerStore(
      probeRunner: runner,
      pathExists: existing.contains,
      platform: AdapterPlatform.linux,
    );
    final state = AppState.ephemeral(externalRunners: store);

    await pumpPanel(
      tester,
      state,
      pickExecutable: (d) async =>
          d.id == 'azahar' ? '/opt/azahar/azahar' : null,
      pickUserFile: (d, req) async =>
          d.id == 'azahar' && req.category == 'firmware'
          ? '/user/3ds/system.bin'
          : null,
    );

    final azaharCard = find.byKey(const ValueKey('runner-card-azahar'));
    expect(azaharCard, findsOneWidget);

    // 1. Check readiness with nothing configured -> Missing executable & firmware.
    await tester.tap(
      find.descendant(
        of: azaharCard,
        matching: find.text('Check readiness'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: azaharCard,
        matching: find.text('Missing executable'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: azaharCard,
        matching: find.textContaining('choose your local Azahar build'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: azaharCard,
        matching: find.textContaining('firmware'),
      ),
      findsWidgets,
    );

    // 2. Pick executable (too old version) -> Unsupported version.
    existing.add('/opt/azahar/azahar');
    await tester.tap(
      find.descendant(
        of: azaharCard,
        matching: find.text('Choose executable'),
      ),
    );
    await tester.pumpAndSettle();
    expect(state.externalRunners.configFor('azahar').executablePath, '/opt/azahar/azahar');

    final azaharCheck = find.descendant(
      of: azaharCard,
      matching: find.text('Check readiness'),
    );
    await tester.ensureVisible(azaharCheck);
    await tester.tap(azaharCheck);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: azaharCard,
        matching: find.text('Unsupported version'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: azaharCard,
        matching: find.textContaining('2125.0'),
      ),
      findsOneWidget,
    );

    // 3. Upgrade fake binary version and pick firmware -> Ready with version.
    azaharVersion = '2126.4';
    existing.add('/user/3ds/system.bin');
    final chooseFile = find.descendant(
      of: azaharCard,
      matching: find.text('Choose file'),
    );
    await tester.ensureVisible(chooseFile);
    await tester.tap(chooseFile);
    await tester.pumpAndSettle();
    expect(
      state.externalRunners.configFor('azahar').userFilePaths['firmware'],
      '/user/3ds/system.bin',
    );

    await tester.ensureVisible(azaharCheck);
    await tester.tap(azaharCheck);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: azaharCard,
        matching: find.textContaining('Ready (v2126.4)'),
      ),
      findsOneWidget,
    );

    // 4. Clear executable path.
    final clearExe = find.descendant(
      of: azaharCard,
      matching: find.byKey(const ValueKey('clear-exe-azahar')),
    );
    await tester.ensureVisible(clearExe);
    await tester.tap(clearExe);
    await tester.pumpAndSettle();
    expect(state.externalRunners.configFor('azahar').executablePath, isNull);
  });

  testWidgets('displays experimental platform notice when platform is experimental',
      (tester) async {
    final existing = {'/Applications/Eden.app/Contents/MacOS/eden', '/u/fw', '/u/keys'};
    final probe = FakeProbeRunner({
      '/Applications/Eden.app/Contents/MacOS/eden': const ProbeProcessResult(
        exitCode: 0,
        stdoutLines: ['Eden 0.2.2'],
        stderrLines: [],
      ),
    });
    final store = ExternalRunnerStore(
      probeRunner: probe.call,
      pathExists: existing.contains,
      platform: AdapterPlatform.macos,
    );
    final state = AppState.ephemeral(externalRunners: store);
    await state.setExternalRunnerExecutable(
      'eden',
      '/Applications/Eden.app/Contents/MacOS/eden',
    );
    await state.setExternalRunnerUserFile('eden', 'firmware', '/u/fw');
    await state.setExternalRunnerUserFile('eden', 'keys', '/u/keys');

    await pumpPanel(tester, state);
    final edenCard = find.byKey(const ValueKey('runner-card-eden'));
    expect(
      find.descendant(
        of: edenCard,
        matching: find.textContaining('Experimental'),
      ),
      findsWidgets,
    );

    final edenCheck = find.descendant(
      of: edenCard,
      matching: find.text('Check readiness'),
    );
    await tester.ensureVisible(edenCheck);
    await tester.tap(edenCheck);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: edenCard, matching: find.textContaining('Ready (v0.2.2)')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: edenCard, matching: find.textContaining('Experimental')),
      findsWidgets,
    );
  });

  testWidgets('imports valid custom JSON descriptor and reports single error on invalid JSON',
      (tester) async {
    String? nextJson = '{broken-json';
    final state = AppState.ephemeral(
      externalRunners: ExternalRunnerStore(platform: AdapterPlatform.linux),
    );

    await pumpPanel(
      tester,
      state,
      pickDescriptorJson: () async => nextJson,
    );

    // Invalid JSON -> single plain error banner.
    await tester.tap(find.text('Add custom runner (JSON)'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('custom-adapter-error')), findsOneWidget);
    expect(find.text('Skyline Custom'), findsNothing);

    // Valid JSON -> clears error and adds custom runner card.
    nextJson = _validCustomJson;
    await tester.tap(find.text('Add custom runner (JSON)'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('custom-adapter-error')), findsNothing);
    expect(find.text('Skyline Custom'), findsOneWidget);

    // Remove custom runner.
    final removeBtn = find.byKey(const ValueKey('remove-custom-skyline_custom'));
    await tester.ensureVisible(removeBtn);
    await tester.tap(removeBtn);
    await tester.pumpAndSettle();
    expect(find.text('Skyline Custom'), findsNothing);
  });
}
