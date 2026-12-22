// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ezcore/screens/import_screen.dart';
import 'package:ezcore/state/app_state.dart';

/// The source step offers every way in as a first-class card, and a card
/// whose source is not there says so instead of pretending to work.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<AppState> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = AppState.ephemeral();
    await tester.runAsync(() async {
      await state.load();
      await state.addRomFolder('/Games');
    });
    await tester.pumpWidget(MaterialApp(home: ImportScreen(state: state)));
    await tester.pumpAndSettle();
    return state;
  }

  testWidgets('Add files is its own card beside folder and drive',
      (tester) async {
    final state = await pump(tester);
    expect(find.byKey(const Key('import-source-files')), findsOneWidget);
    expect(find.text('Add files…'), findsOneWidget);
    final files = tester.getRect(find.byKey(const Key('import-source-files')));
    final folder = tester.getRect(find.byKey(const Key('import-source-folder')));
    final drive = tester.getRect(find.byKey(const Key('import-source-drive')));
    expect(files.top, lessThan(folder.top));
    expect(folder.top, lessThan(drive.top));
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });
}
