// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The picture with a player-chosen or core-supplied control layout.
//
// The automatic placement (the picture in the middle of the controls) is
// tuned to the built-in boards. A player who moved their controls, or a core
// that ships its own board, chose that arrangement: the picture then keeps
// the board's own placement (the layout's own screen rectangle on a larger window, the
// largest centred fit on a phone) and a control may lie over it.
//
// The safety net for every layout: the picture is never smaller than 60% of
// the size it has with the controls hidden.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:ezcore/controls/control_layout.dart';
import 'package:ezcore/controls/control_overlay.dart';
import 'package:ezcore/controls/layout_store.dart';
import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/screens/player_screen.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/state/save_sync.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'font_loading.dart';
import 'screen_checks.dart';

const _sizes = <String, Size>{
  'sideways phone': Size(844, 390),
  'phone': Size(390, 844),
  'tablet': Size(1024, 768),
};

/// One control of a made-up board.
ControlSpec _c(String id, String? input, double x, double y) => ControlSpec(
  id: id,
  type: id == 'dpad' ? ControlType.dpad : ControlType.button,
  input: input,
  rect: NormRect(x, y, 0.12, 0.2),
);

/// A board with the given controls and screen rectangle.
ControlLayout _layout(
  String id,
  List<ControlSpec> controls, {
  NormRect screen = const NormRect(0.2, 0.1, 0.6, 0.7),
}) => ControlLayout(
  id: id,
  name: id,
  systems: const ['gba'],
  orientation: LayoutOrientation.landscape,
  screen: ScreenSpec(rect: screen),
  controls: controls,
);

AppState _state() {
  final s = AppState.internal(
    persistence: null,
    saves: MemorySaveSyncProvider(),
  );
  s.games = const [
    GameEntry(
      id: 'starfall',
      title: 'Starfall Courier',
      system: 'gba',
      filePath: '/Games/starfall.gba',
      extension: 'gba',
      coreId: 'advancebit',
    ),
  ];
  return s;
}

Future<ui.Image?> _frame(WidgetTester tester) => tester.runAsync(() async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    const Rect.fromLTWH(0, 0, 240, 160),
    Paint()..color = const Color(0xFF003341),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(240, 160);
  picture.dispose();
  return image;
});

/// The picture's rectangle with the touch controls on, and off.
Future<(Rect shown, Rect hidden)> _pictures(
  WidgetTester tester,
  AppState state,
) async {
  final frame = await _frame(tester);
  Future<Rect> pump({required bool touch}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: PlayerScreen(
          gameId: 'starfall',
          state: state,
          preview: PlayerPreview(frame: frame, touchControls: touch),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    return tester.getRect(find.byKey(const Key('player-frame')));
  }

  final shown = await pump(touch: true);
  final hidden = await pump(touch: false);
  await tester.pumpWidget(const SizedBox.shrink());
  return (shown, hidden);
}

void main() {
  setUpAll(loadBundledFonts);

  // A player's own boards: each one breaks an assumption the automatic
  // placement makes about where the built-in boards put their controls.
  final custom = <String, ControlLayout>{
    'swapped': _layout('swapped', [
      _c('a', 'a', 0.05, 0.4),
      _c('b', 'b', 0.05, 0.7),
      _c('dpad', null, 0.8, 0.4),
    ]),
    'menu on top': _layout('menu on top', [
      _c('menu', 'menu', 0.02, 0.02),
      _c('a', 'a', 0.8, 0.4),
      _c('dpad', null, 0.05, 0.6),
    ]),
    'all lower left': _layout('all lower left', [
      _c('dpad', null, 0.05, 0.7),
      _c('a', 'a', 0.2, 0.75),
      _c('b', 'b', 0.35, 0.75),
    ]),
  };

  for (final entry in custom.entries) {
    for (final size in _sizes.entries) {
      testWidgets(
        'a custom layout (${entry.key}) keeps the picture at ${size.key}',
        (tester) async {
          useScreen(tester, size.value);
          final state = _state();
          // The editor saves the player's version under the built-in id it
          // replaces.
          final base = LayoutStore(
            state,
          ).defaultFor('gba', portrait: false, coreId: 'advancebit').id;
          final mine = _layout(
            base,
            entry.value.controls,
            screen: entry.value.screen.rect,
          );
          await state.setSetting(customLayoutsKey, {base: mine.toJson()});
          final (shown, hidden) = await _pictures(tester, state);
          expect(
            shown.width,
            greaterThanOrEqualTo(hidden.width * 0.6),
            reason: 'the picture shrank to $shown from $hidden',
          );
          // The board's own placement: the layout's own screen rectangle where the
          // window is large enough, the centred integer fit on a phone.
          final large = size.value.shortestSide >= 600;
          if (large) {
            final expected = mine.screen.rect.resolve(
              size.value.width,
              size.value.height,
            );
            expect(shown.left, closeTo(expected.left, 4));
            expect(shown.top, closeTo(expected.top, 4));
          } else {
            expect(
              shown.center.dx,
              closeTo(size.value.width / 2, 8),
              reason: 'the picture is not centred',
            );
          }
        },
      );
    }
  }

  for (final size in _sizes.entries) {
    testWidgets('a package layout with its own screen rectangle is used at '
        '${size.key}', (tester) async {
      useScreen(tester, size.value);
      final dir = Directory.systemTemp.createTempSync('ezcore-layout-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final core = Directory('${dir.path}/advancebit')
        ..createSync(recursive: true);
      File('${core.path}/manifest.json').writeAsStringSync(
        json.encode({
          'systems': ['gba'],
        }),
      );
      final layouts = Directory('${core.path}/layouts')
        ..createSync(recursive: true);
      final board = _layout('wide_picture', [
        _c('a', 'a', 0.85, 0.6),
        _c('dpad', null, 0.05, 0.6),
      ], screen: const NormRect(0.25, 0.2, 0.5, 0.5));
      File(
        '${layouts.path}/one.json',
      ).writeAsStringSync(json.encode(board.toJson()));
      final state = _state();
      state.coreRootPath = dir.path;
      state.packageLayouts.invalidate();
      // An invalid board is skipped without a word: make sure this one is not.
      expect(
        state.packageLayouts
            .layoutFor('advancebit', 'gba', portrait: false)
            ?.id,
        'wide_picture',
      );
      final (shown, hidden) = await _pictures(tester, state);
      // The board's own placement: the board's screen rectangle on a larger window,
      // the centred largest fit on a phone (and the same size either way).
      final expected = size.value.shortestSide >= 600
          ? board.screen.rect.resolve(size.value.width, size.value.height)
          : hidden;
      final slack = size.value.shortestSide >= 600 ? 1 : 8;
      expect(shown.left, closeTo(expected.left, slack));
      expect(shown.top, closeTo(expected.top, slack));
      expect(shown.width, greaterThanOrEqualTo(hidden.width * 0.6));
      if (size.value.shortestSide >= 600) {
        // The core's controls stay where the core drew them.
        await tester.pumpWidget(
          MaterialApp(
            theme: Tokens.theme(),
            home: PlayerScreen(
              gameId: 'starfall',
              state: state,
              preview: PlayerPreview(
                frame: await _frame(tester),
                touchControls: true,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        final overlay = tester.widget<ControlOverlay>(
          find.byType(ControlOverlay),
        );
        final a = overlay.layout.controls.firstWhere((c) => c.id == 'a');
        expect(a.rect.x, closeTo(0.85, 0.001));
        expect(a.rect.y, closeTo(0.6, 0.001));
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });
  }

  // The built-in boards keep the automatic placement: the picture between
  // the controls, and no control over it, in every system's board.
  const systems = [
    'gb',
    'gba',
    'nes',
    'snes',
    'genesis',
    'pce',
    'n64',
    'psx',
    'psp',
    'nds',
    'atari',
    'arcade',
    'generic',
  ];
  for (final system in systems) {
    for (final size in {
      'sideways phone': const Size(844, 390),
      'small sideways phone': const Size(667, 375),
      'tablet': const Size(1024, 768),
    }.entries) {
      testWidgets(
        'the built-in $system board keeps every control off the picture at '
        '${size.key}',
        (tester) async {
          useScreen(tester, size.value);
          final state = _state();
          state.games = [
            GameEntry(
              id: 'starfall',
              title: 'Starfall Courier',
              system: system,
              filePath: '/Games/starfall.gba',
              extension: 'gba',
              coreId: 'advancebit',
            ),
          ];
          final frame = await _frame(tester);
          await tester.pumpWidget(
            MaterialApp(
              theme: Tokens.theme(),
              home: PlayerScreen(
                gameId: 'starfall',
                state: state,
                preview: PlayerPreview(frame: frame, touchControls: true),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 200));
          final faults = await screenFaults(tester);
          // The picture's rectangle and each control's, measured.
          final picture = tester.getRect(find.byKey(const Key('player-frame')));
          final overlay = tester.widget<ControlOverlay>(
            find.byType(ControlOverlay),
          );
          final stage = tester.getRect(find.byType(ControlOverlay));
          for (final c in overlay.layout.controls) {
            final r = c.rect
                .resolve(stage.width, stage.height)
                .shift(stage.topLeft);
            final over = r.intersect(picture);
            expect(
              over.width <= 0 || over.height <= 0,
              isTrue,
              reason: 'control ${c.id} ($r) lies over the picture ($picture)',
            );
          }
          expect(faults, isEmpty, reason: faults.join('\n'));
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }
}
