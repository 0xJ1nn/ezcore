// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/screens/launch.dart';
import 'package:ezcore/services/local_data_dir.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/theme/tokens.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// When a game's assigned core is not installed, launch must prefer an
/// installed core that serves the game's system before falling back to any
/// other core claiming the same file extension.
void main() {
  late Directory data;

  setUp(() {
    data = Directory.systemTemp.createTempSync('ezcore-launch-routing-');
    PlatformLocalDataDirProvider.pinStartupDir(data.path);
  });
  tearDown(() => data.deleteSync(recursive: true));

  Future<void> launchAndSettle(
    WidgetTester tester,
    AppState state,
    GameEntry game,
  ) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Builder(
          builder: (context) {
            ctx = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    launchGame(ctx, state, game);
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  }

  testWidgets(
    'a .bin Genesis game prefers an installed Genesis core over an earlier Atari 2600 core',
    (tester) async {
      final state = AppState.ephemeral();
      state.registry.loadCatalog({
        'alpha_atari':
            '{"id":"alpha_atari","name":"Alpha 2600","version":"1",'
            '"license":"MIT","systems":["atari2600"],"extensions":["bin"],'
            '"delivery":{},"artifacts":{}}',
        'zeta_genesis':
            '{"id":"zeta_genesis","name":"Zeta Drive","version":"1",'
            '"license":"MIT","systems":["genesis"],"extensions":["bin"],'
            '"delivery":{},"artifacts":{}}',
      });
      for (final core in state.registry.catalog) {
        state.registry.install(core, expectedSha256: 'fixture-${core.id}');
      }
      const game = GameEntry(
        id: 'copper-circuit',
        title: 'Copper Circuit',
        system: 'genesis',
        extension: 'bin',
        coreId: 'missing_genesis_core',
        filePath: '/Games/copper-circuit.bin',
      );
      state.games = [game];

      await launchAndSettle(tester, state, game);

      expect(state.games.single.coreId, 'zeta_genesis');
    },
  );

  testWidgets(
    'an .exe PlayStation game prefers an installed PSX core over an earlier DOS core',
    (tester) async {
      final state = AppState.ephemeral();
      state.registry.loadCatalog({
        'alpha_dos':
            '{"id":"alpha_dos","name":"Alpha DOS","version":"1",'
            '"license":"MIT","systems":["dos"],"extensions":["exe"],'
            '"delivery":{},"artifacts":{}}',
        'zeta_psx':
            '{"id":"zeta_psx","name":"Zeta PSX","version":"1",'
            '"license":"MIT","systems":["psx"],"extensions":["exe"],'
            '"delivery":{},"artifacts":{}}',
      });
      for (final core in state.registry.catalog) {
        state.registry.install(core, expectedSha256: 'fixture-${core.id}');
      }
      const game = GameEntry(
        id: 'prism-demo',
        title: 'Prism Demo',
        system: 'psx',
        extension: 'exe',
        coreId: 'missing_psx_core',
        filePath: '/Games/prism-demo.exe',
      );
      state.games = [game];

      await launchAndSettle(tester, state, game);

      expect(state.games.single.coreId, 'zeta_psx');
    },
  );
}
