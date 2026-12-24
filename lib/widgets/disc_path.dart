// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:math' as math;

import 'package:flutter/rendering.dart';

/// A circle as a many-sided path.
///
/// Some Linux renderers fill the whole box around a large circle, which shows
/// as a hard line or corners in the background. They draw a path correctly.
Path discPath(Offset centre, double radius) {
  final sides = (radius * 0.6).clamp(48, 720).round();
  return Path()..addPolygon([
    for (var i = 0; i < sides; i++)
      centre + Offset.fromDirection(2 * math.pi * i / sides, radius),
  ], true);
}

/// A one pixel ring that fills its box.
class RingPainter extends CustomPainter {
  const RingPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    discPath(size.center(Offset.zero), size.shortestSide / 2 - 0.5),
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = color,
  );

  @override
  bool shouldRepaint(RingPainter oldDelegate) => oldDelegate.color != color;
}
