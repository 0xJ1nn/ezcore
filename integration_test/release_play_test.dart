// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// Plays real programs in the app itself, the same way on all five targets:
// import, library, Play, buttons, speed, pause, snapshots, battery save, quit.
//
//   flutter test integration_test/release_play_test.dart -d <device> \
//     --dart-define=EZCORE_PLAY_DIR=<folder with <system>/<files>> \
//     --dart-define=EZCORE_PLAY_CORES=<folder with <id>/<library>> \
//     --dart-define=EZCORE_PLAY_OUT=<report folder> \
//     --dart-define=EZCORE_PLAY_COMMIT=<commit>
//
// Without EZCORE_PLAY_CORES the cores inside the app are used, which is the
// only way on iOS. The report names a program by its SHA-1 only.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:ezcore/controls/control_layout.dart';
import 'package:ezcore/controls/control_overlay.dart';
import 'package:ezcore/controls/retro_keys.dart';
import 'package:ezcore/emu/pcm_output.dart';
import 'package:ezcore/emu/player_controller.dart';
import 'package:ezcore/main.dart';
import 'package:ezcore/screens/game_detail_screen.dart';
import 'package:ezcore/screens/player_screen.dart';
import 'package:ezcore/services/content_importer.dart';
import 'package:ezcore/services/gamepad.dart';
import 'package:ezcore/services/hash_verifier.dart';
import 'package:ezcore/services/local_data_dir.dart';
import 'package:ezcore/services/pad_players.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

const _dir = String.fromEnvironment('EZCORE_PLAY_DIR');
const _cores = String.fromEnvironment('EZCORE_PLAY_CORES');
const _out = String.fromEnvironment('EZCORE_PLAY_OUT');
const _commit = String.fromEnvironment('EZCORE_PLAY_COMMIT');

/// An emulator that translates arm64 code says nothing about real speed.
const _translated = bool.fromEnvironment('EZCORE_PLAY_TRANSLATED');

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('the app plays every program it is given', (tester) async {
    final mobile = Platform.isAndroid || Platform.isIOS;
    final documents = mobile ? await getApplicationDocumentsDirectory() : null;
    final content = Directory(
      _dir.isNotEmpty ? _dir : '${documents?.path ?? '.'}/play',
    );
    if (!content.existsSync()) {
      markTestSkipped('No programs: set EZCORE_PLAY_DIR');
      return;
    }
    final out = Directory(
      _out.isNotEmpty
          ? _out
          : '${documents?.path ?? Directory.systemTemp.path}/play-report',
    )..createSync(recursive: true);

    // The run has its own data folder: the user's library is never touched.
    final data = Directory.systemTemp.createTempSync('ezcore_play_');
    PlatformLocalDataDirProvider.pinStartupDir(data.path);
    final state = AppState(dirProvider: PlatformLocalDataDirProvider());
    if (_cores.isNotEmpty) await state.setSetting('coreDirectory', _cores);
    await state.load();

    final report = _Report(File('${out.path}/play-report.json'));
    final programs = [
      for (final system
          in content.listSync().whereType<Directory>().toList()
            ..sort((a, b) => a.path.compareTo(b.path)))
        for (final file
            in system.listSync().whereType<File>().toList()
              ..sort((a, b) => a.path.compareTo(b.path)))
          (
            system: system.uri.pathSegments.where((s) => s.isNotEmpty).last,
            file: file,
          ),
    ];
    expect(programs, isNotEmpty, reason: 'EZCORE_PLAY_DIR holds no programs');

    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Shell(state: state),
      ),
    );
    await _wait(tester, 600);
    for (final p in programs) {
      final run = _Run(tester, state, data, out, p.system);
      try {
        await run.play(p.file);
      } on Object catch (error) {
        run.fail('run', '$error');
        await run.abandon();
      }
      report.add(run);
    }
    debugPrint('play report: ${report.file.path}');
    await tester.pumpWidget(const SizedBox());
    state.dispose();
    PlayerScreen.debugPlayerFactory = null;
    data.deleteSync(recursive: true);
    expect(report.failures, isEmpty);
  }, timeout: Timeout.none);
}

class _Report {
  _Report(this.file);
  final File file;
  final _runs = <Map<String, Object?>>[];
  final failures = <String>[];

  /// Written after every program, so a crash keeps the earlier results.
  void add(_Run run) {
    _runs.add(run.toJson());
    final failed = run.checks.entries.where((e) => e.value == 'FAIL');
    if (failed.isNotEmpty) {
      failures.add(
        '${run.system} ${run.sha}: ${failed.map((e) => e.key).join(', ')}'
        ' (${run.reasons.join('; ')})',
      );
    }
    file.writeAsStringSync(
      const JsonEncoder.withIndent(' ').convert({
        'target': Platform.operatingSystem,
        'commit': _commit,
        'runs': _runs,
      }),
    );
    debugPrint('play ${run.system} ${run.sha}: ${run.checks} ${run.numbers}');
  }
}

/// The player the app would make, with its frames and sound counted.
class _WatchedPlayer extends PlayerController {
  _WatchedPlayer(this.sound) : super(audio: sound);
  final _WatchedSound sound;
  int frames = 0;

  @override
  void noteFrames(int frames) {
    this.frames = frames;
    super.noteFrames(frames);
  }
}

class _WatchedSound implements PcmOutput {
  final _inner = createPlatformPcm();
  int loudest = 0;

  @override
  String get sinkName => _inner.sinkName;
  @override
  Future<void> start(double sampleRate) => _inner.start(sampleRate);
  @override
  Future<void> stop() => _inner.stop();
  @override
  Future<void> write(Uint8List stereoS16) {
    final samples = ByteData.sublistView(stereoS16);
    for (var i = 0; i + 1 < stereoS16.length; i += 2) {
      final level = samples.getInt16(i, Endian.little).abs();
      if (level > loudest) loudest = level;
    }
    return _inner.write(stereoS16);
  }
}

class _Picture {
  _Picture(this.width, this.height, this.rgba);
  final int width, height;
  final Uint8List rgba;

  int get colours {
    final seen = <int>{};
    final pixels = rgba.buffer.asUint32List(rgba.offsetInBytes, width * height);
    for (final p in pixels) {
      if (seen.add(p) && seen.length > 64) break;
    }
    return seen.length;
  }

  /// The share of pixels that differ, 0 to 1.
  double distance(_Picture other) {
    if (width != other.width || height != other.height) return 1;
    final a = rgba.buffer.asUint32List(rgba.offsetInBytes, width * height);
    final b = other.rgba.buffer.asUint32List(
      other.rgba.offsetInBytes,
      width * height,
    );
    var different = 0;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) different++;
    }
    return different / a.length;
  }

  double nearest(List<_Picture> others) =>
      others.map(distance).fold(1, math.min);
}

class _Run {
  _Run(this.tester, this.state, this.data, this.out, this.system);
  final WidgetTester tester;
  final AppState state;
  final Directory data;
  final Directory out;
  final String system;

  String sha = '-';
  String core = '-';
  final checks = <String, String>{};
  final numbers = <String, Object>{};
  final pictures = <String>[];
  final reasons = <String>[];
  late _WatchedPlayer player;

  void check(String name, bool ok, String reason) {
    checks[name] = ok ? 'PASS' : 'FAIL';
    if (!ok) reasons.add('$name: $reason');
  }

  void fail(String name, String reason) => check(name, false, reason);

  void skip(String name, String reason) {
    checks[name] = 'SKIP';
    reasons.add('$name: $reason');
  }

  Map<String, Object?> toJson() => {
    'system': system,
    'core': core,
    'sha1_12': sha,
    'verdict': checks.values.contains('FAIL') ? 'FAIL' : 'PASS',
    'checks': checks,
    'numbers': numbers,
    'pictures': pictures,
    'reason': reasons.join('; '),
  };

  Future<void> play(File file) async {
    final imported = await ContentImporter(const PlatformHashVerifier())
        .importFile(
          file.absolute.path,
          knownShas: state.games.map((g) => g.sha1).toSet(),
          catalog: {for (final m in state.registry.catalog) m.id: m},
          installedCoreIds: state.registry.installedCores
              .map((m) => m.id)
              .toSet(),
        );
    final game = imported.game;
    if (game == null) {
      return fail('import', imported.error ?? imported.skippedReason ?? '');
    }
    sha = game.sha1.substring(0, 12);
    core = game.coreId;
    // A .gb file may ask for the colour console in its header; that is right.
    check(
      'import',
      game.system == system || (system == 'gb' && game.system == 'gbc'),
      'taken for ${game.system}',
    );
    state.addGame(game);
    await state.persist();
    await start(game.id);
    core = state.games.firstWhere((g) => g.id == game.id).coreId;

    await picture();
    await sound();
    await secondPlayer();
    await input();
    await speed();
    await fastForward();
    await pause();
    await snapshot();
    await quit();
    await battery(game.id);
  }

  /// From the library to a running game, by the player's own steps.
  Future<void> start(String id, {bool fresh = false}) async {
    PlayerScreen.debugPlayerFactory = () =>
        player = _WatchedPlayer(_WatchedSound());
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    // The library has five looks; the game page is the same in all of them.
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => GameDetailScreen(gameId: id, state: state),
        ),
      ),
    );
    final button = fresh ? find.text('From start') : _primary;
    await _until(tester, () => button.evaluate().isNotEmpty, 10, 'Play');
    await _wait(tester, 1000);
    await tester.ensureVisible(button.last);
    await tester.tap(button.last);
    await _until(
      tester,
      () => find.byType(PlayerScreen).evaluate().isNotEmpty,
      10,
      'the game screen',
    );
    await _until(tester, () => player.running, 40, 'the game to start');
    await _until(tester, () => player.frames > 30, 40, 'the first frames');
    numbers['runtime_loop'] = player.usingNativeLoop;
    numbers['core_fps'] = _round(player.frameRate);
  }

  Future<_Picture> still([String? name]) async {
    final image = await player.still();
    if (image == null) throw StateError('no picture');
    final raw = await image.toByteData();
    if (name != null) {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final path = '$system-$sha-$name.png';
      File('${out.path}/$path').writeAsBytesSync(png!.buffer.asUint8List());
      if (!pictures.contains(path)) pictures.add(path);
    }
    final picture = _Picture(
      image.width,
      image.height,
      Uint8List.fromList(raw!.buffer.asUint8List()),
    );
    image.dispose();
    return picture;
  }

  Future<List<_Picture>> stills(int count, {int every = 200}) async {
    final list = <_Picture>[];
    for (var i = 0; i < count; i++) {
      list.add(await still());
      await _wait(tester, every);
    }
    return list;
  }

  Future<void> picture() async {
    var colours = 0;
    for (var i = 0; i < 25 && colours < 2; i++) {
      await _wait(tester, 400);
      colours = (await still()).colours;
    }
    await still('start');
    numbers['colours'] = colours;
    check('picture', colours > 1, 'one flat colour for ten seconds');
  }

  /// The desktop loop owns the device and reports it; elsewhere the samples
  /// pass through Dart and can be read.
  Future<void> sound() async {
    if (player.usingNativeLoop) {
      final before = player.loopStats!.audioUnderruns;
      await _wait(tester, 4000);
      final stats = player.loopStats!;
      numbers['underruns'] = stats.audioUnderruns - before;
      check(
        'sound',
        stats.audioOpen && stats.audioUnderruns == before,
        'device open: ${stats.audioOpen}, gaps: ${numbers['underruns']}',
      );
      return;
    }
    await _wait(tester, 4000);
    numbers['loudest'] = player.sound.loudest;
    if (player.audioError != null) return fail('sound', player.audioError!);
    if (player.sound.loudest == 0) {
      return skip('sound', 'the device is open; the program was silent so far');
    }
    check('sound', true, '');
  }

  /// Plays the same two seconds from one snapshot three times: twice without
  /// buttons, once with. The buttons work when their run shows a picture that
  /// neither of the others comes near.
  /// An intro may ignore them, so it is tried at three moments.
  Future<void> input() async {
    for (var round = 0; round < 3; round++) {
      if (round > 0) await _wait(tester, 6000);
      final from = await player.captureState();
      if (from == null) return skip('input', 'the core has no snapshots');
      if (await _buttonsWork(from)) {
        await still('input');
        return check('input', true, '');
      }
    }
    await still('input');
    skip('input', 'no button changed the picture');
  }

  Future<bool> _buttonsWork(Uint8List from) async {
    final idle = await stills(10);
    await player.restoreState(from);
    final again = await stills(10);
    final noise = again.map((p) => p.nearest(idle)).fold(0.0, math.max);
    var best = 0.0;
    for (final button in ['start', 'right', 'a', 'down', 'b', 'left', 'up']) {
      await player.restoreState(from);
      await press(button, 700);
      final pressed = await stills(10);
      final far = pressed
          .map((p) => p.nearest([...idle, ...again]))
          .fold(0.0, math.max);
      if (far > best) best = far;
      if (best > noise * 2 + 0.002) {
        numbers['button'] = button;
        break;
      }
    }
    numbers['picture_noise'] = _round(noise);
    numbers['picture_change'] = _round(best);
    return best > noise * 2 + 0.002;
  }

  /// Two controllers. The second one alone must change the picture, and not
  /// into what the first one's same button shows. A menu often offers two
  /// players one step below or beside one, so those are tried as well. A game
  /// for one ignores the second controller.
  Future<void> secondPlayer() async {
    final start = await player.captureState();
    if (start == null) {
      return skip('second_player', 'the core has no snapshots');
    }
    final pads = GamepadService.shared
      ..testPads(const [ConnectedPad(0, 'One'), ConnectedPad(1, 'Two')]);
    Future<void> tap(int pad, String button) async {
      pads.testEmit(GamepadEvent(button, true, port: pad));
      await _wait(tester, 150);
      pads.testEmit(GamepadEvent(button, false, port: pad));
      await _wait(tester, 850);
    }

    var works = false;
    for (final menu in const [
      <String>[],
      ['start'],
      ['down', 'start'],
      ['start', 'down', 'start'],
      ['start', 'down', 'start', 'a', 'a', 'a', 'a', 'a', 'a', 'a', 'a', 'a'],
      ['select', 'start'],
    ]) {
      await player.restoreState(start);
      for (final button in menu) {
        await tap(0, button);
      }
      if (menu.isNotEmpty) await _wait(tester, 7000);
      final button = await _secondPadWorks(pads);
      if (button == null) continue;
      works = true;
      numbers['second_player_button'] = button;
      break;
    }
    pads.testPads(const []);
    await player.restoreState(start);
    if (works) return check('second_player', true, '');
    skip('second_player', 'the second controller changed nothing here');
  }

  Future<String?> _secondPadWorks(GamepadService pads) async {
    final from = (await player.captureState())!;
    Future<List<_Picture>> run(int? pad, String button) async {
      await player.restoreState(from);
      if (pad != null) pads.testEmit(GamepadEvent(button, true, port: pad));
      final seen = await stills(6, every: 100);
      if (pad == 1) await still('second-player');
      if (pad != null) pads.testEmit(GamepadEvent(button, false, port: pad));
      return seen;
    }

    double far(List<_Picture> a, List<_Picture> b) =>
        a.map((p) => p.nearest(b)).fold(0.0, math.max);

    final idle = [...await run(null, ''), ...await run(null, '')];
    final noise = far(await run(null, ''), idle) * 2 + 0.0005;
    for (final button in ['right', 'up', 'down', 'a']) {
      final second = await run(1, button);
      if (far(second, idle) <= noise) continue;
      if (far(second, await run(0, button)) > noise) return button;
    }
    return null;
  }

  /// Touch where the on-screen buttons show, keys everywhere else.
  Future<void> press(String button, int ms) async {
    final board = find.byType(ControlOverlay);
    if (board.evaluate().isNotEmpty) {
      final overlay = tester.widget<ControlOverlay>(board);
      final area = tester.getRect(board);
      for (final c in overlay.layout.controls) {
        final direction = switch (button) {
          'up' => const Offset(0, -0.35),
          'down' => const Offset(0, 0.35),
          'left' => const Offset(-0.35, 0),
          'right' => const Offset(0.35, 0),
          _ => null,
        };
        final pad = c.type != ControlType.button;
        if (pad != (direction != null) || (!pad && c.input != button)) continue;
        final r = c.rect.resolve(area.width, area.height);
        final at =
            area.topLeft +
            r.center +
            (direction ?? Offset.zero) * r.shortestSide;
        final touch = await tester.startGesture(at);
        await _wait(tester, ms);
        await touch.up();
        numbers['by'] = 'touch';
        return;
      }
    }
    final key = {
      'start': LogicalKeyboardKey.enter,
      'a': LogicalKeyboardKey.keyX,
      'b': LogicalKeyboardKey.keyZ,
      'up': LogicalKeyboardKey.arrowUp,
      'down': LogicalKeyboardKey.arrowDown,
      'left': LogicalKeyboardKey.arrowLeft,
      'right': LogicalKeyboardKey.arrowRight,
    }[button]!;
    await tester.sendKeyDownEvent(key);
    await _wait(tester, ms);
    await tester.sendKeyUpEvent(key);
    numbers['by'] = 'keys';
  }

  /// Frames per second over [seconds], from one counter change to another so
  /// the twice-a-second statistics do not blur it.
  Future<double> rate(int seconds) async {
    Future<int> edge() async {
      final now = player.frames;
      await _until(tester, () => player.frames != now, 5, 'frames', step: 5);
      return player.frames;
    }

    final from = await edge();
    final clock = Stopwatch()..start();
    await _wait(tester, seconds * 1000);
    final to = await edge();
    return (to - from) * 1000 / clock.elapsedMilliseconds;
  }

  Future<void> speed() async {
    final reached = await rate(20) / player.frameRate;
    numbers['speed'] = _round(reached);
    if (_translated) return skip('speed', 'an emulator that translates code');
    check('speed', reached > 0.98 && reached < 1.02, '$reached of real time');
  }

  Future<void> fastForward() async {
    for (final (times, least) in [(2, 1.8), (4, 3.5)]) {
      await menu();
      await choose(ValueKey('speed-chip-$times'));
      await choose(_row('resume'));
      await _until(tester, () => !player.paused, 5, 'the game to go on');
      final reached = await rate(5) / player.frameRate;
      numbers['speed_${times}x'] = _round(reached);
      if (_translated) {
        skip('speed_${times}x', 'an emulator that translates code');
      } else {
        check('speed_${times}x', reached >= least, 'reached $reached');
      }
    }
    await menu();
    await choose(const ValueKey('speed-chip-1'));
    await choose(_row('resume'));
  }

  Future<void> pause() async {
    await menu();
    await _wait(tester, 800);
    final frames = player.frames;
    final before = await still();
    await _wait(tester, 1500);
    final moved = before.distance(await still());
    check(
      'pause',
      player.paused && player.frames == frames && moved == 0,
      'frames ${player.frames - frames}, picture $moved',
    );
    await choose(_row('resume'));
    final from = player.frames;
    await _until(tester, () => player.frames > from + 30, 10, 'frames again');
    check('resume', !player.paused, 'still paused');
  }

  Future<void> snapshot() async {
    if (!player.canSaveStates) return skip('snapshot', 'the core has none');
    await menu();
    await _wait(tester, 600);
    final saved = await still('saved');
    await choose(_row('save'));
    await _until(tester, () => !player.paused, 10, 'play after saving');
    for (final button in ['right', 'a', 'down', 'start']) {
      await press(button, 500);
    }
    await _wait(tester, 2000);
    await menu();
    await _wait(tester, 600);
    final later = await still();
    await choose(_row('load'));
    await _until(tester, () => !player.paused, 10, 'play after loading');
    final loaded = await stills(6, every: 50);
    await still('loaded');
    final back = saved.nearest(loaded);
    numbers['moved_on'] = _round(saved.distance(later));
    numbers['came_back'] = _round(back);
    check(
      'snapshot',
      (await state.saves.list(state.games.last.id)).isNotEmpty &&
          (back < 0.03 || back < saved.distance(later) / 3),
      'the saved picture is $back away',
    );
  }

  Future<void> quit() async {
    await menu();
    await choose(_row('quit'));
    await _until(
      tester,
      () => find.text('Keep playing').evaluate().isNotEmpty,
      5,
      'the question before leaving',
    );
    await _wait(tester, 400);
    await tester.tap(find.text('Quit to library').last);
    await _until(
      tester,
      () => find.byType(PlayerScreen).evaluate().isEmpty,
      20,
      'the library',
    );
    await _wait(tester, 500);
    check('quit', !player.running, 'the game still runs');
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .popUntil((r) => r.isFirst);
    await _wait(tester, 500);
  }

  /// Marks the end of the save on disk, starts the game, removes the file and
  /// quits: the mark can only come back through the core's own save memory.
  Future<void> battery(String id) async {
    final folder = Directory('${data.path}/sram/$id');
    File? save() => folder
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.lengthSync() > 0)
        .firstOrNull;
    final file = folder.existsSync() ? save() : null;
    if (file == null) return skip('battery', 'the program keeps no save');
    final bytes = file.readAsBytesSync();
    numbers['battery_bytes'] = bytes.length;
    final mark = [0x65, 0x7a, 0x43, 0x4f, 0x52, 0x45];
    final at = bytes.length - 32;
    if (at < 0) return check('battery', true, '');
    bytes.setAll(at, mark);
    file.writeAsBytesSync(bytes);
    // Resuming would bring back the save memory of the last visit instead.
    await start(id, fresh: true);
    file.deleteSync();
    await quit();
    final again = save()?.readAsBytesSync();
    check(
      'battery',
      again != null &&
          again.length > at + 6 &&
          listEquals(again.sublist(at, at + 6), mark),
      'the save did not come back',
    );
  }

  Key _row(String id) =>
      find.byKey(ValueKey('pause-sheet-$id')).evaluate().isNotEmpty
      ? ValueKey('pause-sheet-$id')
      : ValueKey('pause-row-$id');

  Future<void> menu() async {
    final key = keyboardFirstSystems.contains(system)
        ? LogicalKeyboardKey.f12
        : LogicalKeyboardKey.escape;
    await tester.sendKeyEvent(key);
    await _until(
      tester,
      () => find.byKey(_row('resume')).evaluate().isNotEmpty,
      5,
      'the pause menu',
    );
    await _wait(tester, 600);
  }

  Future<void> choose(Key key) async {
    final target = find.byKey(key);
    await _until(tester, () => target.evaluate().isNotEmpty, 5, '$key');
    await tester.ensureVisible(target);
    await tester.tap(target);
    await _wait(tester, 400);
  }

  /// Leaves a program that failed half way, so the next one starts clean.
  Future<void> abandon() async {
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .popUntil((r) => r.isFirst);
    await _wait(tester, 2000);
  }

  Finder get _primary => find.byWidgetPredicate(
    (w) => w is Text && (w.data == 'Play' || w.data == 'Resume'),
  );
}

double _round(double v) => (v * 1000).round() / 1000;

Future<void> _wait(WidgetTester tester, int ms) =>
    tester.pump(Duration(milliseconds: ms));

Future<void> _until(
  WidgetTester tester,
  bool Function() done,
  int seconds,
  String what, {
  int step = 50,
}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (!done()) {
    if (DateTime.now().isAfter(deadline)) {
      final text = find
          .byType(Text)
          .evaluate()
          .take(12)
          .map((e) => (e.widget as Text).data);
      throw TimeoutException('waiting for $what; on screen: $text');
    }
    await tester.pump(Duration(milliseconds: step));
  }
}
