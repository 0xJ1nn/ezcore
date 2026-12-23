// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../theme/layout.dart';

/// Lifts every text style to the 10-foot text floor (design §3.2, 1f/4h/5a):
/// on a TV the whole interface is drawn at 1.33 scale, so a style of 13.5
/// logical pixels already reads as 18 on the screen. Anything smaller is
/// scaled up to that floor; larger text and the person's own text-size
/// setting are left as they are.
///
/// One widget per screen root, so the floor is a single rule instead of a
/// size bumped by hand in every label.
class TvTextFloor extends StatelessWidget {
  const TvTextFloor({super.key, required this.child});

  final Widget child;

  /// The smallest logical size that reads as 18 px once the TV's 1.33
  /// viewport scale is applied.
  static const floor = 18 / 1.33;

  @override
  Widget build(BuildContext context) {
    if (!Layout.isTv(Layout.modifierOf(context))) return child;
    final media = MediaQuery.of(context);
    return MediaQuery(
      data: media.copyWith(textScaler: _FloorScaler(media.textScaler, floor)),
      child: child,
    );
  }
}

/// A text scaler that never goes below [floor], on top of the person's own
/// text-size choice.
class _FloorScaler extends TextScaler {
  const _FloorScaler(this.base, this.floor);

  final TextScaler base;
  final double floor;

  @override
  double scale(double fontSize) => math.max(base.scale(fontSize), floor);

  // The base scaler's own factor, kept for code that still reads it; the
  // per-size [scale] above is what layouts use.
  @override
  double get textScaleFactor =>
      // ignore: deprecated_member_use
      base.textScaleFactor;

  @override
  TextScaler clamp({
    double minScaleFactor = 0,
    double maxScaleFactor = double.infinity,
  }) => _FloorScaler(
    base.clamp(minScaleFactor: minScaleFactor, maxScaleFactor: maxScaleFactor),
    floor,
  );
}
