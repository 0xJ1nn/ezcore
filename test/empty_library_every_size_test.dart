// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The empty library inside the shell: its two actions must stay above the
// phone command bar, at every text size.
import 'package:ezcore/main.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/state/input_mode.dart';
import 'package:ezcore/theme/accessibility.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:ezcore/widgets/empty_library.dart';
import 'package:ezcore/widgets/nav_slot.dart';
import 'package:ezcore/widgets/orbit_nav.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'font_loading.dart';
import 'screen_checks.dart';

void main() {
  setUpAll(loadBundledFonts);

  for (final (name, size) in const [
    ('phone', Size(390, 844)),
    ('small phone', Size(320, 568)),
    ('sideways phone', Size(844, 390)),
  ]) {
    for (final scale in screenTextScales) {
      testWidgets('empty library is usable: $name at text $scale', (
        tester,
      ) async {
        useScreen(tester, size);
        InputMode.shared.reset();
        addTearDown(InputMode.shared.reset);
        final state = AppState.ephemeral()
          ..loaded = true
          ..games = [];
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(
              size: size,
              textScaler: TextScaler.linear(scale),
            ),
            child: AccessibilityScope(
              reducedMotion: ReducedMotion.system,
              textScale: 1,
              child: MaterialApp(
                theme: Tokens.theme(),
                home: Shell(state: state),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 600));

        // Every action stays in view and clear of the bar. The bar floats at
        // the bottom on a tall window, stands at the left edge on a short
        // one and sits in the top row on a wide one; what matters for an
        // action is the edge it can collide with.
        final bar = find.byType(OrbitNav);
        final placement = bar.evaluate().isEmpty
            ? OrbitNavPlacement.top
            : tester.widget<OrbitNav>(bar).placement;
        final barRect = bar.evaluate().isEmpty ? null : tester.getRect(bar);
        final barTop = placement == OrbitNavPlacement.bottom
            ? barRect!.top
            : size.height;
        final barLeft = placement == OrbitNavPlacement.side
            ? barRect!.right
            : 0.0;
        final scroll = find.descendant(
          of: find.byType(EmptyLibrary),
          matching: find.byType(Scrollable),
        );
        for (final label in ['Add games', 'Open Systems']) {
          final finder = find.text(label);
          expect(finder, findsOneWidget, reason: label);
          // A short window scrolls: bring the action into view the way a
          // finger would, then it must sit above the bar.
          await tester.scrollUntilVisible(finder, 80, scrollable: scroll.first);
          await tester.pump();
          final rect = tester.getRect(finder);
          expect(rect.bottom, lessThanOrEqualTo(barTop), reason: label);
          expect(rect.left, greaterThanOrEqualTo(barLeft), reason: label);
        }
        final faults = await screenFaults(tester);
        expect(faults, isEmpty, reason: faults.join('\n'));
      });
    }
  }
}
