// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ezcore/screens/import_screen.dart';
import 'package:ezcore/services/content_importer.dart';
import 'package:ezcore/state/app_state.dart';

/// Add games is a pushed route, so every step of it must show a way back, and
/// that control must answer to a mouse or a finger, a keyboard and a pad.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<AppState> stateWithFolder(WidgetTester tester) async {
    final state = AppState.ephemeral();
    await tester.runAsync(() async {
      await state.load();
      await state.addRomFolder('/Games');
    });
    return state;
  }

  /// A host page that pushes Add games, so a pop is observable.
  Future<void> pumpHost(
    WidgetTester tester,
    AppState state, {
    ImportScanFixture? fixture,
  }) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    ImportScreen(state: state, scanFixture: fixture),
              ),
            ),
            child: const Text('open add games'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open add games'));
    await tester.pumpAndSettle();
  }

  testWidgets('Choose shows a back control that returns to the previous page',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = await stateWithFolder(tester);
    await pumpHost(tester, state);

    expect(find.byKey(const Key('import-back')), findsOneWidget);
    await tester.tap(find.byKey(const Key('import-back')));
    await tester.pumpAndSettle();
    expect(find.byType(ImportScreen), findsNothing);
    expect(find.text('open add games'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('the scan and review steps keep the back control', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = await stateWithFolder(tester);
    final game = ImportResult(
      filePath: 'Games/GBA/ember-circuit.gba',
      skippedReason: 'Duplicate (already in library)',
    );
    await pumpHost(
      tester,
      state,
      fixture: ImportScanFixture(root: '~/Games', results: [game]),
    );

    // Scan.
    await tester.tap(find.byKey(const Key('import-source-watched')));
    await tester.pump();
    expect(find.text('Looking for games…'), findsOneWidget);
    expect(find.byKey(const Key('import-back')), findsOneWidget);

    // Review.
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Here’s what I found'), findsOneWidget);
    expect(find.byKey(const Key('import-back')), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('the source step names every way in, not only a folder',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = await stateWithFolder(tester);
    await pumpHost(tester, state);

    // Files can be picked and dropped now, so "point at a folder" is no
    // longer what this step is.
    expect(find.text('FOLDERS, FILES OR A DRIVE'), findsOneWidget);
    expect(find.text('POINT AT A FOLDER'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('the back control has a 48 x 48 hit area', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = await stateWithFolder(tester);
    await pumpHost(tester, state);

    final rect = tester.getRect(find.byKey(const Key('import-back')));
    expect(rect.width, greaterThanOrEqualTo(48));
    expect(rect.height, greaterThanOrEqualTo(48));
    // A tap at the edge of that area, outside the drawn circle, still works.
    await tester.tapAt(rect.topLeft + const Offset(2, 2));
    await tester.pumpAndSettle();
    expect(find.byType(ImportScreen), findsNothing);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('the back control answers the keyboard and the pad',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = await stateWithFolder(tester);

    // Keyboard: focus the control and press Enter.
    await pumpHost(tester, state);
    final back = find.byKey(const Key('import-back'));
    final inner = find.descendant(of: back, matching: find.byType(Icon)).first;
    Focus.of(tester.element(inner)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(ImportScreen), findsNothing);

    // Pad: the focused control handles ActivateIntent, which is what a pad's
    // A button invokes.
    await tester.tap(find.text('open add games'));
    await tester.pumpAndSettle();
    final back2 = find.byKey(const Key('import-back'));
    final inner2 =
        find.descendant(of: back2, matching: find.byType(Icon)).first;
    Focus.of(tester.element(inner2)).requestFocus();
    await tester.pump();
    Actions.invoke(tester.element(inner2), const ActivateIntent());
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(ImportScreen), findsNothing);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });
}
