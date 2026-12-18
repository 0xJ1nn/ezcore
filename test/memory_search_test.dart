// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:typed_data';

import 'package:ezcore/models/memory_region.dart';
import 'package:ezcore/services/memory_search.dart';
import 'package:flutter_test/flutter_test.dart';

MemoryRegion region({
  String name = 'WRAM',
  int start = 0x03000000,
  List<int> bytes = const [],
}) => MemoryRegion(name: name, start: start, bytes: Uint8List.fromList(bytes));

void main() {
  test('a first scan reports every address holding the typed value', () {
    final search = MemorySearchSession();
    final found = search.scan(
      [
        region(bytes: [1, 9, 2, 9, 9, 0]),
      ],
      width: MemoryWidth.byte,
      comparison: MemoryComparison.equal,
      value: 9,
    );
    expect(
      [for (final m in found) m.address],
      [0x03000001, 0x03000003, 0x03000004],
    );
    expect(found.first.region, 'WRAM');
    expect(found.first.value, 9);
  });

  test('greater and less compare against the typed value', () {
    final snapshot = [
      region(bytes: [4, 10, 200]),
    ];
    final greater = MemorySearchSession().scan(
      snapshot,
      width: MemoryWidth.byte,
      comparison: MemoryComparison.greater,
      value: 9,
    );
    expect([for (final m in greater) m.address], [0x03000001, 0x03000002]);
    final less = MemorySearchSession().scan(
      snapshot,
      width: MemoryWidth.byte,
      comparison: MemoryComparison.less,
      value: 5,
    );
    expect([for (final m in less) m.address], [0x03000000]);
  });

  test('values are little-endian at every width', () {
    final snapshot = [
      region(bytes: [0x78, 0x56, 0x34, 0x12, 0x00, 0x00]),
    ];
    final dword = MemorySearchSession().scan(
      snapshot,
      width: MemoryWidth.dword,
      comparison: MemoryComparison.equal,
      value: 0x12345678,
    );
    expect(dword.single.value, 0x12345678);
    expect(dword.single.address, 0x03000000);
    final word = MemorySearchSession().scan(
      snapshot,
      width: MemoryWidth.word,
      comparison: MemoryComparison.equal,
      value: 0x5678,
    );
    expect(word.single.address, 0x03000000);
  });

  test('changed narrows the earlier matches to values that moved', () {
    final search = MemorySearchSession();
    search.scan(
      [
        region(bytes: [5, 5, 9]),
      ],
      width: MemoryWidth.byte,
      comparison: MemoryComparison.equal,
      value: 5,
    );
    final changed = search.scan(
      [
        region(bytes: [5, 6, 9]),
      ],
      width: MemoryWidth.byte,
      comparison: MemoryComparison.changed,
    );
    expect([for (final m in changed) m.address], [0x03000001]);
    expect(changed.single.value, 6);
  });

  test('unchanged keeps the addresses that held still', () {
    final search = MemorySearchSession();
    search.scan(
      [
        region(bytes: [5, 5, 9]),
      ],
      width: MemoryWidth.byte,
      comparison: MemoryComparison.equal,
      value: 5,
    );
    final unchanged = search.scan(
      [
        region(bytes: [5, 6, 9]),
      ],
      width: MemoryWidth.byte,
      comparison: MemoryComparison.unchanged,
    );
    expect([for (final m in unchanged) m.address], [0x03000000]);
  });

  test('a refine with equal keeps only matches that still equal it', () {
    final search = MemorySearchSession();
    search.scan(
      [
        region(bytes: [7, 7]),
      ],
      width: MemoryWidth.byte,
      comparison: MemoryComparison.equal,
      value: 7,
    );
    final kept = search.scan(
      [
        region(bytes: [7, 8]),
      ],
      width: MemoryWidth.byte,
      comparison: MemoryComparison.equal,
      value: 7,
    );
    expect([for (final m in kept) m.address], [0x03000000]);
  });

  test('changed needs an earlier scan, equal needs a value', () {
    final search = MemorySearchSession();
    expect(
      () => search.scan(
        [
          region(bytes: [1]),
        ],
        width: MemoryWidth.byte,
        comparison: MemoryComparison.changed,
      ),
      throwsArgumentError,
    );
    expect(
      () => search.scan(
        [
          region(bytes: [1]),
        ],
        width: MemoryWidth.byte,
        comparison: MemoryComparison.equal,
      ),
      throwsArgumentError,
    );
  });

  test('a region that stops being published drops its matches', () {
    final search = MemorySearchSession();
    search.scan(
      [
        region(bytes: [3, 3]),
      ],
      width: MemoryWidth.byte,
      comparison: MemoryComparison.equal,
      value: 3,
    );
    expect(
      search.scan(
        [],
        width: MemoryWidth.byte,
        comparison: MemoryComparison.unchanged,
      ),
      isEmpty,
    );
  });

  test('matches stop at the cap and say so', () {
    final search = MemorySearchSession(maxMatches: 2);
    final found = search.scan(
      [
        region(bytes: [9, 9, 9, 9]),
      ],
      width: MemoryWidth.byte,
      comparison: MemoryComparison.equal,
      value: 9,
    );
    expect(found.length, 2);
    expect(search.truncated, isTrue);
  });

  test('clear drops the baseline so changed needs a new first scan', () {
    final search = MemorySearchSession();
    search.scan(
      [
        region(bytes: [1]),
      ],
      width: MemoryWidth.byte,
      comparison: MemoryComparison.equal,
      value: 1,
    );
    expect(search.hasBaseline, isTrue);
    search.clear();
    expect(search.hasBaseline, isFalse);
    expect(search.matches, isEmpty);
    expect(
      () => search.scan(
        [
          region(bytes: [1]),
        ],
        width: MemoryWidth.byte,
        comparison: MemoryComparison.changed,
      ),
      throwsArgumentError,
    );
  });
}
