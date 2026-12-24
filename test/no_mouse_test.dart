// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// A player with only a keyboard or a pad reaches the games, and the outline
// always names the game that Enter would start.
import 'package:ezcore/main.dart' show shellKeyEvent;
import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/screens/game_detail_screen.dart';
import 'package:ezcore/screens/home_screen.dart';
import 'package:ezcore/screens/import_screen.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/state/input_mode.dart';
import 'package:ezcore/widgets/nav_slot.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:ezcore/widgets/collection_view.dart' show libraryViewKey;
import 'package:ezcore/widgets/game_dock.dart';
import 'package:ezcore/widgets/library_header.dart';
import 'package:ezcore/widgets/pad_navigator.dart';
import 'package:ezcore/widgets/search_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final owner = FocusOwner.shared;

  setUp(() {
    InputMode.shared.reset();
    owner.reset();
  });
  tearDown(() {
    owner.reset();
    InputMode.shared.reset();
  });

  const games = [
    GameEntry(
      id: 'a',
      title: 'Amber Road',
      filePath: '/a.gb',
      extension: '.gb',
      system: 'gb',
    ),
    GameEntry(
      id: 'b',
      title: 'Blue Harbor',
      filePath: '/b.gb',
      extension: '.gb',
      system: 'gb',
    ),
    GameEntry(
      id: 'c',
      title: 'Copper Sky',
      filePath: '/c.nes',
      extension: '.nes',
      system: 'nes',
    ),
  ];

  Future<void> pump(
    WidgetTester t, {
    List<GameEntry> games = games,
    String look = 'shelf',
    Size size = const Size(1280, 753),
    Widget Function(AppState)? page,
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final state = AppState.ephemeral()..games = games;
    await state.setSetting(libraryViewKey, look);
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        builder: (context, child) => Focus(
          canRequestFocus: false,
          onKeyEvent: (_, event) => shellKeyEvent(event),
          child: child!,
        ),
        home: Scaffold(
          body:
              page?.call(state) ?? HomeScreen(state: state, onOpenCores: () {}),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  String? focused() {
    final node = FocusManager.instance.primaryFocus;
    return node == null ? null : owner.idOf(node);
  }

  String docked(WidgetTester t) =>
      t.widget<GameDock>(find.byType(GameDock)).game.title;

  testWidgets('an empty shelf: Enter adds games straight away', (t) async {
    await pump(t, games: const []);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(find.byType(ImportScreen), findsOneWidget);
  });

  testWidgets('an empty shelf: an arrow selects Add games first', (t) async {
    await pump(t, games: const []);
    expect(focused(), isNull, reason: 'nothing is outlined for a mouse');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pumpAndSettle();
    expect(focused(), 'Add games');
  });

  const laptop = Size(1280, 753);
  // The wall is separate cards on a large window only.
  for (final (look, size) in [
    ('shelf', laptop),
    ('grid', laptop),
    ('list', laptop),
    ('wall', const Size(1440, 900)),
  ]) {
    testWidgets('$look: the dock follows the outline', (t) async {
      await pump(t, look: look, size: size);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
      expect(focused(), docked(t), reason: 'the first arrow selects');
      for (final key in [
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowLeft,
      ]) {
        await t.sendKeyEvent(key);
        await t.pumpAndSettle();
        if (games.any((g) => g.title == focused())) {
          expect(focused(), docked(t), reason: '$key');
        }
      }
    });
  }

  testWidgets('a page opened with keys starts on its main control', (t) async {
    InputMode.shared.noteKeyboard();
    await pump(t);
    expect(focused(), docked(t));
  });

  testWidgets('Escape clears the search and returns to the games', (t) async {
    await pump(t);
    await t.tap(find.byTooltip('Search'));
    await t.pump(const Duration(milliseconds: 400));
    await t.enterText(find.byType(EditableText), 'copper');
    await t.pump(const Duration(milliseconds: 400));
    InputMode.shared.noteKeyboard();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump(const Duration(milliseconds: 400));
    expect(find.byType(LibrarySearchField), findsNothing);
    expect(find.text('Amber Road'), findsWidgets);
    expect(games.map((g) => g.title), contains(focused()));
  });

  testWidgets('Escape closes the search page too', (t) async {
    await pump(t);
    InputMode.shared.noteKeyboard();
    await t.sendKeyEvent(LogicalKeyboardKey.slash);
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byType(SearchOverlay), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byType(SearchOverlay), findsNothing);
    expect(games.map((g) => g.title), contains(focused()));
  });

  testWidgets('a game page: the first arrow lands on Play', (t) async {
    await pump(
      t,
      page: (state) => GameDetailScreen(gameId: 'a', state: state),
    );
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pumpAndSettle();
    final context = FocusManager.instance.primaryFocus!.context!;
    expect(context.findAncestorWidgetOfExactType<MainControl>(), isNotNull);
  });

  testWidgets('Up at the top of an opened page never leaves it', (t) async {
    // The library's own bar stays alive under the page.
    final hidden = FocusNode();
    addTearDown(hidden.dispose);
    await pump(
      t,
      page: (_) => Focus(focusNode: hidden, child: const SizedBox.expand()),
    );
    owner.attachBar([hidden], edge: OrbitFocusEdge.top);
    t
        .state<NavigatorState>(find.byType(Navigator))
        .push(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              body: TextButton(onPressed: () {}, child: const Text('Only one')),
            ),
          ),
        );
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
    final only = FocusManager.instance.primaryFocus;
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await t.pumpAndSettle();
    expect(hidden.hasPrimaryFocus, isFalse);
    expect(FocusManager.instance.primaryFocus, same(only));
  });
}
