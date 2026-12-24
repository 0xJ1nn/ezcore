// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';

import 'package:flutter/material.dart';

import '../models/game_entry.dart';
import '../models/save_version.dart';
import '../services/save_folder.dart';
import '../state/app_state.dart';
import '../state/folder_sync.dart';
import '../theme/symbols.dart';
import 'orbit_dialog.dart';
import 'orbit_sheet.dart';
import 'orbit_widgets.dart' show orbitToast;

/// "today at 14:10", "yesterday at 21:30", "12 Mar at 08:05".
String saveTime(DateTime at, {DateTime? now}) {
  now ??= DateTime.now();
  final days = DateTime.utc(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime.utc(at.year, at.month, at.day)).inDays;
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  final day = switch (days) {
    0 => 'today',
    1 => 'yesterday',
    _ =>
      '${at.day} ${months[at.month - 1]}'
          '${at.year == now.year ? '' : ' ${at.year}'}',
  };
  String two(int n) => n.toString().padLeft(2, '0');
  return '$day at ${two(at.hour)}:${two(at.minute)}';
}

/// Gets [game]'s newest saves before it starts, for three seconds at most, and
/// asks what only the user can decide. False when the game should not start.
Future<bool> savesReady(
  BuildContext context,
  AppState state,
  GameEntry game,
) async {
  final sync = state.sync;
  if (!sync.enabled) return true;
  final slow = Timer(const Duration(milliseconds: 600), () {
    if (context.mounted) orbitToast(context, 'Checking your saves folder');
  });
  await sync
      .run(game: game.id)
      .timeout(const Duration(seconds: 3), onTimeout: () {});
  slow.cancel();
  if (!context.mounted) return false;
  if (sync.conflictFor(game.id) case final conflict?) {
    return askWhichSave(context, state, conflict);
  }
  if (!sync.isWaiting(game.id)) return true;
  return showOrbitConfirmDialog(
    context,
    title: 'A newer save is on its way',
    body:
        'Another device saved ${game.title}, and the save has not arrived '
        'here yet. If you play now, ezCORE asks you later which save to keep.',
    confirmLabel: 'Play now',
    cancelLabel: 'Wait',
    danger: false,
    icon: Symbols.cloudSync,
  );
}

/// Asks which of two saves to go on with. False when the user leaves it open.
Future<bool> askWhichSave(
  BuildContext context,
  AppState state,
  SaveConflict conflict,
) async {
  final theirs = await showOrbitDialog<bool>(
    context,
    title: 'Which save do you want?',
    body:
        '${conflict.game.title} was played on two devices apart.\n'
        'This device: ${saveTime(conflict.mine.time)}\n'
        '${conflict.device}: ${saveTime(conflict.theirs.time)}\n'
        'The other one stays on the game page, under Earlier saves.',
    icon: Symbols.cloudSync,
    tone: OrbitDialogTone.info,
    actions: [
      OrbitDialogAction(
        label: 'This device',
        value: false,
        kind: OrbitDialogActionKind.primary,
      ),
      OrbitDialogAction(
        label: conflict.device,
        value: true,
        kind: OrbitDialogActionKind.secondary,
      ),
    ],
  );
  if (theirs == null) return false;
  final done = await state.sync.choose(conflict, theirs: theirs);
  if (done) unawaited(state.sync.run(game: conflict.game.id));
  if (!done && context.mounted) {
    orbitToast(context, 'The save changed meanwhile. Try again.');
  }
  return done;
}

/// Battery saves of [game] that another one took the place of.
Future<void> showEarlierSaves(
  BuildContext context, {
  required AppState state,
  required GameEntry game,
}) async {
  final version = await showOrbitOptionsSheet<SaveVersion>(
    context,
    title: 'Earlier saves',
    subtitle: 'Kept for two months. The save in use now joins them.',
    items: [
      for (final v in state.sync.earlier(game.id))
        OrbitSheetItem(
          label: 'Saved ${saveTime(v.time)}',
          icon: Symbols.history,
          value: v,
        ),
    ],
  );
  if (version == null) return;
  final done = await state.sync.bringBack(game, version);
  if (done) unawaited(state.sync.run(game: game.id));
  if (!context.mounted) return;
  orbitToast(
    context,
    done
        ? 'Back to the save of ${saveTime(version.time)}'
        : 'That save cannot be used now',
  );
}

/// Chooses the saves folder, or changes or stops using the one in use.
Future<void> showSaveFolder(BuildContext context, AppState state) async {
  final sync = state.sync;
  if (sync.folder case final folder?) {
    final stop = await showOrbitOptionsSheet<bool>(
      context,
      title: 'Saves folder',
      subtitle: folder.name,
      items: const [
        OrbitSheetItem(
          label: 'Choose another folder',
          icon: Symbols.folderOpen,
          value: false,
        ),
        OrbitSheetItem(
          label: 'Stop using a folder',
          icon: Symbols.folderOff,
          value: true,
        ),
      ],
    );
    if (stop == null || !context.mounted) return;
    if (stop) {
      await sync.stop();
      if (context.mounted) {
        orbitToast(context, 'Your saves stay here and in the folder');
      }
      return;
    }
  }
  final SaveFolderChoice? choice;
  try {
    choice = await pickSaveFolder();
  } on Exception {
    if (context.mounted) orbitToast(context, 'That folder cannot be used');
    return;
  }
  if (choice == null) return;
  await sync.use(choice);
  await sync.run();
  if (!context.mounted) return;
  orbitToast(context, sync.problem ?? 'Saves are kept in "${choice.name}"');
}
