// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/foundation.dart';

import '../emu/emulation_worker.dart' show kControllerPorts;

/// One connected controller: the [slot] its platform backend numbers it with,
/// and its model name.
class ConnectedPad {
  const ConnectedPad(this.slot, this.name);
  final int slot;
  final String name;

  @override
  bool operator ==(Object other) =>
      other is ConnectedPad && other.slot == slot && other.name == name;

  @override
  int get hashCode => Object.hash(slot, name);
}

/// Which connected controller is which player.
///
/// A backend's slot only tells controllers apart. The player number is decided
/// here, for every platform: a controller that appears takes the lowest player
/// nobody has, keeps it while it stays connected, and the user can change it.
/// The on-screen controls and the keyboard are always player one.
class PadPlayers extends ChangeNotifier {
  List<ConnectedPad> _pads = const [];
  final _playerOf = <int, int>{};

  /// The user picked a player for a controller, so a new game keeps the
  /// numbers as they are. Forgotten when the last controller leaves.
  bool _chosen = false;

  /// The connected controllers in player order.
  List<ConnectedPad> get pads =>
      List.of(_pads)
        ..sort((a, b) => playerOf(a.slot).compareTo(playerOf(b.slot)));

  /// The player (0-3) the controller on [slot] drives. A slot no backend has
  /// announced yet stands for itself.
  int playerOf(int slot) => _playerOf[slot] ?? slot;

  /// The controller that drives [player], or null.
  ConnectedPad? padOf(int player) =>
      _pads.where((p) => playerOf(p.slot) == player).firstOrNull;

  /// Takes the backend's full list of connected controllers.
  void update(List<ConnectedPad> pads) {
    if (listEquals(pads, _pads)) return;
    _pads = List.unmodifiable(pads);
    final slots = {for (final p in pads) p.slot};
    _playerOf.removeWhere((slot, _) => !slots.contains(slot));
    if (pads.isEmpty) _chosen = false;
    for (final slot in slots) {
      _playerOf.putIfAbsent(slot, () {
        final taken = _playerOf.values.toSet();
        for (var player = 0; player < kControllerPorts; player++) {
          if (!taken.contains(player)) return player;
        }
        return kControllerPorts - 1;
      });
    }
    notifyListeners();
  }

  /// Makes the controller on [slot] drive [player]. Whoever drove it before
  /// takes the old number, so two controllers never move the same player.
  void assign(int slot, int player) {
    RangeError.checkValueInInterval(player, 0, kControllerPorts - 1, 'player');
    final before = _playerOf[slot];
    if (before == null) return;
    _chosen = true;
    if (before == player) return;
    for (final other in _playerOf.keys.toList()) {
      if (_playerOf[other] == player) _playerOf[other] = before;
    }
    _playerOf[slot] = player;
    notifyListeners();
  }

  /// A game starts. Unless the user chose the numbers, the gaps left by
  /// controllers that went away close, so the only one there is player one.
  void newGame() {
    if (_chosen) return;
    final slots = _playerOf.keys.toList()
      ..sort((a, b) => playerOf(a).compareTo(playerOf(b)));
    for (var player = 0; player < slots.length; player++) {
      _playerOf[slots[player]] = player;
    }
    notifyListeners();
  }

  /// The name shown for [pad]: two of the same model are numbered.
  String labelOf(ConnectedPad pad) {
    final same = [
      for (final p in _pads)
        if (p.name == pad.name) p,
    ];
    return same.length < 2 ? pad.name : '${pad.name} ${same.indexOf(pad) + 1}';
  }
}
