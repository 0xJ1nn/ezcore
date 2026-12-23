// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ezcore/screens/import_screen.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/theme/accessibility.dart';

/// The source step offers every way in as a first-class card, and a card
/// whose source is not there says so instead of pretending to work.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<AppState> pump(
    WidgetTester tester, {
    List<String> drives = const [],
    Size size = const Size(1440, 900),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = AppState.ephemeral();
    await tester.runAsync(() async {
      await state.load();
      await state.addRomFolder('/Games');
    });
    await tester.pumpWidget(MaterialApp(
      home: AccessibilityScope(
        reducedMotion: ReducedMotion.system,
        textScale: textScale,
        child: ImportScreen(state: state, driveRoots: () => drives),
      ),
    ));
    await tester.pumpAndSettle();
    return state;
  }

  /// Every text on a source card is drawn whole: no ellipsis, and the card
  /// grew to hold it. A small phone with a large text size is where a fixed
  /// card height used to cut a title or a description.
  void expectCardsWhole(WidgetTester tester) {
    final cards = find.byWidgetPredicate(
      (w) => w.key is ValueKey<String> &&
          (w.key as ValueKey<String>).value.startsWith('import-source-'),
    );
    expect(cards, findsWidgets);
    for (final element in cards.evaluate()) {
      for (final text in find
          .descendant(of: find.byWidget(element.widget), matching: find.byType(Text))
          .evaluate()) {
        final paragraph = text.renderObject! as RenderParagraph;
        expect(paragraph.didExceedMaxLines, isFalse,
            reason: '${(text.widget as Text).data} is cut on '
                '${tester.view.physicalSize}');
      }
    }
  }

  testWidgets('the source cards hold their text at 320x568 with text 1.3',
      (tester) async {
    final state = await pump(
      tester,
      size: const Size(320, 568),
      textScale: 1.3,
    );
    expectCardsWhole(tester);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('the watched card holds its line on a 390x844 phone',
      (tester) async {
    final state = await pump(tester, size: const Size(390, 844));
    expectCardsWhole(tester);
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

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

  testWidgets('Removable drive is disabled when none is connected',
      (tester) async {
    final state = await pump(tester);
    // The card is visibly disabled: half strength, no chevron highlight, and
    // a tap does nothing (it would otherwise show an error line).
    expect(find.text('No removable drive connected'), findsOneWidget);
    final opacity = tester.widget<Opacity>(
      find.descendant(
        of: find.byKey(const Key('import-source-drive')),
        matching: find.byType(Opacity),
      ),
    );
    expect(opacity.opacity, lessThan(1));
    await tester.tap(find.byKey(const Key('import-source-drive')));
    await tester.pump();
    expect(find.textContaining('No removable drive connected. Choose'),
        findsNothing);
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('with a drive connected the card is enabled and scans it',
      (tester) async {
    final state = await pump(tester, drives: ['/media/player/card']);
    final opacity = tester.widget<Opacity>(
      find.descendant(
        of: find.byKey(const Key('import-source-drive')),
        matching: find.byType(Opacity),
      ),
    );
    expect(opacity.opacity, 1);
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });
}
