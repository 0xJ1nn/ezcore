// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';

/// Collects rows as a scan produces them and hands them out at most once per
/// [interval], plus one last time when the scan ends.
///
/// A folder of thousands of files would otherwise repaint the page once per
/// file. Rows are appended to one list, and each delivery gets a copy, so a
/// reader can keep what it was given while the scan goes on.
class LiveBatch<T> {
  LiveBatch({required this.interval, required this.onFlush});

  /// The shortest time between two deliveries.
  final Duration interval;

  /// Called with everything collected so far, at most once per [interval].
  final void Function(List<T> rows) onFlush;

  final List<T> _rows = [];
  Timer? _timer;

  /// Rows arrived since the last delivery.
  bool _pending = false;

  /// Adds one row; the first row of an interval starts its timer.
  void add(T row) {
    _rows.add(row);
    _pending = true;
    _timer ??= Timer(interval, _flush);
  }

  /// Delivers whatever is left and stops. The last rows of a scan are never
  /// dropped for arriving inside an interval.
  void close() {
    _timer?.cancel();
    _timer = null;
    _flush();
  }

  void _flush() {
    _timer = null;
    if (!_pending) return;
    _pending = false;
    onFlush(List<T>.of(_rows));
  }
}
