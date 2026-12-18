// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import '../models/memory_region.dart';

/// Width of one emulated value, in bytes.
enum MemoryWidth {
  byte(1, '8-bit'),
  word(2, '16-bit'),
  dword(4, '32-bit');

  const MemoryWidth(this.bytes, this.label);
  final int bytes;
  final String label;
}

/// What a scan looks for.
enum MemoryComparison {
  equal('Equal to', true),
  greater('Greater than', true),
  less('Less than', true),
  changed('Changed', false),
  unchanged('Unchanged', false);

  const MemoryComparison(this.label, this.needsValue);

  final String label;

  /// Whether the scan compares against a typed value. "Changed" and
  /// "unchanged" compare the new snapshot with the previous one instead.
  final bool needsValue;
}

/// One address whose value matched the scan.
class MemoryMatch {
  const MemoryMatch({
    required this.region,
    required this.address,
    required this.value,
  });

  /// Region label the address lives in ("WRAM", "Main RAM", ...).
  final String region;

  /// Console address of the value.
  final int address;

  /// The value read at [address] in the scan that produced the match.
  final int value;

  @override
  String toString() =>
      'MemoryMatch($region 0x${address.toRadixString(16)}, 0x${value.toRadixString(16)})';
}

/// A narrowing memory search over the core's published memory maps.
///
/// The first scan finds every address whose value matches; each later scan
/// narrows that set. "Changed" and "unchanged" compare a fresh snapshot with
/// the scan before it, which is how a player follows a value they can see on
/// screen (lives, gold, a timer) to its address without knowing it.
///
/// Values are little-endian, which every system ezCORE runs uses. Addresses
/// are stepped by the chosen width, so a 32-bit search finds values at the
/// addresses 32-bit writes can reach.
class MemorySearchSession {
  MemorySearchSession({this.maxMatches = 200});

  /// Upper bound on reported matches. A first scan of a large RAM region can
  /// match hundreds of thousands of addresses and the panel cannot show them
  /// all; the player narrows instead. [truncated] says when the cap was hit.
  final int maxMatches;

  List<MemoryMatch> _matches = const [];
  bool _scanned = false;
  bool _truncated = false;

  /// True once a scan has stored a snapshot to compare against.
  bool get hasBaseline => _scanned;

  /// Matches of the last scan, in region and address order.
  List<MemoryMatch> get matches => List.unmodifiable(_matches);

  /// True when the last scan stopped at [maxMatches] with more addresses
  /// still matching. Reported, never silently dropped.
  bool get truncated => _truncated;

  /// Scans [snapshot]. A first scan needs a value comparison; a later scan
  /// accepts every comparison and narrows the earlier matches.
  ///
  /// Throws [ArgumentError] when the comparison cannot be answered: no value
  /// for equal/greater/less, or changed/unchanged before any scan.
  List<MemoryMatch> scan(
    List<MemoryRegion> snapshot, {
    required MemoryWidth width,
    required MemoryComparison comparison,
    int? value,
  }) {
    if (comparison.needsValue && value == null) {
      throw ArgumentError.value(
        comparison.name,
        'comparison',
        'needs a value to compare with',
      );
    }
    if (!comparison.needsValue && !_scanned) {
      throw ArgumentError.value(
        comparison.name,
        'comparison',
        'needs an earlier scan to compare with',
      );
    }
    final typed = comparison.needsValue ? value! : 0;
    final found = <MemoryMatch>[];
    var truncated = false;

    if (!_scanned) {
      for (final region in snapshot) {
        for (
          var offset = 0;
          offset + width.bytes <= region.length;
          offset += width.bytes
        ) {
          final at = readValue(region, offset, width);
          if (!_accept(at, typed, comparison, null)) continue;
          if (found.length >= maxMatches) {
            truncated = true;
            break;
          }
          found.add(
            MemoryMatch(
              region: region.name,
              address: region.start + offset,
              value: at,
            ),
          );
        }
        if (truncated) break;
      }
    } else {
      for (final match in _matches) {
        final owner = _regionFor(snapshot, match);
        if (owner == null) continue;
        final offset = match.address - owner.start;
        if (offset + width.bytes > owner.length) continue;
        final at = readValue(owner, offset, width);
        if (!_accept(at, typed, comparison, match.value)) continue;
        if (found.length >= maxMatches) {
          truncated = true;
          break;
        }
        found.add(
          MemoryMatch(region: owner.name, address: match.address, value: at),
        );
      }
    }

    _scanned = true;
    _matches = found;
    _truncated = truncated;
    return matches;
  }

  /// Drops the baseline and every match: the next scan is a first scan again.
  void clear() {
    _scanned = false;
    _matches = const [];
    _truncated = false;
  }

  /// The region of [snapshot] that still holds [match]'s address, or null
  /// when the core stopped publishing it (a different address space after a
  /// reset must not be compared with the old one).
  static MemoryRegion? _regionFor(
    List<MemoryRegion> snapshot,
    MemoryMatch match,
  ) {
    for (final region in snapshot) {
      if (region.name != match.region) continue;
      if (region.holds(match.address, 1)) return region;
    }
    return null;
  }

  bool _accept(int at, int typed, MemoryComparison comparison, int? previous) {
    switch (comparison) {
      case MemoryComparison.equal:
        return at == typed;
      case MemoryComparison.greater:
        return at > typed;
      case MemoryComparison.less:
        return at < typed;
      case MemoryComparison.changed:
        return previous != null && at != previous;
      case MemoryComparison.unchanged:
        return previous != null && at == previous;
    }
  }

  /// Little-endian value of [width] at [offset] in [region].
  static int readValue(MemoryRegion region, int offset, MemoryWidth width) {
    final bytes = region.bytes;
    var out = 0;
    for (var i = width.bytes - 1; i >= 0; i--) {
      out = (out << 8) | bytes[offset + i];
    }
    return out;
  }
}
