// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/material.dart';

import '../models/game_entry.dart';
import '../services/game_catalog.dart';
import '../state/app_state.dart';
import '../theme/symbols.dart';
import 'orbit_dialog.dart';
import 'orbit_sheet.dart';
import 'orbit_widgets.dart' show orbitToast;

/// Asks which game [game] is, for one that was not found or was mistaken for
/// another. The answer gives it its title, year and cover.
Future<void> showGameMatch(
  BuildContext context, {
  required AppState state,
  required GameEntry game,
}) async {
  var name = game.title;
  while (true) {
    final found = await state.lookup.search(game, name);
    if (!context.mounted) return;
    if (found == null) {
      orbitToast(
        context,
        state.lookup.enabled
            ? 'The public list cannot be reached now. Try again later.'
            : 'First turn on Look up titles and covers in Settings, Storage',
      );
      return;
    }
    final choice = await showOrbitOptionsSheet<Object>(
      context,
      title: 'Which game is this?',
      subtitle: found.isEmpty
          ? 'No game called "$name" in the list'
          : game.filePath.split(RegExp(r'[\\/]')).last,
      items: [
        for (final g in found)
          OrbitSheetItem(
            label: g.name,
            icon: g.name == game.catalogName
                ? Symbols.checkCircle
                : Symbols.videogameAsset,
            value: g,
            note: g.year?.toString(),
            lit: g.name == game.catalogName,
          ),
        const OrbitSheetItem(
          label: 'Search for another name',
          icon: Symbols.search,
          value: _search,
        ),
        const OrbitSheetItem(
          label: "Use the file's name",
          icon: Symbols.undo,
          value: _fileName,
        ),
      ],
    );
    if (!context.mounted) return;
    if (choice == _search) {
      final next = await askOrbitText(
        context,
        title: 'Search for a game',
        initial: name,
        maxLength: 80,
        check: (value) => value.isEmpty ? 'Type a name.' : null,
        confirmLabel: 'Search',
        hint: 'Part of the name',
      );
      if (!context.mounted) return;
      name = next ?? name;
      continue;
    }
    if (choice is CatalogGame) {
      await state.lookup.choose(game, choice);
    } else if (choice == _fileName) {
      await state.lookup.choose(game, null);
    }
    return;
  }
}

const _search = 'search';
const _fileName = 'file';
