// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ezcore/screens/import_screen.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/state/input_mode.dart';

/// One focus owner: exactly one source card shows the halo, whichever input
/// moved it there. And the copy only names a controller when one is connected.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    InputMode.shared.reset();
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
  });

  tearDown(() {
    InputMode.shared.reset();
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
  });

  Future<AppState> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = AppState.ephemeral();
    await tester.runAsync(() async {
      await state.load();
      await state.addRomFolder('/Games');
    });
    await tester.pumpWidget(MaterialApp(
      home: ImportScreen(state: state, driveRoots: () => const []),
    ));
    await tester.pumpAndSettle();
    return state;
  }

  /// Number of source cards drawing the focus halo right now.
  int halos(WidgetTester tester) {
    var count = 0;
    for (final key in const [
      'import-source-watched',
      'import-source-files',
      'import-source-folder',
      'import-source-drive',
    ]) {
      final card = find.byKey(Key(key));
      if (card.evaluate().isEmpty) continue;
      final containers = tester.widgetList<AnimatedContainer>(
        find.descendant(of: card, matching: find.byType(AnimatedContainer)),
      );
      final glowing = containers.where((c) {
        final shadows = (c.decoration as BoxDecoration?)?.boxShadow;
        return shadows != null && shadows.isNotEmpty;
      });
      count += glowing.length;
    }
    return count;
  }

  testWidgets('hovering a card moves the one halo instead of adding one',
      (tester) async {
    final state = await pump(tester);
    expect(halos(tester), 1, reason: 'the first card owns the focus at rest');

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await tester.pump();
    await mouse.moveTo(
      tester.getCenter(find.byKey(const Key('import-source-files'))),
    );
    await tester.pump();
    expect(halos(tester), 1, reason: 'hover must not paint a second halo');

    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('the copy names a controller only when one is connected',
      (tester) async {
    final state = await pump(tester);
    expect(find.textContaining('controller'), findsNothing);

    InputMode.shared.notePad('Xbox Wireless Controller');
    await tester.pump();
    expect(find.textContaining('controller'), findsOneWidget);

    InputMode.shared.notePad(null);
    await tester.pump();
    expect(find.textContaining('controller'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });
}
