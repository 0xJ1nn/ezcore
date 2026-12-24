// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/material.dart';

import '../../state/app_state.dart' show contentPresentFor;
import '../../theme/tokens.dart';
import 'library_cover.dart';
import 'look_theme.dart';

/// Grid: every cover at a glance.
///
/// From 1180 px wide the desktop reference draws eight columns of 132×176.
/// Below that (a sideways phone, a tablet, a small window) the grid keeps the
/// cover's 132:176 shape instead: as many columns as fit with a cover at least
/// 104 px wide, and the height follows the width. The page scrolls, so the
/// last row always ends above the dock.
class GridLook extends StatelessWidget {
  const GridLook({super.key, required this.actions, this.compact = false});

  final LookActions actions;
  final bool compact;

  /// The narrowest a cover may be drawn in the fitting grid.
  static const double minCoverWidth = 104;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final games = inDesignLookOrder(actions.games);
        final reference = c.maxWidth >= Tokens.bpDesktop;
        final columns = reference ? LookTheme.gridColumns : _columnsFor(c);
        final pad = compact ? 12.0 : 47.0;
        final coverWidth = reference
            ? LookTheme.gridCover.width
            : ((c.maxWidth - pad * 2 - (columns - 1) * 12) / columns);
        final height = coverWidth * 176 / 132;
        final crossSpacing = reference
            ? ((c.maxWidth - pad * 2) - columns * LookTheme.gridCover.width) /
                  (columns - 1)
            : 12.0;
        return GridView.builder(
          padding: EdgeInsets.fromLTRB(pad, compact ? 8 : 20, pad, 24),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisSpacing: compact ? 12 : LookTheme.gridRowGap,
            crossAxisSpacing: reference
                ? (crossSpacing < 8 ? 8 : crossSpacing - 2)
                : crossSpacing,
            mainAxisExtent: height,
          ),
          itemCount: games.length,
          itemBuilder: (context, i) {
            final game = games[i];
            final badge = lookBadge(game, actions.state);
            return actions.focusable(
              game,
              LookTile(
                onTap: () => actions.onTap(game),
                radius: Tokens.radiusCover,
                lift: 1.02,
                semanticLabel: game.title,
                semanticHint: actions.selected(game)
                    ? 'Resume'
                    : 'Show details',
                child: LibraryCover(
                  gameId: game.id,
                  title: libraryCoverTitle(game.title, coverWidth: coverWidth),
                  systemId: game.system,
                  year: game.year,
                  favorite: game.favorite,
                  badgeText: badge,
                  badgeColor: lookBadgeColor(badge),
                  // The selected ring is drawn inside the same box: widening
                  // the cover for it would break its 132:176 shape.
                  width: coverWidth,
                  height: height,
                  radius: Tokens.radiusCover,
                  selected: actions.selected(game),
                  contentPresent: contentPresentFor(
                    game,
                    actions.state.romFolders,
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// As many columns as fit with a cover at least [minCoverWidth] wide.
  int _columnsFor(BoxConstraints c) {
    final pad = compact ? 12.0 : 47.0;
    final room = c.maxWidth - pad * 2;
    final columns = ((room + 12) / (minCoverWidth + 12)).floor();
    return columns.clamp(2, LookTheme.gridColumns);
  }
}
