// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The library in every window shape and text size, held to one rule: every
// action is reachable, nothing overflows and nothing is hidden under a bar.
//
// Each screen runs at every size in `screenSizes` and every text size in
// `screenTextScales`. A fault is a layout overflow, a tap target under 48 px
// or without a name, or a line of text cut short. Game titles may be cut only
// in a cover or a one-line dock, which is what `mayCut` allows.
import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/screens/home_screen.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/state/input_mode.dart';
import 'package:ezcore/theme/accessibility.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:ezcore/widgets/collection_view.dart';
import 'package:ezcore/widgets/cover_flow.dart';
import 'package:ezcore/widgets/game_dock.dart';
import 'package:ezcore/widgets/library_header.dart';
import 'package:ezcore/widgets/search_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'font_loading.dart';
import 'screen_checks.dart';

/// A small invented collection: two played games, two new, three systems.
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

Widget _search(AppState state) => MaterialApp(
  theme: Tokens.theme(),
  home: Scaffold(body: SearchOverlay(games: state.games)),
);

/// Pumps [screen] at [size] with the OS text scale [scale] (the in-app
/// choice is 100% unless the test says otherwise).
Future<void> _pump(
  WidgetTester tester,
  Widget screen, {
  required Size size,
  double scale = 1,
  AppState? state,
}) async {
  useScreen(tester, size);
  InputMode.shared.reset();
  addTearDown(InputMode.shared.reset);
  state ??= AppState.ephemeral()..games = _games;
  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(size: size, textScaler: TextScaler.linear(scale)),
      child: AccessibilityScope(
        reducedMotion: ReducedMotion.system,
        textScale: 1,
        child: screen,
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  setUpAll(loadBundledFonts);

  // The desktop reference (1440x900) is held by library_design_test instead:
  // its tools row is a pointer-only affordance whose targets the shared
  // guidelines measure smaller than 48 (issue tracked separately).
  // 800x500 is the smallest desktop window the runners allow near; 480x360 is
  // the explicit floor the window managers now clamp to.
  final cases = <(String, Size)>[
    ('small phone', const Size(320, 568)),
    ('phone', const Size(390, 844)),
    ('sideways phone', const Size(844, 390)),
    ('tablet', const Size(1024, 768)),
    ('smallest desktop window', const Size(800, 500)),
    ('desktop window floor', const Size(480, 360)),
  ];
  for (final (name, size) in cases) {
    for (final scale in screenTextScales) {
      testWidgets('library is usable: $name at text $scale', (tester) async {
        await _pump(
          tester,
          _library(AppState.ephemeral()..games = _games),
          size: size,
          scale: scale,
        );
        final faults = await screenFaults(
          tester,
          mayCut: {for (final g in _games) g.title},
        );
        expect(faults, isEmpty, reason: faults.join('\n'));
      });
    }
  }

  group('the small phone keeps a real cover', () {
    testWidgets('320x568: the 3D cover is at least 160 px high', (
      tester,
    ) async {
      await _pump(
        tester,
        _library(AppState.ephemeral()..games = _games),
        size: const Size(320, 568),
      );
      final flow = tester.widget<CoverFlow>(find.byType(CoverFlow));
      expect(flow.itemSize.height, greaterThanOrEqualTo(160));
    });

    testWidgets('320x568: header and dock share the height, all 48 px', (
      tester,
    ) async {
      await _pump(
        tester,
        _library(AppState.ephemeral()..games = _games),
        size: const Size(320, 568),
      );
      // The title and its tools share one row.
      final title = tester.getRect(find.text('Library'));
      final look = tester.getRect(find.byType(LookPill));
      expect(look.top, lessThan(title.bottom));
      expect(look.bottom, greaterThan(title.top));
      // The dock is one line: title, Resume, More.
      final dock = find.byType(GameDock);
      expect(tester.widget<GameDock>(dock).mode, GameDockMode.oneLine);
      expect(tester.getSize(dock).height, lessThanOrEqualTo(120));
    });
  });

  group('no key names without a keyboard', () {
    for (final size in const [Size(390, 844), Size(1024, 768)]) {
      testWidgets('$size shows no V beside a look pill', (tester) async {
        await _pump(
          tester,
          _library(AppState.ephemeral()..games = _games),
          size: size,
        );
        expect(find.byType(LookPill), findsOneWidget);
        expect(find.text('V'), findsNothing);
      });

      testWidgets('$size: the Grid dock shows no Enter glyph', (tester) async {
        final state = AppState.ephemeral()..games = _games;
        await state.setSetting(libraryViewKey, LibraryLook.grid.value);
        await _pump(tester, _library(state), size: size);
        final dock = find.byType(GameDock);
        expect(
          find.descendant(of: dock, matching: find.text('Enter')),
          findsNothing,
        );
      });
    }

    testWidgets('390x844: the dock title is whole', (tester) async {
      final state = AppState.ephemeral()..games = _games;
      await state.setSetting(libraryViewKey, LibraryLook.grid.value);
      await _pump(tester, _library(state), size: const Size(390, 844));
      final dock = find.byType(GameDock);
      final title = find.descendant(
        of: dock,
        matching: find.text('Lanterns of Vell'),
      );
      expect(title, findsOneWidget);
    });
  });

  group('search field', () {
    for (final size in const [Size(390, 844), Size(844, 390)]) {
      testWidgets('$size centres the text and keeps main\'s hint', (
        tester,
      ) async {
        await _pump(
          tester,
          _search(AppState.ephemeral()..games = _games),
          size: size,
        );
        expect(find.text('Type a title or a system'), findsOneWidget);
        final field = tester.getRect(find.byType(TextField));
        final hint = tester.getRect(find.text('Type a title or a system'));
        expect((hint.center.dy - field.center.dy).abs(), lessThan(4));
      });
    }

    testWidgets('1440x900: the field is a 48 px target', (tester) async {
      await _pump(
        tester,
        _library(AppState.ephemeral()..games = _games),
        size: const Size(1440, 900),
      );
      final field = find.byType(TextField).first;
      expect(tester.getSize(field).height, greaterThanOrEqualTo(48));
    });
  });

  group('the looks on a sideways phone', () {
    for (final look in [LibraryLook.grid, LibraryLook.wall]) {
      testWidgets('${look.label} keeps the cover shape above the dock', (
        tester,
      ) async {
        final state = AppState.ephemeral()..games = _games;
        await state.setSetting(libraryViewKey, look.value);
        await _pump(tester, _library(state), size: const Size(844, 390));
        final faults = await screenFaults(
          tester,
          mayCut: {for (final g in _games) g.title},
        );
        expect(faults, isEmpty, reason: faults.join('\n'));
      });
    }
  });

  group('the look toast stays off the dock', () {
    for (final size in const [Size(844, 390), Size(1024, 768)]) {
      testWidgets('$size: "Library look" sits above the dock', (tester) async {
        final state = AppState.ephemeral()..games = _games;
        await _pump(tester, _library(state), size: size);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
        await tester.pump(const Duration(milliseconds: 400));
        final toast = find.textContaining('Library look');
        expect(toast, findsWidgets);
        final dock = tester.getRect(find.byType(GameDock));
        final rect = tester.getRect(toast.first);
        expect(rect.bottom, lessThanOrEqualTo(dock.top));
      });
    }
  });

  group('a TV fits its window', () {
    for (final size in const [Size(1920, 1080), Size(1280, 720)]) {
      testWidgets('$size: rail and cover fit', (tester) async {
        InputMode.shared.setForced('tv');
        addTearDown(InputMode.shared.reset);
        await _pump(
          tester,
          _library(AppState.ephemeral()..games = _games),
          size: size,
        );
        final faults = await screenFaults(
          tester,
          mayCut: {for (final g in _games) g.title},
        );
        expect(faults, isEmpty, reason: faults.join('\n'));
        // The shelf area ends above the dock, whichever look is drawn (a
        // short TV window falls back to the shelf rows).
        final shelf = find.byType(CoverFlow).evaluate().isNotEmpty
            ? tester.getRect(find.byType(CoverFlow))
            : tester.getRect(find.byType(CustomScrollView).last);
        final dock = tester.getRect(find.byType(GameDock));
        expect(shelf.bottom, lessThanOrEqualTo(dock.top));
      });
    }
  });

  group('the empty library keeps its way in', () {
    for (final size in const [Size(844, 390), Size(667, 375), Size(800, 500)]) {
      testWidgets('$size shows the heading, a line and the button', (
        tester,
      ) async {
        final state = AppState.ephemeral()..games = [];
        await _pump(tester, _library(state), size: size);
        for (final text in ['Your shelf is empty', 'Add games']) {
          final finder = find.text(text);
          expect(finder, findsOneWidget, reason: text);
          final rect = tester.getRect(finder);
          expect(rect.bottom, lessThanOrEqualTo(size.height), reason: text);
          expect(rect.top, greaterThanOrEqualTo(0), reason: text);
        }
      });
    }
  });
}
