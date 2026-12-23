// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/material.dart';

import '../screens/game_detail_screen.dart' show saveName, snapshotWhen;
import '../state/save_sync.dart';
import '../theme/symbols.dart';
import '../theme/tokens.dart';
import '../widgets/orbit_dialog.dart';
import '../widgets/orbit_sheet.dart';

/// What the player chose in a snapshot card's menu.
enum SnapshotAction { load, rename, lock, delete }

/// The menu every snapshot card opens on a long press, a right click or the
/// options button: Load, Rename, Lock, Delete, in that order, with Delete last
/// and marked as the one that cannot be undone.
///
/// The same rows appear wherever a card does -- the pause menu, the game page
/// and the Capsule -- so a card behaves the same in all three.
Future<SnapshotAction?> showSnapshotMenu(
  BuildContext context, {
  required SaveSlot slot,
  required bool locked,
}) {
  return showOrbitOptionsSheet<SnapshotAction>(
    context,
    title: saveName(slot.id),
    subtitle: snapshotWhen(slot),
    items: [
      const OrbitSheetItem(
        label: 'Load',
        icon: Symbols.playArrow,
        value: SnapshotAction.load,
      ),
      const OrbitSheetItem(
        label: 'Rename',
        icon: Symbols.tune,
        value: SnapshotAction.rename,
      ),
      OrbitSheetItem(
        label: locked ? 'Unlock' : 'Lock',
        icon: locked ? Symbols.lockOpen : Symbols.lock,
        value: SnapshotAction.lock,
      ),
      const OrbitSheetItem(
        label: 'Delete',
        icon: Symbols.delete,
        value: SnapshotAction.delete,
        danger: true,
      ),
    ],
  );
}

/// Asks for a new name for [slot], starting from its current one. Null when
/// the player cancels or leaves it empty.
Future<String?> askSnapshotName(BuildContext context, SaveSlot slot) {
  final controller = TextEditingController(text: saveName(slot.id));
  return showDialog<String>(
    context: context,
    builder: (dialog) => AlertDialog(
      backgroundColor: Tokens.panel,
      title: Text('Name this snapshot', style: Tokens.body(size: 18)),
      content: TextField(
        controller: controller,
        autofocus: true,
        style: Tokens.body(size: 15),
        decoration: const InputDecoration(hintText: 'A name you will know'),
        onSubmitted: (value) => Navigator.of(dialog).pop(value.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialog).pop(),
          child: const Text('Keep'),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialog).pop(controller.text.trim()),
          child: const Text('Rename'),
        ),
      ],
    ),
  ).whenComplete(controller.dispose);
}

/// Asks before a delete, with the safe choice first. True means delete.
Future<bool> confirmSnapshotDelete(BuildContext context, SaveSlot slot) async {
  final ok = await showOrbitConfirmDialog(
    context,
    title: 'Delete this snapshot?',
    body:
        '${saveName(slot.id)} from ${snapshotWhen(slot)}. '
        'This cannot be undone.',
    confirmLabel: 'Delete',
    cancelLabel: 'Keep',
  );
  return ok;
}
