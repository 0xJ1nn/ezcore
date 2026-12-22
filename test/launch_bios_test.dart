// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/screens/bios_screen.dart';
import 'package:ezcore/screens/launch.dart';
import 'package:ezcore/services/local_data_dir.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A launch blocked by a required BIOS file says which file it is and opens
/// the BIOS screen from its action, instead of failing silently.
void main() {
  testWidgets('a missing required file is named and opens the BIOS screen',
      (tester) async {
    final data = Directory.systemTemp.createTempSync('ezcore-launch-bios-');
    addTearDown(() => data.deleteSync(recursive: true));
    PlatformLocalDataDirProvider.pinStartupDir(data.path);

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final state = AppState.ephemeral();
    state.registry.loadCatalog({
      'probe': '{"id":"probe","name":"Probe","version":"1","license":"MIT",'
          '"systems":["saturn"],"extensions":["cue"],"delivery":{},"artifacts":{},'
          '"bios_required":true,"bios_files":["sega_101.bin"],'
          '"system_files":[{"path":"sega_101.bin","system":"saturn",'
          '"required":true,"md5":"85ec9ca47d8f6807718151cbcca8b964"}]}',
    });
    state.registry.install(
      state.registry.catalog.single,
      expectedSha256: 'fixture',
    );
    state.games = [
      const GameEntry(
        id: 'nights',
        title: 'Night Circuit',
        system: 'saturn',
        extension: 'cue',
        coreId: 'probe',
        filePath: '/Games/night.cue',
      ),
    ];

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

    launchGame(ctx, state, state.games.first);
    // The gate reads the folder before it decides; hand it real time.
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(find.text('BIOS file needed'), findsOneWidget);
    expect(find.textContaining('sega_101.bin'), findsOneWidget);
    expect(find.text('Add BIOS file'), findsOneWidget);

    await tester.tap(find.text('Add BIOS file'));
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.byType(BiosScreen), findsOneWidget);
  });
}
