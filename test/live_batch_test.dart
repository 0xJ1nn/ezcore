// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter_test/flutter_test.dart';

import 'package:ezcore/services/live_batch.dart';

/// The scan's counter follows the files without repainting the page once per
/// file: one delivery per interval, and every row in the end.
void main() {
  testWidgets('3000 rows make at most ten deliveries per second, and all arrive',
      (tester) async {
    final delivered = <int>[];
    final batch = LiveBatch<int>(
      interval: const Duration(milliseconds: 100),
      onFlush: (rows) => delivered.add(rows.length),
    );
    // One row every millisecond: three seconds of a busy folder.
    for (var i = 0; i < 3000; i++) {
      batch.add(i);
      await tester.pump(const Duration(milliseconds: 1));
    }
    batch.close();

    // Three seconds of fake time allow at most ten deliveries per second.
    expect(delivered.length, lessThanOrEqualTo(31));
    // The final count the counter shows is every row.
    expect(delivered.last, 3000);
    for (var i = 1; i < delivered.length; i++) {
      expect(delivered[i], greaterThan(delivered[i - 1]));
    }
  });

  testWidgets('a slow stream delivers each row once, promptly', (tester) async {
    final delivered = <int>[];
    final batch = LiveBatch<int>(
      interval: const Duration(milliseconds: 100),
      onFlush: (rows) => delivered.add(rows.length),
    );
    for (var i = 0; i < 5; i++) {
      batch.add(i);
      await tester.pump(const Duration(milliseconds: 200));
    }
    batch.close();
    expect(delivered, [1, 2, 3, 4, 5]);
  });

  testWidgets('the last rows inside an interval are not dropped',
      (tester) async {
    final delivered = <List<int>>[];
    final batch = LiveBatch<int>(
      interval: const Duration(milliseconds: 100),
      onFlush: delivered.add,
    );
    batch.add(1);
    await tester.pump(const Duration(milliseconds: 100));
    batch.add(2);
    batch.add(3);
    batch.close();
    expect(delivered, [
      [1],
      [1, 2, 3],
    ]);
  });
}
