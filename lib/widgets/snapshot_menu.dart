// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/material.dart';

import '../screens/game_detail_screen.dart' show saveName, snapshotWhen;
import '../state/save_sync.dart';
import '../theme/symbols.dart';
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
        icon: Symbols.lock,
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
/// the player cancels.
///
/// The name is checked here so the player is told what is wrong in plain
/// words, and checked again in the provider, which is the one gate that
/// every rename passes.
Future<String?> askSnapshotName(BuildContext context, SaveSlot slot) =>
    askOrbitText(
      context,
      title: 'Name this snapshot',
      initial: saveName(slot.id),
      maxLength: maxSnapshotNameLength,
      check: checkSnapshotName,
      confirmLabel: 'Rename',
      cancelLabel: 'Keep',
    );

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
