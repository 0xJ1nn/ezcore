// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import '../controls/control_layout.dart' show retroPadInputs, retroPadId;
import '../state/app_state.dart';

/// Which controller button presses which RetroPad input, editable by the
/// user and saved in settings under [padMappingKey] as `{button: input}`.
///
/// Buttons are the names every platform backend reports (`a`, `lb`, `rt`,
/// `start`, `up`, …). The default maps each to its natural RetroPad input;
/// a saved mapping only stores what the user changed, so a reset is simply
/// deleting it.
const padMappingKey = 'padMapping';

/// The buttons of players two to four, as `{"2": {button: input}}` with the
/// player number people see. A player without an entry uses player one's.
const playerPadMappingKey = 'padMappingByPlayer';

/// Controller buttons, in the order the Controllers settings lists them.
const padButtons = [
  'a', 'b', 'x', 'y', 'lb', 'rb', 'lt', 'rt', 'l3', 'r3', //
  'select', 'start', 'up', 'down', 'left', 'right',
];

/// The natural RetroPad input for each controller button.
const defaultPadMapping = {
  'a': 'a', 'b': 'b', 'x': 'x', 'y': 'y',
  'lb': 'l', 'rb': 'r', 'lt': 'l2', 'rt': 'r2', 'l3': 'l3', 'r3': 'r3',
  'select': 'select', 'start': 'start',
  'up': 'up', 'down': 'down', 'left': 'left', 'right': 'right',
};

class PadMapping {
  PadMapping(this.state, {this.coreId = '', this.gameId = ''});
  final AppState state;

  /// The core and game whose per-game remaps apply, if any: a saved remap
  /// for this game wins over this core's, which wins over the global map.
  final String coreId;
  final String gameId;

  Map<String, String> get current => mapOf(0);

  /// The buttons [player] (0-3) set for themselves, or null when they use
  /// player one's.
  Map? _own(int player) {
    final all = state.settings[playerPadMappingKey];
    final own = player > 0 && all is Map ? all['${player + 1}'] : null;
    return own is Map ? own : null;
  }

  bool hasOwn(int player) => _own(player) != null;

  /// The effective mapping of [player] (0-3): defaults, overlaid with the
  /// player's map, the core's remap and the game's remap (in that order). The
  /// last two are for everyone who plays. A saved entry naming an unknown
  /// button or input is ignored.
  Map<String, String> mapOf(int player) {
    final out = Map.of(defaultPadMapping);
    final saved = _own(player) ?? state.settings[padMappingKey];
    final layers = <Map>[
      if (saved is Map) saved,
      state.inputRemapFor(coreId: coreId, gameId: gameId),
    ];
    for (final saved in layers) {
      for (final e in saved.entries) {
        final button = e.key, input = e.value;
        if (button is String &&
            input is String &&
            padButtons.contains(button) &&
            retroPadInputs.contains(input)) {
          out[button] = input;
        }
      }
    }
    return out;
  }

  /// The RetroPad id [button] presses for [player], or null for an unknown
  /// button.
  int? retroIdFor(String button, {int player = 0}) {
    final input = mapOf(player)[button];
    return input == null ? null : retroPadId(input);
  }

  /// The controller button that presses [input] for [player], if any.
  String? buttonFor(String input, {int player = 0}) {
    for (final e in mapOf(player).entries) {
      if (e.value == input) return e.key;
    }
    return null;
  }

  /// Makes [button] press [input] for [player]. Whatever button pressed [input] before
  /// takes [button]'s old input, so no input is ever left unreachable.
  Future<void> assign(String button, String input, {int player = 0}) async {
    if (!padButtons.contains(button) || !retroPadInputs.contains(input)) {
      throw ArgumentError('unknown button "$button" or input "$input"');
    }
    final next = mapOf(player);
    final previous = next[button];
    final other = buttonFor(input, player: player);
    next[button] = input;
    if (other != null && other != button && previous != null) {
      next[other] = previous;
    }
    final changed = {
      for (final e in next.entries)
        if (defaultPadMapping[e.key] != e.value) e.key: e.value,
    };
    await (player == 0
        ? state.setSetting(padMappingKey, changed)
        : _setOwn(player, changed));
  }

  Future<void> _setOwn(int player, Map<String, String>? map) {
    final all = state.settings[playerPadMappingKey];
    return state.setSetting(playerPadMappingKey, {
      if (all is Map)
        for (final e in all.entries)
          if (e.key != '${player + 1}') '${e.key}': e.value,
      '${player + 1}': ?map,
    });
  }

  bool get isDefault => current.entries
      .every((e) => defaultPadMapping[e.key] == e.value);

  /// Player one goes back to the defaults, any other player to player one's.
  Future<void> reset({int player = 0}) =>
      player == 0 ? state.removeSetting(padMappingKey) : _setOwn(player, null);
}

/// How a controller button is named to people.
String padButtonLabel(String? button) => switch (button) {
  null => 'not assigned',
  'lb' => 'LB / L1',
  'rb' => 'RB / R1',
  'lt' => 'LT / L2',
  'rt' => 'RT / R2',
  'l3' => 'Left stick press',
  'r3' => 'Right stick press',
  'select' => 'Select / Back',
  'start' => 'Start / Menu',
  'up' => 'D-pad up',
  'down' => 'D-pad down',
  'left' => 'D-pad left',
  'right' => 'D-pad right',
  final b => b.toUpperCase(),
};

enum ChordResult { pass, openMenu, swallow }

/// Detects Select + Start held together (the controller's way into the pause
/// menu, since no platform reports a Home button). The chord's own presses
/// and releases are withdrawn from the game: the caller releases Select and
/// Start in the core on [ChordResult.openMenu], and drops events marked
/// [ChordResult.swallow].
class PadChord {
  static const buttons = {'select', 'start'};
  final _held = <String>{};
  bool _fired = false;

  ChordResult feed(String button, bool pressed) {
    if (pressed) {
      _held.add(button);
    } else {
      _held.remove(button);
    }
    if (_held.containsAll(buttons)) {
      if (_fired) return ChordResult.swallow;
      _fired = true;
      return ChordResult.openMenu;
    }
    if (_fired && buttons.contains(button)) {
      if (_held.intersection(buttons).isEmpty) _fired = false;
      return ChordResult.swallow;
    }
    return ChordResult.pass;
  }
}
