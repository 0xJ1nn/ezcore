// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import '../emu/emulation_worker.dart' show kControllerPorts;

/// Which controller is which player.
///
/// The core has four controller ports; a pad takes one in connection order,
/// keeps it while it stays connected, and a disconnect frees it for the next
/// pad. Identity is the device path the backend opened, never the model name:
/// two controllers of the same model share that. Pure data: hot-plug order is decided here, in one place,
/// and the player asks this map instead of assuming every pad is player one.
class PadPorts {
  final Map<String, int> _portOf = {};

  /// The port [name] drives, assigning the lowest free one (and remembering
  /// it) the first time this pad is seen. A fifth pad shares the last port
  /// rather than being dropped: its input still reaches a player.
  int portOf(String name) {
    final known = _portOf[name];
    if (known != null) return known;
    var port = 0;
    while (port < kControllerPorts - 1 && _portOf.containsValue(port)) {
      port++;
    }
    _portOf[name] = port;
    return port;
  }

  /// Frees the port a disconnected pad held, so a pad plugged in later can
  /// take it. An unknown name changes nothing.
  void release(String name) {
    _portOf.remove(name);
  }

  /// Forgets every pad (the poller stopped).
  void clear() => _portOf.clear();
}
