// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';

import 'package:flutter/material.dart';

import '../emu/emulation_worker.dart' show kControllerPorts;
import '../services/gamepad.dart';
import '../services/pad_players.dart';
import '../theme/symbols.dart';
import 'orbit_sheet.dart';

/// Says which controller is which player, and lets the user change it. The
/// list follows controllers as they come and go, and a button press lights
/// the row of the controller it came from.
Future<void> showControllersSheet(
  BuildContext context, {
  required GamepadService gamepads,
}) async {
  while (true) {
    if (!context.mounted) return;
    final slot = await showOrbitSheet<int>(
      context,
      (_, pop) => _ControllersSheet(gamepads: gamepads, onChosen: pop),
    );
    if (slot == null || slot < 0 || !context.mounted) return;
    final players = gamepads.players;
    final pad = players.pads.where((p) => p.slot == slot).firstOrNull;
    if (pad == null) continue;
    final now = players.playerOf(slot);
    final player = await showOrbitOptionsSheet<int>(
      context,
      title: players.labelOf(pad),
      subtitle: 'Which player is it?',
      items: [
        for (var i = 0; i < kControllerPorts; i++)
          OrbitSheetItem(
            label: 'Player ${i + 1}',
            icon: i == now ? Symbols.check : Symbols.sportsEsports,
            value: i,
            note: switch (players.padOf(i)) {
              null => null,
              final other when i == now => players.labelOf(other),
              final other => 'Swaps with ${players.labelOf(other)}',
            },
          ),
      ],
    );
    if (player != null) players.assign(slot, player);
  }
}

class _ControllersSheet extends StatefulWidget {
  const _ControllersSheet({required this.gamepads, required this.onChosen});
  final GamepadService gamepads;
  final ValueChanged<Object?> onChosen;

  @override
  State<_ControllersSheet> createState() => _ControllersSheetState();
}

class _ControllersSheetState extends State<_ControllersSheet> {
  late final VoidCallback _cancel;
  Timer? _dim;

  /// The player whose controller was used last, while its row is lit.
  int? _lit;

  PadPlayers get _players => widget.gamepads.players;

  @override
  void initState() {
    super.initState();
    _players.addListener(_refresh);
    _cancel = widget.gamepads.onButton((e) {
      if (!e.pressed || !mounted) return;
      _dim?.cancel();
      _dim = Timer(const Duration(milliseconds: 900), () {
        if (mounted) setState(() => _lit = null);
      });
      setState(() => _lit = e.port);
    });
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _dim?.cancel();
    _cancel();
    _players.removeListener(_refresh);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pads = _players.pads;
    return OrbitOptionsSheet(
      title: 'Controllers',
      subtitle: pads.isEmpty
          ? 'Connect one, then press a button on it'
          : 'Press a button to see which one it is',
      items: [
        for (final pad in pads)
          OrbitSheetItem(
            label: _players.labelOf(pad),
            icon: Symbols.sportsEsports,
            value: pad.slot,
            note: 'Player ${_players.playerOf(pad.slot) + 1}',
            lit: _players.playerOf(pad.slot) == _lit,
          ),
        const OrbitSheetItem(
          label: 'Keyboard and touch',
          icon: Symbols.keyboard,
          note: 'Player 1',
          enabled: false,
        ),
        const OrbitSheetItem(label: 'Done', icon: Symbols.check, value: -1),
      ],
      onSelected: widget.onChosen,
    );
  }
}
