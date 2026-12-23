// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/widgets.dart';

/// Where the one navigation bar sits for the current window.
///
/// The bar has three places, not five:
///  - [top]: a wide window (desktop, tablet landscape, ultrawide, TV) carries
///    it in the top row between the lockup and the status corner;
///  - [bottom]: a tall window (phone, tablet upright) floats it at the bottom;
///  - [side]: a short window (a phone held sideways, 320 px high included)
///    puts it at the left edge, icons only.
enum OrbitNavPlacement { top, bottom, side }

/// Which edge the bar stands on, for the focus owner: the direction that
/// leaves the page for it is the one pointing at that edge.
enum OrbitFocusEdge { top, bottom, side }

/// The navigation bar's own tokens, shared by the bar and the screens that
/// must leave room for it. No screen hard-codes these numbers.
abstract final class OrbitNavMetrics {
  /// The wide bar and a tablet's bottom bar: one 64 px capsule.
  static const double barHeight = 64;

  /// An upright phone's bar.
  static const double phoneBarHeight = 68;

  /// The bar slims to this while a list scrolls down on an upright phone.
  static const double slimBarHeight = 58;

  /// Gap between the bar and a short window's left edge, inside the notch.
  static const double edge = 18;

  /// Gap between the bar and the bottom of a window with no gesture area.
  static const double bottomGap = 18;

  /// Gap between the bar and the bottom of the window: the design's 18 px, or
  /// clear of a gesture area of [inset] px by a little.
  static double footGap(double inset) =>
      inset + 8 > bottomGap ? inset + 8 : bottomGap;

  /// Gap between the bar capsule and the round Add games button.
  static const double addGap = 10;

  /// The smallest side of any stop or button.
  static const double minTarget = 48;

  /// A vertical bar occupies this much of the left edge: the 60 px capsule
  /// (a 50 px column of 48 px stops plus its inset and ring) and the 18 px
  /// inset on each side.
  static const double sideWidth = 60 + edge * 2;
}

/// Which place the bar takes for a window of [size]. Pure, so tests can call
/// it without a widget tree; the shell uses it with the real MediaQuery.
OrbitNavPlacement navPlacementFor(
  Size size,
  Orientation orientation, {
  double bpCompact = 700,
  double bpShortHeight = 650,
}) {
  if (orientation == Orientation.portrait) return OrbitNavPlacement.bottom;
  if (size.height < bpShortHeight || size.width < bpCompact) {
    return OrbitNavPlacement.side;
  }
  return OrbitNavPlacement.top;
}
