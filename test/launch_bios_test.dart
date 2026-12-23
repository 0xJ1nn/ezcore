// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/screens/bios_screen.dart';
import 'package:ezcore/screens/launch.dart';
import 'package:ezcore/services/checksums.dart';
import 'package:ezcore/services/local_data_dir.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The launch gate: a required BIOS file that is absent stops the launch with
/// its name, a file that is there but has the wrong checksum never does, and
/// an optional file is never named.
void main() {
  late Directory data;

  setUp(() {
    data = Directory.systemTemp.createTempSync('ezcore-launch-bios-');
    PlatformLocalDataDirProvider.pinStartupDir(data.path);
  });
  tearDown(() => data.deleteSync(recursive: true));

  final good = List<int>.generate(32, (i) => i);
  final wrong = List<int>.generate(32, (i) => 200 - i);
  final goodMd5 = digestBytes(good).md5;

  AppState stateWith({required bool biosRequired, required String manifestFiles}) {
    final state = AppState.ephemeral();
    state.registry.loadCatalog({
      'probe': '{"id":"probe","name":"Probe","version":"1","license":"MIT",'
          '"systems":["saturn"],"extensions":["cue"],"delivery":{},"artifacts":{},'
          '"bios_required":$biosRequired,"bios_files":[],'
          '"system_files":[$manifestFiles]}',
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
    return state;
  }

  Future<void> launchAndSettle(WidgetTester tester, AppState state) async {
    tester.view.physicalSize = const Size(390, 844);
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
    launchGame(ctx, state, state.games.first);
    // The gate reads the folder before it decides; hand it real time.
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  testWidgets('a missing required file is named and opens the BIOS screen',
      (tester) async {
    final state = stateWith(
      biosRequired: true,
      manifestFiles:
          '{"path":"sega_101.bin","system":"saturn","required":true,"md5":"$goodMd5"}',
    );
    await launchAndSettle(tester, state);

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

  testWidgets('a present file with a wrong checksum does not block',
      (tester) async {
    // Written with the wrong content under the right name: present, wrong.
    File('${data.path}/system/sega_101.bin')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(wrong);
    final state = stateWith(
      biosRequired: true,
      manifestFiles:
          '{"path":"sega_101.bin","system":"saturn","required":true,"md5":"$goodMd5"}',
    );
    await launchAndSettle(tester, state);

    // No BIOS dialog: the launch goes on (to the player, which then reports
    // that no core is installed for this platform in a headless test).
    expect(find.text('BIOS file needed'), findsNothing);
  });

  testWidgets('an optional missing file is never named', (tester) async {
    final state = stateWith(
      biosRequired: false,
      manifestFiles:
          '{"path":"dc/dc_boot.bin","system":"dc","required":false,"md5":"$goodMd5"}',
    );
    await launchAndSettle(tester, state);

    expect(find.text('BIOS file needed'), findsNothing);
    expect(find.textContaining('dc_boot.bin'), findsNothing);
  });
}
