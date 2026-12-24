// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The user's own lists of games: kept over a restart, made and changed from a
// game's options, and shown as filters in the library at every size.
import 'dart:io';

import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/screens/home_screen.dart';
import 'package:ezcore/services/local_data_dir.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/state/input_mode.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:ezcore/widgets/collection_view.dart' show libraryViewKey;
import 'package:ezcore/widgets/library_header.dart';
import 'package:ezcore/widgets/snapshot_menu.dart';
import 'package:ezcore/state/save_sync.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'font_loading.dart';
import 'screen_checks.dart';

GameEntry _game(String id, String title, String system) => GameEntry(
  id: id,
  title: title,
  system: system,
  filePath: '/games/$id',
  extension: system,
);

final _games = [
  _game('lanterns', 'Lanterns of Vell', 'gba'),
  _game('aurora', 'Aurora Drift', 'nes'),
  _game('tidal', 'Tidal Keep', 'nes'),
];

AppState _state() => AppState.ephemeral()..games = _games;

class _Folder implements LocalDataDirProvider {
  _Folder(this.dir);
  final Directory dir;
  @override
  Future<Directory> localDataDir() async => dir;
  @override
  String localDataDirPath() => dir.path;
}

void main() {
  setUpAll(loadBundledFonts);

  group('the lists', () {
    test('make, fill, empty, rename, reorder and delete', () async {
      final s = _state();
      await s.addCollection(' Rainy days ', gameId: 'aurora');
      await s.addCollection('With Sam');
      final [rainy, sam] = s.collections;
      expect(rainy.name, 'Rainy days');
      expect(s.gamesIn(rainy).single.id, 'aurora');
      await s.setInCollection(sam.id, 'tidal', true);
      await s.setInCollection(sam.id, 'tidal', true);
      expect(s.collections.last.gameIds, ['tidal'], reason: 'once only');
      await s.setInCollection(rainy.id, 'aurora', false);
      expect(s.gamesIn(s.collections.first), isEmpty);
      await s.renameCollection(sam.id, 'Couch');
      await s.moveCollection(sam.id, -1);
      expect(s.collections.map((c) => c.name), ['Couch', 'Rainy days']);
      await s.moveCollection(sam.id, -1);
      expect(s.collections.first.name, 'Couch', reason: 'already first');
      await s.deleteCollection(rainy.id);
      expect(s.collections.single.name, 'Couch');
      expect(s.games, _games, reason: 'games stay');
    });

    test('a name must exist and be free', () async {
      final s = _state();
      await s.addCollection('Couch');
      expect(s.collectionNameProblem('  '), isNotNull);
      expect(s.collectionNameProblem('couch'), isNotNull);
      expect(
        s.collectionNameProblem('Couch', except: s.collections.single.id),
        isNull,
      );
    });

    test('a removed game is back in its lists when it returns', () async {
      final s = _state();
      await s.addCollection('Couch', gameId: 'tidal');
      s.removeGame('tidal');
      expect(s.gamesIn(s.collections.single), isEmpty);
      s.addGame(_games.last);
      expect(s.gamesIn(s.collections.single).single.id, 'tidal');
    });

    test('they survive a restart, and damaged ones are left out', () async {
      final dir = Directory.systemTemp.createTempSync('ezcore_collections_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final before = AppState(dirProvider: _Folder(dir))..games = _games;
      await before.addCollection('Couch', gameId: 'aurora');
      final after = AppState(dirProvider: _Folder(dir));
      await after.load();
      expect(after.collections.single.name, 'Couch');
      expect(after.collections.single.gameIds, ['aurora']);
      await after.setSetting(AppState.collectionsKey, [
        7,
        {'name': 'No id'},
        {
          'id': 'x',
          'name': 'Kept',
          'games': [1, 'aurora'],
        },
      ]);
      expect(after.collections.single.name, 'Kept');
      expect(after.collections.single.gameIds, ['aurora']);
    });
  });

  Future<void> library(WidgetTester t, AppState state, Size size) async {
    useScreen(t, size);
    InputMode.shared.reset();
    addTearDown(InputMode.shared.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: state,
            builder: (_, _) => HomeScreen(state: state),
          ),
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 600));
  }

  Future<void> tapRow(WidgetTester t, String label) async {
    final row = find.byKey(ValueKey('orbit-sheet-row-$label'));
    await t.ensureVisible(row);
    await t.tap(row);
    await t.pumpAndSettle();
  }

  testWidgets('a game goes into a new collection, which filters the library', (
    t,
  ) async {
    final state = _state();
    await state.setSetting(libraryViewKey, 'grid');
    await library(t, state, const Size(1440, 900));
    await t.tap(find.byTooltip('More options').last);
    await t.pumpAndSettle();
    await tapRow(t, 'Collections');
    await tapRow(t, 'New collection');
    // The suggested name is good enough for a controller.
    expect(find.text('Collection 1'), findsOneWidget);
    await t.enterText(find.byType(TextField).last, 'Couch');
    await t.tap(find.text('Create'));
    await t.pumpAndSettle();
    expect(find.text('Added'), findsOneWidget);
    await tapRow(t, 'Done');

    final chip = find.descendant(
      of: find.byType(LibraryChips),
      matching: find.text('Couch'),
    );
    await t.tap(chip);
    await t.pumpAndSettle();
    final inside = state.gamesIn(state.collections.single).single;
    for (final g in _games) {
      expect(
        find.text(g.title),
        g == inside ? findsWidgets : findsNothing,
        reason: g.title,
      );
    }

    await t.longPress(chip);
    await t.pumpAndSettle();
    await tapRow(t, 'Delete collection');
    await t.tap(find.text('Delete'));
    await t.pumpAndSettle();
    expect(state.collections, isEmpty);
    expect(find.text('Aurora Drift'), findsWidgets, reason: 'all games again');
  });

  testWidgets('a taken name is refused with the reason', (t) async {
    final state = _state();
    await state.addCollection('Couch');
    await library(t, state, const Size(390, 844));
    await t.longPress(find.text('Couch'));
    await t.pumpAndSettle();
    await state.addCollection('Rainy');
    await tapRow(t, 'Rename');
    await t.enterText(find.byType(TextField).last, 'rainy');
    await t.tap(find.text('Rename'));
    await t.pump();
    expect(
      find.text('You already have a collection with this name.'),
      findsOneWidget,
    );
    await t.enterText(find.byType(TextField).last, 'Sofa');
    await t.tap(find.text('Rename'));
    await t.pumpAndSettle();
    expect(state.collections.first.name, 'Sofa');
  });

  testWidgets('a snapshot name that cannot be used says why', (t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => askSnapshotName(
              context,
              SaveSlot(id: 'slot1', modified: DateTime(2026), size: 1),
            ),
            child: const Text('ask'),
          ),
        ),
      ),
    );
    await t.tap(find.text('ask'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '../x');
    await t.tap(find.text('Rename'));
    await t.pump();
    expect(find.text(checkSnapshotName('../x')!), findsOneWidget);
  });

  testWidgets('screens without chips choose the list from the title', (
    t,
  ) async {
    for (final size in const [
      Size(844, 390),
      Size(1024, 768),
      Size(820, 1180),
    ]) {
      final state = _state();
      await state.addCollection('Couch', gameId: 'tidal');
      await library(t, state, size);
      expect(find.byType(LibraryChips), findsNothing);
      await t.tap(find.text('Library'));
      await t.pumpAndSettle();
      await tapRow(t, 'Couch');
      expect(find.text('Library'), findsNothing, reason: '$size');
      expect(find.text('Couch'), findsOneWidget, reason: '$size');
      expect(find.text('Aurora Drift'), findsNothing, reason: '$size');
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a long name fits every size and text size', (t) async {
    for (final size in const [
      Size(320, 568),
      Size(390, 844),
      Size(844, 390),
      Size(1024, 768),
      Size(800, 500),
    ]) {
      for (final scale in const [1.0, 1.3, 2.0]) {
        final state = _state();
        await state.addCollection('W' * 40, gameId: 'tidal');
        t.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        await library(t, state, size);
        if (find.byType(LibraryChips).evaluate().isEmpty) {
          await t.tap(find.text('Library'));
          await t.pumpAndSettle();
          await tapRow(t, 'W' * 40);
        }
        expect(t.takeException(), isNull, reason: '$size at $scale');
        await t.pumpWidget(const SizedBox());
      }
    }
  });
}
