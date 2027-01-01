// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// Every screen this job owns, at every window shape and text size: nothing
// overflows, every tap target is at least 48 px and named, and no text is cut
// that the design does not cut.
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:ezcore/controls/control_overlay.dart';
import 'package:ezcore/models/cheat.dart';
import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/screens/cheats_screen.dart';
import 'package:ezcore/screens/core_manager_screen.dart';
import 'package:ezcore/screens/core_options_screen.dart';
import 'package:ezcore/screens/game_detail_screen.dart';
import 'package:ezcore/screens/memory_search_screen.dart';
import 'package:ezcore/screens/onboarding_screen.dart';
import 'package:ezcore/screens/player_screen.dart';
import 'package:ezcore/screens/settings_screen.dart';
import 'package:ezcore/screens/vault_screen.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/state/input_mode.dart';
import 'package:ezcore/state/save_sync.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'font_loading.dart';
import 'screen_checks.dart';

/// A save provider with fixed slots, so every snapshot row has content and
/// stable ages no matter when the test runs.
class _TimedSaves extends SaveSyncProvider {
  @override
  String get id => 'test';

  DateTime _ago(Duration by) => DateTime(2026, 12, 20, 21, 30).subtract(by);

  @override
  Future<List<SaveSlot>> list(String gameId) async => [
    SaveSlot(id: 'auto', modified: _ago(Duration.zero), size: 512),
    SaveSlot(id: 'slot0', modified: _ago(const Duration(days: 1)), size: 256),
    SaveSlot(id: 'slot1', modified: _ago(const Duration(days: 3)), size: 128),
  ];

  @override
  Future<Uint8List?> download(String gameId, String slot) async =>
      Uint8List.fromList(const [1, 2, 3]);

  @override
  Future<void> upload(String gameId, String slot, Uint8List bytes) async {}

  @override
  Future<void> remove(String gameId, String slot) async {}
}

/// One screen under test: a name, how to build it, and whether its first
/// setting must be visible without scrolling.
class _Screen {
  const _Screen(this.name, this.build, {this.firstSettingVisible = false});
  final String name;
  final Widget Function(AppState s) build;
  final bool firstSettingVisible;
}

/// The app's own core catalog into [s], with one core installed, so Systems
/// has cards with real names to draw.
Future<void> _catalogLoaded(AppState s) async {
  final raw = await rootBundle.loadString('cores/catalog.json');
  final catalog = json.decode(raw) as Map<String, dynamic>;
  s.registry.loadCatalog({
    for (final e in catalog.entries) e.key: json.encode(e.value),
  });
  // The core that covers the most systems: its card's title is the long
  // "Game Boy Advance, Game Boy, Game Boy Color" list.
  final widest = s.registry.catalog.reduce(
    (a, b) => b.systems.length > a.systems.length ? b : a,
  );
  s.registry.install(widest, expectedSha256: widest.artifacts.values.first);
}

AppState _state() {
  final s = AppState.internal(persistence: null, saves: _TimedSaves());
  s.games = const [
    GameEntry(
      id: 'lanterns',
      title: 'Lanterns of Vell',
      system: 'nds',
      filePath: '/Games/lanterns.nds',
      extension: 'nds',
      coreId: 'dualscreen',
      year: 2008,
      fileSize: 64 << 20,
      favorite: true,
      stateCount: 4,
    ),
  ];
  s.cheatsByGame['lanterns'] = const [
    CheatEntry(index: 0, desc: 'Infinite health', code: '00', enabled: true),
    CheatEntry(index: 1, desc: 'Max gold', code: '01', enabled: true),
    CheatEntry(index: 2, desc: 'Broken code', code: 'ZZ'),
  ];
  return s;
}

Widget _app(Widget home) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: Tokens.theme(),
  home: home,
);

final _screens = <_Screen>[
  _Screen(
    'game page',
    (s) => _app(GameDetailScreen(gameId: 'lanterns', state: s)),
  ),
  _Screen('cheats', (s) => _app(CheatsScreen(gameId: 'lanterns', state: s))),
  // Systems with the shipped core list, so every card draws a real name
  // (the catalog is the app's own asset, not a game).
  _Screen(
    'systems',
    (s) => _app(
      FutureBuilder(
        future: _catalogLoaded(s),
        builder: (context, _) => CoreManagerScreen(state: s),
      ),
    ),
  ),
  _Screen(
    'core options',
    (s) => _app(
      Scaffold(
        body: CoreOptionsSheet(state: s, coreId: 'dualscreen'),
      ),
    ),
  ),
  _Screen(
    'memory search',
    (s) => _app(
      MemorySearchScreen(
        host: MemorySearchHost(
          capture: () async => const [],
          setPaused: (_) async {},
          isPaused: () => true,
        ),
        gameTitle: 'Lanterns of Vell',
        families: const ['nds_actionreplay'],
        onSave: (code, label) async {},
      ),
    ),
  ),
  _Screen(
    'settings',
    (s) => _app(SettingsScreen(state: s)),
    // A setting must be on screen without scrolling: the pills share rows
    // and leave the first row's settings visible.
    firstSettingVisible: true,
  ),
  _Screen('capsule', (s) => _app(VaultScreen(state: s))),
  _Screen('first run', (s) => _app(OnboardingScreen(state: s))),
  _Screen(
    'first run: input',
    (s) => _app(OnboardingScreen(state: s, initialStep: 1)),
  ),
  _Screen(
    'first run: look',
    (s) => _app(OnboardingScreen(state: s, initialStep: 2)),
  ),
  _Screen(
    'first run: systems',
    (s) => _app(
      FutureBuilder(
        future: _catalogLoaded(s),
        builder: (context, _) => OnboardingScreen(state: s, initialStep: 3),
      ),
    ),
  ),
];

/// A flat still, the shape of a captured frame.
Future<ui.Image?> _frame(WidgetTester tester, Size size) async {
  return tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    Canvas(
      recorder,
    ).drawRect(Offset.zero & size, Paint()..color = const Color(0xFF003341));
    final picture = recorder.endRecording();
    final image = await picture.toImage(
      size.width.round(),
      size.height.round(),
    );
    picture.dispose();
    return image;
  });
}

void main() {
  setUpAll(loadBundledFonts);
  // The TV modifier follows the last input device; a test that forces it
  // must not leak into the next one.
  tearDown(() => InputMode.shared.setForced(null));

  for (final screen in _screens) {
    for (final entry in screenSizes.entries) {
      for (final scale in screenTextScales) {
        testWidgets('${screen.name} is usable at ${entry.key} at text $scale', (
          tester,
        ) async {
          useScreen(tester, entry.value);
          final state = _state();
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(
                size: entry.value,
                textScaler: TextScaler.linear(scale),
                // The space scenes twinkle forever; a still scene keeps
                // pumpAndSettle honest without changing any measurement.
                disableAnimations: true,
              ),
              child: screen.build(state),
            ),
          );
          await tester.pumpAndSettle();
          final faults = await screenFaults(tester);
          // Where Settings shows its section pills and rows (from 700 wide;
          // a phone portrait shows the section index instead): the pills
          // wrap, so a pill that fills its row (a Center with no widthFactor
          // inside the 48 px target) stacks them one per row and pushes every
          // setting below the fold.
          final tab = find.text('Appearance');
          if (screen.firstSettingVisible && entry.value.width >= 700) {
            expect(tab, findsWidgets, reason: 'no Appearance pill');
            // The pill families wrap their sections side by side; the wide
            // compositions keep the design's vertical tab column.
            final pills =
                entry.value.height > entry.value.width ||
                entry.value.height < 650;
            if (pills) {
              final row = find.text('Play');
              expect(row, findsWidgets, reason: 'no Play pill');
              expect(
                tester.getCenter(row.first).dy,
                closeTo(tester.getCenter(tab.first).dy, 1),
                reason: 'the pills stack one per row instead of sharing one',
              );
            }
            final first = find.text('Text size');
            expect(first, findsWidgets, reason: 'no first setting');
            expect(
              tester.getRect(first.first).top,
              lessThan(entry.value.height),
              reason: 'the first setting is below the fold',
            );
          }
          expect(faults, isEmpty, reason: faults.join('\n'));
          await tester.pumpWidget(const SizedBox.shrink());
        });
      }
    }
  }

  // A television: the same screens at 1.33 scale with an 18 px text floor.
  // Only the TV sizes, so the matrix stays quick.
  for (final screen in _screens) {
    for (final entry in {
      'TV': const Size(1920, 1080),
      'small TV': const Size(1280, 720),
    }.entries) {
      testWidgets('${screen.name} is usable on a ${entry.key}', (tester) async {
        InputMode.shared.setForced('tv');
        useScreen(tester, entry.value);
        final state = _state();
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(size: entry.value, disableAnimations: true),
            child: screen.build(state),
          ),
        );
        await tester.pumpAndSettle();
        // The design's TV floor: 18 px on screen, and the TV draws at 1.33
        // scale, so 18 / 1.33 is the smallest logical size allowed.
        final faults = await screenFaults(tester, minText: 18 / 1.33);
        expect(faults, isEmpty, reason: faults.join('\n'));
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  // A sideways phone is short: every action on the game page must stay on
  // one row, with the snapshots still on the screen.
  for (final size in const [Size(844, 390), Size(667, 375)]) {
    testWidgets('game page keeps one row of actions at $size', (tester) async {
      useScreen(tester, size);
      final state = _state();
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(size: size, disableAnimations: true),
          child: _app(GameDetailScreen(gameId: 'lanterns', state: state)),
        ),
      );
      await tester.pumpAndSettle();
      final tops = [
        for (final label in ['Resume', 'From start', 'Cheats · 2'])
          if (find.text(label).evaluate().isNotEmpty)
            tester.getRect(find.text(label).first).top,
      ];
      // One row means every action's top is within a pixel of the others
      // (labels of different heights centre by a fraction of a pixel).
      expect(
        tops.reduce((a, b) => a > b ? a : b) -
            tops.reduce((a, b) => a < b ? a : b),
        lessThan(2),
        reason: 'actions fell onto $tops',
      );
      final favourite = find.bySemanticsLabel(
        RegExp('favourites', caseSensitive: false),
      );
      expect(favourite, findsWidgets);
      expect(
        (tester.getRect(favourite.first).center.dy - tops.first).abs(),
        lessThan(24),
        reason: 'the heart is on its own row',
      );
      final snapshots = find.text('Snapshots');
      expect(snapshots, findsOneWidget);
      expect(
        tester.getRect(snapshots).bottom,
        lessThan(size.height),
        reason: 'the snapshot header is off the screen',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  // A sideways phone: the picture is as large as fits between the controls,
  // keeps its shape, and is at least 400 px wide on the 844 and 932 windows.
  for (final entry in {
    'sideways phone': const Size(844, 390),
    'small sideways phone': const Size(667, 375),
    'large sideways phone': const Size(932, 430),
  }.entries) {
    testWidgets(
      'player picture fills the space between the controls at ${entry.key}',
      (tester) async {
        useScreen(tester, entry.value);
        final state = _state();
        final frame = await _frame(tester, const Size(240, 160));
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(size: entry.value),
            child: _app(
              PlayerScreen(
                gameId: 'lanterns',
                state: state,
                preview: PlayerPreview(frame: frame, touchControls: true),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        final picture = tester.getRect(find.byKey(const Key('player-frame')));
        // The game's own 3:2 shape, kept.
        expect(picture.width / picture.height, closeTo(1.5, 0.01));
        // As large as the space between the controls allows: the gap from
        // the d-pad to the picture and from the picture to B is small.
        final overlay = tester.widget<ControlOverlay>(
          find.byType(ControlOverlay),
        );
        final stage = tester.getRect(find.byType(ControlOverlay));
        Rect rect(String id) => overlay.layout.controls
            .firstWhere((c) => c.id == id)
            .rect
            .resolve(stage.width, stage.height)
            .shift(stage.topLeft);
        // As large as fits: within 15% of the largest picture the band and
        // the height allow (the design prefers the whole-number scale, which
        // can leave up to that much room).
        final bandLeft = rect('dpad').right + 8;
        final bandRight =
            [
              rect('b').left,
              rect('a').left,
              rect('x').left,
              rect('y').left,
            ].reduce((p, q) => p < q ? p : q) -
            8;
        final byWidth = bandRight - bandLeft;
        final byHeight = stage.height * 1.5;
        final fit = byWidth < byHeight ? byWidth : byHeight;
        expect(
          picture.width,
          greaterThan(fit * 0.85),
          reason:
              'the picture ($picture) is far smaller than the $fit that fit',
        );
        // 400 px is the review's floor where the window is 844 or wider; a
        // 667 window is narrower and has less room.
        if (entry.value.width >= 844) {
          expect(picture.width, greaterThanOrEqualTo(400));
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  // The player is its own case: it needs a preview frame and a game, and the
  // touch controls must stay off the picture on every size.
  for (final entry in screenSizes.entries) {
    for (final scale in [1.0, 1.3]) {
      testWidgets('player is usable at ${entry.key} at text $scale', (
        tester,
      ) async {
        useScreen(tester, entry.value);
        final state = _state();
        final portrait = entry.value.height > entry.value.width;
        final frame = await _frame(
          tester,
          portrait ? const Size(256, 384) : const Size(240, 160),
        );
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(
              size: entry.value,
              textScaler: TextScaler.linear(scale),
            ),
            child: _app(
              PlayerScreen(
                gameId: 'lanterns',
                state: state,
                preview: PlayerPreview(frame: frame, touchControls: true),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        final picture = tester.getRect(find.byKey(const Key('player-frame')));
        final overlay = tester.widget<ControlOverlay>(
          find.byType(ControlOverlay),
        );
        final stage = tester.getRect(find.byType(ControlOverlay));
        final controls = [
          for (final c in overlay.layout.controls)
            (
              name: c.id,
              rect: c.rect
                  .resolve(stage.width, stage.height)
                  .shift(stage.topLeft),
            ),
        ];
        final faults = await screenFaults(
          tester,
          picture: picture,
          controls: controls,
          controlsOpacity: overlay.layout.opacity,
        );
        expect(faults, isEmpty, reason: faults.join('\n'));
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
}
