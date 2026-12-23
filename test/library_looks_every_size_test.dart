// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The library's looks at the widths the reports named: every cover keeps its
// 132:176 shape, the dock's title either fits or is not drawn, and the
// look control appears exactly once.
import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/screens/home_screen.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/state/input_mode.dart';
import 'package:ezcore/theme/accessibility.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:ezcore/widgets/collection_view.dart';
import 'package:ezcore/widgets/game_dock.dart';
import 'package:ezcore/widgets/library_header.dart';
import 'package:ezcore/widgets/library_looks/grid_look.dart';
import 'package:ezcore/widgets/library_looks/library_cover.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'font_loading.dart';
import 'screen_checks.dart';

const _games = <GameEntry>[
  GameEntry(
    id: 'lanterns',
    title: 'Lanterns of Vell',
    system: 'nds',
    filePath: '/games/lanterns.nds',
    extension: 'nds',
    coreId: 'dualscreen',
    lastPlayedMs: 1758500000000,
  ),
  GameEntry(
    id: 'aurora',
    title: 'Aurora Drift',
    system: 'gba',
    filePath: '/games/aurora.gba',
    extension: 'gba',
    coreId: 'advancebit',
    lastPlayedMs: 1758400000000,
  ),
];

Widget _library(AppState state) => MaterialApp(
  theme: Tokens.theme(),
  home: Scaffold(body: HomeScreen(state: state)),
);

Future<void> _pump(WidgetTester tester, Size size, {LibraryLook? look}) async {
  useScreen(tester, size);
  InputMode.shared.reset();
  addTearDown(InputMode.shared.reset);
  final state = AppState.ephemeral()..games = _games;
  if (look != null) await state.setSetting(libraryViewKey, look.value);
  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(size: size),
      child: AccessibilityScope(
        reducedMotion: ReducedMotion.system,
        textScale: 1,
        child: _library(state),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  setUpAll(loadBundledFonts);

  group('Grid keeps the cover shape at every width', () {
    for (final size in const [
      Size(844, 390),
      Size(667, 375),
      Size(800, 500),
      Size(820, 1180),
      Size(1024, 768),
    ]) {
      testWidgets('$size: every cover is 132:176', (tester) async {
        await _pump(tester, size, look: LibraryLook.grid);
        final covers = find.byType(LibraryCover);
        expect(covers, findsWidgets);
        for (final element in covers.evaluate()) {
          final box = element.renderObject! as RenderBox;
          expect(
            box.size.width / box.size.height,
            closeTo(132 / 176, 132 / 176 * 0.02),
            reason: '$size: ${box.size}',
          );
          expect(box.size.width, greaterThanOrEqualTo(104), reason: '$size');
        }
        // The page scrolls and its last row ends above the dock.
        final scroll = find
            .descendant(
              of: find.byType(GridLook),
              matching: find.byType(Scrollable),
            )
            .first;
        expect(scroll, findsOneWidget);
        final dock = tester.getRect(find.byType(GameDock));
        final last = tester.getRect(covers.last);
        expect(last.bottom, lessThan(dock.top + 1), reason: '$size');
      });
    }
  });

  group('the one-line dock fits its title, or leaves it out', () {
    testWidgets('320x568 on the 3D shelf: no title, Resume takes the room', (
      tester,
    ) async {
      await _pump(tester, const Size(320, 568));
      final dock = find.byType(GameDock);
      expect(
        find.descendant(of: dock, matching: find.text('Lanterns of Vell')),
        findsNothing,
      );
      expect(
        find.descendant(of: dock, matching: find.textContaining('Resume')),
        findsWidgets,
      );
      // The screen reader still hears which game the button resumes.
      final semantics = tester.ensureSemantics();
      await tester.pump();
      // The button's spoken label carries the title the dock no longer draws.
      expect(find.bySemanticsLabel(RegExp('Resume')), findsWidgets);
      expect(
        find.bySemanticsLabel(RegExp('Resume Lanterns of Vell')),
        findsWidgets,
      );
      semantics.dispose();
    });

    for (final look in [LibraryLook.grid, LibraryLook.list]) {
      testWidgets('320x568 in ${look.label}: the title stays whole', (
        tester,
      ) async {
        await _pump(tester, const Size(320, 568), look: look);
        final dock = find.byType(GameDock);
        expect(
          find.descendant(of: dock, matching: find.text('Lanterns of Vell')),
          findsOneWidget,
        );
        // More is left out instead (a long press on the card opens it).
        expect(
          find.descendant(of: dock, matching: find.byTooltip('More options')),
          findsNothing,
        );
      });
    }
  });

  group('the look control appears once', () {
    for (final size in const [
      Size(390, 844),
      Size(844, 390),
      Size(1024, 768),
    ]) {
      testWidgets('$size: the pill, no extra look button', (tester) async {
        await _pump(tester, size);
        expect(find.byType(LookPill), findsOneWidget);
        expect(find.byType(LibraryViewChip), findsNothing);
      });
    }

    testWidgets('desktop: the segmented switch, and the V chip after a key', (
      tester,
    ) async {
      await _pump(tester, const Size(1440, 900));
      expect(find.byType(LibraryLookSwitch), findsOneWidget);
      expect(find.byType(LookPill), findsNothing);
      // No key has been pressed: no V chip.
      expect(find.byType(LibraryViewChip), findsNothing);
      // A real key press goes through the shell's PadNavigator, which is
      // what records the keyboard (a bare test widget has no shell).
      InputMode.shared.noteKeyboard();
      await tester.pump();
      expect(find.byType(LibraryViewChip), findsOneWidget);
      expect(find.text('V'), findsWidgets);
    });
  });
}
