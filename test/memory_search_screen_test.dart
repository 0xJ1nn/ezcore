// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:typed_data';

import 'package:ezcore/models/memory_region.dart';
import 'package:ezcore/screens/memory_search_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

MemoryRegion _wram(List<int> bytes) => MemoryRegion(
  name: 'WRAM',
  start: 0x03000000,
  bytes: Uint8List.fromList(bytes),
);

class _Host {
  _Host({required this.snapshot, this.paused = true});
  List<MemoryRegion>? snapshot;
  bool paused;
  final saved = <(String, String)>[];

  MemorySearchHost get host => MemorySearchHost(
    capture: () async => snapshot,
    setPaused: (value) async => paused = value,
    isPaused: () => paused,
  );
}

Future<_Host> _pump(
  WidgetTester tester, {
  List<MemoryRegion>? snapshot,
  bool readable = true,
  bool paused = true,
  List<String> families = const ['nds_actionreplay'],
}) async {
  final harness = _Host(
    snapshot: readable
        ? (snapshot ?? [_wram([0x42, 0, 0, 0, 0x41, 0, 0, 0])])
        : null,
    paused: paused,
  );
  await tester.pumpWidget(
    MaterialApp(
      home: MemorySearchScreen(
        host: harness.host,
        gameTitle: 'Lanterns of Vell',
        families: families,
        onSave: (code, label) async => harness.saved.add((code, label)),
      ),
    ),
  );
  return harness;
}

Future<void> _scan(WidgetTester tester, String value) async {
  await tester.enterText(find.byKey(const Key('memory-value')), value);
  await tester.tap(find.byKey(const Key('memory-scan')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a scan finds the address and saving it builds a code', (
    tester,
  ) async {
    final harness = await _pump(tester);
    await _scan(tester, '42');
    expect(
      find.text('1 match.'),
      findsOneWidget,
      reason: 'the message reports the narrowed count',
    );
    final add = find.byKey(const Key('memory-add-50331648'));
    expect(add, findsOneWidget);
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(harness.saved, [('03000000 00000042', 'Found at 03000000')]);
  });

  testWidgets('a scan pauses a running session first', (tester) async {
    final harness = await _pump(tester, paused: false);
    await _scan(tester, '42');
    expect(harness.paused, isTrue, reason: 'memory is read between frames');
  });

  testWidgets('the pause button resumes the game', (tester) async {
    final harness = await _pump(tester);
    await tester.tap(find.byKey(const Key('memory-pause')));
    await tester.pumpAndSettle();
    expect(harness.paused, isFalse);
  });

  testWidgets('a core without memory maps says so', (tester) async {
    await _pump(tester, snapshot: const []);
    await _scan(tester, '42');
    expect(find.textContaining('publishes no memory map'), findsOneWidget);
  });

  testWidgets('crash containment explains why memory cannot be read', (
    tester,
  ) async {
    await _pump(tester, readable: false);
    await _scan(tester, '42');
    expect(find.textContaining('own process'), findsOneWidget);
  });

  testWidgets('a non-numeric value is refused before reading memory', (
    tester,
  ) async {
    await _pump(tester);
    await _scan(tester, 'zz');
    expect(find.textContaining('Enter the value in hex'), findsOneWidget);
    expect(find.byKey(const Key('memory-results')), findsNothing);
  });

  testWidgets('an encrypted core offers the address and value only', (
    tester,
  ) async {
    final harness = await _pump(tester, families: const ['nes_gamegenie']);
    await _scan(tester, '42');
    await tester.tap(find.byKey(const Key('memory-add-50331648')));
    await tester.pumpAndSettle();
    expect(harness.saved, isEmpty);
    expect(find.textContaining('encrypted cheat format'), findsOneWidget);
  });
}
