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

  group('a snapshot name is checked before it reaches the disk', () {
    final refused = <String, String>{
      'a path separator': 'boss/fight',
      'a backslash': r'boss\fight',
      'a parent': '../escape',
      'a dot-dot inside': 'a..b',
      '. itself': '.',
      'a colon': 'boss: 2',
      'a star': 'boss*',
      'a question mark': 'why?',
      'a quote': 'the "last" one',
      'an angle bracket': '<boss>',
      'a pipe': 'a|b',
      'a control character': 'a\u0007b',
      'a trailing dot': 'boss.',
      'a trailing space': 'boss ',
      'CON': 'CON',
      'con in lower case': 'con',
      'NUL with an extension': 'nul.txt',
      'COM1': 'COM1',
      'LPT9': 'lpt9.log',
      'too long': 'x' * (maxSnapshotNameLength + 1),
      'auto': 'auto',
      'AUTO in upper case': 'AUTO',
      'crash-safe': 'crash-safe',
      'a numbered slot': 'slot 2',
      'slot0': 'slot0',
      'a battery save': 'battery',
      'empty': '',
      'spaces only': '   ',
    };
    for (final e in refused.entries) {
      test('refuses ${e.key}', () {
        expect(checkSnapshotName(e.value), isNotNull, reason: e.value);
      });
    }

    for (final ok in const ['before the boss', 'Before the boss', 'Forest 2']) {
      test('accepts "$ok"', () {
        expect(checkSnapshotName(ok), isNull);
      });
    }

    test('two names differing only in case are one file', () {
      expect(sameNameIgnoringCase('Boss', 'boss'), isTrue);
      expect(sameNameIgnoringCase('boss', 'bosses'), isFalse);
    });

    test(
      'the local provider refuses every bad name and writes nothing',
      () async {
        final root = await Directory.systemTemp.createTemp('ezcore_saves');
        try {
          final provider = LocalSaveSyncProvider(root);
          await provider.upload('game-1', 'auto', Uint8List.fromList([1]));
          for (final name in const [
            'boss/fight',
            r'boss\fight',
            '../escape',
            'boss: 2',
            'CON',
            'boss.',
            'slot 2',
            'auto',
          ]) {
            expect(
              await provider.rename('game-1', 'auto', name),
              isNull,
              reason: name,
            );
          }
          // Nothing was written under any of those names.
          expect((await provider.list('game-1')).map((s) => s.id), ['auto']);
          final files = Directory(
            '${root.path}/game-1',
          ).listSync().map((e) => e.uri.pathSegments.last).toSet();
          expect(files, {'auto.bin'});
        } finally {
          await root.delete(recursive: true);
        }
      },
    );

    test(
      'a rename that differs only in case from another slot is refused',
      () async {
        final root = await Directory.systemTemp.createTemp('ezcore_saves');
        try {
          final provider = LocalSaveSyncProvider(root);
          await provider.upload('game-1', 'one', Uint8List.fromList([1]));
          await provider.upload('game-1', 'Two', Uint8List.fromList([2]));
          expect(await provider.rename('game-1', 'one', 'two'), isNull);
          expect((await provider.list('game-1')).map((s) => s.id).toSet(), {
            'one',
            'Two',
          });
        } finally {
          await root.delete(recursive: true);
        }
      },
    );
  });
}
