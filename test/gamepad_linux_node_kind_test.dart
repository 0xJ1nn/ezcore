// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// Which Linux input nodes count as controllers. A temporary folder stands in
// for /dev/input and /sys/class/input.
import 'dart:io';
import 'dart:typed_data';

import 'package:ezcore/services/gamepad_linux.dart';
import 'package:flutter_test/flutter_test.dart';

/// [codes] as the kernel writes a capability file.
String caps(Set<int> codes) {
  var bits = BigInt.zero;
  for (final code in codes) {
    bits |= BigInt.one << code;
  }
  final mask = (BigInt.one << 64) - BigInt.one;
  final words = <String>[];
  do {
    words.insert(0, (bits & mask).toRadixString(16));
    bits >>= 64;
  } while (bits > BigInt.zero);
  return words.join(' ');
}

/// One 24-byte input_event.
Uint8List event(int type, int code, int value) {
  final data = ByteData(24)
    ..setUint16(16, type, Endian.host)
    ..setUint16(18, code, Endian.host)
    ..setInt32(20, value, Endian.host);
  return data.buffer.asUint8List();
}

const padKeys = {0x130, 0x131, 0x133, 0x134, 0x13a, 0x13b};

// Capability files copied from real devices.
const touchpadKeys = 'e520 10000 0 0 0 0';
const mouseKeys = '30000 0 0 0 0';
const keyboardKeys =
    '402000007 ff803078f800d001 feffffdfffcfffff fffffffffffffffe';

void main() {
  bool judge(String key, {Set<int> abs = const {}, Set<int> props = const {}}) =>
      LinuxEvdevPads.isController(
        key: LinuxEvdevPads.parseCapabilities(key),
        abs: abs,
        props: props,
      );

  test('capability words run from the highest codes to the lowest', () {
    expect(LinuxEvdevPads.parseCapabilities('0\n'), isEmpty);
    expect(LinuxEvdevPads.parseCapabilities('3\n'), {0, 1});
    expect(LinuxEvdevPads.parseCapabilities('400 0 0 0 0 0\n'), {0x14a});
    expect(LinuxEvdevPads.parseCapabilities('8000000000000000 1\n'), {0, 127});
  });

  test('a gamepad and a joystick are controllers', () {
    expect(judge(caps(padKeys), abs: {0, 1, 2, 3, 4, 5, 16, 17}), isTrue);
    expect(judge(caps({0x120, 0x121}), abs: {0, 1}), isTrue);
    expect(judge(caps(padKeys)), isTrue, reason: 'a pad without sticks');
  });

  test('touchpads, screens, tablets, mice and keyboards are not', () {
    expect(judge(touchpadKeys, abs: {0, 1, 0x2f, 0x35, 0x36}), isFalse);
    expect(judge(caps({0x14a}), abs: {0, 1}, props: {1}), isFalse);
    expect(judge(caps({0x130, 0x140, 0x14b}), abs: {0, 1}), isFalse);
    expect(judge(mouseKeys), isFalse);
    expect(judge(caps({0x110, 0x120}), abs: {0, 1}), isFalse);
    expect(judge(keyboardKeys), isFalse);
    final keyboard = LinuxEvdevPads.parseCapabilities(keyboardKeys);
    expect(judge(caps({...keyboard, 0x120, 0x130})), isFalse);
  });

  test('the motion sensor inside a pad is not a second controller', () {
    expect(judge('0', abs: {0, 1, 2, 3, 4, 5}, props: {6}), isFalse);
    expect(judge(caps(padKeys), abs: {0, 1, 2}, props: {6}), isFalse);
  });

  group('a scan', () {
    late Directory root;
    late LinuxEvdevPads pads;
    late List<(String, bool, int)> buttons;
    late List<bool> connections;

    setUp(() {
      root = Directory.systemTemp.createTempSync('ezcore_evdev_');
      Directory('${root.path}/dev').createSync();
      buttons = [];
      connections = [];
      pads = LinuxEvdevPads(
        devInputRoot: '${root.path}/dev',
        sysInputRoot: '${root.path}/sys',
      );
    });
    tearDown(() {
      pads.stop();
      root.deleteSync(recursive: true);
    });

    void node(int n, String key, String abs, List<Uint8List> events) {
      File('${root.path}/dev/event$n').writeAsBytesSync(
          [for (final e in events) ...e]);
      final device = Directory('${root.path}/sys/event$n/device/capabilities')
        ..createSync(recursive: true);
      File('${device.path}/key').writeAsStringSync('$key\n');
      File('${device.path}/abs').writeAsStringSync('$abs\n');
      File('${device.parent.path}/properties').writeAsStringSync('0\n');
    }

    Future<void> scan() async {
      pads.start(
        (code, pressed, {int port = 0}) => buttons.add((code, pressed, port)),
        (connected, name) => connections.add(connected),
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }

    final swipe = [
      for (final x in [100, 3000, 1500, 100]) event(3, 0, x),
      for (final y in [100, 2000, 1000, 100]) event(3, 1, y),
    ];

    test('ignores a finger moving on a touchpad', () async {
      node(0, touchpadKeys, caps({0, 1, 0x35, 0x36}), swipe);
      await scan();
      expect(buttons, isEmpty);
      expect(connections, isEmpty);
    });

    test('gives the pad beside a touchpad the first player', () async {
      node(0, touchpadKeys, caps({0, 1, 0x35, 0x36}), swipe);
      node(1, caps(padKeys), caps({0, 1}),
          [event(1, 0x130, 1), event(1, 0x130, 0)]);
      await scan();
      expect(buttons, [('a', true, 0), ('a', false, 0)]);
    });

    test('ignores a node the kernel does not describe', () async {
      File('${root.path}/dev/event0').writeAsBytesSync(
          [for (final e in swipe) ...e]);
      await scan();
      expect(buttons, isEmpty);
    });
  });
}
