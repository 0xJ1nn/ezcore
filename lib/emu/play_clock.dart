// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';

/// Counts the time a game really runs and hands it to a sink.
///
/// Only time between [start] and [stop] counts: the player starts it when the
/// session is live (not launching, not paused, the app in front) and stops it
/// on pause, on the background, on the menu and on leaving. The clock measures
/// real elapsed time, so fast-forward counts the same as normal speed.
///
/// The count is handed over about once a minute and whenever the clock stops,
/// and each hand-over resets the count: a value can never be counted twice,
/// and a crash loses at most the last minute. [flush] forces a hand-over (the
/// pause menu reports the time it shows).
class PlayClock {
  PlayClock({
    required this.sink,
    this.interval = const Duration(minutes: 1),
    int Function()? micros,
  }) : _micros = micros ?? _monotonic();

  /// Receives the elapsed milliseconds. Production adds them to the game's
  /// recorded play time; a test collects them.
  final Future<void> Function(int ms) sink;

  /// How often a running clock hands over its count.
  final Duration interval;

  /// A monotonic microsecond source. Tests pass a counter they advance
  /// themselves; production measures real elapsed time.
  final int Function() _micros;

  static int Function() _monotonic() {
    final watch = Stopwatch()..start();
    return () => watch.elapsedMicroseconds;
  }

  Timer? _timer;
  int? _since;

  /// Whether time is being counted right now.
  bool get running => _since != null;

  /// Milliseconds counted since the last hand-over, without handing them over.
  int get pendingMs => _since == null ? 0 : (_micros() - _since!) ~/ 1000;

  /// Begins counting. A clock already counting is left alone, so two callers
  /// asking for the same state cannot count the time twice.
  void start() {
    if (_since != null) return;
    _since = _micros();
    _timer = Timer.periodic(interval, (_) => _report());
  }

  /// Stops counting and hands over the last part. A stopped clock is left
  /// alone: the idle time after it is not counted.
  Future<void> stop() async {
    if (_since == null) return;
    _timer?.cancel();
    _timer = null;
    await _deliver();
    _since = null;
  }

  /// Hands over what has been counted so far without stopping, for a screen
  /// that shows the total in the middle of a session.
  Future<void> flush() async {
    if (_since == null) return;
    await _deliver();
  }

  void _report() {
    if (_since != null) unawaited(_deliver());
  }

  Future<void> _deliver() async {
    final since = _since;
    if (since == null) return;
    final now = _micros();
    _since = now;
    final ms = (now - since) ~/ 1000;
    if (ms > 0) await sink(ms);
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
    _since = null;
  }
}
