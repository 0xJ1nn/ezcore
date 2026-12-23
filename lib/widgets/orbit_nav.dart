// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import 'nav_slot.dart';

/// One stop of the bar. [id] is the shell's page id, or [addId] for the route.
class OrbitNavStop {
  const OrbitNavStop(this.id, this.label, this.icon);
  final String id;
  final String label;
  final OrbitNavIcon icon;
}

/// The four switching spaces, in order. Add games is drawn separately.
const orbitNavStops = <OrbitNavStop>[
  OrbitNavStop('library', 'Library', OrbitNavIcon.library),
  OrbitNavStop('cores', 'Systems', OrbitNavIcon.systems),
  OrbitNavStop('capsule', 'Capsule', OrbitNavIcon.capsule),
  OrbitNavStop('settings', 'Settings', OrbitNavIcon.settings),
];

const String orbitNavAddId = 'import';

/// Which drawn icon a stop shows.
enum OrbitNavIcon { library, systems, capsule, settings, plus }

/// The bar's icons, drawn from constant outlines (no icon package): 24 px
/// box, 1.75 stroke, round ends. The outline is one path; the selected stop
/// also fills the shape at 32 %.
class OrbitNavGlyph extends StatelessWidget {
  const OrbitNavGlyph(
    this.icon, {
    super.key,
    this.selected = false,
    this.color = Colors.white,
    this.size = 24,
  });

  final OrbitNavIcon icon;
  final bool selected;
  final Color color;
  final double size;

  /// The body of each icon: always stroked, filled at 32 % when selected.
  static const Map<OrbitNavIcon, String> _body = {
    OrbitNavIcon.library:
        'M 9.6 3.8 H 14.4 A 1.9 1.9 0 0 1 16.3 5.7 V 18.3 '
        'A 1.9 1.9 0 0 1 14.4 20.2 H 9.6 A 1.9 1.9 0 0 1 7.7 18.3 '
        'V 5.7 A 1.9 1.9 0 0 1 9.6 3.8 Z',
    OrbitNavIcon.systems:
        'M 7.6 6.8 H 16.4 A 5 5 0 0 1 21.3 10.8 L 22.2 15.4 '
        'A 2.6 2.6 0 0 1 17.6 17.5 L 15.4 15 H 8.6 L 6.4 17.5 '
        'A 2.6 2.6 0 0 1 1.8 15.4 L 2.7 10.8 A 5 5 0 0 1 7.6 6.8 Z',
    OrbitNavIcon.capsule: 'M 16.2 5.2 A 8 8 0 1 0 19.8 9.6',
    OrbitNavIcon.settings:
        'M 10.7 3.4 A 2.6 2.6 0 0 1 13.3 3.4 L 18.5 6.4 '
        'A 2.6 2.6 0 0 1 19.8 8.6 V 15.4 A 2.6 2.6 0 0 1 18.5 17.6 '
        'L 13.3 20.6 A 2.6 2.6 0 0 1 10.7 20.6 L 5.5 17.6 '
        'A 2.6 2.6 0 0 1 4.2 15.4 V 8.6 A 2.6 2.6 0 0 1 5.5 6.4 Z',
  };

  /// The lines around or inside the body, stroked only.
  static const Map<OrbitNavIcon, List<String>> _lines = {
    OrbitNavIcon.library: [
      'M 5.2 6 L 2.8 6.9 V 17.1 L 5.2 18',
      'M 18.8 6 L 21.2 6.9 V 17.1 L 18.8 18',
    ],
    OrbitNavIcon.systems: [
      'M 8.4 9.4 V 12.4',
      'M 6.9 10.9 H 9.9',
      'M 15 10 H 15.01',
      'M 17 11.9 H 17.01',
    ],
    OrbitNavIcon.capsule: [
      'M 12 8 V 12.2 L 14.8 13.9',
      'M 18.9 6.3 H 18.91',
      'M 18.4 6.3 H 19.4',
    ],
    OrbitNavIcon.settings: ['M 12 9 A 3 3 0 1 1 11.99 9 Z'],
    OrbitNavIcon.plus: ['M 12 5 V 19', 'M 5 12 H 19'],
  };

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _GlyphPainter(
          icon: icon,
          color: color,
          selected: selected,
          strokeWidth: icon == OrbitNavIcon.plus ? 2.2 : 1.75,
        ),
      ),
    );
  }
}

class _GlyphPainter extends CustomPainter {
  const _GlyphPainter({
    required this.icon,
    required this.color,
    required this.selected,
    required this.strokeWidth,
  });

  final OrbitNavIcon icon;
  final Color color;
  final bool selected;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 24;
    canvas.save();
    canvas.scale(scale);
    final body = OrbitNavGlyph._body[icon];
    if (selected && body != null) {
      canvas.drawPath(
        _parseSvg(body),
        Paint()..color = color.withValues(alpha: 0.32),
      );
    }
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;
    for (final data in [?body, ...?OrbitNavGlyph._lines[icon]]) {
      canvas.drawPath(_parseSvg(data), stroke);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlyphPainter old) =>
      old.icon != icon ||
      old.color != color ||
      old.selected != selected ||
      old.strokeWidth != strokeWidth;
}

/// Parses the small subset of SVG path data these icons use: M, L, H, V, A,
/// Z (and their relative forms), which is the same alphabet the design's
/// paths are written in. Kept here so the icons stay constant strings.
Path _parseSvg(String data) {
  final tokens = RegExp(
    r'[MLHVAZmlhvaz]|-?\d*\.?\d+',
  ).allMatches(data).map((m) => m.group(0)!).toList();
  final path = Path();
  var i = 0;
  var cmd = '';
  var x = 0.0, y = 0.0;
  double num() => double.parse(tokens[i++]);
  while (i < tokens.length) {
    final token = tokens[i];
    if (RegExp(r'[A-Za-z]').hasMatch(token)) {
      cmd = token;
      i++;
      if (cmd == 'Z' || cmd == 'z') {
        path.close();
        continue;
      }
    }
    switch (cmd) {
      case 'M':
        x = num();
        y = num();
        path.moveTo(x, y);
        cmd = 'L';
      case 'L':
        x = num();
        y = num();
        path.lineTo(x, y);
      case 'H':
        x = num();
        path.lineTo(x, y);
      case 'V':
        y = num();
        path.lineTo(x, y);
      case 'A':
        final rx = num();
        final ry = num();
        final rotation = num();
        final large = num() != 0;
        final sweep = num() != 0;
        final ex = num();
        final ey = num();
        path.arcToPoint(
          Offset(ex, ey),
          radius: Radius.elliptical(rx, ry),
          rotation: rotation,
          largeArc: large,
          clockwise: sweep,
        );
        x = ex;
        y = ey;
      case 'm':
        x += num();
        y += num();
        path.moveTo(x, y);
        cmd = 'l';
      case 'l':
        x += num();
        y += num();
        path.lineTo(x, y);
      case 'h':
        x += num();
        path.lineTo(x, y);
      case 'v':
        y += num();
        path.lineTo(x, y);
      case 'a':
        final rx = num();
        final ry = num();
        final rotation = num();
        final large = num() != 0;
        final sweep = num() != 0;
        x += num();
        y += num();
        path.arcToPoint(
          Offset(x, y),
          radius: Radius.elliptical(rx, ry),
          rotation: rotation,
          largeArc: large,
          clockwise: sweep,
        );
      default:
        i++;
    }
  }
  return path;
}

/// The size every part of a horizontal bar draws at for the room it is given.
///
/// All four names share one text size, so none looks smaller than another.
/// When room runs out, Add games folds to the round plus first, then the
/// stops give up their side padding, then the names shrink a little, and when
/// they would no longer be readable they fold away and the icons stay.
class OrbitNavFit {
  const OrbitNavFit._({
    required this.labelSize,
    required this.stops,
    required this.addWidth,
    required this.addRound,
    this.named = true,
  });

  /// An upright phone: four equal stops and the round Add games button.
  factory OrbitNavFit.phone(BuildContext context, double room) {
    // The narrowest phones take a slightly smaller Add games button, which
    // leaves the four names room to stand apart.
    final add = room < 340 ? 62.0 : OrbitNavMetrics.phoneBarHeight;
    final cell = ((room - add - phoneGap - _chrome) / 4).clamp(
      OrbitNavMetrics.minTarget,
      double.infinity,
    );
    final widest = [
      for (final s in orbitNavStops) _textWidth(context, s.label),
    ].reduce((a, b) => a > b ? a : b);
    final fits = (cell - 9) / widest;
    final wanted = 12.5 * _textScale(context);
    return OrbitNavFit._(
      labelSize: fits < wanted ? fits : wanted,
      stops: List.filled(4, cell),
      addWidth: add,
      addRound: true,
    );
  }

  /// A wide window or an upright tablet: every stop as wide as its name.
  factory OrbitNavFit.wide(BuildContext context, double room) {
    final names = [for (final s in orbitNavStops) _textWidth(context, s.label)];
    final allNames = names.reduce((a, b) => a + b);
    final addName = _textWidth(context, 'Add games');
    var size = 15 * _textScale(context);
    var pad = 20.0;
    var round = false;
    double addWidth() =>
        round ? OrbitNavMetrics.barHeight : 75 + addName * size;
    double fixed() =>
        _chrome + 4 * (24 + 10 + pad * 2) + OrbitNavMetrics.addGap + addWidth();
    if (fixed() + allNames * size > room) round = true;
    if (fixed() + allNames * size > room) pad = 10;
    if (fixed() + allNames * size > room) {
      size = (room - fixed()) / allNames;
    }
    if (size < smallestName) {
      final cell = (room - _chrome - OrbitNavMetrics.addGap - addWidth()) / 4;
      return OrbitNavFit._(
        labelSize: smallestName,
        stops: List.filled(4, cell.clamp(OrbitNavMetrics.minTarget, 72.0)),
        addWidth: addWidth(),
        addRound: true,
        named: false,
      );
    }
    return OrbitNavFit._(
      labelSize: size,
      stops: [for (final n in names) 24 + 10 + pad * 2 + n * size],
      addWidth: addWidth(),
      addRound: round,
    );
  }

  final double labelSize;
  final List<double> stops;
  final double addWidth;
  final bool addRound;

  /// Whether the stops show their names.
  final bool named;

  /// Between a phone's bar and its Add games button.
  static const double phoneGap = 8;

  /// Below this a name is no longer drawn on a wide bar.
  static const double smallestName = 11.5;

  /// The capsule's own inset (6) and hairline (1) on both sides.
  static const double _chrome = 14;

  double get capsuleWidth => stops.reduce((a, b) => a + b) + _chrome;
  double get width => capsuleWidth + OrbitNavMetrics.addGap + addWidth;

  static TextStyle style(double size, Color color) =>
      Tokens.body(size: size, weight: FontWeight.w700, color: color);

  /// The names follow the text size setting up to what a 64 px bar can hold.
  static double _textScale(BuildContext context) =>
      (MediaQuery.textScalerOf(context).scale(15) / 15).clamp(0.8, 1.35);

  /// Width of [text] per pixel of text size, with a hair of rounding room.
  static double _textWidth(BuildContext context, String text) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style(100, Colors.white)),
      textDirection: Directionality.of(context),
      maxLines: 1,
    )..layout();
    final width = painter.width / 100 + 0.02;
    painter.dispose();
    return width;
  }
}

/// The press, hover and focus behaviour every button of the bar shares.
class _NavPress extends StatefulWidget {
  const _NavPress({
    required this.onPressed,
    required this.focusNode,
    required this.radius,
    required this.child,
    this.hoverFill = true,
  });

  final VoidCallback onPressed;
  final FocusNode? focusNode;
  final double radius;
  final bool hoverFill;
  final Widget child;

  @override
  State<_NavPress> createState() => _NavPressState();
}

class _NavPressState extends State<_NavPress> {
  bool _hover = false;
  bool _focus = false;
  bool _press = false;

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final shape = BorderRadius.circular(widget.radius);
    return FocusableActionDetector(
      focusNode: widget.focusNode,
      includeFocusSemantics: false,
      mouseCursor: SystemMouseCursors.click,
      onShowHoverHighlight: (v) => setState(() => _hover = v),
      onShowFocusHighlight: (v) => setState(() => _focus = v),
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onPressed();
            return null;
          },
        ),
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _press = true),
        onTapCancel: () => setState(() => _press = false),
        onTapUp: (_) => setState(() => _press = false),
        onTap: widget.onPressed,
        child: AnimatedScale(
          scale: _press && !reduce ? 0.94 : 1,
          duration: const Duration(milliseconds: 120),
          child: AnimatedContainer(
            duration: Tokens.fastDur,
            curve: Tokens.ease,
            decoration: BoxDecoration(
              borderRadius: shape,
              color: _hover && widget.hoverFill
                  ? const Color(0x0FFFFFFF)
                  : const Color(0x00FFFFFF),
              boxShadow: _focus
                  ? const [
                      BoxShadow(
                        color: Color(0x4D007BFF),
                        spreadRadius: 6,
                        blurStyle: BlurStyle.outer,
                      ),
                    ]
                  : null,
            ),
            // Drawn over the content, so a focused stop does not move it.
            foregroundDecoration: _focus
                ? BoxDecoration(
                    borderRadius: shape,
                    border: Border.all(
                      color: const Color(0xFFCFE2FF),
                      width: 2,
                    ),
                  )
                : null,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// One stop of the bar: a whole-cell target with its icon and, where the
/// family draws it, its name. The highlight behind the selected stop is the
/// bar's, so it can glide from one stop to the next.
class OrbitNavTab extends StatelessWidget {
  const OrbitNavTab({
    super.key,
    required this.stop,
    required this.selected,
    required this.onPressed,
    this.stack = true,
    this.showLabel = true,
    this.labelSize = 12.5,
    this.badge = false,
    this.badgeLabel = '',
    this.focusNode,
  });

  final OrbitNavStop stop;
  final bool selected;
  final VoidCallback onPressed;

  /// Icon above the name (phone) or beside it (wide bar and tablet).
  final bool stack;
  final bool showLabel;
  final double labelSize;

  /// The amber dot on Systems when a system with games needs a file.
  final bool badge;
  final String badgeLabel;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final color = selected ? Colors.white : const Color(0xFFA9B7CB);
    final icon = Stack(
      clipBehavior: Clip.none,
      children: [
        OrbitNavGlyph(stop.icon, selected: selected, color: color),
        if (badge)
          const Positioned(
            right: -2,
            top: -3,
            child: SizedBox.square(
              dimension: 9,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Tokens.warn,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(color: Color(0xFF142033), spreadRadius: 2.5),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
    final label = ExcludeSemantics(
      child: Text(
        stop.label,
        maxLines: 1,
        softWrap: false,
        textScaler: TextScaler.noScaling,
        style: OrbitNavFit.style(labelSize, color),
      ),
    );
    return Semantics(
      button: true,
      selected: selected,
      label: badge && badgeLabel.isNotEmpty
          ? '${stop.label}, $badgeLabel'
          : stop.label,
      child: _NavPress(
        onPressed: onPressed,
        focusNode: focusNode,
        radius: 28,
        hoverFill: !selected,
        child: Center(
          child: stack
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    icon,
                    _Fold(
                      open: showLabel,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: label,
                      ),
                    ),
                  ],
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    icon,
                    if (showLabel) ...[const SizedBox(width: 10), label],
                  ],
                ),
        ),
      ),
    );
  }
}

/// Folds its child's height away and back, for the bar that slims on scroll.
class _Fold extends StatelessWidget {
  const _Fold({required this.open, required this.child});

  final bool open;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(end: open ? 1 : 0),
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 300),
    curve: Tokens.ease,
    child: child,
    builder: (context, t, child) => t == 0
        ? const SizedBox.shrink()
        : ClipRect(
            child: Align(
              alignment: Alignment.topCenter,
              heightFactor: t,
              child: Opacity(opacity: t.clamp(0, 1), child: child),
            ),
          ),
  );
}

/// The glass the bar and the Add games button stand on: a dark gradient over
/// a blur, a hairline ring, a light line along the top and a soft shadow.
/// High contrast swaps the gradient for a solid fill.
///
/// Only the glass is clipped to its shape. What stands on it is not, so the
/// selected stop's glow can spill past the rim.
class OrbitGlass extends StatelessWidget {
  const OrbitGlass({
    super.key,
    required this.child,
    required this.radius,
    this.highContrast = false,
  });

  final Widget child;
  final double radius;
  final bool highContrast;

  @override
  Widget build(BuildContext context) {
    final shape = BorderRadius.circular(radius);
    final surface = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: shape,
        gradient: highContrast
            ? null
            : const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xCC1A283C), Color(0xD90C1523)],
              ),
        color: highContrast ? const Color(0xFF101A28) : null,
        border: Border.all(
          color: highContrast
              ? const Color(0xB3DDE6F4)
              : const Color(0x26DDE6F4),
        ),
      ),
      child: CustomPaint(painter: _TopLight(radius)),
    );
    return DecoratedBox(
      // Outer shadows: the glass is translucent, and an ordinary shadow
      // would show through it as a darker patch.
      decoration: BoxDecoration(
        borderRadius: shape,
        boxShadow: const [
          BoxShadow(
            color: Color(0xCC000000),
            offset: Offset(0, 14),
            blurRadius: 34,
            spreadRadius: -8,
            blurStyle: BlurStyle.outer,
          ),
          BoxShadow(
            color: Color(0x55007BFF),
            blurRadius: 40,
            spreadRadius: -14,
            blurStyle: BlurStyle.outer,
          ),
        ],
      ),
      child: Stack(
        fit: StackFit.passthrough,
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: ClipRRect(
              borderRadius: shape,
              child: highContrast
                  ? surface
                  : BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
                      child: surface,
                    ),
            ),
          ),
          Padding(padding: const EdgeInsets.all(1), child: child),
        ],
      ),
    );
  }
}

/// The light line along the glass's top edge, fading out down its sides.
class _TopLight extends CustomPainter {
  const _TopLight(this.radius);

  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(1.5);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(radius - 1.5)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x1FFFFFFF), Color(0x00FFFFFF)],
          stops: [0, 0.4],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_TopLight old) => old.radius != radius;
}

/// The one navigation bar: Library, Systems, Capsule, Settings and Add games.
///
/// Its place comes from [OrbitNavPlacement]; its size from the room it is
/// given (see [OrbitNavFit]).
class OrbitNav extends StatelessWidget {
  const OrbitNav({
    super.key,
    required this.page,
    required this.onGo,
    required this.onAddGames,
    this.placement = OrbitNavPlacement.top,
    this.slim = false,
    this.badge = false,
    this.badgeCount = 0,
    this.highContrast = false,
    this.focusNodes,
  });

  /// The current page id ('library', 'cores', 'capsule', 'settings').
  final String page;
  final ValueChanged<String> onGo;
  final VoidCallback onAddGames;
  final OrbitNavPlacement placement;

  /// A list is scrolling down on a phone: names fold away, every stop stays.
  final bool slim;

  /// A system that has games in the library needs a missing BIOS file.
  final bool badge;
  final int badgeCount;
  final bool highContrast;

  /// One node per stop (four, then Add games) so the shell can hand focus
  /// between the bar and the page.
  final List<FocusNode>? focusNodes;

  static const Duration _glide = Duration(milliseconds: 550);
  static const Duration _fold = Duration(milliseconds: 300);

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final phone =
        placement == OrbitNavPlacement.bottom && width < Tokens.bpCompact;
    // One navigation container, named "Main", holding the stops in order and
    // Add games: a screen reader hears one landmark, not five loose buttons.
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: 'Main',
      child: placement == OrbitNavPlacement.side
          ? _side(context)
          : LayoutBuilder(
              builder: (context, c) {
                final room = c.hasBoundedWidth ? c.maxWidth : width;
                return phone ? _phone(context, room) : _wide(context, room);
              },
            ),
    );
  }

  Duration _time(BuildContext context, Duration d) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : d;

  Widget _wide(BuildContext context, double room) {
    final fit = OrbitNavFit.wide(context, room);
    const height = OrbitNavMetrics.barHeight;
    return Center(
      heightFactor: 1,
      child: SizedBox(
        width: fit.width,
        height: height,
        child: Row(
          children: [
            _capsule(context, fit, height: height, stack: false, light: 9),
            const SizedBox(width: OrbitNavMetrics.addGap),
            _add(width: fit.addWidth, height: height, fit: fit),
          ],
        ),
      ),
    );
  }

  Widget _phone(BuildContext context, double room) {
    final margin = room < 360 ? 8.0 : 12.0;
    final fit = OrbitNavFit.phone(context, room - margin * 2);
    // Slimming keeps the bar's foot where it is; the page's room stays too,
    // so nothing under it jumps.
    return SizedBox(
      height: OrbitNavMetrics.phoneBarHeight,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: margin),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: AnimatedContainer(
            duration: _time(context, _fold),
            curve: Tokens.ease,
            height: slim
                ? OrbitNavMetrics.slimBarHeight
                : OrbitNavMetrics.phoneBarHeight,
            child: LayoutBuilder(
              builder: (context, c) => Row(
                children: [
                  _capsule(
                    context,
                    fit,
                    height: c.maxHeight,
                    stack: true,
                    light: 6,
                  ),
                  const Spacer(),
                  _add(
                    width: math.min(fit.addWidth, c.maxHeight),
                    height: math.min(fit.addWidth, c.maxHeight),
                    fit: fit,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The capsule: the gliding highlight behind, the stops in front.
  Widget _capsule(
    BuildContext context,
    OrbitNavFit fit, {
    required double height,
    required bool stack,
    required double light,
  }) {
    final selected = orbitNavStops.indexWhere((s) => s.id == page);
    return SizedBox(
      width: fit.capsuleWidth,
      height: height,
      child: OrbitGlass(
        radius: height / 2,
        highContrast: highContrast,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              if (selected >= 0)
                AnimatedPositioned(
                  duration: _time(context, _glide),
                  curve: Tokens.ease,
                  left: fit.stops
                      .take(selected)
                      .fold<double>(0, (a, b) => a + b),
                  width: fit.stops[selected],
                  top: 0,
                  bottom: 0,
                  child: _Highlight(light: light),
                ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < orbitNavStops.length; i++)
                    SizedBox(
                      width: fit.stops[i],
                      child: _stop(
                        i,
                        stack: stack,
                        showLabel: fit.named && !(stack && slim),
                        labelSize: fit.labelSize,
                        // A phone draws the names small; a long press shows
                        // them large.
                        tooltip: stack || !fit.named,
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _stop(
    int i, {
    required bool stack,
    required bool showLabel,
    required bool tooltip,
    double labelSize = 12.5,
  }) {
    final stop = orbitNavStops[i];
    final tab = OrbitNavTab(
      stop: stop,
      selected: page == stop.id,
      focusNode: focusNodes?[i],
      stack: stack,
      showLabel: showLabel,
      labelSize: labelSize,
      badge: stop.id == 'cores' && badge,
      badgeLabel: badgeCount == 1
          ? 'one needs a file'
          : '$badgeCount need a file',
      onPressed: () => onGo(stop.id),
    );
    if (!tooltip) return tab;
    return Tooltip(message: stop.label, excludeFromSemantics: true, child: tab);
  }

  Widget _add({
    required double width,
    required double height,
    OrbitNavFit? fit,
  }) {
    final round = fit?.addRound ?? true;
    final button = Semantics(
      button: true,
      label: 'Add games',
      child: SizedBox(
        width: width,
        height: height,
        child: OrbitGlass(
          radius: height / 2,
          highContrast: highContrast,
          child: _NavPress(
            onPressed: onAddGames,
            focusNode: focusNodes?[orbitNavStops.length],
            radius: height / 2,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const OrbitNavGlyph(
                  OrbitNavIcon.plus,
                  color: Color(0xFF5AAEFF),
                ),
                if (!round) ...[
                  const SizedBox(width: 9),
                  ExcludeSemantics(
                    child: Text(
                      'Add games',
                      maxLines: 1,
                      softWrap: false,
                      textScaler: TextScaler.noScaling,
                      style: OrbitNavFit.style(
                        fit!.labelSize,
                        const Color(0xFFDCEBFF),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    if (!round) return button;
    return Tooltip(
      message: 'Add games',
      excludeFromSemantics: true,
      child: button,
    );
  }

  /// A short window: icons only, in a column at the left edge.
  Widget _side(BuildContext context) {
    const target = OrbitNavMetrics.minTarget;
    const addSize = 58.0;
    final height = MediaQuery.sizeOf(context).height;
    // The gaps give way before a 48 px target does.
    final spare = height - 36 - 12 - addSize - 8 - target * 4;
    final gap = (spare / 3).clamp(0.0, 2.0);
    final selected = orbitNavStops.indexWhere((s) => s.id == page);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        OrbitGlass(
          radius: 30,
          highContrast: highContrast,
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: SizedBox(
              width: target,
              height: target * 4 + gap * 3,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  if (selected >= 0)
                    AnimatedPositioned(
                      duration: _time(context, _glide),
                      curve: Tokens.ease,
                      left: 0,
                      width: target,
                      top: selected * (target + gap),
                      height: target,
                      child: const _Highlight(light: 6),
                    ),
                  for (var i = 0; i < orbitNavStops.length; i++)
                    Positioned(
                      left: 0,
                      width: target,
                      top: i * (target + gap),
                      height: target,
                      child: _stop(
                        i,
                        stack: true,
                        showLabel: false,
                        tooltip: true,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        _add(width: addSize, height: addSize),
      ],
    );
  }
}

/// The selected stop's highlight: the blue pill, its rim and glow, and the
/// horizon light at its foot — the top of a large circle with an ice-blue
/// rim, [light] pixels tall at its middle.
class _Highlight extends StatelessWidget {
  const _Highlight({required this.light});

  final double light;

  @override
  Widget build(BuildContext context) {
    final shape = BorderRadius.circular(28);
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: shape,
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xE60B4FA6), Color(0xE60A3A80)],
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x9E007BFF),
              blurRadius: 22,
              offset: Offset(0, 4),
              spreadRadius: -2,
              blurStyle: BlurStyle.outer,
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: shape,
          child: CustomPaint(
            painter: _HorizonPainter(light),
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: shape,
                border: Border.all(color: const Color(0x8C3F97FF)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HorizonPainter extends CustomPainter {
  const _HorizonPainter(this.light);

  final double light;

  @override
  void paint(Canvas canvas, Size size) {
    final width = size.width * 1.5;
    final r = (width < 120 ? 120.0 : width) / 2;
    final top = size.height - light;
    final centre = Offset(size.width / 2, top + r);
    canvas.drawCircle(
      centre.translate(0, -3),
      r + 1,
      Paint()
        ..color = const Color(0xFF6DB1FF)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    canvas.drawCircle(
      centre.translate(0, -1),
      r + 0.5,
      Paint()..color = const Color(0xFFD8E8FF),
    );
    final reach = Rect.fromCircle(
      center: Offset(size.width / 2, top),
      radius: r * 0.67,
    );
    canvas.drawCircle(
      centre,
      r,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0xFF2F8DFF), Color(0xFF0B57C4)],
        ).createShader(reach),
    );
  }

  @override
  bool shouldRepaint(_HorizonPainter old) => old.light != light;
}
