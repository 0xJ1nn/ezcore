// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../theme/tokens.dart';

/// Where the one navigation bar sits for the current window.
enum OrbitNavPlacement {
  /// Desktop, tablet landscape, ultrawide and TV: the top row, between the
  /// lockup and the status corner (on a TV the page title takes the left).
  wide,

  /// Phone and tablet held upright: floating at the bottom.
  tall,

  /// Phone held sideways (and any very short window): a vertical bar at the
  /// left edge.
  short,
}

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

  /// The filled part of each icon, drawn under the outline.
  static const Map<OrbitNavIcon, List<String>> _fill = {
    OrbitNavIcon.library: [
      'M 7.7 3.8 H 16.3 A 1.9 1.9 0 0 1 18.2 5.7 V 18.3 '
          'A 1.9 1.9 0 0 1 16.3 20.2 H 7.7 A 1.9 1.9 0 0 1 5.8 18.3 '
          'V 5.7 A 1.9 1.9 0 0 1 7.7 3.8 Z',
    ],
    OrbitNavIcon.systems: [
      'M 7.6 6.8 H 16.4 A 5 5 0 0 1 21.3 10.8 L 22.2 15.4 '
          'A 2.6 2.6 0 0 1 17.6 17.5 L 15.4 15 H 8.6 L 6.4 17.5 '
          'A 2.6 2.6 0 0 1 1.8 15.4 L 2.7 10.8 A 5 5 0 0 1 7.6 6.8 Z',
    ],
    OrbitNavIcon.capsule: [
      'M 16.2 5.2 A 8 8 0 1 0 19.8 9.6 A 8 8 0 0 0 16.2 5.2 Z',
    ],
    OrbitNavIcon.settings: [
      'M 10.7 3.4 A 2.6 2.6 0 0 1 13.3 3.4 L 18.5 6.4 '
          'A 2.6 2.6 0 0 1 19.8 8.6 V 15.4 A 2.6 2.6 0 0 1 18.5 17.6 '
          'L 13.3 20.6 A 2.6 2.6 0 0 1 10.7 20.6 L 5.5 17.6 '
          'A 2.6 2.6 0 0 1 4.2 15.4 V 8.6 A 2.6 2.6 0 0 1 5.5 6.4 Z',
    ],
  };

  /// The outline strokes, as SVG path data in the 24 px box.
  static const Map<OrbitNavIcon, List<String>> _outline = {
    OrbitNavIcon.library: [
      'M 5.2 6 L 2.8 6.9 V 17.1 L 5.2 18',
      'M 18.8 6 L 21.2 6.9 V 17.1 L 18.8 18',
      'M 7.7 3.8 H 16.3 A 1.9 1.9 0 0 1 18.2 5.7 V 18.3 '
          'A 1.9 1.9 0 0 1 16.3 20.2 H 7.7 A 1.9 1.9 0 0 1 5.8 18.3 '
          'V 5.7 A 1.9 1.9 0 0 1 7.7 3.8 Z',
    ],
    OrbitNavIcon.systems: [
      'M 8.4 9.4 V 12.4',
      'M 6.9 10.9 H 9.9',
      'M 15 10 H 15.01',
      'M 17 11.9 H 17.01',
    ],
    OrbitNavIcon.capsule: [
      'M 16.2 5.2 A 8 8 0 1 0 19.8 9.6',
      'M 12 8 V 12.2 L 14.8 13.9',
      'M 18.9 6.4 H 18.91',
    ],
    OrbitNavIcon.settings: [
      'M 10.7 3.4 A 2.6 2.6 0 0 1 13.3 3.4 L 18.5 6.4 '
          'A 2.6 2.6 0 0 1 19.8 8.6 V 15.4 A 2.6 2.6 0 0 1 18.5 17.6 '
          'L 13.3 20.6 A 2.6 2.6 0 0 1 10.7 20.6 L 5.5 17.6 '
          'A 2.6 2.6 0 0 1 4.2 15.4 V 8.6 A 2.6 2.6 0 0 1 5.5 6.4 Z',
      'M 12 9 A 3 3 0 1 1 11.99 9 Z',
    ],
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
    // A stroke centred on the box's edge would spill half its width past it;
    // the drawn glyph stays inside its 24 px.
    canvas.clipRect(Offset.zero & size);
    canvas.scale(scale);
    final fills = OrbitNavGlyph._fill[icon] ?? const <String>[];
    if (selected && fills.isNotEmpty) {
      final fillPaint = Paint()
        ..style = PaintingStyle.fill
        ..color = color.withValues(alpha: 0.32);
      for (final data in fills) {
        canvas.drawPath(_parseSvg(data), fillPaint);
      }
    }
    final strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;
    for (final data in OrbitNavGlyph._outline[icon] ?? const <String>[]) {
      canvas.drawPath(_parseSvg(data), strokePaint);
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

/// One tab of the bar: a whole-cell hit target with its icon and (where the
/// family draws them) its name. The highlight behind the selected tab is the
/// bar's, so it can glide from one cell to the next.
class OrbitNavTab extends StatefulWidget {
  const OrbitNavTab({
    super.key,
    required this.stop,
    required this.selected,
    required this.onPressed,
    this.stack = true,
    this.showLabel = true,
    this.badge = false,
    this.badgeLabel = '',
    this.focusNode,
    this.selectedColor = Colors.white,
    this.idleColor = Tokens.muted,
    this.textHeight,
  });

  final OrbitNavStop stop;
  final bool selected;
  final VoidCallback onPressed;

  /// Icon above the name (phone, tablet) or beside it (wide bar).
  final bool stack;
  final bool showLabel;

  /// The amber dot on Systems when a system with games needs a file.
  final bool badge;
  final String badgeLabel;
  final FocusNode? focusNode;
  final Color selectedColor;
  final Color idleColor;

  /// The name's line height, fixed by the caller so the bar's height does not
  /// change with the text size; the name shrinks to fit inside it instead.
  final double? textHeight;

  @override
  State<OrbitNavTab> createState() => _OrbitNavTabState();
}

class _OrbitNavTabState extends State<OrbitNavTab> {
  bool _hover = false;
  bool _focus = false;
  bool _press = false;

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final semanticsLabel = widget.badge && widget.badgeLabel.isNotEmpty
        ? '${widget.stop.label}, ${widget.badgeLabel}'
        : widget.stop.label;
    return Semantics(
      button: true,
      selected: widget.selected,
      label: semanticsLabel,
      child: FocusableActionDetector(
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
          // The whole cell is the target, whatever the drawn content is.
          child: SizedBox.expand(child: _pressable(context, reduce)),
        ),
      ),
    );
  }

  Widget _pressable(BuildContext context, bool reduce) {
    final color = widget.selected ? widget.selectedColor : widget.idleColor;
    final icon = Stack(
      clipBehavior: Clip.none,
      children: [
        OrbitNavGlyph(
          widget.stop.icon,
          selected: widget.selected,
          color: color,
        ),
        if (widget.badge)
          Positioned(
            right: 1,
            top: 0,
            child: ExcludeSemantics(
              child: Container(
                width: 9,
                height: 9,
                decoration: const BoxDecoration(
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
    Widget label = const SizedBox.shrink();
    if (widget.showLabel) {
      // The name grows with the text size up to what the cell can hold, then
      // shrinks to fit: it is never cut.
      label = Flexible(
        child: ExcludeSemantics(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              widget.stop.label,
              maxLines: 1,
              softWrap: false,
              style: Tokens.body(
                size: 12.5,
                weight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ),
      );
    }
    final content = widget.stack
        ? Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              icon,
              if (widget.showLabel) const SizedBox(height: 3),
              if (widget.showLabel) label,
            ],
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              icon,
              if (widget.showLabel) const SizedBox(width: 10),
              if (widget.showLabel) label,
            ],
          );
    return AnimatedScale(
      scale: _press && !reduce ? 0.94 : 1,
      duration: const Duration(milliseconds: 120),
      child: AnimatedContainer(
        duration: Tokens.fastDur,
        curve: Tokens.ease,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(26),
          color: _hover && !widget.selected ? const Color(0x0FDDE6F4) : null,
          border: _focus
              ? Border.all(color: const Color(0xFFCFE2FF), width: 2)
              : null,
          boxShadow: _focus
              ? const [BoxShadow(color: Color(0x4D007BFF), blurRadius: 7)]
              : null,
        ),
        child: Center(child: content),
      ),
    );
  }
}

/// The glass surface both the bar and the Add games button stand on: a dark
/// gradient, a hairline ring, a light inner line on top and a soft shadow,
/// with one blur behind it. High contrast swaps the gradient for a solid fill.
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
    final inner = Container(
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
        border: Border.all(color: const Color(0x26DDE6F4)),
        boxShadow: const [
          BoxShadow(color: Color(0x1FFFFFFF), offset: Offset(0, 1)),
          BoxShadow(
            color: Color(0xCC000000),
            offset: Offset(0, 14),
            blurRadius: 34,
            spreadRadius: -8,
          ),
          BoxShadow(
            color: Color(0x55007BFF),
            blurRadius: 40,
            spreadRadius: -14,
          ),
        ],
      ),
      child: child,
    );
    if (highContrast) return ClipRRect(borderRadius: shape, child: inner);
    return ClipRRect(
      borderRadius: shape,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
        child: inner,
      ),
    );
  }
}

/// The one navigation bar: Library, Systems, Capsule, Settings and Add games.
///
/// Its place comes from [OrbitNavPlacement]; its size from the room it is
/// given. A stop never draws below a 48 px target: when the window is too
/// small for the names they fold away before a target shrinks.
class OrbitNav extends StatefulWidget {
  const OrbitNav({
    super.key,
    required this.page,
    required this.onGo,
    required this.onAddGames,
    this.placement = OrbitNavPlacement.wide,
    this.slim = false,
    this.badge = false,
    this.badgeCount = 0,
    this.highContrast = false,
    this.showAdd = true,
    this.focusNodes,
  });

  /// The current page id ('library', 'cores', 'capsule', 'settings').
  final String page;
  final ValueChanged<String> onGo;
  final VoidCallback onAddGames;
  final OrbitNavPlacement placement;

  /// A list is scrolling down: names fold away, every stop stays.
  final bool slim;

  /// A system that has games in the library needs a missing BIOS file.
  final bool badge;
  final int badgeCount;
  final bool highContrast;

  /// The short side bar drops Add games when the window cannot hold it.
  final bool showAdd;

  /// One node per stop (four, then Add games) so the shell can hand focus
  /// between the bar and the page.
  final List<FocusNode>? focusNodes;

  /// The measured height of the horizontal bar (wide and tall families).
  static const double barHeight = 64;
  static const double phoneBarHeight = 68;

  /// The minimum a stop may draw at, on either axis.
  static const double minTarget = 48;

  @override
  State<OrbitNav> createState() => _OrbitNavState();
}

class _OrbitNavState extends State<OrbitNav> with TickerProviderStateMixin {
  late final AnimationController _glide = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 550),
  );
  late final AnimationController _rise = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
  );

  /// Selected stop index, in the bar's own order (Add games is the fifth).
  int? _shown;

  /// Where the highlight glides from when the selection changes.
  int? _from;

  @override
  void initState() {
    super.initState();
    _shown = _indexOfSelection();
    _from = _shown;
    _glide.value = 1;
    _rise.value = 1;
  }

  @override
  void didUpdateWidget(OrbitNav old) {
    super.didUpdateWidget(old);
    final next = _indexOfSelection();
    if (next != _shown) {
      _from = _shown;
      _shown = next;
      final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
      if (reduce) {
        _glide.value = 1;
      } else {
        _glide.forward(from: 0);
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _rise.forward();
  }

  int? _indexOfSelection() {
    final i = orbitNavStops.indexWhere((s) => s.id == widget.page);
    return i < 0 ? null : i;
  }

  @override
  void dispose() {
    _glide.dispose();
    _rise.dispose();
    super.dispose();
  }

  String get _spokenBadge => widget.badgeCount == 1
      ? 'one needs a file'
      : '${widget.badgeCount} need a file';

  /// The side bar exists only where the window is short and still wide
  /// enough to give it a column of its own beside the page.
  bool get _vertical {
    if (widget.placement != OrbitNavPlacement.short) return false;
    return MediaQuery.sizeOf(context).width >= Tokens.bpCompact;
  }

  @override
  Widget build(BuildContext context) {
    if (_vertical) return _sideBar(context);
    return _horizontalBar(context);
  }

  /// Icon + name beside it on the wide top bar and the tablet's bottom bar,
  /// icon above the name on a phone.
  bool get _stack {
    if (widget.placement != OrbitNavPlacement.tall) return false;
    final size = MediaQuery.sizeOf(context);
    return size.width < Tokens.bpCompact || size.height < size.width;
  }

  Widget _horizontalBar(BuildContext context) {
    final phone = _stack;
    final height = phone ? OrbitNav.phoneBarHeight : OrbitNav.barHeight;
    final sidePad = phone
        ? (MediaQuery.sizeOf(context).width < 360 ? 8.0 : 12.0)
        : 6.0;
    final names = !widget.slim;
    return LayoutBuilder(
      builder: (context, c) {
        // Add games keeps its name while there is room beside the bar; on a
        // phone it is the round plus, and it folds back to it when the
        // window runs out.
        var addRound = phone;
        var addWidth = addRound ? (phone ? 68.0 : 64.0) : 150.0;
        final gap = 10.0;
        var avail = c.maxWidth - sidePad * 2 - gap - addWidth;
        if (!addRound && avail / orbitNavStops.length < 56) {
          addRound = true;
          addWidth = 64;
          avail = c.maxWidth - sidePad * 2 - gap - addWidth;
        }
        final perStop = avail / orbitNavStops.length;
        final showNames = names;
        // The narrowest phone keeps all five stops and their names at a 48 px
        // target by shrinking the type and the rim, not the target.
        final compact = perStop < 64;
        final inset = compact ? 3.0 : 6.0;
        return SizedBox(
          height: height,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: sidePad),
            child: Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: height,
                    child: RepaintBoundary(
                      child: OrbitGlass(
                        radius: height / 2,
                        highContrast: widget.highContrast,
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: LayoutBuilder(
                                builder: (context, bar) {
                                  final cellW =
                                      (bar.maxWidth - inset * 2) /
                                      orbitNavStops.length;
                                  return Stack(
                                    children: [
                                      if (_shown != null)
                                        AnimatedBuilder(
                                          animation: _glide,
                                          builder: (context, _) {
                                            final target = _shown!;
                                            final from = _from ?? target;
                                            final t = _glide.value;
                                            final i =
                                                from + (target - from) * t;
                                            return Positioned(
                                              left: inset + cellW * i,
                                              top: inset,
                                              width: cellW,
                                              height: bar.maxHeight - inset * 2,
                                              child: _Highlight(
                                                width: cellW,
                                                height:
                                                    bar.maxHeight - inset * 2,
                                                radius:
                                                    (bar.maxHeight -
                                                        inset * 2) /
                                                    2,
                                                lightHeight: phone
                                                    ? (MediaQuery.sizeOf(
                                                                context,
                                                              ).width <=
                                                              320
                                                          ? 4
                                                          : 6)
                                                    : 9,
                                              ),
                                            );
                                          },
                                        ),
                                    ],
                                  );
                                },
                              ),
                            ),
                            Positioned.fill(
                              child: Row(
                                children: [
                                  for (var i = 0; i < orbitNavStops.length; i++)
                                    Expanded(
                                      child: Padding(
                                        padding: EdgeInsets.all(inset),
                                        child: SizedBox(
                                          height: height - inset * 2,
                                          child: OrbitNavTab(
                                            stop: orbitNavStops[i],
                                            selected:
                                                widget.page ==
                                                orbitNavStops[i].id,
                                            focusNode: widget.focusNodes?[i],
                                            stack: phone,
                                            showLabel: showNames,
                                            textHeight: compact ? 14 : null,
                                            badge:
                                                orbitNavStops[i].id ==
                                                    'cores' &&
                                                widget.badge,
                                            badgeLabel: _spokenBadge,
                                            onPressed: () => widget.onGo(
                                              orbitNavStops[i].id,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox(width: gap),
                SizedBox(
                  width: addWidth,
                  height: height,
                  child: _addButton(context, phone: phone, round: addRound),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _addButton(
    BuildContext context, {
    required bool phone,
    required bool round,
  }) {
    final semantics = Semantics(
      button: true,
      label: 'Add games',
      child: FocusableActionDetector(
        focusNode: widget.focusNodes?[orbitNavStops.length],
        includeFocusSemantics: false,
        mouseCursor: SystemMouseCursors.click,
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onAddGames();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onAddGames,
          child: SizedBox.expand(
            child: RepaintBoundary(
              child: OrbitGlass(
                radius: 32,
                highContrast: widget.highContrast,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: round ? 0 : 18),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const OrbitNavGlyph(
                        OrbitNavIcon.plus,
                        color: Color(0xFF5AAEFF),
                      ),
                      if (!round) ...[
                        const SizedBox(width: 9),
                        Flexible(
                          child: Text(
                            'Add games',
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.fade,
                            style: Tokens.body(
                              size: 15,
                              weight: FontWeight.w700,
                              color: const Color(0xFFDCEBFF),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (!phone) return semantics;
    return Tooltip(message: 'Add games', child: semantics);
  }

  Widget _sideBar(BuildContext context) {
    final nodes = widget.focusNodes;
    final height = MediaQuery.sizeOf(context).height;
    // Icons only, and the gaps give way before a 48 px target does.
    final stops = orbitNavStops.length;
    const pad = 5.0;
    const addSize = 58.0;
    final addGap = 8.0;
    final room = height - 36 - pad * 2 - addSize - addGap;
    final perStop = room / stops;
    final cell = perStop.clamp(OrbitNav.minTarget, 48.0);
    final gap = perStop >= 52 ? (perStop - 48).clamp(0.0, 4.0) : 0.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        RepaintBoundary(
          child: OrbitGlass(
            radius: 30,
            highContrast: widget.highContrast,
            child: Padding(
              padding: const EdgeInsets.all(pad),
              child: SizedBox(
                width: 48,
                child: Stack(
                  children: [
                    if (_shown != null)
                      AnimatedBuilder(
                        animation: _glide,
                        builder: (context, _) {
                          final from = _from ?? _shown!;
                          final i = from + (_shown! - from) * _glide.value;
                          return Positioned(
                            top: i * (cell + gap),
                            left: 0,
                            width: 48,
                            height: cell,
                            child: IgnorePointer(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(24),
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: const LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        Color(0xE60B4FA6),
                                        Color(0xE60A3A80),
                                      ],
                                    ),
                                    borderRadius: BorderRadius.circular(24),
                                    border: Border.all(
                                      color: const Color(0x8C3F97FF),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < stops; i++) ...[
                          SizedBox(
                            width: 48,
                            height: cell,
                            child: OrbitNavTab(
                              stop: orbitNavStops[i],
                              selected: widget.page == orbitNavStops[i].id,
                              focusNode: nodes?[i],
                              stack: true,
                              showLabel: false,
                              badge:
                                  orbitNavStops[i].id == 'cores' &&
                                  widget.badge,
                              badgeLabel: _spokenBadge,
                              onPressed: () => widget.onGo(orbitNavStops[i].id),
                            ),
                          ),
                          if (i < stops - 1) SizedBox(height: gap),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (widget.showAdd) ...[
          SizedBox(height: addGap),
          RepaintBoundary(
            child: Tooltip(
              message: 'Add games',
              child: Semantics(
                button: true,
                label: 'Add games',
                child: FocusableActionDetector(
                  focusNode: nodes?[orbitNavStops.length],
                  includeFocusSemantics: false,
                  mouseCursor: SystemMouseCursors.click,
                  actions: {
                    ActivateIntent: CallbackAction<ActivateIntent>(
                      onInvoke: (_) {
                        widget.onAddGames();
                        return null;
                      },
                    ),
                  },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onAddGames,
                    child: SizedBox.square(
                      dimension: addSize,
                      child: OrbitGlass(
                        radius: addSize / 2,
                        highContrast: widget.highContrast,
                        child: const Center(
                          child: OrbitNavGlyph(
                            OrbitNavIcon.plus,
                            color: Color(0xFF5AAEFF),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// The selected stop's highlight: the blue gradient pill, its rim and glow,
/// and the horizon light at its foot (the top of a large circle with an
/// ice-blue rim), clipped to the pill.
class _Highlight extends StatelessWidget {
  const _Highlight({
    required this.width,
    required this.height,
    required this.radius,
    required this.lightHeight,
  });

  final double width;
  final double height;
  final double radius;
  final double lightHeight;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Stack(
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xE60B4FA6), Color(0xE60A3A80)],
                  ),
                  borderRadius: BorderRadius.circular(radius),
                  border: Border.all(color: const Color(0x8C3F97FF)),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x9E007BFF),
                      blurRadius: 22,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              left: width / 2 - width,
              top: height - lightHeight,
              width: width * 2,
              height: width * 2,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: const RadialGradient(
                    center: Alignment(0, -1),
                    radius: 0.6,
                    colors: [Color(0xFF2F8DFF), Color(0xFF0B57C4)],
                  ),
                  boxShadow: const [
                    BoxShadow(color: Color(0xFFD8E8FF), spreadRadius: 0.5),
                    BoxShadow(
                      color: Color(0xFF6DB1FF),
                      blurRadius: 12,
                      spreadRadius: 1,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
