// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// What an event node is, judged from the kernel's capability files with a
// temporary folder standing in for /sys and /dev/input: a touchpad, a touch
// screen, a mouse with an ABS axis, a keyboard, a pad, a pad's motion-sensor
// node, an unreadable node, and the player port a real scan hands out while a
// touchpad is also present.
import 'dart:io';
import 'dart:typed_data';

import 'package:ezcore/services/gamepad_linux.dart';
import 'package:flutter_test/flutter_test.dart';

// Linux input-event-codes.h values used by the fixtures.
const _evKey = 0x01, _evRel = 0x02, _evAbs = 0x03;
const _keyEsc = 0x01, _keyA = 0x1e, _keySpace = 0x39;
const _btnLeft = 0x110, _btnRight = 0x111;
const _btnSouth = 0x130, _btnEast = 0x131, _btnTrigger = 0x120;
const _btnStick = 0x13c; // a stick press in the gamepad button block
const _btnTouch = 0x14a, _btnToolFinger = 0x145;
const _relX = 0x00, _relY = 0x01;
const _absX = 0x00, _absY = 0x01, _absZ = 0x02, _absRx = 0x03;
const _absMtX = 0x35, _absMtY = 0x36, _absPressure = 0x18;

/// [bits] as the kernel writes a capabilities file: hex words, most
/// significant first, each word 64 bits with the lowest code in the least
/// significant bit.
String caps(Set<int> bits) {
  final words = <int>[];
  for (final b in bits) {
    final w = b ~/ 64;
    while (words.length <= w) {
      words.add(0);
    }
    words[w] |= 1 << (b % 64);
  }
  if (words.isEmpty) return '0';
  return words.reversed.map((w) => w.toRadixString(16)).join(' ');
}

/// Builds one synthetic 24-byte input_event: type at 16, code at 18,
/// value at 20 (native endianness).
Uint8List inputEvent(int type, int code, int value) {
  final data = ByteData(24);
  data.setUint16(16, type, Endian.host);
  data.setUint16(18, code, Endian.host);
  data.setInt32(20, value, Endian.host);
  return data.buffer.asUint8List();
}

void main() {
  late Directory tmp;
  late String dev, sys;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('ezcore_evdev_');
    dev = '${tmp.path}/dev';
    sys = '${tmp.path}/sys';
    Directory(dev).createSync(recursive: true);
    Directory(sys).createSync(recursive: true);
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  /// Writes one fake node: [dev]/eventN is a plain file the scan can open,
  /// [sys]/eventN/device carries the capability files.
  void node(
    int n, {
    Map<String, Set<int>> capsFiles = const {},
    List<Uint8List> events = const [],
  }) {
    final bytes = BytesBuilder();
    for (final e in events) {
      bytes.add(e);
    }
    File('$dev/event$n').writeAsBytesSync(bytes.toBytes());
    final base = '$sys/event$n/device';
    Directory(base).createSync(recursive: true);
    for (final entry in capsFiles.entries) {
      File('$base/${entry.key}')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(caps(entry.value));
    }
  }

  EvdevNodeKind kindOf(int n) =>
      LinuxEvdevPads.classifyNode('$dev/event$n', sysRoot: sys);

  test('a touchpad is a pointer, never a controller', () {
    // Touchpad shape: ABS_X/Y plus multitouch, BTN_LEFT, BTN_TOUCH and the
    // finger tool -- exactly the ABS axes a pad also announces.
    node(
      9,
      capsFiles: {
        'capabilities/ev': {_evAbs, _evKey},
        'capabilities/abs': {_absX, _absY, _absMtX, _absMtY, _absPressure},
        'capabilities/key': {_btnLeft, _btnTouch, _btnToolFinger, 0x14d},
      },
    );
    expect(kindOf(9), EvdevNodeKind.pointer);
  });

  test('a touch screen is a pointer, never a controller', () {
    // BTN_TOUCH, a direct property and a gamepad button thrown in: udev's
    // touch screen branch still wins.
    node(
      3,
      capsFiles: {
        'capabilities/ev': {_evAbs, _evKey},
        'capabilities/abs': {_absX, _absY, _absMtX, _absMtY},
        'capabilities/key': {_btnTouch, _btnSouth},
        'properties': {0x01}, // INPUT_PROP_DIRECT
      },
    );
    expect(kindOf(3), EvdevNodeKind.pointer);
  });

  test('a mouse with an ABS axis is a pointer, never a controller', () {
    node(
      8,
      capsFiles: {
        'capabilities/ev': {_evAbs, _evRel, _evKey},
        'capabilities/abs': {_absX, _absY},
        'capabilities/rel': {_relX, _relY},
        'capabilities/key': {_btnLeft, _btnRight},
      },
    );
    expect(kindOf(8), EvdevNodeKind.pointer);
  });

  test('a keyboard is neither (joystick bits and all)', () {
    // A keyboard that happens to carry BTN_SOUTH: udev's keyboard heuristic
    // (several well-known keys) drops the joystick answer.
    node(
      4,
      capsFiles: {
        'capabilities/ev': {_evKey},
        'capabilities/key': {_keyEsc, _keyA, _keySpace, _btnSouth},
      },
    );
    expect(kindOf(4), EvdevNodeKind.other);
  });

  test('a pad is a controller', () {
    node(
      1,
      capsFiles: {
        'capabilities/ev': {_evKey, _evAbs},
        'capabilities/abs': {_absX, _absY, _absRx, _absZ},
        'capabilities/key': {_btnSouth, _btnEast, _btnTrigger, _btnStick},
      },
    );
    expect(kindOf(1), EvdevNodeKind.controller);
  });

  test("a pad's motion-sensor node is not a controller", () {
    // A pad's gyro node: ABS_X/Y/Z and no buttons at all.
    node(
      2,
      capsFiles: {
        'capabilities/ev': {_evAbs},
        'capabilities/abs': {_absX, _absY, _absZ, _absRx},
        'properties': {0x06}, // INPUT_PROP_ACCELEROMETER
      },
    );
    expect(kindOf(2), EvdevNodeKind.other);
  });

  test('an unreadable capability file means not a controller', () {
    node(
      6,
      capsFiles: {
        'capabilities/ev': {_evKey, _evAbs},
        'capabilities/key': {_btnSouth, _btnEast},
        'capabilities/abs': {_absX, _absY},
      },
    );
    final evFile = File('$sys/event6/device/capabilities/ev');
    final canStillRead =
        (Process.runSync('chmod', ['000', evFile.path]).exitCode == 0) &&
        !_readable(evFile);
    if (!canStillRead) return; // running as root: permissions prove nothing
    expect(kindOf(6), EvdevNodeKind.other);
  });

  test('a missing capability file means not a controller', () {
    node(
      7,
      capsFiles: {
        'capabilities/key': {_btnSouth, _btnEast},
      },
    );
    expect(kindOf(7), EvdevNodeKind.other);
  });

  test('capability words are read most significant first', () {
    // BTN_TOUCH (0x14a) is word 5, bit 10, so a six-word file writes it as
    // the FIRST word: '400 0 0 0 0 0'. A real touchpad's key file starts
    // with 'e520' for the same reason.
    expect(LinuxEvdevPads.parseCapabilities('400 0 0 0 0 0'), {_btnTouch});
    // One word is codes 0..63.
    expect(LinuxEvdevPads.parseCapabilities('3'), {0, 1});
    expect(LinuxEvdevPads.parseCapabilities(''), isEmpty);
  });

  test(
    'a touchpad takes no player port, so the only pad is player one',
    () async {
      // event0 is the touchpad (ABS axes, finger tool, no gamepad buttons);
      // event1 is a pad that presses BTN_SOUTH once.
      node(
        0,
        capsFiles: {
          'capabilities/ev': {_evAbs, _evKey},
          'capabilities/abs': {_absX, _absY, _absMtX, _absMtY},
          'capabilities/key': {_btnLeft, _btnTouch, _btnToolFinger},
        },
        events: [inputEvent(_evAbs, _absX, 120)],
      );
      node(
        1,
        capsFiles: {
          'capabilities/ev': {_evKey, _evAbs},
          'capabilities/abs': {_absX, _absY, _absRx},
          'capabilities/key': {_btnSouth, _btnEast, _btnStick},
        },
        events: [
          inputEvent(_evKey, _btnSouth, 1),
          inputEvent(_evKey, _btnSouth, 0),
        ],
      );
      final ports = <int>[];
      final pads = LinuxEvdevPads(devInputRoot: dev, sysInputRoot: sys);
      pads.start(
        (code, pressed, {int port = 0}) => ports.add(port),
        (connected, name) {},
      );
      // The pump reads the written events on its first pass, then the files
      // are at end of file and the devices are dropped.
      await Future<void>.delayed(const Duration(milliseconds: 80));
      pads.stop();
      expect(ports, isNotEmpty, reason: 'the pad events must reach the caller');
      expect(
        ports,
        everyElement(0),
        reason: 'the touchpad must not hold a port in front of the pad',
      );
    },
  );
}

bool _readable(File file) {
  try {
    file.readAsStringSync();
    return true;
  } on FileSystemException {
    return false;
  }
}
