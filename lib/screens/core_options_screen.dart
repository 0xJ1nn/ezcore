// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/material.dart';

import '../state/app_state.dart';
import '../theme/tokens.dart';
import '../widgets/tv_text.dart';
import 'core_manager_screen.dart' show coreTitle;

/// One core option as the core declared it, plus the player's choice.
///
/// The list is what the loaded core published through any of libretro's
/// option calls (legacy variables, v1 or v2), so a core on the oldest API
/// appears here exactly like a modern one. [visible] is the core's own
/// answer: some cores hide an option that cannot apply (a renderer choice
/// while another backend is selected), and the screen must not offer it.
class CoreOptionEntry {
  const CoreOptionEntry({
    required this.key,
    required this.defaultValue,
    required this.value,
    this.visible = true,
  });

  final String key;
  final String defaultValue;
  final String value;
  final bool visible;

  String get label => key.replaceAll('_', ' ');

  @override
  bool operator ==(Object other) =>
      other is CoreOptionEntry &&
      other.key == key &&
      other.defaultValue == defaultValue &&
      other.value == value &&
      other.visible == visible;

  @override
  int get hashCode => Object.hash(key, defaultValue, value, visible);
}

/// "Core options" for one core: every option the core declared, every value
/// it allows, and the player's current choice.
///
/// Values are saved through [AppState.setCoreOptionOverride] (per core) or
/// [AppState.setGameCoreOptionOverride] (per game), which is the same store
/// the player applies at launch. An option the core hides is not listed, and
/// its saved value is kept untouched so it returns when the core shows it
/// again.
class CoreOptionsSheet extends StatelessWidget {
  const CoreOptionsSheet({
    super.key,
    required this.state,
    required this.coreId,
    this.gameId,
    this.options,
    this.onApply,
  });

  final AppState state;

  /// The core whose options these are.
  final String coreId;

  /// When set, choices are saved for this game instead of the whole core.
  final String? gameId;

  /// Live metadata from the running core. Null when no core is running: the
  /// sheet then lists only what is already saved.
  final List<CoreOptionEntry>? options;

  /// Called after a value is saved, so a live player can push it to the core.
  final Future<void> Function(String key, String value)? onApply;

  /// The name players see for [coreId]: the core's own title from the
  /// catalog, or the id itself when the core is not known here.
  String _coreLabel() {
    final manifest = state.registry.catalog
        .where((m) => m.id == coreId)
        .firstOrNull;
    return manifest == null ? coreId : coreTitle(manifest);
  }

  @override
  Widget build(BuildContext context) {
    final shown = [
      for (final o in options ?? const <CoreOptionEntry>[])
        if (o.visible) o,
    ];
    final saved = state.coreOptionsFor(coreId: coreId, gameId: gameId ?? '');
    return TvTextFloor(
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 44,
                  height: 5,
                  decoration: BoxDecoration(
                    color: Tokens.lineStrong,
                    borderRadius: BorderRadius.circular(Tokens.radiusPill),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Core options',
                style: Tokens.displayPanel.copyWith(color: Colors.white),
              ),
              const SizedBox(height: 4),
              Text(
                options == null
                    ? 'Saved choices for ${_coreLabel()}. Start a game to see '
                          'every option the core offers.'
                    : gameId == null
                    ? 'Saved for this core, and used by every game on it.'
                    : 'Saved for this game only.',
                style: Tokens.body(size: 13, color: Tokens.muted, height: 1.5),
              ),
              const SizedBox(height: 14),
              if (options != null && shown.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    'This core declares no options.',
                    style: Tokens.body(size: 13.5, color: Tokens.muted),
                  ),
                ),
              for (final option in shown) ...[
                _OptionRow(
                  entry: option,
                  chosen: saved[option.key] ?? option.value,
                  onChoose: (value) async {
                    if (gameId == null) {
                      await state.setCoreOptionOverride(
                        coreId,
                        option.key,
                        value,
                      );
                    } else {
                      await state.setGameCoreOptionOverride(
                        gameId!,
                        option.key,
                        value,
                      );
                    }
                    await onApply?.call(option.key, value);
                  },
                ),
                const SizedBox(height: 8),
              ],
              if (options != null) ...[
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    /* Every option, hidden ones included: their saved value
                   * must not survive a reset just because the core hides
                   * them right now. */
                    onPressed: () async {
                      for (final option in options!) {
                        if (gameId == null) {
                          await state.setCoreOptionOverride(
                            coreId,
                            option.key,
                            null,
                          );
                        } else {
                          await state.setGameCoreOptionOverride(
                            gameId!,
                            option.key,
                            null,
                          );
                        }
                        await onApply?.call(option.key, option.defaultValue);
                      }
                    },
                    child: const Text('Reset to the core defaults'),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// One option: its name, the current value, and every allowed value as a
/// chip. Choosing a chip saves at once; the chosen one is highlighted.
class _OptionRow extends StatelessWidget {
  const _OptionRow({
    required this.entry,
    required this.chosen,
    required this.onChoose,
  });

  final CoreOptionEntry entry;
  final String chosen;
  final Future<void> Function(String value) onChoose;

  @override
  Widget build(BuildContext context) {
    final values = <String>{entry.defaultValue, entry.value, chosen};
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        color: Tokens.panel,
        borderRadius: BorderRadius.circular(Tokens.radiusPrimary),
        border: Border.all(color: Tokens.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  entry.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Tokens.body(
                    size: 14,
                    weight: FontWeight.w600,
                    color: Tokens.text,
                  ),
                ),
              ),
              Text(
                chosen,
                style: Tokens.body(size: 12.5, color: Tokens.accent),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final value in values)
                _ValueChip(
                  key: ValueKey('option-chip-${entry.key}-$value'),
                  label: value.isEmpty ? 'default' : value,
                  selected: value == chosen,
                  onTap: () => onChoose(value),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ValueChip extends StatelessWidget {
  const _ValueChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: selected ? Tokens.accent : Colors.transparent,
        borderRadius: BorderRadius.circular(Tokens.radiusPill),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(Tokens.radiusPill),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(Tokens.radiusPill),
              border: Border.all(
                color: selected ? Tokens.accent : Tokens.lineStrong,
              ),
            ),
            child: Text(
              label,
              style: Tokens.body(
                size: 12.5,
                weight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? Colors.white : Tokens.text,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens [CoreOptionsSheet] at the bottom of the screen.
Future<void> showCoreOptionsSheet(
  BuildContext context, {
  required AppState state,
  required String coreId,
  String? gameId,
  List<CoreOptionEntry>? options,
  Future<void> Function(String key, String value)? onApply,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    isDismissible: true,
    backgroundColor: Tokens.sheetDecor.color,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(Tokens.radiusSheet),
      ),
    ),
    builder: (_) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.8,
      ),
      child: SingleChildScrollView(
        child: CoreOptionsSheet(
          state: state,
          coreId: coreId,
          gameId: gameId,
          options: options,
          onApply: onApply,
        ),
      ),
    ),
  );
}
