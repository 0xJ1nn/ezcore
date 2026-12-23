// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:ezcore/widgets/orbit_cover.dart' show OrbitCover;
import 'package:ezcore/widgets/orbit_widgets.dart' show GameCover;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// The window shapes every screen must work in, in logical pixels.
const screenSizes = <String, Size>{
  'small phone': Size(320, 568),
  'phone': Size(390, 844),
  'large phone': Size(430, 932),
  'sideways phone': Size(844, 390),
  'small sideways phone': Size(667, 375),
  'tablet': Size(1024, 768),
  'upright tablet': Size(820, 1180),
  'foldable': Size(900, 1000),
  'smallest desktop window': Size(800, 500),
  'desktop': Size(1440, 900),
  'ultrawide': Size(2560, 1080),
};

/// Text sizes every screen must work at: normal, the largest in-app choice and
/// a large system setting.
const screenTextScales = <double>[1.0, 1.3, 2.0];

/// Sets the window, with a notch and a gesture bar on phones.
void useScreen(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  if (size.shortestSide < 500) {
    final insets = size.height > size.width
        ? const FakeViewPadding(top: 47, bottom: 34)
        : const FakeViewPadding(left: 47, right: 47, bottom: 21);
    tester.view.padding = insets;
    tester.view.viewPadding = insets;
  }
  addTearDown(tester.view.reset);
}

/// Everything wrong with what is on screen now: layout overflow, tap targets
/// under 48 px or without a name, text cut short that [mayCut] does not
/// allow, and text drawn under 12 px. Empty means usable.
///
/// [picture] with [controls]: the game picture's rectangle and the touch
/// controls on it. A control may not lie over the picture unless
/// [controlsOpacity] is at most 0.5 (the design lets a half-transparent
/// control overlap, never a solid one).
/// [covered]: rectangles that hide what is under them (a bar, a sheet). A
/// text whose centre lies inside one is unreachable, so it counts as a fault.
/// [minText]: the smallest text this layout may draw (18 on a TV).
Future<List<String>> screenFaults(
  WidgetTester tester, {
  Set<String> mayCut = const {},
  Rect? picture,
  List<({String name, Rect rect})> controls = const [],
  double controlsOpacity = 1,
  List<Rect> covered = const [],
  double minText = 12,
}) async {
  final faults = <String>[];
  for (Object? e = tester.takeException(); e != null;) {
    faults.add('$e'.split('\n').first);
    e = tester.takeException();
  }
  final semantics = tester.ensureSemantics();
  await tester.pump();
  for (final guideline in [
    androidTapTargetGuideline,
    labeledTapTargetGuideline,
  ]) {
    final result = await guideline.evaluate(tester);
    if (!result.passed) faults.add(result.reason!);
  }
  semantics.dispose();
  if (picture != null) {
    for (final c in controls) {
      final over = c.rect.intersect(picture);
      if (over.width > 0 && over.height > 0 && controlsOpacity > 0.5) {
        faults.add(
          'control ${c.name} (${c.rect}) lies over the picture ($picture) '
          'at opacity $controlsOpacity',
        );
      }
    }
  }
  // Text inside cover art and miniatures is part of the picture, not page
  // text: it scales with the cover and is excluded from the size floor.
  final coverText = <Element>{};
  for (final type in [GameCover, OrbitCover]) {
    for (final cover in find.byType(type).evaluate()) {
      coverText.addAll(
        find
            .descendant(
              of: find.byWidget(cover.widget),
              matching: find.byType(RichText),
            )
            .evaluate(),
      );
    }
  }
  for (final element in find.byType(RichText).evaluate()) {
    final paragraph = element.renderObject;
    final text = (element.widget as RichText).text.toPlainText();
    if (paragraph is! RenderParagraph) continue;
    if (paragraph.didExceedMaxLines && !mayCut.contains(text)) {
      faults.add('cut short: "$text"');
    }
    final smallest = <double>[];
    if (!coverText.contains(element)) {
      // What the text draws at, after the person's text size and any layout
      // floor, not the style's raw size.
      final scaler =
          MediaQuery.maybeTextScalerOf(element) ?? TextScaler.noScaling;
      (element.widget as RichText).text.visitChildren((span) {
        final s = span.style?.fontSize;
        final family = span.style?.fontFamily ?? '';
        if (span is! TextSpan) return true;
        if ((span.text ?? '').trim().isEmpty || s == null) return true;
        if (family.contains('Symbols') || family.contains('Icons')) return true;
        final drawn = scaler.scale(s);
        if (drawn < minText) smallest.add(drawn);
        return true;
      });
    }
    if (smallest.isNotEmpty) {
      faults.add(
        'text under $minText px: "${smallest.map((s) => s.toStringAsFixed(1)).toSet().join(', ')}" '
        'in "$text"',
      );
    }
    for (final box in covered) {
      final centre = paragraph.localToGlobal(
        paragraph.size.center(Offset.zero),
      );
      if (box.contains(centre)) {
        faults.add('hidden under a bar: "$text" at $centre inside $box');
      }
    }
  }
  return faults;
}
