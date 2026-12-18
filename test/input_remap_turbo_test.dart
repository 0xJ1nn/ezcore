// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// Remaps and turbo persist per game: the game's own remap wins over the
// core's, turbo is a set of buttons per game, and both survive a reload of
// the persisted state.
import 'dart:io';

import 'package:ezcore/controls/control_layout.dart';
import 'package:ezcore/services/local_data_dir.dart';
import 'package:ezcore/services/pad_mapping.dart';
import 'package:ezcore/services/persistence_service.dart';
import 'package:ezcore/state/save_sync.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';

class _Dir implements LocalDataDirProvider {
  _Dir(this.path);
  final String path;
  @override
  Future<Directory> localDataDir() async => Directory(path);
  @override
  String localDataDirPath() => path;
}

void main() {
  test('a game remap wins over the core remap', () async {
    final state = AppState.ephemeral();
    await state.setInputRemap('core1', 'a', 'b');
    await state.setInputRemap('game1', 'a', 'x', perGame: true);
    await state.setInputRemap('game1', 'start', 'select', perGame: true);
    expect(state.inputRemapFor(coreId: 'core1', gameId: 'game1'),
        {'a': 'x', 'start': 'select'});
    expect(state.inputRemapFor(coreId: 'core1', gameId: 'other'),
        {'a': 'b'});
    expect(state.inputRemapFor(coreId: 'other', gameId: 'other'), isEmpty);
  });

  test('clearing a remap removes it and its empty layer', () async {
    final state = AppState.ephemeral();
    await state.setInputRemap('game1', 'a', 'b', perGame: true);
    await state.setInputRemap('game1', 'a', null, perGame: true);
    expect(state.inputRemapFor(coreId: '', gameId: 'game1'), isEmpty);
    expect((state.settings[AppState.gameInputRemapKey] as Map), isEmpty);
  });

  test('turbo is a sorted set of buttons per game', () async {
    final state = AppState.ephemeral();
    await state.setTurbo('game1', 'b', true);
    await state.setTurbo('game1', 'a', true);
    await state.setTurbo('game2', 'x', true);
    expect(state.turboFor('game1'), ['a', 'b']);
    expect(state.turboFor('game2'), ['x']);
    await state.setTurbo('game1', 'a', false);
    expect(state.turboFor('game1'), ['b']);
    expect(state.turboFor('game2'), ['x'], reason: 'games keep their own set');
  });

  test('the last turbo off drops the game entry', () async {
    final state = AppState.ephemeral();
    await state.setTurbo('game1', 'a', true);
    await state.setTurbo('game1', 'a', false);
    expect((state.settings[AppState.gameTurboKey] as Map), isEmpty);
    expect(state.turboFor('game1'), isEmpty);
  });

  test('remaps and turbo survive a persisted reload', () async {
    final dir = await Directory.systemTemp.createTemp('ezcore_input');
    addTearDown(() => dir.delete(recursive: true));
    final provider = _Dir(dir.path);
    final first = AppState.internal(
      persistence: PersistenceService(provider),
      saves: MemorySaveSyncProvider(),
    );
    await first.setInputRemap('game1', 'a', 'y', perGame: true);
    await first.setTurbo('game1', 'b', true);

    final second = AppState.internal(
      persistence: PersistenceService(_Dir(dir.path)),
      saves: MemorySaveSyncProvider(),
    );
    final loaded = await second.persistence!.load();
    final reloaded = AppState.internal(
      persistence: null,
      saves: MemorySaveSyncProvider(),
    );
    for (final e in loaded.settings.entries) {
      await reloaded.setSetting(e.key, e.value);
    }
    expect(reloaded.inputRemapFor(coreId: '', gameId: 'game1'), {'a': 'y'});
    expect(reloaded.turboFor('game1'), ['b']);
  });

  test('PadMapping applies the game remap over the core remap', () async {
    final state = AppState.ephemeral();
    await state.setInputRemap('core1', 'a', 'b');
    await state.setInputRemap('game1', 'a', 'x', perGame: true);
    // The game's pad: its own remap wins.
    final inGame = PadMapping(state, coreId: 'core1', gameId: 'game1');
    expect(inGame.retroIdFor('a'), retroPadId('x'));
    // Another game on the same core gets the core's remap.
    final other = PadMapping(state, coreId: 'core1', gameId: 'game2');
    expect(other.retroIdFor('a'), retroPadId('b'));
    // No ids at all: the global map only, unchanged behaviour.
    final plain = PadMapping(state);
    expect(plain.retroIdFor('a'), retroPadId('a'));
  });
}
