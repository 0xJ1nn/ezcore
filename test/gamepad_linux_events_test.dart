// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The evdev event path, driven with plain event tuples instead of a
// /dev/input node: a button is a transition, a stick axis is one direction at
// a time, and a device that vanishes mid-press is released.
import 'package:ezcore/services/gamepad_linux.dart';
import 'package:flutter_test/flutter_test.dart';

const _evKey = 1, _evAbs = 3;

void main() {
  late List<(String, bool)> emitted;
  late int announced;
  void announce() => announced++;

  setUp(() {
    emitted = [];
    announced = 0;
  });

  void send(EvdevPadState dev, int type, int code, int value) =>
      LinuxEvdevPads.applyEvent(
        dev,
        type,
        code,
        value,
        (code, pressed) => emitted.add((code, pressed)),
        announce,
      );

  test('a button press and release are one transition each', () {
    final dev = EvdevPadState();
    send(dev, _evKey, 304, 1); // BTN_SOUTH = a
    send(dev, _evKey, 304, 1); // repeated value: no second press
    send(dev, _evKey, 304, 0);
    expect(emitted, [('a', true), ('a', false)]);
    expect(announced, 1, reason: 'only the first real control announces');
    expect(dev.held, isEmpty);
  });

  test('a stick axis holds one direction and swaps cleanly', () {
    final dev = EvdevPadState(absRanges: {0: (0, 255)});
    send(dev, _evAbs, 0, 250); // ABS_X far right
    send(dev, _evAbs, 0, 128); // centred: the direction is released
    send(dev, _evAbs, 0, 5); // far left
    expect(emitted, [('right', true), ('right', false), ('left', true)]);
    expect(dev.stickDirs['abs0'], 'left');
  });

  test('a key the pad does not own is ignored', () {
    final dev = EvdevPadState();
    send(dev, _evKey, 999, 1);
    expect(emitted, isEmpty);
    expect(announced, 0);
  });

  test('a button event stamps the device port on the state', () {
    final dev = EvdevPadState(port: 2);
    send(dev, _evKey, 304, 1);
    expect(dev.port, 2);
    expect(emitted, [('a', true)]);
  });

  test('the observed range grows from samples when the kernel gave none', () {
    final dev = EvdevPadState();
    send(dev, _evAbs, 1, -32768); // ABS_Y far up
    send(dev, _evAbs, 1, 32767); // far down
    expect(emitted, [('down', true)]);
    expect(dev.absMin[1], -32768);
    expect(dev.absMax[1], 32767);
    expect(dev.stickDirs['abs1'], 'down');
  });
}
