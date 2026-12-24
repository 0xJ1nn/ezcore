// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';

/// Turbo at play time: a button the game holds as turbo repeats while it is
/// held, and every other button stays a plain press/release.
///
/// The set of turbo buttons is per game and comes from the saved settings;
/// this class only decides what to send and when. One timer drives every held
/// turbo button, so a second one never doubles the rate.
class TurboPulse {
  TurboPulse({
    required this.turbo,
    required this.release,
    required this.press,
  });

  /// The button codes (the pad's own names: `a`, `b`, …) held as turbo.
  final Set<String> turbo;

  /// How often a held turbo button repeats.
  static const period = Duration(milliseconds: 66);

  final void Function(String code, int port) release;
  final void Function(String code, int port) press;

  /// Held turbo buttons, each with the player's port it belongs to: two
  /// players may hold the same one.
  final _held = <(String, int)>{};

  Timer? _timer;

  bool get active => _timer != null;

  /// A turbo button went down: send it now and start repeating.
  void down(String code, int port) {
    _held.add((code, port));
    _timer ??= Timer.periodic(period, (_) => _tick());
    press(code, port);
  }

  /// A turbo button came up: stop it, and stop the timer with the last one.
  void up(String code, int port) {
    _held.remove((code, port));
    if (_held.isEmpty) {
      _timer?.cancel();
      _timer = null;
    }
    release(code, port);
  }

  /// [code] is no longer turbo: every player that holds it stops repeating.
  void drop(String code) {
    for (final held in List.of(_held)) {
      if (held.$1 == code) up(code, held.$2);
    }
  }

  /// One repeat: release then press, so a core that fires on the press edge
  /// sees a new press each time. The held map is copied first: the callbacks
  /// reach the core and may come back through [up] or [stop].
  void _tick() {
    for (final held in List.of(_held)) {
      if (!_held.contains(held)) continue;
      release(held.$1, held.$2);
      press(held.$1, held.$2);
    }
  }

  /// Stops repeating and releases everything held (the menu opened, the
  /// session ended).
  void stop() {
    final held = List.of(_held);
    _held.clear();
    _timer?.cancel();
    _timer = null;
    for (final (code, port) in held) {
      release(code, port);
    }
  }
}
