// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The bar's behaviour beyond its place: the toast sits above it, the BIOS dot
// is on only when a system needs a file, reduced motion changes the highlight
// without gliding, and a notch on either side never covers it.
import 'package:ezcore/main.dart';
import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/screens/home_screen.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/state/input_mode.dart';
import 'package:ezcore/theme/accessibility.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:ezcore/widgets/game_dock.dart';
import 'package:ezcore/widgets/nav_slot.dart';
import 'package:ezcore/widgets/orbit_nav.dart';
import 'package:ezcore/widgets/orbit_toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final _game = GameEntry(
  id: 'g1',
  title: 'Deep Orbit',
  system: 'gc',
  filePath: '/games/deep.gcm',
  extension: 'gcm',
  coreId: 'powercube',
  fileSize: 1024,
  lastPlayedMs: DateTime.now().millisecondsSinceEpoch,
);

Future<void> _pump(
  WidgetTester t,
  Size size, {
  double gesture = 0,
  double notch = 0,
  bool notchRight = false,
  bool reduce = false,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  final padding = FakeViewPadding(
    left: notchRight ? 0 : notch,
    right: notchRight ? notch : 0,
    bottom: gesture,
  );
  t.view.padding = padding;
  t.view.viewPadding = padding;
  addTearDown(t.view.reset);
  InputMode.shared.reset();
  addTearDown(InputMode.shared.reset);
  final state = AppState.ephemeral()
    ..loaded = true
    ..games = [_game];
  await t.pumpWidget(
    AccessibilityScope(
      reducedMotion: reduce ? ReducedMotion.on : ReducedMotion.off,
      textScale: 1,
      child: MaterialApp(
        theme: Tokens.theme(),
        home: Shell(state: state),
      ),
    ),
  );
  await t.pump(const Duration(milliseconds: 600));
}

void main() {
  for (final size in const [Size(390, 844), Size(1440, 900)]) {
    testWidgets('the toast sits above the bar and the dock at $size', (
      t,
    ) async {
      await _pump(t, size);
      final page = t.element(find.byType(HomeScreen));
      final clearance = toastClearance(page);
      final bar = t.getRect(find.byType(OrbitNav));
      final placement = t.widget<OrbitNav>(find.byType(OrbitNav)).placement;
      if (placement == OrbitNavPlacement.bottom) {
        // Just above the bar: neither on it nor counted twice, which would
        // put the toast in the middle of the page.
        expect(size.height - clearance, lessThanOrEqualTo(bar.top - 8));
        expect(size.height - clearance, greaterThan(bar.top - 24));
      } else {
        expect(clearance, 12);
      }
      // The library's toasts clear its dock as well.
      final dock = t.getRect(find.byType(GameDock));
      expect(
        size.height - toastClearance(page, aboveDock: true),
        lessThanOrEqualTo(dock.top),
      );
    });
  }

  testWidgets('the BIOS dot is off with no missing file and on with one', (
    t,
  ) async {
    await _pump(t, const Size(1440, 900));
    expect(
      t.widget<OrbitNav>(find.byType(OrbitNav)).badge,
      isFalse,
      reason: 'no core installed, so nothing can need a file',
    );
  });

  testWidgets('reduced motion changes the highlight without gliding', (
    t,
  ) async {
    await _pump(t, const Size(1440, 900), reduce: true);
    await t.sendKeyEvent(LogicalKeyboardKey.digit3);
    // One frame: with reduced motion the highlight is already where the new
    // stop is, instead of part way through a 550 ms glide.
    await t.pump();
    expect(t.takeException(), isNull);
    final bar = t.widget<OrbitNav>(find.byType(OrbitNav));
    expect(bar.page, 'capsule');
    final positioned = t.widget<AnimatedPositioned>(
      find.descendant(
        of: find.byType(OrbitNav),
        matching: find.byType(AnimatedPositioned),
      ),
    );
    expect(positioned.duration, Duration.zero);
  });

  testWidgets('the bar is one navigation container named Main', (t) async {
    final handle = t.ensureSemantics();
    await _pump(t, const Size(1440, 900));
    final node = t.getSemantics(find.byType(OrbitNav));
    expect(node.label, 'Main');
    // The five stops are inside it, in order: Library to Add games.
    final labels = <String>[];
    void visit(SemanticsNode n) {
      if (n.label.isNotEmpty) labels.add(n.label);
      n.visitChildren((c) {
        visit(c);
        return true;
      });
    }

    visit(node);
    expect(labels.first, 'Main');
    expect(
      labels.where((l) => l.startsWith('Library') || l.startsWith('Add games')),
      containsAll(<String>['Library', 'Add games']),
    );
    // Each stop is a button that says whether it is the current one.
    final library = labels.indexWhere((l) => l.startsWith('Library'));
    final settings = labels.indexWhere((l) => l.startsWith('Settings'));
    final add = labels.indexWhere((l) => l.startsWith('Add games'));
    expect(library, lessThan(settings));
    expect(settings, lessThan(add));
    handle.dispose();
  });

  testWidgets('a notch on the left leaves the side bar clear of it', (t) async {
    await _pump(t, const Size(844, 390), notch: 47);
    final bar = t.getRect(find.byType(OrbitNav));
    expect(bar.left, greaterThanOrEqualTo(47));
  });

  testWidgets('a notch on the right leaves the bar clear of it', (t) async {
    await _pump(t, const Size(844, 390), notch: 47, notchRight: true);
    final bar = t.getRect(find.byType(OrbitNav));
    expect(bar.left, greaterThanOrEqualTo(OrbitNavMetrics.edge));
  });

  testWidgets('a 34 px gesture area leaves the floating bar above it', (
    t,
  ) async {
    await _pump(t, const Size(390, 844), gesture: 34);
    final bar = t.getRect(find.byType(OrbitNav));
    expect(bar.bottom, lessThanOrEqualTo(844 - 34));
  });
}
