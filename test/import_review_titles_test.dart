// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/screens/import_screen.dart';
import 'package:ezcore/services/content_importer.dart';
import 'package:ezcore/state/app_state.dart';

import 'font_loading.dart';

/// Review names a game, not a file: no extension, no underscores, no region
/// or version tags, and the title the header or the library already knows
/// wins over the file name.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadBundledFonts();
  });

  /// Production ships its bundled cores; a bare test state has none, so a
  /// "ready" row would read as "needs a system".
  void installCore(AppState state, String id) {
    for (final m in state.registry.catalog) {
      if (m.id != id) continue;
      state.registry.install(
        m,
        expectedSha256:
            m.artifacts.values.isEmpty ? 'test' : m.artifacts.values.first,
      );
      return;
    }
  }

  GameEntry game(String path) => GameEntry(
        id: 'test-$path',
        title: path,
        system: 'gba',
        filePath: path,
        extension: 'gba',
        coreId: 'advancebit',
      );

  /// A library entry for a file that was imported earlier, under the name
  /// the player sees.
  GameEntry libraryGame(String path, String title) => GameEntry(
        id: 'lib-$path',
        title: title,
        system: 'gba',
        filePath: path,
        extension: 'gba',
        coreId: 'advancebit',
      );

  /// Opens the flow with [library] already in the collection.
  Future<AppState> open(
    WidgetTester tester, {
    Size size = const Size(1440, 900),
    List<GameEntry> library = const [],
    ImportScanFixture? scanFixture,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = AppState.ephemeral();
    addTearDown(state.dispose);
    await tester.runAsync(() async {
      await state.load();
      installCore(state, 'advancebit');
      for (final g in library) {
        state.addGame(g);
      }
      await state.addRomFolder('/Games');
    });
    await tester.pumpWidget(MaterialApp(
      home: ImportScreen(state: state, scanFixture: scanFixture),
    ));
    await tester.pump();
    return state;
  }

  /// Taps the watched-folder card and waits for Review (or for the empty
  /// result), with real I/O allowed while a real scan runs.
  Future<void> scan(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('import-source-watched')));
    await tester.runAsync(() async {
      for (var i = 0; i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump(const Duration(milliseconds: 100));
        if (find.text('Here’s what I found').evaluate().isNotEmpty ||
            find.text('No games found in this folder.').evaluate().isNotEmpty) {
          break;
        }
      }
    });
    await tester.pumpAndSettle();
  }

  List<String?> texts(WidgetTester tester) => tester
      .widgetList<Text>(find.byType(Text))
      .map((t) => t.data)
      .toList();

  testWidgets('the file name noise is gone from a review title', (tester) async {
    await open(
      tester,
      library: [
        libraryGame('Games/GBA/invented_title_v1.2.gba', 'Invented Title'),
      ],
      scanFixture: ImportScanFixture(
        root: '~/Games',
        results: [
          ImportResult(
            filePath: 'Games/GBA/invented_title_v1.2.gba',
            game: game('Games/GBA/invented_title_v1.2.gba'),
          ),
          ImportResult(
            filePath: 'Games/GBA/another_game_(Europe)_[b].gba',
            skippedReason: 'Duplicate (already in library)',
          ),
        ],
      ),
    );
    await scan(tester);

    final shown = texts(tester);
    expect(shown, contains('Invented Title'));
    expect(shown, contains('Another Game'));
    for (final t in shown.whereType<String>()) {
      expect(t, isNot(contains('_')), reason: t);
      expect(t, isNot(contains('v1.2')), reason: t);
      expect(t, isNot(contains('(Europe)')), reason: t);
      expect(t, isNot(contains('[b]')), reason: t);
      expect(t, isNot(contains('.gba')), reason: t);
    }
  });

  testWidgets('a title the library knows wins over the file name',
      (tester) async {
    await open(
      tester,
      library: [libraryGame('Games/GBA/invented_code.gba', 'Paper Lunar')],
      scanFixture: ImportScanFixture(
        root: '~/Games',
        results: [
          ImportResult(
            filePath: 'Games/GBA/invented_code.gba',
            game: game('Games/GBA/invented_code.gba'),
          ),
        ],
      ),
    );
    await scan(tester);
    expect(find.text('Paper Lunar'), findsOneWidget);
    expect(find.text('Invented Code'), findsNothing);
  });

  testWidgets('the header title is used when the file carries one',
      (tester) async {
    late Directory folder;
    late String path;
    await tester.runAsync(() async {
      folder = await Directory.systemTemp.createTemp('ezcore_review_header');
      final bytes = List<int>.filled(4096, 0xFF);
      const magic = [0x24, 0xFF, 0xAE, 0x51, 0x69, 0x9A, 0xA2, 0x21];
      for (var i = 0; i < magic.length; i++) {
        bytes[0x04 + i] = magic[i];
      }
      // The GBA cartridge header carries the game's own title at 0xA0, in a
      // 12-byte field.
      const title = 'EMBER RUN';
      for (var i = 0; i < title.length; i++) {
        bytes[0xA0 + i] = title.codeUnitAt(i);
      }
      path = '${folder.path}${Platform.pathSeparator}invented_noise_v1.gba';
      await File(path).writeAsBytes(bytes);
    });
    addTearDown(() => folder.delete(recursive: true));
    // No scripted scan: the real importer reads the header.
    await open(tester);
    await tester.runAsync(() async {
      // The watched folder is the one holding the fixture.
      final state = tester
          .widget<MaterialApp>(find.byType(MaterialApp))
          .home as ImportScreen;
      await state.state.removeRomFolder('/Games');
      await state.state.addRomFolder(folder.path);
    });
    await tester.pump();
    await scan(tester);
    // The header says it in capitals; the row reads it as a title.
    expect(find.text('Ember Run'), findsOneWidget);
    expect(find.text('Invented Noise'), findsNothing);
  });

  testWidgets('no text runs under the summary panel at 1266 px or on a phone',
      (tester) async {
    for (final size in const [Size(1266, 900), Size(390, 844)]) {
      await open(
        tester,
        size: size,
        scanFixture: ImportScanFixture(
          root: '~/Games',
          results: [
            ImportResult(
              filePath: 'Games/GBA/a-rather-long-invented-title_that-keeps-'
                  'going_and-going_v1.2.gba',
              game: game('Games/GBA/long.gba'),
            ),
          ],
        ),
      );
      await scan(tester);
      final rows = find.byType(Text).evaluate().where((e) {
        final r = tester.getRect(find.byWidget(e.widget));
        return r.width > 0 && r.height > 0;
      });
      // Every piece of text stays inside the page: nothing is drawn past the
      // right edge or under another column.
      for (final element in rows) {
        final rect = tester.getRect(find.byWidget(element.widget));
        expect(rect.right, lessThanOrEqualTo(size.width),
            reason: '$size: ${(element.widget as Text).data} runs off the page');
      }
      final list = find.byKey(const Key('import-review-list'));
      final summary = find.byKey(const Key('import-review-summary'));
      if (list.evaluate().isNotEmpty && summary.evaluate().isNotEmpty) {
        expect(tester.getRect(list).right,
            lessThanOrEqualTo(tester.getRect(summary).left),
            reason: '$size');
      }
      await tester.pumpWidget(const SizedBox());
    }
  });
}
