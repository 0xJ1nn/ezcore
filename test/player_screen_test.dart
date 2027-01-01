// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ezcore/controls/control_overlay.dart';
import 'package:ezcore/emu/core_session_backend.dart';
import 'package:ezcore/emu/pcm_output.dart';
import 'package:ezcore/emu/player_controller.dart';
import 'package:ezcore/services/player_window.dart';
import 'package:ezcore/services/gamepad.dart';
import 'package:ezcore/services/pad_players.dart';
import 'package:ezcore/services/local_data_dir.dart';
import 'package:ezcore/models/cheat.dart';
import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/emu/play_clock.dart';
import 'package:ezcore/screens/game_detail_screen.dart';
import 'package:ezcore/screens/player_screen.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/state/save_sync.dart';
import 'package:ezcore/theme/symbols.dart';
import 'package:ezcore/theme/tokens.dart';

/// A save provider with fixed timestamps, so the snapshot copy is stable.
class _FixedSaves extends SaveSyncProvider {
  _FixedSaves(this.slots);
  final Map<String, List<SaveSlot>> slots;
  final Map<String, Map<String, Uint8List>> _bytes = {};
  final Map<String, Map<String, Uint8List>> thumbnails = {};

  /// When true, storing a still fails the way a read-only vault would.
  bool rejectStills = false;

  /// Puts bytes in a slot without the timestamp bookkeeping of a save.
  void seed(String gameId, String slot, Uint8List bytes) {
    _bytes.putIfAbsent(gameId, () => {})[slot] = bytes;
  }

  /// Pinned slots, as the local vault keeps them.
  final Map<String, Set<String>> pins = {};

  @override
  Future<Set<String>> locked(String gameId) async =>
      Set<String>.of(pins[gameId] ?? const {});

  @override
  Future<void> setLocked(String gameId, String slot, bool locked) async {
    final set = pins.putIfAbsent(gameId, () => {});
    if (locked) {
      set.add(slot);
    } else {
      set.remove(slot);
    }
  }

  @override
  String get id => 'test';

  @override
  Future<List<SaveSlot>> list(String gameId) async =>
      List<SaveSlot>.from(slots[gameId] ?? const []);

  @override
  Future<Uint8List?> download(String gameId, String slot) async =>
      _bytes[gameId]?[slot];

  @override
  Future<void> upload(String gameId, String slot, Uint8List bytes) async {
    _bytes.putIfAbsent(gameId, () => {})[slot] = bytes;
    final list = slots.putIfAbsent(gameId, () => []);
    list.removeWhere((s) => s.id == slot);
    list.add(SaveSlot(id: slot, modified: DateTime.now(), size: bytes.length));
  }

  @override
  Future<void> remove(String gameId, String slot) async {
    _bytes[gameId]?.remove(slot);
    thumbnails[gameId]?.remove(slot);
    slots[gameId]?.removeWhere((s) => s.id == slot);
  }

  @override
  Future<Uint8List?> thumbnail(String gameId, String slot) async =>
      thumbnails[gameId]?[slot];

  @override
  Future<void> putThumbnail(String gameId, String slot, Uint8List png) async {
    if (rejectStills) throw StateError('still folder is read-only');
    thumbnails.putIfAbsent(gameId, () => {})[slot] = png;
  }
}

/// A session backend that answers a scripted save; the preview never opens
/// a real core, so only the save path is exercised.
class _SaveBackend implements CoreSessionBackend {
  @override
  Future<bool> attachVideo(int window, int width, int height) async => false;
  int saves = 0;

  /// RetroPad ids the game itself received.
  final gameButtons = <int>[];

  @override
  Future<void> button(int id, bool pressed, {int port = 0}) async {
    if (pressed) gameButtons.add(id);
  }

  /// What the core's state is now: a save reads it, a restore puts it back.
  Uint8List current = Uint8List.fromList([7, 7, 7, 7]);

  @override
  Future<GamePicture?> picture() async => null;
  @override
  Future<Uint8List> save() async {
    saves++;
    return current;
  }

  /// The last bytes handed back to the core by a restore.
  Uint8List? get restored => _restored;
  Uint8List? _restored;

  @override
  Future<void> restore(Uint8List bytes) async {
    _restored = bytes;
    current = bytes;
  }

  @override
  Future<void> close() async {}

  @override
  Future<void> pause(bool paused) async {}

  @override
  Future<Map<String, dynamic>?> frame({int count = 1}) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// A silent sink, so a preview player never opens a real audio device.
class _SilentAudio implements PcmOutput {
  @override
  String get sinkName => 'test';
  @override
  Future<void> start(double sampleRate) async {}
  @override
  Future<void> write(Uint8List stereoS16) async {}
  @override
  Future<void> stop() async {}
}

/// A preview player on the scripted backend: a preview skips the launch that
/// would otherwise install it. Running lets button events through, and the
/// silent sink keeps the real audio device out of the test.
PlayerController _previewPlayer(_SaveBackend backend) =>
    PlayerController(audio: _SilentAudio())..useBackend(backend);

AppState _state({SaveSyncProvider? saves}) {
  final state = saves == null
      ? AppState.ephemeral()
      : AppState.internal(persistence: null, saves: saves);
  state.games = const [
    GameEntry(
      id: 'lanterns',
      title: 'Lanterns of Vell',
      system: 'nds',
      extension: 'nds',
      filePath: '/games/lanterns.nds',
      coreId: 'dualscreen',
    ),
  ];
  state.cheatsByGame['lanterns'] = const [
    CheatEntry(index: 0, desc: 'Infinite health', code: '00', enabled: true),
    CheatEntry(index: 1, desc: 'Max gold', code: '01', enabled: true),
  ];
  return state;
}

AppState _gbaState() {
  final state = _state();
  state.games = const [
    GameEntry(
      id: 'starfall',
      title: 'Starfall Courier',
      system: 'gba',
      extension: 'gba',
      filePath: '/games/starfall.gba',
      coreId: 'advancebit',
    ),
  ];
  state.cheatsByGame.remove('lanterns');
  return state;
}

Future<ui.Image> _frame(WidgetTester tester, Size size) async {
  final recorder = ui.PictureRecorder();
  Canvas(
    recorder,
  ).drawRect(Offset.zero & size, Paint()..color = const Color(0xFF003341));
  final picture = recorder.endRecording();
  final image = await tester.runAsync(() async {
    final image = await picture.toImage(
      size.width.round(),
      size.height.round(),
    );
    picture.dispose();
    return image;
  });
  return image!;
}

Future<void> _pumpPlayer(
  WidgetTester tester, {
  required AppState state,
  PlayerController? previewPlayer,
  String gameId = 'lanterns',
  Size size = const Size(1440, 900),
  Size frameSize = const Size(120, 90),
  bool touch = false,
  String? slot = 'auto',
  CoreSessionBackend? backend,
  bool frame = true,
  Future<Uint8List?> Function(ui.Image? frame)? captureStill,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final picture = frame ? await _frame(tester, frameSize) : null;
  if (previewPlayer != null) {
    PlayerScreen.debugPlayerFactory = () => previewPlayer;
    addTearDown(() => PlayerScreen.debugPlayerFactory = null);
  }
  await tester.pumpWidget(
    MaterialApp(
      theme: Tokens.theme(),
      home: PlayerScreen(
        gameId: gameId,
        state: state,
        initialSlot: slot,
        preview: PlayerPreview(
          frame: picture,
          touchControls: touch,
          backend: backend,
          captureStill: captureStill,
          sessionMinutes: 38,
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
  // A preview skips the launch, so nothing would ever mark the player running;
  // do it now that the screen has applied its session settings, as opening a
  // game would.
  previewPlayer?.running = true;
}

/// A PNG of a flat [size] field, the shape of a captured still.
Future<Uint8List> _stillPng(WidgetTester tester, Size size) async {
  final image = await _frame(tester, size);
  final data = await tester.runAsync(
    () => image.toByteData(format: ui.ImageByteFormat.png),
  );
  image.dispose();
  return data!.buffer.asUint8List();
}

/// Lets a decoded still arrive. The codec's work is real async, so the test
/// waits outside its fake clock before pumping the rebuild into place.
Future<void> _settleStills(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 100)),
  );
  await tester.pump();
}

/// Taps Save and lets the tap's handler start before waiting on its work.
Future<void> _tapSave(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('pause-row-save')));
  await tester.pump();
}

/// Runs real time until [done] holds, pumping between checks. Saving writes
/// snapshots with real file IO, so a fixed delay races completion on Windows.
Future<void> _waitUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 250; i++) {
    if (done()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

Future<void> _openPause(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('player-hud')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 700));
}

/// Sends one controller button event as a connected pad would.
Future<void> _sendPad(
  WidgetTester tester,
  String code, {
  bool pressed = true,
}) async {
  GamepadService.shared.testEmit(GamepadEvent(code, pressed));
  await tester.pump();
}

Future<void> _dispose(WidgetTester tester, AppState state) async {
  await tester.pumpWidget(const SizedBox());
  state.dispose();
}

void main() {
  // Player UI: failure chrome, the fading HUD, the receded pause layer, the
  // three device layouts, and the actions the pause menu must keep.
  testWidgets('missing core shows launch failure, not simulated gameplay', (
    tester,
  ) async {
    final state = AppState.ephemeral();
    state.addGame(
      const GameEntry(
        id: 'missing',
        title: 'Missing content',
        system: 'gba',
        extension: 'gba',
        filePath: '/missing.gba',
        coreId: 'missing',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(gameId: 'missing', state: state),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Launch failed'), findsOneWidget);
    expect(find.textContaining('Native canvas binds'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('the HUD fades after five seconds; the launch toast says so', (
    tester,
  ) async {
    final state = _state();
    await _pumpPlayer(tester, state: state);
    expect(find.byKey(const Key('player-hud')), findsOneWidget);
    expect(find.text('Picked up where you left off'), findsOneWidget);
    expect(
      tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
      1,
    );

    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 700));
    expect(
      tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
      0,
    );
    expect(find.text('Picked up where you left off'), findsNothing);
    await _dispose(tester, state);
  });

  testWidgets('a fresh launch names the game in the toast', (tester) async {
    final state = _state();
    await _pumpPlayer(tester, state: state, slot: null);
    expect(find.text('Starting Lanterns of Vell'), findsOneWidget);
    await _dispose(tester, state);
  });

  testWidgets('the frame recedes to 56% and tilts when paused', (tester) async {
    final now = DateTime.now();
    final yesterday = DateTime(now.year, now.month, now.day - 1, 21, 30);
    final saves = _FixedSaves({
      'lanterns': [
        SaveSlot(id: 'auto', modified: now, size: 8),
        SaveSlot(id: 'slot0', modified: yesterday, size: 8),
        SaveSlot(
          id: 'slot1',
          modified: now.subtract(const Duration(days: 3)),
          size: 8,
        ),
        SaveSlot(
          id: 'crash-1',
          modified: now.subtract(const Duration(days: 8)),
          size: 8,
        ),
      ],
    });
    final state = _state(saves: saves);
    await _pumpPlayer(tester, state: state);

    await _openPause(tester);
    expect(find.text('Lanterns of Vell'), findsOneWidget);
    expect(find.text('TAKE A BREATHER'), findsNothing);
    expect(
      find.text('Nintendo DS · dualscreen · session 38 min'),
      findsOneWidget,
    );
    for (final id in const [
      'resume',
      'save',
      'load',
      'cheats',
      'controls',
      'restart',
      'quit',
    ]) {
      expect(find.byKey(ValueKey('pause-row-$id')), findsOneWidget);
    }
    expect(find.byIcon(Symbols.tune), findsOneWidget);
    expect(find.byIcon(Symbols.sportsEsports), findsNothing);
    expect(find.text('4 saved'), findsOneWidget);
    expect(find.text('2 on'), findsOneWidget);
    expect(find.text('Snapshots'), findsOneWidget);
    expect(
      find.textContaining('Slot 1 · Yesterday 21:30', findRichText: true),
      findsOneWidget,
    );
    expect(
      find.textContaining('Slot 2 · 3 days ago', findRichText: true),
      findsOneWidget,
    );
    expect(
      find.textContaining('Last week', findRichText: true),
      findsOneWidget,
    );

    final recede = tester.widget<Transform>(
      find.byKey(const Key('player-frame-recede')),
    );
    final m = recede.transform;
    expect(
      math.sqrt(m.entry(0, 0) * m.entry(0, 0) + m.entry(0, 2) * m.entry(0, 2)),
      closeTo(0.56, 0.01),
    );
    expect(
      math.atan2(m.entry(0, 2), m.entry(0, 0)),
      closeTo(8 * math.pi / 180, 0.01),
    );
    // The receded frame keeps a soft -30px 50px 90px -24px shadow.
    final decorated = tester.widget<DecoratedBox>(
      find.descendant(
        of: find.byKey(const Key('player-frame')),
        matching: find.byType(DecoratedBox),
      ),
    );
    final shadow = (decorated.decoration as BoxDecoration).boxShadow!.single;
    expect(shadow.offset, const Offset(-30, 50));
    expect(shadow.blurRadius, 90);
    expect(shadow.spreadRadius, -24);
    await _dispose(tester, state);
  });

  testWidgets('a turned core changes the stage box to its display shape', (
    tester,
  ) async {
    final state = _state();
    // A wide frame, upright: the desktop stage fits it by its width.
    await _pumpPlayer(
      tester,
      state: state,
      size: const Size(1440, 900),
      frameSize: const Size(160, 90),
    );
    final upright = tester.getRect(find.byKey(const Key('player-frame')));
    expect(upright.width, greaterThan(upright.height));
    await _dispose(tester, state);

    // The same frame with the core's quarter turn: the stage must lay it out
    // by the displayed shape, which is tall.
    final turned = _state();
    final player = _previewPlayer(_SaveBackend())..rotation = 1;
    await _pumpPlayer(
      tester,
      state: turned,
      size: const Size(1440, 900),
      frameSize: const Size(160, 90),
      previewPlayer: player,
    );
    final box = tester.getRect(find.byKey(const Key('player-frame')));
    expect(
      box.height,
      greaterThan(box.width),
      reason: 'a quarter turn makes the wide frame tall on screen',
    );
    await _dispose(tester, turned);
  });

  testWidgets('phone portrait puts the HUD on top and the pad below the game', (
    tester,
  ) async {
    final state = _state();
    await _pumpPlayer(
      tester,
      state: state,
      size: const Size(390, 844),
      frameSize: const Size(130, 194),
      touch: true,
    );

    // The picture is full-bleed and the menu chip stays centred above it.
    expect(
      tester.getRect(find.byKey(const Key('player-frame'))),
      rectMoreOrLessEquals(const Rect.fromLTWH(0, 56, 390, 582), epsilon: 0.1),
    );
    expect(
      tester.getCenter(find.byKey(const Key('player-hud'))).dx,
      closeTo(195, 1),
    );
    // The touch HUD uses the pause glyph, not a hamburger.
    expect(find.byIcon(Symbols.pause), findsOneWidget);
    final layout = tester
        .widget<ControlOverlay>(find.byType(ControlOverlay))
        .layout;
    Rect rect(String id) =>
        layout.controls.firstWhere((c) => c.id == id).rect.resolve(390, 844);
    expect(rect('a').center.dx, closeTo(344, 2));
    expect(rect('a').center.dy, closeTo(759, 2));
    expect(rect('y').center.dx, closeTo(259, 2));
    expect(rect('x').center.dy, closeTo(717, 2));
    expect(rect('b').center.dy, closeTo(801, 2));
    expect(rect('dpad').center.dx, closeTo(87.5, 2));
    expect(rect('select').center.dx, closeTo(161, 2));
    expect(rect('start').center.dx, closeTo(233, 2));
    // The touch board owns the menu, so there is no duplicate menu control.
    expect(layout.controls.any((c) => c.id == 'menu'), isFalse);
    await _dispose(tester, state);
  });

  testWidgets('phone landscape keeps the game centred and A/B in the gutter', (
    tester,
  ) async {
    final state = _gbaState();
    await _pumpPlayer(
      tester,
      state: state,
      gameId: 'starfall',
      size: const Size(844, 390),
      frameSize: const Size(120, 80),
      touch: true,
    );

    expect(
      tester.getRect(find.byKey(const Key('player-frame'))),
      rectMoreOrLessEquals(
        // The design's 480x320 picture (2b) sits between the d-pad and the
        // face buttons; the notch's side insets narrow the stage, so the
        // picture gives way by a smaller scale rather than running under a
        // control.
        const Rect.fromLTWH(173.8, 12, 480, 320),
        epsilon: 0.2,
      ),
    );
    // The HUD gives way to the touch menu button.
    expect(find.byKey(const Key('player-hud')), findsNothing);
    final layout = tester
        .widget<ControlOverlay>(find.byType(ControlOverlay))
        .layout;
    Rect rect(String id) =>
        layout.controls.firstWhere((c) => c.id == id).rect.resolve(844, 390);
    // A/B are 64 px circles beside the frame; B sits 32 px past its right
    // edge at 63% height, and A is up and to the right of B.
    expect(rect('a').width, closeTo(64, 0.1));
    expect(rect('a').center.dx, closeTo(780, 2));
    expect(rect('a').center.dy, closeTo(208, 2));
    expect(rect('b').width, closeTo(64, 0.1));
    expect(rect('b').center.dx, closeTo(694, 2));
    expect(rect('b').center.dy, closeTo(246, 2));
    expect(rect('l').top, closeTo(24, 2));
    expect(rect('l').left, closeTo(24, 2));
    expect(rect('r').right, closeTo(820, 2));
    // D-pad: 140 px across, centred at 58% of the height.
    expect(rect('dpad').width, closeTo(140, 0.1));
    expect(rect('dpad').center.dy, closeTo(226, 2));
    // Bottom row: 32 px pills with a pause glyph on Menu, drawn by the bar.
    expect(rect('select').height, closeTo(32, 0.1));
    expect(rect('menu').height, closeTo(32, 0.1));
    expect(rect('menu').center.dx, closeTo(423, 2));
    expect(rect('select').right + 8, closeTo(rect('menu').left, 2));
    expect(rect('menu').right + 8, closeTo(rect('start').left, 2));
    expect(find.byIcon(Symbols.pause), findsOneWidget);
    expect(find.text('Select'), findsOneWidget);
    expect(find.text('Menu'), findsOneWidget);
    expect(find.text('Start'), findsOneWidget);
    await _dispose(tester, state);
  });

  testWidgets(
    'the phone pause sheet keeps every action and builds a 3x2 grid',
    (tester) async {
      final now = DateTime.now();
      final saves = _FixedSaves({
        'lanterns': [
          SaveSlot(
            id: 'auto',
            modified: now.subtract(const Duration(minutes: 1)),
            size: 8,
          ),
          SaveSlot(id: 'slot0', modified: now, size: 8),
          SaveSlot(id: 'slot1', modified: now, size: 8),
        ],
      });
      final state = _state(saves: saves);
      await _pumpPlayer(
        tester,
        state: state,
        size: const Size(390, 844),
        frameSize: const Size(130, 194),
        touch: true,
      );
      await _openPause(tester);

      expect(find.textContaining('Session 38 min'), findsOneWidget);
      expect(find.textContaining('autosaved 1 min ago'), findsOneWidget);
      for (final id in const [
        'resume',
        'save',
        'load',
        'cheats',
        'controls',
        'quit',
      ]) {
        expect(find.byKey(ValueKey('pause-sheet-$id')), findsOneWidget);
      }
      expect(
        tester.getRect(find.byKey(const Key('player-frame'))),
        rectMoreOrLessEquals(
          const Rect.fromLTWH(53.5, 68, 283, 207),
          epsilon: 0.2,
        ),
      );
      // The still above the sheet tilts back: top edge a little narrower.
      final tilt = tester.widget<Transform>(
        find.byKey(const Key('player-frame-tilt')),
      );
      expect(tilt.transform.entry(3, 2), greaterThan(0));
      expect(tilt.transform.entry(1, 2), greaterThan(0));
      // Snapshot labels are plain 600 12 px text (the minimum), not chips.
      expect(find.text('TAKE A BREATHER'), findsNothing);
      final auto = tester.widget<Text>(find.text('Auto'));
      expect(auto.style?.fontSize, 12);
      expect(auto.style?.fontWeight, FontWeight.w600);
      // Restart is in the phone sheet's own grid, not only behind Controls.
      expect(find.byKey(const ValueKey('pause-sheet-restart')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('pause-sheet-controls')));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Restart game'), findsOneWidget);
      await _dispose(tester, state);
    },
  );

  testWidgets('the phone landscape pause panel pairs six actions, no hints', (
    tester,
  ) async {
    final state = _gbaState();
    for (final id in const ['auto', 'slot0', 'slot1']) {
      await state.saves.upload('starfall', id, Uint8List(4));
    }
    await _pumpPlayer(
      tester,
      state: state,
      gameId: 'starfall',
      size: const Size(844, 390),
      frameSize: const Size(120, 80),
      touch: true,
    );
    final overlay = tester.widget<ControlOverlay>(find.byType(ControlOverlay));
    final menu = overlay.layout.controls
        .firstWhere((c) => c.id == 'menu')
        .rect
        .resolve(844, 390);
    await tester.tapAt(menu.center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));

    expect(find.text('Starfall Courier'), findsOneWidget);
    expect(find.text('TAKE A BREATHER'), findsNothing);
    expect(find.byIcon(Symbols.tune), findsOneWidget);
    for (final id in const [
      'resume',
      'save',
      'load',
      'cheats',
      'controls',
      'quit',
    ]) {
      expect(find.byKey(ValueKey('pause-row-$id')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('pause-row-restart')), findsOneWidget);
    expect(find.text('3 saved'), findsNothing);
    expect(find.text('Snapshots'), findsNothing);
    final auto = tester.widget<Text>(find.text('Auto'));
    expect(auto.style?.fontSize, 12);
    expect(auto.style?.fontWeight, FontWeight.w600);
    // The landscape preview tilts like the desktop one: rotateY 8°.
    final recede = tester.widget<Transform>(
      find.byKey(const Key('player-frame-recede')),
    );
    final m = recede.transform;
    expect(
      math.sqrt(m.entry(0, 0) * m.entry(0, 0) + m.entry(0, 2) * m.entry(0, 2)),
      // 68% of the picture's own width, capped so it stays clear of the
      // pause panel.
      closeTo(0.68, 0.01),
    );
    expect(
      math.atan2(m.entry(0, 2), m.entry(0, 0)),
      closeTo(8 * math.pi / 180, 0.01),
    );
    await _dispose(tester, state);
  });

  testWidgets('quitting the session explains that it snapshots first', (
    tester,
  ) async {
    final state = _state();
    await _pumpPlayer(tester, state: state);
    await _openPause(tester);
    await tester.tap(find.byKey(const ValueKey('pause-row-quit')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Back to the library?'), findsOneWidget);
    expect(find.textContaining('takes a snapshot'), findsOneWidget);
    await _dispose(tester, state);
  });

  testWidgets('a still paints on its card; a slot without one keeps stripes', (
    tester,
  ) async {
    final now = DateTime.now();
    final saves = _FixedSaves({
      'lanterns': [
        SaveSlot(id: 'auto', modified: now, size: 8),
        SaveSlot(id: 'slot0', modified: now, size: 8),
      ],
    });
    saves.thumbnails['lanterns'] = {
      'auto': await _stillPng(tester, const Size(120, 90)),
    };
    final state = _state(saves: saves);
    await _pumpPlayer(tester, state: state);
    await _settleStills(tester);
    await _openPause(tester);

    expect(find.byKey(const ValueKey('snapshot-still-auto')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('snapshot-placeholder-auto')),
      findsNothing,
    );
    // The slot with no captured still is the design's placeholder.
    expect(
      find.byKey(const ValueKey('snapshot-placeholder-slot0')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('snapshot-still-slot0')), findsNothing);
    final still = tester.widget<RawImage>(
      find.byKey(const ValueKey('snapshot-still-auto')),
    );
    expect(still.fit, BoxFit.cover);
    await _dispose(tester, state);
  });

  testWidgets('saving a snapshot stores a still for both slots it writes', (
    tester,
  ) async {
    final saves = _FixedSaves({'lanterns': <SaveSlot>[]});
    final backend = _SaveBackend();
    final state = _state(saves: saves);
    await _pumpPlayer(tester, state: state, backend: backend);
    await _openPause(tester);

    await _tapSave(tester);
    await _waitUntil(
      tester,
      () => find.textContaining('Saved to ').evaluate().isNotEmpty,
    );
    await tester.pump(const Duration(milliseconds: 400));

    expect(backend.saves, 2);
    final stills = saves.thumbnails['lanterns'] ?? const {};
    expect(stills.keys, contains('slot0'));
    expect(stills.keys.where((id) => id.startsWith('slot-')), hasLength(1));
    // The bytes are a PNG, not the state's own payload.
    expect(stills['slot0']!.sublist(0, 8), [137, 80, 78, 71, 13, 10, 26, 10]);
    await _dispose(tester, state);
  });

  testWidgets('a save with no picture still writes both snapshots', (
    tester,
  ) async {
    final saves = _FixedSaves({'lanterns': <SaveSlot>[]});
    final state = _state(saves: saves);
    await _pumpPlayer(
      tester,
      state: state,
      backend: _SaveBackend(),
      frame: false,
    );
    await _openPause(tester);

    await _tapSave(tester);
    await _waitUntil(
      tester,
      () => find.textContaining('Saved to ').evaluate().isNotEmpty,
    );
    await tester.pump(const Duration(milliseconds: 400));

    final ids = (await saves.list('lanterns')).map((s) => s.id).toSet();
    expect(ids, contains('slot0'));
    expect(ids.where((id) => id.startsWith('slot-')), hasLength(1));
    expect(saves.thumbnails, isEmpty);
    await _dispose(tester, state);
  });

  testWidgets('a save whose still cannot be stored keeps the snapshot', (
    tester,
  ) async {
    final saves = _FixedSaves({'lanterns': <SaveSlot>[]})..rejectStills = true;
    final state = _state(saves: saves);
    await _pumpPlayer(tester, state: state, backend: _SaveBackend());
    await _openPause(tester);

    await _tapSave(tester);
    await _waitUntil(
      tester,
      () => find.textContaining('Saved to ').evaluate().isNotEmpty,
    );
    await tester.pump(const Duration(milliseconds: 400));

    final ids = (await saves.list('lanterns')).map((s) => s.id).toSet();
    expect(ids, contains('slot0'));
    expect(ids.where((id) => id.startsWith('slot-')), hasLength(1));
    expect(find.textContaining('Saved to '), findsOneWidget);
    await _dispose(tester, state);
  });

  testWidgets('a capture that throws still saves both snapshots', (
    tester,
  ) async {
    final saves = _FixedSaves({'lanterns': <SaveSlot>[]});
    final state = _state(saves: saves);
    await _pumpPlayer(
      tester,
      state: state,
      backend: _SaveBackend(),
      captureStill: (_) async => throw StateError('encoder is busy'),
    );
    await _openPause(tester);

    await _tapSave(tester);
    await _waitUntil(
      tester,
      () => find.textContaining('Saved to ').evaluate().isNotEmpty,
    );
    await tester.pump(const Duration(milliseconds: 400));

    final ids = (await saves.list('lanterns')).map((s) => s.id).toSet();
    expect(ids, contains('slot0'));
    expect(ids.where((id) => id.startsWith('slot-')), hasLength(1));
    expect(saves.thumbnails, isEmpty);
    expect(find.textContaining('Saved to '), findsOneWidget);
    await _dispose(tester, state);
  });

  testWidgets('a save flashes the frame white, then clears it', (tester) async {
    final saves = _FixedSaves({'lanterns': <SaveSlot>[]});
    final state = _state(saves: saves);
    await _pumpPlayer(tester, state: state, backend: _SaveBackend());
    await _openPause(tester);
    expect(find.byKey(const Key('player-flash')), findsNothing);

    await _tapSave(tester);
    await _waitUntil(
      tester,
      () => find.byKey(const Key('player-flash')).evaluate().isNotEmpty,
    );
    await tester.pump(const Duration(milliseconds: 120));
    final flash = tester.widget<ColoredBox>(
      find.byKey(const Key('player-flash')),
    );
    // A white shutter over the picture.
    expect(flash.color.r, 1);
    expect(flash.color.g, 1);
    expect(flash.color.b, 1);
    expect(flash.color.a, greaterThan(0.2));

    // The flash clears on its own timer, so the wait is real time.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('player-flash')), findsNothing);
    await _dispose(tester, state);
  });

  testWidgets(
    'a connected controller hides the touch overlay until it leaves',
    (tester) async {
      final state = _state();
      await _pumpPlayer(
        tester,
        state: state,
        size: const Size(390, 844),
        frameSize: const Size(130, 194),
        touch: true,
      );
      expect(find.byType(ControlOverlay), findsOneWidget);

      // A pad connects: the touch board steps aside.
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'ezcore/gamepad',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('connection', {
            'connected': true,
            'name': 'Test Pad',
          }),
        ),
        (_) {},
      );
      await tester.pump();
      expect(find.byType(ControlOverlay), findsNothing);

      // It disconnects: the board comes back.
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'ezcore/gamepad',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('connection', {
            'connected': false,
            'name': 'Test Pad',
          }),
        ),
        (_) {},
      );
      await tester.pump();
      expect(find.byType(ControlOverlay), findsOneWidget);
      await _dispose(tester, state);
    },
  );

  testWidgets('a touch on the picture brings the controls back with a pad', (
    tester,
  ) async {
    final state = _state();
    await _pumpPlayer(
      tester,
      state: state,
      size: const Size(390, 844),
      frameSize: const Size(130, 194),
      touch: true,
    );
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'ezcore/gamepad',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('connection', {'connected': true, 'name': 'Test Pad'}),
      ),
      (_) {},
    );
    await tester.pump();
    expect(find.byType(ControlOverlay), findsNothing);

    await tester.tap(find.byKey(const Key('player-frame')));
    await tester.pump();
    expect(
      find.byType(ControlOverlay),
      findsOneWidget,
      reason: 'hidden controls must stay reachable by touch',
    );
    await _dispose(tester, state);
  });

  testWidgets('two controllers are two players', (tester) async {
    final pads = GamepadService.shared..testPads(const []);
    addTearDown(() => pads.testPads(const []));
    final state = _state();
    await _pumpPlayer(tester, state: state);
    pads.testPads(const [ConnectedPad(0, 'Red pad')]);
    await tester.pump(const Duration(milliseconds: 700));
    pads.testPads(const [ConnectedPad(0, 'Red pad'), ConnectedPad(1, 'Blue pad')]);
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('Blue pad is player 2'), findsOneWidget);

    pads
      ..testEmit(const GamepadEvent('select', true))
      ..testEmit(const GamepadEvent('start', true, port: 1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('2 controllers'), findsNothing, reason: 'no menu');
    pads.testEmit(const GamepadEvent('start', true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('2 controllers'), findsOneWidget);
    for (final (code, port) in const [('select', 0), ('start', 0), ('start', 1)]) {
      pads.testEmit(GamepadEvent(code, false, port: port));
    }
    await _dispose(tester, state);
  });

  group('touch overlay and a controller', () {
    // The shared pad service outlives each test, so a pad an earlier test
    // left connected would decide this group's first frame.
    setUp(() => GamepadService.shared.connectedPad = null);

    Future<void> pumpPhone(
      WidgetTester tester,
      AppState state, {
      bool touch = true,
    }) => _pumpPlayer(
      tester,
      state: state,
      size: const Size(390, 844),
      frameSize: const Size(130, 194),
      touch: touch,
    );

    /// One method call on the pad channel, as a platform runner sends it.
    Future<void> send(
      WidgetTester tester,
      String method,
      Map<String, Object?> args,
    ) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'ezcore/gamepad',
        const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
        (_) {},
      );
      await tester.pump();
    }

    testWidgets('a connected controller hides the touch overlay', (
      tester,
    ) async {
      final state = _state();
      await pumpPhone(tester, state);
      expect(find.byType(ControlOverlay), findsOneWidget);

      await send(tester, 'connection', {'connected': true, 'name': 'Test Pad'});
      expect(find.byType(ControlOverlay), findsNothing);
      await _dispose(tester, state);
    });

    testWidgets('a disconnected controller brings the overlay back', (
      tester,
    ) async {
      final state = _state();
      await pumpPhone(tester, state);
      await send(tester, 'connection', {'connected': true, 'name': 'Test Pad'});
      expect(find.byType(ControlOverlay), findsNothing);

      await send(tester, 'connection', {
        'connected': false,
        'name': 'Test Pad',
      });
      expect(find.byType(ControlOverlay), findsOneWidget);
      await _dispose(tester, state);
    });

    testWidgets('a touch on the picture shows the overlay again', (
      tester,
    ) async {
      final state = _state();
      await pumpPhone(tester, state);
      await send(tester, 'connection', {'connected': true, 'name': 'Test Pad'});
      expect(find.byType(ControlOverlay), findsNothing);

      await tester.tap(find.byKey(const Key('player-frame')));
      await tester.pump();
      expect(find.byType(ControlOverlay), findsOneWidget);
      await _dispose(tester, state);
    });

    testWidgets('with the setting off the overlay stays while a pad is on', (
      tester,
    ) async {
      final state = _state();
      await state.setSetting('hideTouchWithPad', false);
      await pumpPhone(tester, state);

      await send(tester, 'connection', {'connected': true, 'name': 'Test Pad'});
      expect(find.byType(ControlOverlay), findsOneWidget);
      await _dispose(tester, state);
    });

    testWidgets('the first controller input counts as a connected pad', (
      tester,
    ) async {
      final state = _state();
      await pumpPhone(tester, state);
      expect(find.byType(ControlOverlay), findsOneWidget);

      // No connection announced: a platform that only reports the press.
      await send(tester, 'button', {'code': 'a', 'pressed': true});
      expect(find.byType(ControlOverlay), findsNothing);
      await _dispose(tester, state);
    });
  });

  testWidgets('reduced motion holds the flash at 40% and drops the fade', (
    tester,
  ) async {
    final saves = _FixedSaves({'lanterns': <SaveSlot>[]});
    final state = _state(saves: saves);
    await state.setSetting('motion', false);
    await _pumpPlayer(tester, state: state, backend: _SaveBackend());
    await _openPause(tester);

    await _tapSave(tester);
    await _waitUntil(
      tester,
      () => find.byKey(const Key('player-flash')).evaluate().isNotEmpty,
    );
    await tester.pump(const Duration(milliseconds: 20));
    final flash = tester.widget<ColoredBox>(
      find.byKey(const Key('player-flash')),
    );
    expect(flash.color.a, closeTo(0.4, 0.001));
    await _dispose(tester, state);
  });

  group('controller host bindings', () {
    testWidgets(
      'an unset binding does nothing and the button reaches the game',
      (tester) async {
        final backend = _SaveBackend();
        final state = _state(saves: _FixedSaves({'lanterns': <SaveSlot>[]}));
        await _pumpPlayer(
          tester,
          state: state,
          backend: backend,
          previewPlayer: _previewPlayer(backend),
        );

        await _sendPad(tester, 'lb');
        await tester.pump(const Duration(milliseconds: 100));
        expect(backend.saves, 0);
        expect(backend.gameButtons, [10]);
        expect(find.text('Fast-forward'), findsNothing);
        await _dispose(tester, state);
      },
    );

    testWidgets('a bound Quick save button saves and never reaches the game', (
      tester,
    ) async {
      final saves = _FixedSaves({'lanterns': <SaveSlot>[]});
      final backend = _SaveBackend();
      final state = _state(saves: saves);
      await state.setSetting('quickSaveButton', 'lb');
      await _pumpPlayer(
        tester,
        state: state,
        backend: backend,
        previewPlayer: _previewPlayer(backend),
      );

      await _sendPad(tester, 'lb');
      await _waitUntil(tester, () => saves.slots['lanterns']!.isNotEmpty);
      expect(backend.saves, 2);
      expect(backend.gameButtons, isEmpty);
      await _dispose(tester, state);
    });

    testWidgets(
      'a bound Fast-forward button toggles and never reaches the game',
      (tester) async {
        final backend = _SaveBackend();
        final state = _state();
        await state.setSetting('fastForwardButton', 'lb');
        await _pumpPlayer(
          tester,
          state: state,
          backend: backend,
          previewPlayer: _previewPlayer(backend),
        );

        await _sendPad(tester, 'lb');
        expect(find.text('Fast-forward'), findsOneWidget);
        await _sendPad(tester, 'lb');
        expect(find.text('Fast-forward'), findsNothing);
        expect(backend.gameButtons, isEmpty);
        await _dispose(tester, state);
      },
    );

    testWidgets('changing the binding changes which button is swallowed', (
      tester,
    ) async {
      final saves = _FixedSaves({'lanterns': <SaveSlot>[]});
      final backend = _SaveBackend();
      final state = _state(saves: saves);
      await state.setSetting('quickSaveButton', 'lb');
      await _pumpPlayer(
        tester,
        state: state,
        backend: backend,
        previewPlayer: _previewPlayer(backend),
      );

      await _sendPad(tester, 'lb');
      await _waitUntil(tester, () => saves.slots['lanterns']!.isNotEmpty);
      expect(backend.gameButtons, isEmpty);

      // Moving the binding to RB gives LB back to the game.
      await state.setSetting('quickSaveButton', 'rb');
      await _sendPad(tester, 'lb');
      expect(backend.gameButtons, [10]);

      await _sendPad(tester, 'rb');
      await _waitUntil(tester, () => backend.saves == 4);
      expect(backend.gameButtons, [10]);
      await _dispose(tester, state);
    });

    testWidgets('an Off binding does nothing', (tester) async {
      final backend = _SaveBackend();
      final state = _state();
      await state.setSetting('quickSaveButton', 'Off');
      await _pumpPlayer(
        tester,
        state: state,
        backend: backend,
        previewPlayer: _previewPlayer(backend),
      );

      await _sendPad(tester, 'lb');
      await tester.pump(const Duration(milliseconds: 100));
      expect(backend.saves, 0);
      expect(backend.gameButtons, [10]);
      await _dispose(tester, state);
    });
  });

  testWidgets('a snapshot card opens Load, Rename, Lock, Delete', (
    tester,
  ) async {
    final saves = _FixedSaves({
      'lanterns': [SaveSlot(id: 'slot0', modified: DateTime(2026), size: 4)],
    });
    final state = _state(saves: saves);
    await _pumpPlayer(tester, state: state);
    await _openPause(tester);

    await tester.longPress(find.byKey(const ValueKey('snapshot-slot0')));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    for (final row in const ['Load', 'Rename', 'Lock', 'Delete']) {
      expect(find.text(row), findsOneWidget, reason: row);
    }
    await tester.tap(find.text('Lock'));
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(await saves.locked('lanterns'), {'slot0'});
    expect(find.byKey(const ValueKey('snapshot-lock-slot0')), findsOneWidget);
    await _dispose(tester, state);
  });

  testWidgets('a locked slot is never overwritten by a save', (tester) async {
    final saves = _FixedSaves({
      'lanterns': [SaveSlot(id: 'slot0', modified: DateTime(2026), size: 4)],
    });
    saves.seed('lanterns', 'slot0', Uint8List.fromList([9, 9, 9, 9]));
    await saves.setLocked('lanterns', 'slot0', true);
    final state = _state(saves: saves);
    await _pumpPlayer(tester, state: state, backend: _SaveBackend());
    await _openPause(tester);

    await _tapSave(tester);
    await _waitUntil(
      tester,
      () => find.textContaining('Saved to ').evaluate().isNotEmpty,
    );
    expect(
      await saves.download('lanterns', 'slot0'),
      Uint8List.fromList([9, 9, 9, 9]),
      reason: 'the pinned slot kept its moment',
    );
    await _dispose(tester, state);
  });

  testWidgets('leaving pins the last picture as the library cover', (
    tester,
  ) async {
    final data = Directory.systemTemp.createTempSync('ezcore-leave-cover-');
    addTearDown(() => data.deleteSync(recursive: true));
    PlatformLocalDataDirProvider.pinStartupDir(data.path);
    final saves = _FixedSaves({'lanterns': <SaveSlot>[]});
    final backend = _SaveBackend();
    final state = _state(saves: saves);
    await _pumpPlayer(
      tester,
      state: state,
      backend: backend,
      previewPlayer: _previewPlayer(backend),
    );
    // A running session with a picture: the autosave on leaving keeps both.
    await _openPause(tester);
    await tester.tap(find.byKey(const ValueKey('pause-row-quit')));
    await tester.pump(const Duration(milliseconds: 400));
    // The dialog's own button, not the menu row behind it.
    await tester.tap(find.text('Quit to library').last);
    await _waitUntil(
      tester,
      () => File('${data.path}/art/lanterns.png').existsSync(),
    );
    expect(File('${data.path}/art/lanterns.png').existsSync(), isTrue);
    // The autosave the library resumes from carries the same picture.
    expect(await saves.thumbnail('lanterns', 'auto'), isNotNull);
    await _dispose(tester, state);
  });

  testWidgets('the pause menu holds its shape at large text', (tester) async {
    for (final scale in const [1.3, 2.0]) {
      for (final shape in const [
        (Size(390, 844), Size(130, 194)),
        (Size(844, 390), Size(120, 80)),
        (Size(1440, 900), Size(120, 90)),
      ]) {
        final backend = _SaveBackend();
        final state = _state(saves: _FixedSaves({'lanterns': <SaveSlot>[]}));
        await _pumpPlayer(
          tester,
          state: state,
          size: shape.$1,
          frameSize: shape.$2,
          touch: true,
          previewPlayer: _previewPlayer(backend),
        );
        // A large system text size, as the phone setting allows.
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pump();
        // Esc opens the menu whatever the HUD is doing (a touch board hides it).
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));
        expect(
          tester.takeException(),
          isNull,
          reason: 'text scale $scale at ${shape.$1}',
        );
        // The speed choices are still all there and reachable: on the phone
        // sheet the strip can sit below the fold, so scroll to it first.
        if (find.byKey(const ValueKey('speed-chip-1')).evaluate().isEmpty) {
          // Drag the sheet up until the strip is built.
          for (var i = 0; i < 6; i++) {
            await tester.drag(
              find.byType(SingleChildScrollView).first,
              const Offset(0, -120),
            );
            await tester.pump();
            if (find
                .byKey(const ValueKey('speed-chip-1'))
                .evaluate()
                .isNotEmpty) {
              break;
            }
          }
        }
        for (final speed in const [1, 2, 4]) {
          expect(
            find.byKey(ValueKey('speed-chip-$speed')),
            findsOneWidget,
            reason: 'text scale $scale at ${shape.$1}, $speed times',
          );
        }
        await _dispose(tester, state);
      }
    }
  });

  testWidgets('every speed button shows its label on one line, inside it', (
    tester,
  ) async {
    for (final shape in const [
      (Size(390, 844), Size(130, 194), 1.0),
      (Size(320, 568), Size(120, 160), 1.0),
      (Size(844, 390), Size(120, 80), 1.0),
      (Size(390, 844), Size(130, 194), 2.0),
    ]) {
      final backend = _SaveBackend();
      final state = _state(saves: _FixedSaves({'lanterns': <SaveSlot>[]}));
      await _pumpPlayer(
        tester,
        state: state,
        size: shape.$1,
        frameSize: shape.$2,
        touch: true,
        previewPlayer: _previewPlayer(backend),
      );
      tester.platformDispatcher.textScaleFactorTestValue = shape.$3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      final where = '${shape.$1} at text ${shape.$3}';

      for (final speed in const [1, 2, 4]) {
        final button = find.byKey(ValueKey('speed-chip-$speed'));
        expect(button, findsOneWidget, reason: where);
        final label = find.descendant(
          of: button,
          matching: find.text('${speed}x'),
        );
        expect(label, findsOneWidget, reason: '$where, speed $speed');
        // One line high: a wrapped label would be taller than one line.
        final text = tester.widget<Text>(label);
        expect(text.maxLines, 1, reason: where);
        final line = tester.getSize(label);
        final style = text.style!;
        final scaler = MediaQuery.textScalerOf(tester.element(label));
        expect(
          line.height,
          lessThanOrEqualTo(scaler.scale(style.fontSize!) * 2),
          reason: '$where: "$speed x" is one line, not $line',
        );
        // Inside its button, with room to spare.
        final box = tester.getRect(button);
        final inside = tester.getRect(label);
        expect(
          box.contains(inside.topLeft) && box.contains(inside.bottomRight),
          isTrue,
          reason: '$where: $inside lies inside $box',
        );
      }
      await _dispose(tester, state);
    }
  });

  group('speed', () {
    /// A player whose backend answers a frame, so fast-forward is real.
    testWidgets('the pause menu shows Speed with 1x, 2x and 4x side by side', (
      tester,
    ) async {
      final backend = _SaveBackend();
      final state = _state(saves: _FixedSaves({'lanterns': <SaveSlot>[]}));
      final session = _previewPlayer(backend);
      await _pumpPlayer(
        tester,
        state: state,
        backend: backend,
        previewPlayer: session,
      );
      await _openPause(tester);

      expect(find.byKey(const ValueKey('pause-row-speed')), findsOneWidget);
      for (final speed in const [1, 2, 4]) {
        expect(find.byKey(ValueKey('speed-chip-$speed')), findsOneWidget);
      }
      // 1x is the speed at rest.
      expect(session.speed, 1);
      await _dispose(tester, state);
    });

    testWidgets('a tap applies the speed at once and the menu stays open', (
      tester,
    ) async {
      final backend = _SaveBackend();
      final state = _state(saves: _FixedSaves({'lanterns': <SaveSlot>[]}));
      final session = _previewPlayer(backend);
      await _pumpPlayer(
        tester,
        state: state,
        backend: backend,
        previewPlayer: session,
      );
      await _openPause(tester);

      await tester.tap(find.byKey(const ValueKey('speed-chip-2')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(session.speed, 2);
      expect(session.fastForward, isTrue);
      // The menu is still up, and the row now reads 2x.
      expect(find.byKey(const ValueKey('pause-row-resume')), findsOneWidget);
      expect(find.text('2x'), findsWidgets);

      await tester.tap(find.byKey(const ValueKey('speed-chip-1')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(session.speed, 1);
      expect(session.fastForward, isFalse);
      await _dispose(tester, state);
    });

    testWidgets('left and right on the row change the speed', (tester) async {
      final backend = _SaveBackend();
      final state = _state(saves: _FixedSaves({'lanterns': <SaveSlot>[]}));
      final session = _previewPlayer(backend);
      await _pumpPlayer(
        tester,
        state: state,
        backend: backend,
        previewPlayer: session,
      );
      await _openPause(tester);

      // Down to the Speed row as a player would, then right twice: 2x, 4x.
      final row = find.byKey(const ValueKey('pause-row-speed'));
      final speed = Focus.of(tester.element(row));
      for (var i = 0; i < 4 && !speed.hasPrimaryFocus; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump(const Duration(milliseconds: 300));
      }
      expect(speed.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 300));
      expect(session.speed, 2);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 300));
      expect(session.speed, 4);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump(const Duration(milliseconds: 300));
      expect(session.speed, 2);
      expect(speed.hasPrimaryFocus, isTrue, reason: 'the row keeps the focus');
      expect(
        tester.getSize(find.byKey(const ValueKey('speed-chip-4'))).width,
        greaterThanOrEqualTo(48),
      );
      await _dispose(tester, state);
    });

    testWidgets('a game goes on when the player comes back to the app', (
      tester,
    ) async {
      final backend = _SaveBackend();
      final state = _state(saves: _FixedSaves({'lanterns': <SaveSlot>[]}));
      final session = _previewPlayer(backend);
      await _pumpPlayer(
        tester,
        state: state,
        backend: backend,
        previewPlayer: session,
      );
      Future<void> life(AppLifecycleState to) async {
        tester.binding.handleAppLifecycleStateChanged(to);
        await tester.pump(const Duration(milliseconds: 300));
      }

      await life(AppLifecycleState.inactive);
      expect(session.paused, isTrue);
      await life(AppLifecycleState.resumed);
      expect(session.paused, isFalse);

      // In the pause menu it stays paused until the player resumes.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 500));
      await life(AppLifecycleState.inactive);
      await life(AppLifecycleState.resumed);
      expect(session.paused, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 500));
      expect(session.paused, isFalse);
      await _dispose(tester, state);
    });

    testWidgets('the display stays on for the game, not for the menu', (
      tester,
    ) async {
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        PlayerWindow.channel,
        (call) async {
          calls.add('${call.method} ${call.arguments}');
          return call.method == 'isFullScreen' ? false : null;
        },
      );
      PlayerWindow.debugHasFullScreen = true;
      addTearDown(() {
        PlayerWindow.debugHasFullScreen = null;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlayerWindow.channel,
          null,
        );
      });
      final backend = _SaveBackend();
      final state = _state(saves: _FixedSaves({'lanterns': <SaveSlot>[]}));
      final session = _previewPlayer(backend);
      await _pumpPlayer(
        tester,
        state: state,
        backend: backend,
        previewPlayer: session,
      );
      await session.setPaused(false);
      await tester.pump(const Duration(milliseconds: 100));
      expect(calls, ['keepAwake true']);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      final row = find.byKey(const ValueKey('pause-row-fullscreen'));
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pump(const Duration(milliseconds: 100));
      expect(calls, contains('setFullScreen true'));
      expect(calls, isNot(contains('keepAwake false')));
      await tester.pump(const Duration(seconds: 61));
      expect(calls.last, 'keepAwake false');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 500));
      expect(calls.last, 'keepAwake true');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(milliseconds: 100));
      expect(calls.last, 'keepAwake false');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 100));
      await _dispose(tester, state);
      expect(calls.last, 'keepAwake false');
    });

    testWidgets('the playing pill shows the speed and a tap returns to 1x', (
      tester,
    ) async {
      final backend = _SaveBackend();
      final state = _state(saves: _FixedSaves({'lanterns': <SaveSlot>[]}));
      final session = _previewPlayer(backend);
      await _pumpPlayer(
        tester,
        state: state,
        backend: backend,
        previewPlayer: session,
      );
      expect(find.byKey(const Key('speed-pill')), findsNothing);

      session.fastSpeed = 2;
      session.fastForward = true;
      await tester.pump();
      expect(find.byKey(const Key('speed-pill')), findsOneWidget);
      expect(find.text('2×'), findsOneWidget);

      await tester.tap(find.byKey(const Key('speed-pill')));
      await tester.pump();
      expect(session.fastForward, isFalse);
      expect(find.byKey(const Key('speed-pill')), findsNothing);
      await _dispose(tester, state);
    });

    testWidgets('the hold button uses the last chosen speed', (tester) async {
      final backend = _SaveBackend();
      final state = _state(saves: _FixedSaves({'lanterns': <SaveSlot>[]}));
      await state.setSetting('fastForwardButton', 'lb');
      final session = _previewPlayer(backend);
      await _pumpPlayer(
        tester,
        state: state,
        backend: backend,
        previewPlayer: session,
      );
      session.fastSpeed = 2;
      await _sendPad(tester, 'lb');
      expect(session.fastForward, isTrue);
      expect(session.speed, 2);
      await _sendPad(tester, 'lb', pressed: false);
      await _sendPad(tester, 'lb');
      expect(session.fastForward, isFalse);
      await _dispose(tester, state);
    });

    testWidgets('a core that cannot keep 4x says the speed it reached', (
      tester,
    ) async {
      final backend = _SaveBackend();
      final state = _state(saves: _FixedSaves({'lanterns': <SaveSlot>[]}));
      final session = _previewPlayer(backend);
      await _pumpPlayer(
        tester,
        state: state,
        backend: backend,
        previewPlayer: session,
      );
      // The core runs slower than asked for: the pill says so instead of
      // pretending 4x.
      session.fastSpeed = 4;
      session.fastForward = true;
      session.reachedForTest = 2.4;
      await tester.pump();
      expect(find.text('4× · 2.4× reached'), findsOneWidget);
      await _dispose(tester, state);
    });
  });

  group('saving answers at once', () {
    testWidgets(
      'the toast names the slot and the moment, and the picture shows',
      (tester) async {
        final saves = _FixedSaves({'lanterns': <SaveSlot>[]});
        final state = _state(saves: saves);
        await _pumpPlayer(tester, state: state, backend: _SaveBackend());
        await _openPause(tester);

        await _tapSave(tester);
        await _waitUntil(
          tester,
          () => find.textContaining('Saved to ').evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(milliseconds: 400));

        // The numbered snapshot is the newest, so it is the slot named.
        expect(find.textContaining('Saved to '), findsOneWidget);
        expect(find.textContaining(', just now'), findsOneWidget);
        // The picture is in the row: the still of the slot just written.
        final written = (await saves.list(
          'lanterns',
        )).where((s) => s.id == 'slot0').first;
        expect(
          find.byKey(ValueKey('snapshot-still-${written.id}')),
          findsOneWidget,
        );
        await _dispose(tester, state);
      },
    );

    testWidgets('a slot that was not overwritten offers no Undo', (
      tester,
    ) async {
      final saves = _FixedSaves({'lanterns': <SaveSlot>[]});
      final state = _state(saves: saves);
      await _pumpPlayer(tester, state: state, backend: _SaveBackend());
      await _openPause(tester);

      await _tapSave(tester);
      await _waitUntil(
        tester,
        () => find.textContaining('Saved to ').evaluate().isNotEmpty,
      );
      expect(find.text('Undo'), findsNothing);
      await _dispose(tester, state);
    });

    testWidgets('an overwritten slot offers Undo, which puts it back', (
      tester,
    ) async {
      final saves = _FixedSaves({
        'lanterns': [SaveSlot(id: 'slot0', modified: DateTime(2026), size: 4)],
      });
      saves.seed('lanterns', 'slot0', Uint8List.fromList([9, 9, 9, 9]));
      final state = _state(saves: saves);
      await _pumpPlayer(tester, state: state, backend: _SaveBackend());
      await _openPause(tester);

      await _tapSave(tester);
      await _waitUntil(
        tester,
        () => find.textContaining('Saved to ').evaluate().isNotEmpty,
      );
      expect(find.text('Undo'), findsOneWidget);
      expect(
        await saves.download('lanterns', 'slot0'),
        Uint8List.fromList([7, 7, 7, 7]),
        reason: 'the save overwrote the slot',
      );

      await tester.tap(find.text('Undo'));
      await _waitUntil(
        tester,
        () => find.text('Save undone').evaluate().isNotEmpty,
      );
      expect(
        await saves.download('lanterns', 'slot0'),
        Uint8List.fromList([9, 9, 9, 9]),
        reason: 'Undo put the old bytes back',
      );
      // The numbered snapshot the same save wrote is gone with it, and the
      // slots that were there before are still there.
      final ids = (await saves.list('lanterns')).map((s) => s.id).toSet();
      expect(ids, {'slot0'});
      await _dispose(tester, state);
    });
  });

  testWidgets('the Load row takes the newest save, not an older autosave', (
    tester,
  ) async {
    final saves = _FixedSaves({
      'lanterns': [
        SaveSlot(id: 'auto', modified: DateTime(2026, 1, 1, 12), size: 4),
        SaveSlot(id: 'slot0', modified: DateTime(2026, 1, 1, 13), size: 4),
      ],
    });
    saves.seed('lanterns', 'auto', Uint8List.fromList([1, 1, 1, 1]));
    saves.seed('lanterns', 'slot0', Uint8List.fromList([2, 2, 2, 2]));
    final backend = _SaveBackend();
    final state = _state(saves: saves);
    await _pumpPlayer(
      tester,
      state: state,
      backend: backend,
      previewPlayer: _previewPlayer(backend),
    );
    await _openPause(tester);
    await tester.tap(find.byKey(const ValueKey('pause-row-load')));
    await _waitUntil(tester, () => backend.restored != null);
    expect(backend.restored, Uint8List.fromList([2, 2, 2, 2]));
    await _dispose(tester, state);
  });

  testWidgets('loading a snapshot offers Undo load, which returns to before', (
    tester,
  ) async {
    final saves = _FixedSaves({
      'lanterns': [SaveSlot(id: 'slot0', modified: DateTime(2026), size: 4)],
    });
    saves.seed('lanterns', 'slot0', Uint8List.fromList([1, 2, 3, 4]));
    final backend = _SaveBackend();
    final state = _state(saves: saves);
    await _pumpPlayer(
      tester,
      state: state,
      backend: backend,
      previewPlayer: _previewPlayer(backend),
    );
    // The moment before the load.
    backend.current = Uint8List.fromList([0, 0, 0, 0]);
    await _openPause(tester);

    await tester.tap(find.byKey(const ValueKey('snapshot-slot0')));
    await _waitUntil(
      tester,
      () => find.textContaining('Loaded ').evaluate().isNotEmpty,
    );
    expect(find.text('Undo load'), findsOneWidget);
    expect(backend.restored, Uint8List.fromList([1, 2, 3, 4]));

    await tester.tap(find.text('Undo load'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    // The moment before the load was kept and is back now.
    expect(backend.restored, Uint8List.fromList([0, 0, 0, 0]));
    await _dispose(tester, state);
  });

  /// A fake clock for a widget test: the test moves its time by hand, so no
  /// test waits a minute for the real one.
  ///
  /// The screen may build its clock while handling a frame, so the factory
  /// answers with a clock built the first time it is asked for: the test
  /// reads the same instance afterwards through [fakeNow]/[fakeAdvance].
  late PlayClock fakeClock;
  late int Function() fakeNow;
  late void Function(int ms) fakeAdvance;
  void installFakeClock() {
    var now = 0;
    fakeNow = () => now;
    fakeAdvance = (ms) => now += ms * 1000;
    PlayerScreen.debugPlayClockFactory = (sink) {
      fakeClock = PlayClock(sink: sink, micros: fakeNow);
      return fakeClock;
    };
    addTearDown(() => PlayerScreen.debugPlayClockFactory = null);
  }

  testWidgets('records only the time the game really runs', (tester) async {
    final backend = _SaveBackend();
    final state = _state(saves: _FixedSaves({'lanterns': <SaveSlot>[]}));
    installFakeClock();
    final session = _previewPlayer(backend);
    await _pumpPlayer(
      tester,
      state: state,
      backend: backend,
      previewPlayer: session,
    );

    // A preview marks its session running without notifying; one pause pair
    // lets the screen see it, as a real launch would.
    await session.setPaused(true);
    await session.setPaused(false);
    await tester.pump();
    expect(fakeClock.running, isTrue, reason: 'a live session counts its time');

    // A running session hands its time over and it is recorded.
    fakeAdvance(60000);
    expect(fakeClock.pendingMs, 60000);
    await fakeClock.flush();
    await tester.pump();
    expect(state.playtimeFor('lanterns'), 60000);

    // Paused: the time that passes in the menu is not play.
    await session.setPaused(true);
    await tester.pump();
    fakeAdvance(30000);
    await fakeClock.flush();
    await tester.pump();
    expect(state.playtimeFor('lanterns'), 60000);

    // Resumed: only the time played after it is added, never twice.
    await session.setPaused(false);
    await tester.pump();
    fakeAdvance(5000);
    await session.setPaused(true);
    await tester.pump();
    expect(state.playtimeFor('lanterns'), 65000);
    await _dispose(tester, state);
  });

  testWidgets('the game page shows the recorded time, not a dash', (
    tester,
  ) async {
    final state = _state();
    await state.addPlaytime('lanterns', 14 * 3600000 + 22 * 60000);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(state.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: GameDetailScreen(gameId: 'lanterns', state: state),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('14h 22m'), findsOneWidget);
    expect(find.text('—'), findsNothing);
  });

  testWidgets('removing the game keeps the play time, as it keeps the saves', (
    tester,
  ) async {
    final saves = _FixedSaves({
      'lanterns': [SaveSlot(id: 'auto', modified: DateTime(2026), size: 3)],
    });
    final state = _state(saves: saves);
    await state.addPlaytime('lanterns', 90000);
    state.removeGame('lanterns');
    // The vault still holds the game's saves, so the figure stays with them
    // and comes back with the game.
    expect(await saves.list('lanterns'), isNotEmpty);
    expect(state.playtimeFor('lanterns'), 90000);
  });

  testWidgets(
    'disposing PlayerScreen while the play clock is running does not notify during widget teardown',
    (tester) async {
      final backend = _SaveBackend();
      final state = _state(saves: _FixedSaves({'lanterns': <SaveSlot>[]}));
      installFakeClock();
      final session = _previewPlayer(backend);
      PlayerScreen.debugPlayerFactory = () => session;
      addTearDown(() => PlayerScreen.debugPlayerFactory = null);

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      var showPlayer = true;
      late StateSetter setHostState;
      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(),
          home: StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return ListenableBuilder(
                listenable: state,
                builder: (context, _) => showPlayer
                    ? PlayerScreen(
                        gameId: 'lanterns',
                        state: state,
                        preview: PlayerPreview(backend: backend),
                      )
                    : Text('playtime:${state.playtimeFor('lanterns')}'),
              );
            },
          ),
        ),
      );

      // Start the play clock via a running, unpaused session.
      session.running = true;
      await session.setPaused(true);
      await session.setPaused(false);
      await tester.pump();
      expect(fakeClock.running, isTrue);

      fakeAdvance(5000);

      // Unmount PlayerScreen directly while a sibling ListenableBuilder listens
      // to AppState — simulating Navigator.pop or route replacement.
      setHostState(() => showPlayer = false);
      await tester.pump();

      expect(tester.takeException(), isNull);
      await tester.pump();
      expect(state.playtimeFor('lanterns'), 5000);
      await _dispose(tester, state);
    },
  );
}
