// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/material.dart';

import '../models/game_collection.dart';
import '../models/game_entry.dart';
import '../state/app_state.dart';
import '../theme/symbols.dart';
import 'orbit_dialog.dart';
import 'orbit_sheet.dart';

String _games(int n) => n == 1 ? '1 game' : '$n games';

/// The collections [game] is in: a tap puts it in or takes it out, and the
/// sheet stays open for the next one.
Future<void> showGameCollections(
  BuildContext context, {
  required AppState state,
  required GameEntry game,
}) async {
  while (true) {
    if (!context.mounted) return;
    final choice = await showOrbitSheet<String>(
      context,
      (_, pop) => ListenableBuilder(
        listenable: state,
        builder: (_, _) => OrbitOptionsSheet(
          title: 'Collections',
          subtitle: game.title,
          items: [
            for (final c in state.collections)
              OrbitSheetItem(
                label: c.name,
                icon: c.contains(game.id) ? Symbols.checkCircle : Symbols.add,
                value: c.id,
                note: c.contains(game.id) ? 'Added' : null,
                lit: c.contains(game.id),
              ),
            const OrbitSheetItem(
              label: 'New collection',
              icon: Symbols.createNewFolder,
              value: _new,
            ),
            if (state.collections.isNotEmpty)
              const OrbitSheetItem(
                label: 'Edit collections',
                icon: Symbols.tune,
                value: _edit,
              ),
            const OrbitSheetItem(
              label: 'Done',
              icon: Symbols.check,
              value: _done,
            ),
          ],
          onSelected: (value) {
            final c = state.collections.where((c) => c.id == value).firstOrNull;
            if (c == null) return pop(value);
            state.setInCollection(c.id, game.id, !c.contains(game.id));
          },
        ),
      ),
    );
    if (!context.mounted) return;
    switch (choice) {
      case _new:
        await _create(context, state, gameId: game.id);
      case _edit:
        await showCollections(context, state: state);
      default:
        return;
    }
  }
}

const _new = 'new';
const _edit = 'edit';
const _done = 'done';

/// Every collection, to open, make or change.
Future<void> showCollections(
  BuildContext context, {
  required AppState state,
}) async {
  while (true) {
    if (!context.mounted) return;
    final choice = await showOrbitOptionsSheet<String>(
      context,
      title: 'Edit collections',
      subtitle: 'Your own lists of games',
      items: [
        for (final c in state.collections)
          OrbitSheetItem(
            label: c.name,
            icon: Symbols.folderSpecial,
            value: c.id,
            note: _games(state.gamesIn(c).length),
          ),
        const OrbitSheetItem(
          label: 'New collection',
          icon: Symbols.createNewFolder,
          value: _new,
        ),
        const OrbitSheetItem(label: 'Done', icon: Symbols.check, value: _done),
      ],
    );
    if (!context.mounted || choice == null || choice == _done) return;
    if (choice == _new) {
      await _create(context, state);
    } else {
      await showCollectionMenu(context, state: state, id: choice);
    }
  }
}

/// Rename, move or delete one collection.
Future<void> showCollectionMenu(
  BuildContext context, {
  required AppState state,
  required String id,
}) async {
  final all = state.collections;
  final at = all.indexWhere((c) => c.id == id);
  if (at < 0) return;
  final collection = all[at];
  final choice = await showOrbitOptionsSheet<String>(
    context,
    title: collection.name,
    subtitle: _games(state.gamesIn(collection).length),
    items: [
      const OrbitSheetItem(
        label: 'Rename',
        icon: Symbols.tune,
        value: 'rename',
      ),
      OrbitSheetItem(
        label: 'Move earlier',
        icon: Symbols.chevronLeft,
        value: 'earlier',
        enabled: at > 0,
      ),
      OrbitSheetItem(
        label: 'Move later',
        icon: Symbols.chevronRight,
        value: 'later',
        enabled: at < all.length - 1,
      ),
      const OrbitSheetItem(
        label: 'Delete collection',
        icon: Symbols.delete,
        value: 'delete',
        danger: true,
      ),
    ],
  );
  if (!context.mounted) return;
  switch (choice) {
    case 'rename':
      final name = await askOrbitText(
        context,
        title: 'Rename collection',
        initial: collection.name,
        maxLength: GameCollection.maxNameLength,
        check: (name) => state.collectionNameProblem(name, except: id),
        confirmLabel: 'Rename',
      );
      if (name != null) await state.renameCollection(id, name);
    case 'earlier':
      await state.moveCollection(id, -1);
    case 'later':
      await state.moveCollection(id, 1);
    case 'delete':
      final ok = await showOrbitConfirmDialog(
        context,
        title: 'Delete ${collection.name}?',
        body: 'Only the list goes away. Its games stay in your library.',
        confirmLabel: 'Delete',
      );
      if (ok) await state.deleteCollection(id);
  }
}

Future<void> _create(
  BuildContext context,
  AppState state, {
  String? gameId,
}) async {
  // A name to accept as it is: a controller alone cannot type one.
  var n = state.collections.length + 1;
  while (state.collectionNameProblem('Collection $n') != null) {
    n++;
  }
  final name = await askOrbitText(
    context,
    title: 'New collection',
    initial: 'Collection $n',
    maxLength: GameCollection.maxNameLength,
    check: state.collectionNameProblem,
    confirmLabel: 'Create',
  );
  if (name != null) await state.addCollection(name, gameId: gameId);
}
