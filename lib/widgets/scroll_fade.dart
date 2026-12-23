// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/material.dart';

/// A scrollable with a fade at its bottom edge while there is more content
/// past it.
///
/// A list that ends exactly at its panel's bottom edge looks complete; the
/// fade is the sign that it scrolls (design: the systems detail panel on a
/// short window and on a TV). The child keeps its own scrolling; this only
/// paints over it and listens for its scroll notifications.
class OrbitScrollFade extends StatefulWidget {
  const OrbitScrollFade({
    super.key,
    required this.child,
    this.extent = 36,
    this.fadeColor = const Color(0x000C1522),
  });

  final Widget child;

  /// How tall the fade is at the edge.
  final double extent;

  /// The colour the fade runs to: the surface the list sits on.
  final Color fadeColor;

  @override
  State<OrbitScrollFade> createState() => _OrbitScrollFadeState();
}

class _OrbitScrollFadeState extends State<OrbitScrollFade> {
  bool _more = false;

  bool _onScroll(ScrollNotification n) {
    final more = n.metrics.maxScrollExtent - n.metrics.pixels > 1;
    if (more != _more) setState(() => _more = more);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        NotificationListener<ScrollMetricsNotification>(
          onNotification: (n) {
            final more = n.metrics.maxScrollExtent - n.metrics.pixels > 1;
            if (more != _more) setState(() => _more = more);
            return false;
          },
          child: NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: widget.child,
          ),
        ),
        if (_more)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: widget.extent,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      widget.fadeColor,
                      widget.fadeColor.withValues(alpha: 0.92),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
