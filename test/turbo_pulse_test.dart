// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:ezcore/emu/turbo_pulse.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<String> sent;
  TurboPulse pulse({Set<String> turbo = const {'a'}}) => TurboPulse(
    turbo: turbo,
    release: (code) => sent.add('-$code'),
    press: (code) => sent.add('+$code'),
  );

  setUp(() => sent = []);

  testWidgets('a turbo press repeats: release, press, release, press',
      (t) async {
    final p = pulse();
    p.down('a', 0);
    await t.pump(TurboPulse.period * 2);
    expect(sent, ['+a', '-a', '+a', '-a', '+a']);
    expect(p.active, isTrue);
    p.stop();
  });

  testWidgets('letting go stops the repeat', (t) async {
    final p = pulse();
    p.down('a', 0);
    await t.pump(TurboPulse.period);
    p.up('a');
    await t.pump(TurboPulse.period * 3);
    expect(sent, ['+a', '-a', '+a', '-a']);
    expect(p.active, isFalse);
  });

  testWidgets('two turbo buttons share one timer', (t) async {
    final p = pulse(turbo: {'a', 'b'});
    p.down('a', 0);
    p.down('b', 1);
    sent.clear();
    await t.pump(TurboPulse.period);
    expect(sent, ['-a', '+a', '-b', '+b'], reason: 'one tick, both buttons');
    p.up('a');
    expect(p.active, isTrue, reason: 'b is still held');
    p.up('b');
    expect(p.active, isFalse);
  });

  testWidgets('stop releases everything and ends the timer', (t) async {
    final p = pulse(turbo: {'a', 'b'});
    p.down('a', 0);
    p.down('b', 1);
    sent.clear();
    p.stop();
    expect(sent, ['-a', '-b']);
    expect(p.active, isFalse);
    await t.pump(TurboPulse.period * 3);
    expect(sent, ['-a', '-b'], reason: 'nothing after stop');
  });
}
