// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The one bar at every window shape and text size: it never overflows, never
// overlaps the lockup, title or status, keeps 48 x 48 targets and draws every
// name whole.
import 'package:ezcore/brand/brand_mark.dart';
import 'package:ezcore/main.dart';
import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/screens/home_screen.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/state/input_mode.dart';
import 'package:ezcore/theme/accessibility.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:ezcore/widgets/library_header.dart';
import 'package:ezcore/widgets/nav_slot.dart';
import 'package:ezcore/widgets/cover_flow.dart';
import 'package:ezcore/widgets/game_dock.dart';
import 'package:ezcore/widgets/orbit_widgets.dart' show GameCover;
import 'package:ezcore/widgets/orbit_chrome.dart';
import 'package:ezcore/widgets/orbit_nav.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

const _sizes = <String, Size>{
  '320x568': Size(320, 568),
  '360x640': Size(360, 640),
  '390x844': Size(390, 844),
  '430x932': Size(430, 932),
  '568x320': Size(568, 320),
  '667x375': Size(667, 375),
  '844x390': Size(844, 390),
  '768x1024': Size(768, 1024),
  '820x1180': Size(820, 1180),
  '1024x768': Size(1024, 768),
  '1180x820': Size(1180, 820),
  '1280x800': Size(1280, 800),
  '1440x900': Size(1440, 900),
  '2560x1080': Size(2560, 1080),
};

final _game = GameEntry(
  id: 'g1',
  title: 'Deep Orbit',
  system: 'gc',
  filePath: '/games/deep.gcm',
  extension: 'gcm',
  coreId: 'powercube',
  fileSize: 15728640,
  lastPlayedMs: DateTime.now().millisecondsSinceEpoch,
);

Future<void> _pump(
  WidgetTester t,
  Size size, {
  double scale = 1,
  String? force,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  InputMode.shared.reset();
  if (force != null) InputMode.shared.setForced(force);
  addTearDown(InputMode.shared.reset);
  final state = AppState.ephemeral()
    ..loaded = true
    ..games = [_game];
  // Only the text size is overridden: the window size comes from the view,
  // so a resize (or a rotation) reaches the shell as it does on a device.
  await t.pumpWidget(
    AccessibilityScope(
      reducedMotion: ReducedMotion.system,
      textScale: 1,
      child: MaterialApp(
        theme: Tokens.theme(),
        debugShowCheckedModeBanner: false,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Shell(state: state),
      ),
    ),
  );
  await t.pump(const Duration(milliseconds: 600));
}

void main() {
  _smallestPhone();
  for (final entry in _sizes.entries) {
    for (final scale in const [1.0, 1.3, 2.0]) {
      testWidgets('the bar holds ${entry.key} at text $scale', (t) async {
        // The bar is what this test is about: at a large text size the 3D
        // cover's own top row (system name and year) overflows on main too,
        // which is not this bar's, so only errors from the bar's file fail.
        final errors = <String>[];
        final old = FlutterError.onError;
        FlutterError.onError = (details) => errors.add(details.toString());
        await _pump(t, entry.value, scale: scale);
        FlutterError.onError = old;
        while (t.takeException() != null) {}
        expect(
          errors.where((e) => e.contains('orbit_nav.dart')).toList(),
          isEmpty,
          reason: 'the bar overflows at ${entry.key} x$scale',
        );
        final bar = find.byType(OrbitNav);
        expect(bar, findsOneWidget, reason: entry.key);
        final rect = t.getRect(bar);

        // It stays inside the window.
        expect(rect.left, greaterThanOrEqualTo(0), reason: entry.key);
        expect(rect.top, greaterThanOrEqualTo(0), reason: entry.key);
        expect(rect.right, lessThanOrEqualTo(entry.value.width + 0.01));
        expect(rect.bottom, lessThanOrEqualTo(entry.value.height + 0.01));

        // Never an overlap with the lockup, the title or the status corner.
        for (final other in [
          find.byType(BrandLockup),
          find.byType(OrbitStatus),
          find.byType(BrandMark),
          find.byType(LibraryTitle),
        ]) {
          for (final element in other.evaluate()) {
            final box = t.getRect(find.byElementPredicate((e) => e == element));
            expect(
              rect.overlaps(box),
              isFalse,
              reason:
                  '${other.describeMatch(Plurality.one)} overlaps the bar '
                  'at ${entry.key}',
            );
          }
        }

        // 48 x 48 targets and whole names.
        for (final stop in orbitNavStops) {
          final tab = find.byWidgetPredicate(
            (w) => w is OrbitNavTab && w.stop.id == stop.id,
          );
          expect(tab, findsOneWidget, reason: '${stop.label} ${entry.key}');
          final target = t.getSize(
            find
                .descendant(of: tab, matching: find.byType(GestureDetector))
                .first,
          );
          expect(
            target.width,
            greaterThanOrEqualTo(48),
            reason: '${stop.label} width ${entry.key} x$scale',
          );
          expect(
            target.height,
            greaterThanOrEqualTo(48),
            reason: '${stop.label} height ${entry.key} x$scale',
          );
          for (final paragraph
              in find
                  .descendant(of: tab, matching: find.byType(RichText))
                  .evaluate()) {
            final rich = paragraph.widget as RichText;
            final render = paragraph.renderObject as RenderParagraph;
            expect(
              render.didExceedMaxLines,
              isFalse,
              reason: '${stop.label} name cut at ${entry.key} x$scale',
            );
            expect(rich.text.toPlainText(), stop.label);
          }
        }
      });
    }
  }

  testWidgets('the bar moves with the window and loses nothing', (t) async {
    await _pump(t, const Size(390, 844));
    expect(
      t.widget<OrbitNav>(find.byType(OrbitNav)).placement,
      OrbitNavPlacement.bottom,
    );
    final scrollable = find
        .descendant(
          of: find.byType(HomeScreen),
          matching: find.byType(Scrollable),
        )
        .first;
    await t.drag(scrollable, const Offset(0, -120));
    await t.pump(const Duration(milliseconds: 200));

    // Rotate: the bar moves to the left edge, the library is still there.
    t.view.physicalSize = const Size(844, 390);
    await t.pump(const Duration(milliseconds: 600));
    expect(t.takeException(), isNull);
    expect(
      t.widget<OrbitNav>(find.byType(OrbitNav)).placement,
      OrbitNavPlacement.side,
    );
    expect(find.byType(HomeScreen), findsOneWidget);
  });
}

/// At 320x568 on the 3D shelf the cover sits whole below the chips and the
/// one-line dock gives Resume the room beside More.
void _smallestPhone() {
  testWidgets('the smallest phone keeps the cover whole and Resume wide', (
    t,
  ) async {
    await _pump(t, const Size(320, 568));
    expect(t.takeException(), isNull);

    // 1. The front cover, with its frame and glow, is fully visible below
    //    the chip row and inside the shelf.
    // The front cover is the widest one, and its reflection is drawn below
    // it: of the widest boxes, the top one is the cover itself.
    final covers = find.descendant(
      of: find.byType(CoverFlow),
      matching: find.byType(GameCover),
    );
    final rects = [
      for (var i = 0; i < covers.evaluate().length; i++)
        t.getRect(covers.at(i)),
    ];
    final widest = rects.map((r) => r.width).reduce((a, b) => a > b ? a : b);
    final cover = rects
        .where((r) => r.width == widest)
        .reduce((a, b) => a.top < b.top ? a : b);
    // The frame and glow (a 2 px ring and 7 px halo) stay inside the shelf.
    expect(
      cover.top - 9,
      greaterThanOrEqualTo(t.getRect(find.byType(CoverFlow)).top),
      reason: 'the frame and glow are not cut by the shelf',
    );

    // 2. With no title in the dock, Resume fills the width beside More.
    final resume = t.getRect(
      find
          .descendant(
            of: find.byType(GameDock),
            matching: find.bySemanticsLabel(RegExp('^Resume')),
          )
          .first,
    );
    final more = t.getRect(
      find
          .descendant(
            of: find.byType(GameDock),
            matching: find.bySemanticsLabel('More options'),
          )
          .first,
    );
    final dock = t.getRect(find.byType(GameDock));
    expect(more.left - resume.right, lessThan(24), reason: 'no empty gap');
    expect(
      resume.left - dock.left,
      lessThan(30),
      reason: 'no empty gap left of Resume',
    );
    expect(
      resume.width,
      greaterThan(dock.width * 0.5),
      reason: 'Resume takes the room left beside More',
    );
  });
}
