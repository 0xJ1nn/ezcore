// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';

// Play time is counted only while the game really runs, handed over once a
// minute and when it stops, and never counted twice.
import 'package:ezcore/emu/play_clock.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only running time counts, and stopping hands it over', () async {
    var now = 0;
    final got = <int>[];
    final clock = PlayClock(sink: (ms) async => got.add(ms), micros: () => now);
    now = 5000000;
    await clock.stop(); // never started: nothing counts
    expect(got, isEmpty);

    clock.start();
    now += 3000000; // 3 s
    await clock.stop();
    expect(got, [3000]);

    // Stopped: the idle time after it is not counted.
    now += 60000000;
    expect(clock.pendingMs, 0);
    await clock.stop();
    expect(got, [3000]);
  });

  test('starting twice does not count the time twice', () async {
    var now = 0;
    final got = <int>[];
    final clock = PlayClock(sink: (ms) async => got.add(ms), micros: () => now);
    clock.start();
    now += 2000000;
    clock.start(); // ignored: already counting
    now += 1000000;
    await clock.stop();
    expect(got, [3000]);
  });

  test('a flush hands over the count so far and keeps counting', () async {
    var now = 0;
    final got = <int>[];
    final clock = PlayClock(sink: (ms) async => got.add(ms), micros: () => now);
    clock.start();
    now += 45000000;
    await clock.flush();
    expect(got, [45000]);
    now += 15000000;
    await clock.stop();
    // Each millisecond is handed over once: 45 s + 15 s, never 60 s twice.
    expect(got, [45000, 15000]);
  });

  test('the minute timer hands the count over while running', () async {
    var now = 0;
    final got = <int>[];
    final clock = PlayClock(
      sink: (ms) async => got.add(ms),
      micros: () => now,
      interval: const Duration(milliseconds: 10),
    );
    clock.start();
    now += 4000000;
    await Future<void>.delayed(const Duration(milliseconds: 35));
    await clock.stop();
    // One or more periodic hand-overs, then the rest at the stop: the sum is
    // exactly the time that passed, never more.
    expect(got.fold<int>(0, (a, b) => a + b), 4000);
    clock.dispose();
  });

  test('a start during a slow stop keeps the clock counting', () async {
    var now = 0;
    final got = <int>[];
    final write = Completer<void>();
    final clock = PlayClock(
      // The write takes real time: it finishes only when the test lets it.
      sink: (ms) async {
        got.add(ms);
        await write.future;
      },
      micros: () => now,
    );
    clock.start();
    now += 3000000;
    final stopping = clock.stop();
    // The write is still running when the game resumes.
    expect(clock.running, isFalse);
    clock.start();
    expect(clock.running, isTrue);
    now += 2000000;
    write.complete();
    await stopping;
    // The resume was not swallowed: the two seconds since it are counted.
    expect(clock.pendingMs, 2000);
    await clock.stop();
    expect(got, [3000, 2000]);
  });

  test('pendingMs reports what has not been handed over yet', () {
    var now = 0;
    final clock = PlayClock(sink: (_) async {}, micros: () => now);
    expect(clock.pendingMs, 0);
    clock.start();
    now += 2500000;
    expect(clock.pendingMs, 2500);
    clock.dispose();
  });
}
