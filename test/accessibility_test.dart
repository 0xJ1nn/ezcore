// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:ezcore/theme/accessibility.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(() => MotionPreference.shared.reset());
  tearDown(() => MotionPreference.shared.reset());

  test(
    'missing and legacy reduce-motion values normalise without new states',
    () {
      expect(normalizeReducedMotion(null), ReducedMotion.system);
      expect(normalizeReducedMotion('legacy'), ReducedMotion.system);
      expect(normalizeReducedMotion(true), ReducedMotion.on);
      expect(normalizeReducedMotion(false), ReducedMotion.off);
      expect(normalizeReducedMotion('on'), ReducedMotion.on);
      expect(normalizeReducedMotion('Off'), ReducedMotion.off);

      expect(reducedMotionToken(ReducedMotion.system), isNull);
      expect(reducedMotionToken(ReducedMotion.on), isTrue);
      expect(reducedMotionToken(ReducedMotion.off), isFalse);
    },
  );

  test('Follow system defers to the OS; On and Off override it', () {
    expect(ReducedMotion.system.resolve(true), isTrue);
    expect(ReducedMotion.system.resolve(false), isFalse);
    expect(ReducedMotion.on.resolve(false), isTrue);
    expect(ReducedMotion.off.resolve(true), isFalse);
    expect(
      [
        ReducedMotion.system,
        ReducedMotion.on,
        ReducedMotion.off,
      ].map((state) => state.next),
      [ReducedMotion.on, ReducedMotion.off, ReducedMotion.system],
    );
  });

  test('the switch walks all three states back to Follow system', () {
    var value = ReducedMotion.system;
    final visited = <ReducedMotion>[value];
    for (var i = 0; i < 3; i++) {
      value = value.next;
      visited.add(value);
    }
    expect(visited, [
      ReducedMotion.system,
      ReducedMotion.on,
      ReducedMotion.off,
      ReducedMotion.system,
    ]);
    expect(reducedMotionToken(value), isNull);
  });

  test('text scale only accepts 100, 115 and 130', () {
    expect(textScaleOptions, [100, 115, 130]);
    expect(normalizeTextScale(115), 115);
    expect(normalizeTextScale('130'), 130);
    expect(normalizeTextScale(140), 100);
    expect(normalizeTextScale(null), 100);
  });

  test('the motion preference swaps Tokens durations and curves', () {
    MotionPreference.shared.set(ReducedMotion.off);
    expect(Tokens.fastDur, Tokens.fullFastDur);
    expect(Tokens.baseDur, Tokens.fullBaseDur);
    expect(Tokens.ambientDur, Tokens.fullAmbientDur);
    expect(Tokens.sceneDur, Tokens.fullSceneDur);
    expect(Tokens.ease, Tokens.fullEase);

    MotionPreference.shared.set(ReducedMotion.on);
    expect(Tokens.fastDur, Duration.zero);
    expect(Tokens.baseDur, Tokens.reducedFadeDur);
    expect(Tokens.moveDur, Tokens.reducedFadeDur);
    expect(Tokens.ambientDur, Tokens.reducedFadeDur);
    expect(Tokens.easeDur, Tokens.ambientDur);
    expect(Tokens.sceneDur, Duration.zero);
    expect(Tokens.ease.transform(0.5), closeTo(0.5, 0.001));
  });

  testWidgets('the accessibility scope writes both MediaQuery settings', (
    tester,
  ) async {
    late MediaQueryData seen;
    await tester.pumpWidget(
      MaterialApp(
        home: AccessibilityScope(
          reducedMotion: ReducedMotion.on,
          textScale: 1.3,
          child: Builder(
            builder: (context) {
              seen = MediaQuery.of(context);
              return const SizedBox();
            },
          ),
        ),
      ),
    );

    expect(seen.disableAnimations, isTrue);
    expect(seen.textScaler.scale(100), 130);

    await tester.pumpWidget(
      MaterialApp(
        home: AccessibilityScope(
          reducedMotion: ReducedMotion.system,
          textScale: 1.0,
          child: Builder(
            builder: (context) {
              seen = MediaQuery.of(context);
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    expect(seen.disableAnimations, isFalse);
    expect(seen.textScaler.scale(100), 100);
  });

  group('the OS text scale and the in-app choice combine', () {
    // A stand-in for Android 14's non-linear curve: small text grows more
    // than large text, so a linear check could not tell the two apart.
    final curve = _CurveTextScaler();

    Future<TextScaler> scalerWith(
      WidgetTester tester, {
      required TextScaler system,
      required double inApp,
    }) async {
      late TextScaler seen;
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(textScaler: system),
          child: MaterialApp(
            home: AccessibilityScope(
              reducedMotion: ReducedMotion.system,
              textScale: inApp,
              child: Builder(
                builder: (context) {
                  seen = MediaQuery.of(context).textScaler;
                  return const SizedBox();
                },
              ),
            ),
          ),
        ),
      );
      return seen;
    }

    testWidgets('the system scale alone is kept at 100%', (tester) async {
      final seen = await scalerWith(tester, system: curve, inApp: 1.0);
      expect(seen, same(curve));
    });

    testWidgets('the in-app choice multiplies the system result', (
      tester,
    ) async {
      final seen = await scalerWith(tester, system: curve, inApp: 1.3);
      for (final size in [12.0, 16.0, 24.0, 40.0]) {
        expect(
          seen.scale(size),
          closeTo(curve.scale(size) * 1.3, 0.001),
          reason: '$size',
        );
      }
    });

    testWidgets('the non-linear shape survives the combination', (
      tester,
    ) async {
      final seen = await scalerWith(tester, system: curve, inApp: 1.15);
      // The curve flattens as the size grows; a linear scaler could not.
      final smallGain = seen.scale(12) / 12;
      final largeGain = seen.scale(48) / 48;
      expect(smallGain, greaterThan(largeGain));
      expect(seen.scale(24), closeTo(curve.scale(24) * 1.15, 0.001));
    });

    testWidgets('the total stops at 2.0', (tester) async {
      final seen = await scalerWith(tester, system: curve, inApp: 1.3);
      for (final size in [12.0, 24.0, 60.0]) {
        expect(seen.scale(size), lessThanOrEqualTo(2.0 * size + 0.001));
      }
      // The small end is under the cap, so the curve is still doing work.
      expect(seen.scale(12), lessThan(24));
      expect(seen.scale(12), closeTo(curve.scale(12) * 1.3, 0.001));
      // 1.8 × 1.3 = 2.34 before the cap: every size lands on exactly 2.0.
      final capped = await scalerWith(
        tester,
        system: const TextScaler.linear(1.8),
        inApp: 1.3,
      );
      for (final size in [12.0, 24.0, 100.0]) {
        expect(capped.scale(size), closeTo(2.0 * size, 0.001));
      }
    });

    testWidgets('a linear system scale composes exactly', (tester) async {
      final seen = await scalerWith(
        tester,
        system: const TextScaler.linear(1.5),
        inApp: 1.15,
      );
      expect(seen.scale(20), closeTo(20 * 1.5 * 1.15, 0.001));
    });
  });
}

/// A non-linear scaler shaped like Android's: +40% at 12 px, tapering to
/// +15% at 48 px and flat beyond.
class _CurveTextScaler extends TextScaler {
  const _CurveTextScaler();

  @override
  double scale(double fontSize) {
    final gain = 0.4 - 0.25 * ((fontSize - 12) / 36).clamp(0.0, 1.0);
    return fontSize * (1 + gain);
  }

  @override
  double get textScaleFactor => 1.4;

  @override
  bool operator ==(Object other) => other is _CurveTextScaler;

  @override
  int get hashCode => 0;
}
