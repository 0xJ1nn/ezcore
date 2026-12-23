// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:ezcore/theme/tokens.dart';
import 'package:ezcore/widgets/nav_slot.dart';
import 'package:ezcore/widgets/orbit_nav.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(Widget child) => MaterialApp(
  theme: Tokens.theme(),
  home: Scaffold(backgroundColor: Tokens.bg, body: child),
);

void main() {
  testWidgets('the bar keeps its five stops at every width', (tester) async {
    final handle = tester.ensureSemantics();
    for (final width in [320.0, 390.0, 700.0, 1024.0, 1440.0]) {
      await tester.pumpWidget(
        _host(
          Center(
            child: SizedBox(
              width: width,
              child: OrbitNav(
                page: 'library',
                onGo: (_) {},
                onAddGames: () {},
                placement: width < 700
                    ? OrbitNavPlacement.bottom
                    : OrbitNavPlacement.top,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final stop in orbitNavStops) {
        expect(
          find.bySemanticsLabel(RegExp('^${stop.label}')),
          findsOneWidget,
          reason: '${stop.label} at $width',
        );
      }
      expect(find.bySemanticsLabel(RegExp('^Add games')), findsOneWidget);
      expect(tester.takeException(), isNull, reason: '$width');
    }
    handle.dispose();
  });

  testWidgets('every stop is at least a 48 px target', (tester) async {
    final handle = tester.ensureSemantics();
    for (final size in const [
      Size(320, 568),
      Size(390, 844),
      Size(1280, 720),
    ]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(
          Align(
            alignment: Alignment.topCenter,
            child: OrbitNav(
              page: 'library',
              onGo: (_) {},
              onAddGames: () {},
              placement: size.width < 700
                  ? OrbitNavPlacement.bottom
                  : OrbitNavPlacement.top,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final stop in orbitNavStops) {
        final tab = find.byWidgetPredicate(
          (w) => w is OrbitNavTab && w.stop.id == stop.id,
        );
        expect(tab, findsOneWidget, reason: '${stop.label} $size');
        final box = tester.getSize(
          find
              .descendant(of: tab, matching: find.byType(GestureDetector))
              .first,
        );
        expect(
          box.width,
          greaterThanOrEqualTo(48),
          reason: '${stop.label} $size',
        );
        expect(
          box.height,
          greaterThanOrEqualTo(48),
          reason: '${stop.label} $size',
        );
      }
    }
    handle.dispose();
  });

  testWidgets('a stop switches the page', (tester) async {
    final handle = tester.ensureSemantics();
    String? went;
    await tester.pumpWidget(
      _host(
        OrbitNav(
          page: 'library',
          onGo: (id) => went = id,
          onAddGames: () {},
          placement: OrbitNavPlacement.top,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel(RegExp('^Settings')));
    expect(went, 'settings');
    handle.dispose();
  });

  testWidgets('the selected stop is announced as selected', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      _host(
        OrbitNav(
          page: 'capsule',
          onGo: (_) {},
          onAddGames: () {},
          placement: OrbitNavPlacement.top,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.bySemanticsLabel(RegExp('^Capsule'))),
      matchesSemantics(
        label: 'Capsule',
        isButton: true,
        hasSelectedState: true,
        isSelected: true,
        hasTapAction: true,
      ),
    );
    handle.dispose();
  });

  testWidgets('the BIOS dot is spoken only when a system needs a file', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      _host(
        OrbitNav(
          page: 'library',
          onGo: (_) {},
          onAddGames: () {},
          placement: OrbitNavPlacement.top,
          badge: true,
          badgeCount: 1,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Systems, one needs a file'), findsOneWidget);
    await tester.pumpWidget(
      _host(
        OrbitNav(
          page: 'library',
          onGo: (_) {},
          onAddGames: () {},
          placement: OrbitNavPlacement.top,
          badge: true,
          badgeCount: 2,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Systems, 2 need a file'), findsOneWidget);
    await tester.pumpWidget(
      _host(
        OrbitNav(
          page: 'library',
          onGo: (_) {},
          onAddGames: () {},
          placement: OrbitNavPlacement.top,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp('needs? a file')), findsNothing);
    handle.dispose();
  });
}
