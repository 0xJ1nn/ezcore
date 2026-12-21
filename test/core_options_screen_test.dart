// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The core options screen shows what the core declares and hides what the
// core hides. A core that hides an option by context (a renderer choice that
// only matters for another backend) must not have it offered, while its
// saved value is kept for when the core shows it again.
import 'package:ezcore/screens/core_options_screen.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _options = [
  CoreOptionEntry(
    key: 'renderer',
    defaultValue: 'software',
    value: 'software',
  ),
  CoreOptionEntry(
    key: 'internal_resolution',
    defaultValue: '1x',
    value: '1x',
    visible: false,
  ),
  CoreOptionEntry(key: 'frameskip', defaultValue: 'off', value: 'off'),
];

Future<AppState> _pump(WidgetTester tester, {String? gameId}) async {
  final state = AppState.ephemeral();
  addTearDown(state.dispose);
  await state.setCoreOptionOverride('demo', 'internal_resolution', '2x');
  tester.view.physicalSize = const Size(800, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: Tokens.theme(),
      home: Scaffold(
        body: CoreOptionsSheet(
          state: state,
          coreId: 'demo',
          gameId: gameId,
          options: _options,
        ),
      ),
    ),
  );
  await tester.pump();
  return state;
}

void main() {
  testWidgets('a visible option is listed with its values', (tester) async {
    await _pump(tester);
    expect(find.text('renderer'), findsOneWidget);
    expect(find.text('frameskip'), findsOneWidget);
    // The default is always offered, even when the current value differs.
    expect(find.text('software'), findsWidgets);
  });

  testWidgets('an option the core hides is not offered', (tester) async {
    await _pump(tester);
    expect(find.text('internal resolution'), findsNothing);
    expect(find.text('2x'), findsNothing);
    expect(find.text('1x'), findsNothing);
  });

  testWidgets('the hidden option keeps its saved value', (tester) async {
    final state = await _pump(tester);
    expect(state.coreOptionsFor(coreId: 'demo', gameId: 'g'), {
      'internal_resolution': '2x',
    });
  });

  testWidgets('choosing a value saves it for the core', (tester) async {
    final state = await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('option-chip-frameskip-off')));
    await tester.pumpAndSettle();
    expect(state.coreOptionsFor(coreId: 'demo', gameId: 'g'), {
      'internal_resolution': '2x',
      'frameskip': 'off',
    });
  });

  testWidgets('with a game, a choice saves for that game only', (tester) async {
    final state = await _pump(tester, gameId: 'g');
    await tester.tap(find.byKey(const ValueKey('option-chip-frameskip-off')));
    await tester.pumpAndSettle();
    expect(state.coreOptionsFor(coreId: 'demo', gameId: 'g'), {
      'internal_resolution': '2x',
      'frameskip': 'off',
    });
    expect(state.coreOptionsFor(coreId: 'demo', gameId: 'other'), {
      'internal_resolution': '2x',
    });
  });

  testWidgets('reset clears the saved choices', (tester) async {
    final state = await _pump(tester);
    await tester.tap(find.text('Reset to the core defaults'));
    await tester.pumpAndSettle();
    expect(state.coreOptionsFor(coreId: 'demo', gameId: 'g'), isEmpty);
  });

  testWidgets('with no live core, only saved choices are named', (
    tester,
  ) async {
    final state = AppState.ephemeral();
    addTearDown(state.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: CoreOptionsSheet(state: state, coreId: 'demo'),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('Start a game'), findsOneWidget);
    expect(find.text('Reset to the core defaults'), findsNothing);
  });

  testWidgets('a core with no options says so instead of an empty list', (
    tester,
  ) async {
    final state = AppState.ephemeral();
    addTearDown(state.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: CoreOptionsSheet(
            state: state,
            coreId: 'demo',
            options: const [],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('This core declares no options.'), findsOneWidget);
  });
}
