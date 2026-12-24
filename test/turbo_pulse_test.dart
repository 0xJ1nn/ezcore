// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:ezcore/emu/turbo_pulse.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<String> sent;
  TurboPulse pulse({Set<String> turbo = const {'a'}}) => TurboPulse(
    turbo: turbo,
    release: (code, port) => sent.add('-$code$port'),
    press: (code, port) => sent.add('+$code$port'),
  );

  setUp(() => sent = []);

  testWidgets('a turbo press repeats: release, press, release, press',
      (t) async {
    final p = pulse();
    p.down('a', 0);
    await t.pump(TurboPulse.period * 2);
    expect(sent, ['+a0', '-a0', '+a0', '-a0', '+a0']);
    expect(p.active, isTrue);
    p.stop();
  });

  testWidgets('letting go stops the repeat', (t) async {
    final p = pulse();
    p.down('a', 0);
    await t.pump(TurboPulse.period);
    p.up('a', 0);
    await t.pump(TurboPulse.period * 3);
    expect(sent, ['+a0', '-a0', '+a0', '-a0']);
    expect(p.active, isFalse);
  });

  testWidgets('two turbo buttons share one timer', (t) async {
    final p = pulse(turbo: {'a', 'b'});
    p.down('a', 0);
    p.down('b', 1);
    sent.clear();
    await t.pump(TurboPulse.period);
    expect(sent, ['-a0', '+a0', '-b1', '+b1'], reason: 'one tick, both buttons');
    p.up('a', 0);
    expect(p.active, isTrue, reason: 'b is still held');
    p.up('b', 1);
    expect(p.active, isFalse);
  });

  testWidgets('stop releases everything and ends the timer', (t) async {
    final p = pulse(turbo: {'a', 'b'});
    p.down('a', 0);
    p.down('b', 1);
    sent.clear();
    p.stop();
    expect(sent, ['-a0', '-b1']);
    expect(p.active, isFalse);
    await t.pump(TurboPulse.period * 3);
    expect(sent, ['-a0', '-b1'], reason: 'nothing after stop');
  });

  testWidgets('two players holding the same button repeat on their own', (
    t,
  ) async {
    final p = pulse();
    p.down('a', 0);
    p.down('a', 1);
    p.up('a', 0);
    sent.clear();
    await t.pump(TurboPulse.period);
    expect(sent, ['-a1', '+a1'], reason: 'player two still holds it');
    p.drop('a');
    expect(p.active, isFalse);
    expect(sent.last, '-a1');
  });
}
