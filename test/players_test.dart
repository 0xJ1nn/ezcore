// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// Several controllers on one device: which one is which player, what happens
// when one comes or goes, buttons per player, and the sheet that shows it.
import 'dart:io';

import 'package:ezcore/services/gamepad.dart';
import 'package:ezcore/services/gamepad_linux.dart';
import 'package:ezcore/services/pad_mapping.dart';
import 'package:ezcore/services/pad_players.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:ezcore/widgets/controllers_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'font_loading.dart';

const _red = ConnectedPad(0, 'Red pad');
const _blue = ConnectedPad(1, 'Blue pad');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PadPlayers', () {
    test('controllers become players in the order they arrive', () {
      final p = PadPlayers()..update(const [_blue]);
      expect(p.playerOf(1), 0, reason: 'alone, so player one on any slot');
      p.update(const [_red, _blue]);
      expect(p.playerOf(0), 1);
      expect(p.pads, const [_blue, _red]);
    });

    test('a controller keeps its player when another one leaves', () {
      final p = PadPlayers()..update(const [_red, _blue]);
      p.update(const [_blue]);
      expect(p.playerOf(1), 1);
      p.update(const [_red, _blue]);
      expect(p.playerOf(0), 0, reason: 'back in the free place');
    });

    test('the next game closes the gap', () {
      final p = PadPlayers()..update(const [_red, _blue]);
      p
        ..update(const [_blue])
        ..newGame();
      expect(p.playerOf(1), 0);
    });

    test('a choice swaps two controllers and outlives a new game', () {
      final p = PadPlayers()..update(const [_red, _blue]);
      p
        ..assign(0, 1)
        ..newGame();
      expect((p.playerOf(0), p.playerOf(1)), (1, 0));
      p.update(const []);
      p.update(const [_red]);
      expect(p.playerOf(0), 0, reason: 'forgotten with the last controller');
    });

    test('one controller can be player two beside the keyboard', () {
      final p = PadPlayers()..update(const [_red]);
      p
        ..assign(0, 1)
        ..newGame();
      expect(p.playerOf(0), 1);
      expect(p.padOf(0), isNull);
    });

    test('a fifth controller shares the last player', () {
      final p = PadPlayers()
        ..update(const [
          _red,
          _blue,
          ConnectedPad(2, 'C'),
          ConnectedPad(3, 'D'),
          ConnectedPad(3, 'E'),
        ]);
      expect(p.pads.map((e) => p.playerOf(e.slot)), [0, 1, 2, 3, 3]);
    });

    test('two of one model are told apart', () {
      const twin = ConnectedPad(1, 'Red pad');
      final p = PadPlayers()..update(const [_red, twin]);
      expect(p.labelOf(_red), 'Red pad 1');
      expect(p.labelOf(twin), 'Red pad 2');
    });
  });

  group('GamepadService', () {
    late GamepadService service;
    late List<(int, String, bool)> buttons;
    late List<(int, String, double)> axes;
    late List<(bool, String)> connections;

    setUp(() {
      service = GamepadService();
      buttons = [];
      axes = [];
      connections = [];
      service.onButton((e) => buttons.add((e.port, e.code, e.pressed)));
      service.onAxis((e) => axes.add((e.port, e.axis, e.value)));
      service.onConnection((c, n) => connections.add((c, n)));
    });
    tearDown(() => service.dispose());

    Future<void> call(String method, Map<String, Object?> args) =>
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              'ezcore/gamepad',
              const StandardMethodCodec().encodeMethodCall(
                MethodCall(method, args),
              ),
              (_) {},
            );

    test('a lost controller lets go of its own player only', () async {
      service.testPads(const [_red, _blue]);
      for (final slot in [0, 1]) {
        await call('button', {'code': 'a', 'pressed': true, 'port': slot});
        await call('axis', {'axis': 'lx', 'value': 1.0, 'port': slot});
      }
      buttons.clear();
      axes.clear();
      await call('connection', {
        'connected': false,
        'name': 'Blue pad',
        'pads': [
          {'port': 0, 'name': 'Red pad'},
        ],
      });
      expect(buttons, [(1, 'a', false)]);
      expect(axes, [(1, 'lx', 0.0)]);
      expect(connections.last, (true, 'Red pad'));
      expect(service.connectedPad, 'Red pad');
    });

    test('a button held through a swap comes up for who pressed it', () async {
      service.testPads(const [_red, _blue]);
      await call('button', {'code': 'a', 'pressed': true, 'port': 0});
      await call('axis', {'axis': 'ly', 'value': -1.0, 'port': 0});
      service.players.assign(0, 1);
      await call('button', {'code': 'a', 'pressed': false, 'port': 0});
      await call('axis', {'axis': 'ly', 'value': -1.0, 'port': 0});
      await call('button', {'code': 'b', 'pressed': true, 'port': 0});
      expect(buttons, [(0, 'a', true), (0, 'a', false), (1, 'b', true)]);
      expect(axes, [(0, 'ly', -1.0), (0, 'ly', 0.0), (1, 'ly', -1.0)]);
    });

    test('the phone and Mac backends list every connected controller', () {
      for (final path in const [
        'android/app/src/main/kotlin/com/ezcore/app/MainActivity.kt',
        'apple/EzcoreGamepad.swift',
      ]) {
        final source = File(path).readAsStringSync();
        expect('padList()'.allMatches(source).length, 3, reason: path);
      }
    });
  });

  test('Linux names a controller and leaves a silent one out', () async {
    final root = Directory.systemTemp.createTempSync('ezcore_players_');
    addTearDown(() => root.deleteSync(recursive: true));
    Directory('${root.path}/dev').createSync();
    for (final n in [0, 1]) {
      final device = Directory('${root.path}/sys/event$n/device/capabilities')
        ..createSync(recursive: true);
      // The buttons of a common pad, without sticks.
      File('${device.path}/key').writeAsStringSync('cdb000000000000 0 0 0 0\n');
      File('${device.path}/abs').writeAsStringSync('0\n');
      File('${device.parent.path}/properties').writeAsStringSync('0\n');
      File('${device.parent.path}/name').writeAsStringSync('Pad number $n\n');
      expect(
        Process.runSync('mkfifo', ['${root.path}/dev/event$n']).exitCode,
        0,
      );
    }
    // Open for reading and writing, so that neither side waits for the other.
    final writers = [
      for (final n in [0, 1])
        await Process.start('sh', [
          '-c',
          'exec 3<>"\$0"; while read -r l; do printf "\$l" >&3; done',
          '${root.path}/dev/event$n',
        ]),
    ];
    final pads = LinuxEvdevPads(
      devInputRoot: '${root.path}/dev',
      sysInputRoot: '${root.path}/sys',
    );
    final seen = <List<ConnectedPad>>[];
    await Future<void>.delayed(const Duration(milliseconds: 200));
    pads.start((_, _, {port = 0}) {}, (_, _) => seen.add(pads.pads));
    // Button A (0x130) goes down on the second pad.
    writers[1].stdin.writeln(
      r'\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\001\0\060\001\001\0\0\0',
    );
    await writers[1].stdin.flush();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(seen, [
      [const ConnectedPad(1, 'Pad number 1')],
    ]);
    for (final w in writers) {
      w.kill();
    }
    pads.stop();
  }, skip: !Platform.isLinux);

  group('buttons per player', () {
    test('player two starts with player one\'s and then has its own', () async {
      final m = PadMapping(AppState.ephemeral());
      await m.assign('x', 'a');
      expect(m.buttonFor('a', player: 1), 'x');
      await m.assign('y', 'a', player: 1);
      expect(m.buttonFor('a', player: 1), 'y');
      expect(m.buttonFor('a'), 'x', reason: 'player one is untouched');
      expect(m.buttonFor('a', player: 2), 'x');
      await m.assign('b', 'a');
      expect(m.buttonFor('a', player: 1), 'y');
      await m.reset(player: 1);
      expect(m.hasOwn(1), isFalse);
      expect(m.buttonFor('a', player: 1), 'b');
    });

    test('a remap for one game is for everyone who plays it', () async {
      final state = AppState.ephemeral();
      await PadMapping(state).assign('y', 'a', player: 1);
      await state.setInputRemap('g', 'lb', 'start', perGame: true);
      final m = PadMapping(state, gameId: 'g');
      expect(m.retroIdFor('lb'), 3);
      expect(m.retroIdFor('lb', player: 1), 3);
      expect(m.retroIdFor('y', player: 1), 8);
    });
  });

  group('the sheet', () {
    late GamepadService service;
    setUpAll(loadBundledFonts);
    setUp(() => service = GamepadService());

    Future<void> open(WidgetTester t, Size size, {double scale = 1}) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await t.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(),
          home: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () =>
                    showControllersSheet(context, gamepads: service),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
    }

    testWidgets('follows controllers and swaps two players', (t) async {
      await open(t, const Size(1440, 900));
      expect(
        find.text('Connect one, then press a button on it'),
        findsOneWidget,
      );
      service.testPads(const [_red, _blue]);
      await t.pump();
      expect(find.bySemanticsLabel('Red pad, Player 1'), findsOneWidget);
      await t.tap(find.text('Blue pad'));
      await t.pumpAndSettle();
      expect(find.text('Swaps with Red pad'), findsOneWidget);
      await t.tap(find.text('Player 1'));
      await t.pumpAndSettle();
      expect(find.bySemanticsLabel('Blue pad, Player 1'), findsOneWidget);
      expect(find.bySemanticsLabel('Red pad, Player 2'), findsOneWidget);
      await t.tap(find.text('Done'));
      await t.pumpAndSettle();
      expect(find.text('Controllers'), findsNothing);
    });

    testWidgets('fits every screen at large text', (t) async {
      service.testPads(const [
        ConnectedPad(0, 'Wireless Controller with a Long Name'),
        ConnectedPad(1, 'Wireless Controller with a Long Name'),
        ConnectedPad(2, 'Pad C'),
        ConnectedPad(3, 'Pad D'),
      ]);
      for (final size in const [
        Size(320, 568),
        Size(844, 390),
        Size(820, 1180),
        Size(1920, 1080),
      ]) {
        for (final scale in const [1.0, 1.3, 2.0]) {
          await open(t, size, scale: scale);
          expect(t.takeException(), isNull, reason: '$size at $scale');
          await t.tap(find.textContaining('Long Name 2'));
          await t.pumpAndSettle();
          expect(find.textContaining('Swaps with'), findsNWidgets(3));
          expect(t.takeException(), isNull, reason: '$size at $scale');
          await t.pumpWidget(const SizedBox());
        }
      }
    });
  });
}
