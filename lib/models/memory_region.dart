// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:typed_data';

/// One region of the running core's memory at the moment it was captured.
///
/// Regions come from RETRO_ENVIRONMENT_SET_MEMORY_MAPS, the only interface
/// that also publishes the console address a region starts at. That address
/// is what turns a value found by a search into a code.
class MemoryRegion {
  const MemoryRegion({
    required this.name,
    required this.start,
    required this.bytes,
  });

  /// The core's address-space label ("WRAM", "Main RAM", ...). Empty names
  /// are replaced with "RAM" by the reader.
  final String name;

  /// Console address of [bytes] offset zero.
  final int start;

  /// A snapshot of the region: later scans compare against these bytes, so
  /// the region never aliases core memory after capture.
  final Uint8List bytes;

  int get length => bytes.length;

  /// Console address one past the last byte.
  int get end => start + bytes.length;

  /// Whether [address, address + width) lies inside this region.
  bool holds(int address, int width) =>
      address >= start && address + width <= end;
}
