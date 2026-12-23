// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';
import 'dart:math' as math;

import 'package:ezcore/main.dart';
import 'package:ezcore/models/core_manifest.dart';
import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/brand/brand_mark.dart';
import 'package:ezcore/screens/home_screen.dart';
import 'package:ezcore/screens/import_screen.dart';
import 'package:ezcore/screens/onboarding_screen.dart';
import 'package:ezcore/screens/vault_screen.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/state/input_mode.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:ezcore/widgets/orbit_widgets.dart';
import 'package:ezcore/widgets/collection_view.dart';
import 'package:ezcore/widgets/library_looks/grid_look.dart';
import 'package:ezcore/widgets/library_looks/library_cover.dart';

import 'package:ezcore/widgets/empty_library.dart';
import 'package:ezcore/widgets/game_dock.dart';
import 'package:ezcore/widgets/library_header.dart';
import 'package:ezcore/widgets/pad_navigator.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Cover titles balance across lines in the measured library looks.
Finder findCoverWords(String title) => find.byWidgetPredicate(
  (w) => w is Text && w.data?.replaceAll(RegExp(r'\s+'), ' ').trim() == title,
);

/// Whole-shell gate for layout option A (Library · Cores · Settings).
///
/// Pumps the real [Shell] at every viewport the app supports, because the
/// rail/bottom-bar plus the screen is what users see and what overflows.
void main() {
  const games = <GameEntry>[
    GameEntry(
      id: 'g1',
      title: 'Deep Orbit',
      system: 'gc',
      filePath: '/games/metroid.gcm',
      extension: 'gcm',
      coreId: 'powercube',
      fileSize: 15728640,
      lastPlayedMs: 1758500000000,
      stateCount: 3,
    ),
    GameEntry(
      id: 'g2',
      title: 'Meadow Isles',
      system: 'snes',
      filePath: '/games/smw.sfc',
      extension: 'sfc',
      coreId: 'nesbyte',
      fileSize: 524288,
      lastPlayedMs: 1758400000000,
      stateCount: 1,
      favorite: true,
    ),
    GameEntry(
      id: 'g3',
      title: 'Bluestreak',
      system: 'genesis',
      filePath: '/games/sonic.md',
      extension: 'md',
      coreId: 'twinsh',
    ),
    GameEntry(
      id: 'g4',
      title: 'Lanterns of Vell',
      system: 'snes',
      filePath: '/games/zelda.sfc',
      extension: 'sfc',
      coreId: 'nesbyte',
      stateCount: 2,
    ),
  ];

  const core = CoreManifest(
    id: 'powercube',
    name: 'PowerCube',
    version: '1.0.0',
    license: 'GPL-2.0-or-later',
    systems: ['gc'],
    extensions: ['gcm', 'iso'],
    cheatFamilies: [],
    cheatsSupported: false,
    delivery: {'linux': 'bundled'},
    artifacts: {'linux-x64': 'test-pin'},
  );

  Future<AppState> pumpShell(
    WidgetTester tester,
    Size size, {
    List<GameEntry> library = games,
    CollectionView view = CollectionView.grid,
  }) async {
    // Ephemeral: nothing here may write the developer's real settings.
    final state = AppState.ephemeral()..games = List.of(library);
    // These tests describe the Grid layout (Resume card, Continue playing);
    // the 3D view has its own tests.
    await state.setSetting(libraryViewKey, view.value);
    state.registry.loadCatalog({core.id: jsonEncode(core.toJson())});
    state.registry.install(core, expectedSha256: 'test-pin');
    state.loaded = true;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        debugShowCheckedModeBanner: false,
        home: Shell(key: UniqueKey(), state: state),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    return state;
  }

  final viewports = <String, Size>{
    'desktop': Size(1600, 1000),
    'small desktop window': Size(1280, 720),
    'tablet': Size(1024, 768),
    'tablet portrait': Size(834, 1112),
    'phone landscape': Size(844, 390),
    'short phone landscape': Size(772, 346),
    'compact landscape window': Size(640, 360),
    'very short landscape window': Size(640, 320),
    'phone portrait': Size(390, 844),
    'small phone portrait': Size(360, 640),
    'tiny square': Size(320, 320),
  };

  for (final entry in viewports.entries) {
    testWidgets('populated shell has no overflow: ${entry.key}', (
      tester,
    ) async {
      await pumpShell(tester, entry.value);
      expect(
        tester.takeException(),
        isNull,
        reason: 'layout overflow at ${entry.value}',
      );
    });

    for (final view in [CollectionView.flow, CollectionView.list]) {
      testWidgets('${view.label} library has no overflow: ${entry.key}', (
        tester,
      ) async {
        await pumpShell(tester, entry.value, view: view);
        expect(
          tester.takeException(),
          isNull,
          reason: '${view.label} layout overflow at ${entry.value}',
        );
      });
    }

    testWidgets('empty library has no overflow: ${entry.key}', (tester) async {
      await pumpShell(tester, entry.value, library: const []);
      expect(
        tester.takeException(),
        isNull,
        reason: 'layout overflow at ${entry.value}',
      );
      // The empty state's title is the design's "Your shelf is empty".
      expect(find.text('Your shelf is empty'), findsOneWidget);
    });
  }

  testWidgets('every destination is present at every size', (tester) async {
    for (final size in viewports.values) {
      await pumpShell(tester, size);
      final phone = find.byType(OrbitRail).evaluate().isEmpty;
      final nav = find.byType(phone ? OrbitBottomNav : OrbitRail);
      for (final label in ['Library', 'Systems', 'Capsule', 'Settings']) {
        // The compact rail is icons only (its 72 px cannot hold a whole
        // word), so there the destination is checked by its spoken name.
        final drawn = find.descendant(of: nav, matching: find.text(label));
        final named = find.descendant(
          of: nav,
          matching: find.bySemanticsLabel(label),
        );
        expect(
          drawn.evaluate().isNotEmpty || named.evaluate().isNotEmpty,
          isTrue,
          reason: '$label at $size',
        );
      }
      if (phone) {
        expect(
          find.descendant(of: nav, matching: find.text('Add')),
          findsOneWidget,
          reason: 'Add at $size',
        );
      }
      for (final gone in ['Cores', 'Continue', 'Favorites']) {
        expect(
          find.descendant(of: nav, matching: find.text(gone)),
          findsNothing,
          reason: '$gone is no longer a destination ($size)',
        );
      }
    }
  });

  testWidgets('the phone bar has five destinations and Add opens import', (
    tester,
  ) async {
    await pumpShell(tester, const Size(390, 844));
    final nav = find.byType(OrbitBottomNav);
    expect(nav, findsOneWidget);
    final box = tester.renderObject<RenderBox>(nav);
    expect(box.size.height, Tokens.bottomBarHeight);
    // The plate's 26 px inset is added below the measured row, not carved
    // out of it, so the row keeps its full touch targets and gesture room.
    final inset = tester.renderObject<RenderBox>(
      find.ancestor(of: nav, matching: find.byType(SafeArea)).first,
    );
    expect(inset.size.height, Tokens.bottomBarHeight + 26);
    for (final label in ['Library', 'Systems', 'Capsule', 'Settings', 'Add']) {
      expect(
        find.descendant(of: nav, matching: find.text(label)),
        findsOneWidget,
        reason: label,
      );
    }
    final addIcon = find.descendant(
      of: nav,
      matching: find.byIcon(Icons.add_circle_outline),
    );
    expect(addIcon, findsOneWidget);
    expect(tester.widget<Icon>(addIcon).size, 24);
    final addLabel = find.descendant(of: nav, matching: find.text('Add'));
    final style = tester.widget<Text>(addLabel).style!;
    expect(style.fontSize, 12);
    expect(style.fontWeight, FontWeight.w600);
    expect(find.byType(ImportScreen), findsNothing);
    await tester.tap(find.descendant(of: nav, matching: find.text('Add')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(ImportScreen), findsOneWidget);
  });

  // The plate measures the bar's content row at 64 px and draws a 26 px inset
  // under it. A phone cannot change the row: the row is what keeps the five
  // 24 px icons and their 12 px labels at full touch size. What varies by
  // device is only the room reserved beneath it, which is the larger of the
  // plate's 26 px and the device's own gesture area. Measured here on a small
  // phone, a common one and a large one, with no gesture bar, a shallow one
  // and the deepest one iOS draws.
  for (final phone in const <String, Size>{
    'small phone (360x640)': Size(360, 640),
    'common phone (390x844)': Size(390, 844),
    'large phone (430x932)': Size(430, 932),
  }.entries) {
    for (final gesture in const [0.0, 20.0, 34.0]) {
      testWidgets('phone bar keeps its 64 px row and reserves room below: '
          '${phone.key}, gesture ${gesture.toInt()}', (tester) async {
        tester.view.viewPadding = FakeViewPadding(bottom: gesture);
        tester.view.padding = FakeViewPadding(bottom: gesture);
        addTearDown(() {
          tester.view.resetViewPadding();
          tester.view.resetPadding();
        });
        await pumpShell(tester, phone.value);
        expect(
          tester.takeException(),
          isNull,
          reason: 'overflow at ${phone.value} with gesture $gesture',
        );

        final nav = find.byType(OrbitBottomNav);
        expect(nav, findsOneWidget);
        final row = tester.renderObject<RenderBox>(nav);
        expect(row.size.height, Tokens.bottomBarHeight);
        expect(
          row.size.width,
          phone.value.width,
          reason: 'the bar spans the screen, not a part of it',
        );

        final reserved = tester.renderObject<RenderBox>(
          find.ancestor(of: nav, matching: find.byType(SafeArea)).first,
        );
        expect(
          reserved.size.height,
          Tokens.bottomBarHeight + math.max(26.0, gesture),
          reason: 'the plate inset, or the device gesture area if deeper',
        );

        // Five icons and five labels still fit inside the row at every size:
        // a 360 dp phone gives each cell 72 dp, which is the floor.
        for (final label in const [
          'Library',
          'Systems',
          'Capsule',
          'Settings',
          'Add',
        ]) {
          final text = find.descendant(of: nav, matching: find.text(label));
          expect(text, findsOneWidget, reason: '$label at ${phone.value}');
          expect(
            tester.renderObject<RenderBox>(text).size.width,
            lessThanOrEqualTo(row.size.width / 5),
            reason: '$label overflows its cell at ${phone.value}',
          );
        }
      });
    }
  }

  testWidgets('a deeper gesture inset is added below the measured bar', (
    tester,
  ) async {
    tester.view.viewPadding = const FakeViewPadding(bottom: 34);
    tester.view.padding = const FakeViewPadding(bottom: 34);
    addTearDown(() {
      tester.view.resetViewPadding();
      tester.view.resetPadding();
    });
    await pumpShell(tester, const Size(390, 844));
    final nav = find.byType(OrbitBottomNav);
    expect(
      tester.renderObject<RenderBox>(nav).size.height,
      Tokens.bottomBarHeight,
    );
    final inset = tester.renderObject<RenderBox>(
      find.ancestor(of: nav, matching: find.byType(SafeArea)).first,
    );
    expect(inset.size.height, Tokens.bottomBarHeight + 34);
  });

  testWidgets('digit 5 opens Add games', (tester) async {
    await pumpShell(tester, const Size(1280, 720));
    expect(find.byType(ImportScreen), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit5);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(ImportScreen), findsOneWidget);
  });

  testWidgets('wide screens use the rail, phones in portrait the bottom bar', (
    tester,
  ) async {
    for (final size in const [
      Size(1600, 1000),
      Size(1024, 768),
      Size(844, 390),
    ]) {
      await pumpShell(tester, size);
      expect(find.byType(OrbitRail), findsOneWidget, reason: '$size');
      expect(find.byType(OrbitBottomNav), findsNothing, reason: '$size');
    }
    await pumpShell(tester, const Size(390, 844));
    expect(find.byType(OrbitBottomNav), findsOneWidget);
    expect(find.byType(OrbitRail), findsNothing);
  });

  // The status corner shows only what is true: no controller, no P1.
  testWidgets('no fake status bar or slogans', (tester) async {
    await pumpShell(tester, const Size(1280, 720));
    expect(find.text('P1'), findsNothing);
    expect(find.byIcon(Icons.wifi), findsNothing);
    expect(find.textContaining('GAMES BRING US CLOSER'), findsNothing);
    expect(find.textContaining('Play. Preserve.'), findsNothing);
    expect(find.textContaining('PRESERVE'), findsNothing);
    expect(find.textContaining('SHOULDN'), findsNothing);
    expect(find.byType(BrandLockup), findsWidgets);
  });

  testWidgets('short rail keeps accessible touch targets', (tester) async {
    await pumpShell(tester, const Size(640, 320));
    final rail = find.byType(OrbitRail);
    for (final label in ['Library', 'Systems', 'Capsule', 'Settings']) {
      final target = find.descendant(
        of: rail,
        matching: find.bySemanticsLabel(label),
      );
      expect(target, findsOneWidget, reason: label);
      expect(
        tester.getSize(target).height,
        greaterThanOrEqualTo(48),
        reason: '$label target',
      );
    }
  });

  testWidgets('rail and number keys switch destinations', (tester) async {
    await pumpShell(tester, const Size(1280, 720));
    expect(find.byType(HomeScreen).hitTestable(), findsOneWidget);
    await tester.tap(find.text('Settings'));
    await tester.pump();
    expect(find.text('Appearance').hitTestable(), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.pump();
    expect(find.byType(HomeScreen).hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
    await tester.pump(const Duration(milliseconds: 600));
    expect(
      find
          .descendant(
            of: find.byType(VaultScreen),
            matching: find.text('Capsule'),
          )
          .hitTestable(),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.digit4);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Appearance').hitTestable(), findsWidgets);
  });

  testWidgets('the top bar carries the brand on every space', (tester) async {
    await pumpShell(tester, const Size(1280, 720));
    for (final space in ['Systems', 'Capsule', 'Settings', 'Library']) {
      await tester.tap(
        find.descendant(of: find.byType(OrbitRail), matching: find.text(space)),
      );
      await tester.pump();
      expect(find.byType(BrandLockup), findsWidgets, reason: space);
    }
  });

  testWidgets('Resume shows the game played last, on any core', (tester) async {
    await pumpShell(tester, const Size(1280, 720));
    // The dock itself is the resume affordance now (the separate Resume card
    // was folded into the look); its title is the game played last.
    expect(find.text('Deep Orbit'), findsWidgets);
    expect(
      find.descendant(of: find.byType(GameDock), matching: find.text('Resume')),
      findsOneWidget,
    );
    // g1 (Deep Orbit, GameCube) was played after g2.
    final dock = find.byType(GameDock);
    expect(
      find.descendant(of: dock, matching: find.textContaining('Deep Orbit')),
      findsWidgets,
    );
  });

  testWidgets('the shelf browses the other recently played games', (
    tester,
  ) async {
    await pumpShell(tester, const Size(1280, 720));
    await tester.pump(const Duration(milliseconds: 400));
    // The Grid look lists every game in the collection, played or not, so
    // the recently played ones are there beside the rest.
    expect(find.byType(GridLook), findsOneWidget);
    expect(find.byType(LibraryCover), findsNWidgets(games.length));
  });

  testWidgets('no Resume or Continue before anything is played', (
    tester,
  ) async {
    await pumpShell(
      tester,
      const Size(1600, 1000),
      library: [for (final g in games) g.copyWith(lastPlayedMs: 0)],
    );
    expect(find.text('RESUME'), findsNothing);
    expect(find.text('Continue playing'), findsNothing);
    // Nothing above the games, so no "All games" heading: the chips lead.
    expect(find.byKey(const Key('library-all-games')), findsNothing);
    expect(
      find.descendant(
        of: find.byType(LibraryChips),
        matching: find.text('All games'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('filters use system names, never core names', (tester) async {
    await pumpShell(tester, const Size(1600, 1000));
    expect(
      find.descendant(
        of: find.byType(LibraryChips),
        matching: find.text('All games'),
      ),
      findsOneWidget,
    );
    expect(find.text('Favorites'), findsOneWidget);
    for (final core in ['powercube', 'nesbyte', 'twinsh']) {
      expect(find.textContaining(core), findsNothing, reason: core);
    }
    await tester.tap(find.text('Favorites'));
    await tester.pump();
    final grid = find.byType(SliverGrid);
    expect(grid, findsOneWidget);
    expect(
      find.descendant(of: grid, matching: findCoverWords('Meadow Isles')),
      findsWidgets,
    );
    expect(
      find.descendant(of: grid, matching: findCoverWords('Bluestreak')),
      findsNothing,
    );
  });

  testWidgets('search narrows the grid and says when nothing matches', (
    tester,
  ) async {
    await pumpShell(tester, const Size(1600, 1000));
    await tester.enterText(find.byType(TextField), 'vell');
    await tester.pump();
    final grid = find.byType(SliverGrid);
    expect(
      find.descendant(of: grid, matching: findCoverWords('Lanterns of Vell')),
      findsWidgets,
    );
    expect(
      find.descendant(of: grid, matching: findCoverWords('Deep Orbit')),
      findsNothing,
    );
    await tester.enterText(find.byType(TextField), 'no such game');
    await tester.pump();
    expect(find.textContaining('No games match'), findsOneWidget);
  });

  /// A newcomer with no games must find Add games without being told: the
  /// empty state owns a labelled, keyboard-reachable action on every family.
  Future<void> checkEmptyAddGames(WidgetTester tester, Size size) async {
    await pumpShell(tester, size, library: const []);
    final empty = find.byType(EmptyLibrary);
    expect(empty, findsOneWidget, reason: 'empty state at $size');
    final add = find.descendant(
      of: empty,
      matching: find.bySemanticsLabel('Add games'),
    );
    expect(add, findsOneWidget, reason: 'empty Add games action at $size');
    expect(tester.getRect(add).width, greaterThan(0));

    var reached = false;
    for (var i = 0; i < 24; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final focus = FocusManager.instance.primaryFocus;
      if (focus != null && FocusOwner.shared.idOf(focus) == 'Add games') {
        reached = true;
        break;
      }
    }
    expect(reached, isTrue, reason: 'keyboard reaches Add games at $size');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      find.byType(ImportScreen),
      findsOneWidget,
      reason: 'Enter opens Add games at $size',
    );
  }

  testWidgets('empty phone library offers a focusable Add games action', (
    tester,
  ) async {
    await checkEmptyAddGames(tester, const Size(390, 844));
    expect(
      find.bySemanticsLabel('Add games'),
      findsWidgets,
      reason: 'the bar names the destination too',
    );
  });

  testWidgets('empty desktop library offers a focusable Add games action', (
    tester,
  ) async {
    await checkEmptyAddGames(tester, const Size(1280, 720));
  });

  testWidgets('empty tablet library offers a focusable Add games action', (
    tester,
  ) async {
    await checkEmptyAddGames(tester, const Size(1024, 768));
  });

  testWidgets('empty TV library offers a focusable Add games action', (
    tester,
  ) async {
    InputMode.shared.setForced('tv');
    addTearDown(() => InputMode.shared.setForced(null));
    await checkEmptyAddGames(tester, const Size(1920, 1080));
  });

  // A warm start restores games before the gate decides: first run never
  // replaces a populated library, at any viewport.
  testWidgets('a warm start with games never shows first run', (tester) async {
    final state = AppState.ephemeral()..games = List.of(games);
    await state.setSetting(libraryViewKey, CollectionView.grid.value);
    state.registry.loadCatalog({core.id: jsonEncode(core.toJson())});
    state.registry.install(core, expectedSha256: 'test-pin');
    state.loaded = true;

    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        debugShowCheckedModeBanner: false,
        home: FirstRunGate(
          state: state,
          shell: (_) => Shell(key: UniqueKey(), state: state),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(OnboardingScreen.shouldShow(state), isFalse);
    expect(find.byType(OnboardingScreen), findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
  });
}
