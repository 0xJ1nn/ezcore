// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ezcore/state/save_sync.dart';

Future<void> _exercise(SaveSyncProvider provider) async {
  expect(await provider.list('game-1'), isEmpty);
  expect(await provider.download('game-1', 'auto'), isNull);

  await provider.upload('game-1', 'auto', Uint8List.fromList([1, 2, 3, 4]));
  await provider.upload('game-1', 'slot-0', Uint8List.fromList([9, 9]));

  final slots = await provider.list('game-1');
  expect(slots.map((s) => s.id).toSet(), {'auto', 'slot-0'});
  expect(await provider.download('game-1', 'auto'), [1, 2, 3, 4]);

  await provider.remove('game-1', 'auto');
  expect(await provider.download('game-1', 'auto'), isNull);
  expect((await provider.list('game-1')).map((s) => s.id), ['slot-0']);
}

void main() {
  test('memory provider round-trips', () async {
    await _exercise(MemorySaveSyncProvider());
  });

  test('local provider round-trips on disk', () async {
    final root = await Directory.systemTemp.createTemp('ezcore_saves');
    try {
      final provider = LocalSaveSyncProvider(root);
      expect(provider.id, 'local');
      await _exercise(provider);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('a local still sits beside its save without becoming a slot', () async {
    final root = await Directory.systemTemp.createTemp('ezcore_saves');
    try {
      final provider = LocalSaveSyncProvider(root);
      final still = Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]);

      await provider.putThumbnail('game-1', 'auto', still);
      expect(await provider.thumbnail('game-1', 'auto'), still);
      // The sidecar is not a save: a still on its own is not a slot.
      expect(await provider.list('game-1'), isEmpty);

      await provider.upload('game-1', 'auto', Uint8List.fromList([1, 2]));
      expect((await provider.list('game-1')).map((s) => s.id), ['auto']);
      expect(await provider.thumbnail('game-1', 'auto'), still);

      // Deleting the save takes its still with it.
      await provider.remove('game-1', 'auto');
      expect(await provider.thumbnail('game-1', 'auto'), isNull);
      expect(await provider.list('game-1'), isEmpty);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test(
    'a provider without still storage answers null and keeps the save',
    () async {
      final provider = MemorySaveSyncProvider();
      await provider.putThumbnail('game-1', 'auto', Uint8List(4));
      expect(await provider.thumbnail('game-1', 'auto'), isNull);
      await provider.upload('game-1', 'auto', Uint8List.fromList([5]));
      expect((await provider.list('game-1')).map((s) => s.id), ['auto']);
    },
  );

  test('a local lock marks a slot without becoming one', () async {
    final root = await Directory.systemTemp.createTemp('ezcore_saves');
    try {
      final provider = LocalSaveSyncProvider(root);
      await provider.upload('game-1', 'auto', Uint8List.fromList([1, 2]));
      expect(await provider.locked('game-1'), isEmpty);

      await provider.setLocked('game-1', 'auto', true);
      expect(await provider.locked('game-1'), {'auto'});
      // A mark is not a save: the listing still shows only the slot itself.
      expect((await provider.list('game-1')).map((s) => s.id), ['auto']);

      await provider.setLocked('game-1', 'auto', false);
      expect(await provider.locked('game-1'), isEmpty);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test(
    'a local rename keeps the bytes and the still under the new name',
    () async {
      final root = await Directory.systemTemp.createTemp('ezcore_saves');
      try {
        final provider = LocalSaveSyncProvider(root);
        final still = Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]);
        await provider.upload('game-1', 'auto', Uint8List.fromList([1, 2]));
        await provider.putThumbnail('game-1', 'auto', still);
        await provider.setLocked('game-1', 'auto', true);

        expect(
          await provider.rename('game-1', 'auto', 'before the boss'),
          'before the boss',
        );
        expect((await provider.list('game-1')).map((s) => s.id), [
          'before the boss',
        ]);
        expect(
          await provider.download('game-1', 'before the boss'),
          Uint8List.fromList([1, 2]),
        );
        expect(await provider.thumbnail('game-1', 'before the boss'), still);
        expect(await provider.locked('game-1'), {'before the boss'});

        // A name already in use is refused instead of merged.
        await provider.upload('game-1', 'other', Uint8List.fromList([9]));
        expect(
          await provider.rename('game-1', 'other', 'before the boss'),
          isNull,
        );
        expect(
          await provider.download('game-1', 'other'),
          Uint8List.fromList([9]),
        );
      } finally {
        await root.delete(recursive: true);
      }
    },
  );
}
