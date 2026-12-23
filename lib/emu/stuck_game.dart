// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/// The core stopped answering, as a damaged game can make it do. Its thread
/// cannot be ended from outside, so the app leaves it alone and starts no
/// other game until it is opened again.
class StuckGameException implements Exception {
  const StuckGameException();

  @override
  String toString() =>
      'This game stopped responding. Close ezCORE and open it again before '
      'you play.';
}
