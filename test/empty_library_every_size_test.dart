// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The empty library inside the shell: its two actions must stay above the
// phone command bar, at every text size.
import 'package:ezcore/main.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/state/input_mode.dart';
import 'package:ezcore/theme/accessibility.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:ezcore/widgets/empty_library.dart';
import 'package:ezcore/widgets/orbit_widgets.dart' show OrbitBottomNav;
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

        // Every action stays in view and clear of the bottom bar (when the
        // window has one).
        final bar = find.byType(OrbitBottomNav);
        final barTop = bar.evaluate().isEmpty
            ? size.height
            : tester.getRect(bar).top;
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
        }
        final faults = await screenFaults(tester);
        expect(faults, isEmpty, reason: faults.join('\n'));
      });
    }
  }
}
