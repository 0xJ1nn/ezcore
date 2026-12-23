// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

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
/// under 48 px or without a name, and text cut short that [mayCut] does not
/// allow. Empty means usable.
Future<List<String>> screenFaults(
  WidgetTester tester, {
  Set<String> mayCut = const {},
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
  for (final element in find.byType(RichText).evaluate()) {
    final paragraph = element.renderObject;
    final text = (element.widget as RichText).text.toPlainText();
    if (paragraph is RenderParagraph &&
        paragraph.didExceedMaxLines &&
        !mayCut.contains(text)) {
      faults.add('cut short: "$text"');
    }
  }
  return faults;
}
