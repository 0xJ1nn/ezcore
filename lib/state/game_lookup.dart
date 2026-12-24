// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/game_entry.dart';
import '../services/art_fetcher.dart';
import '../services/game_art.dart';
import '../services/game_catalog.dart';
import '../services/local_data_dir.dart';
import '../services/scoped_files.dart';
import 'app_state.dart';

/// What one run found.
typedef LookupResult = ({int titles, int covers, bool offline});

/// Finds the real title, year, genre and cover of the games in the library.
///
/// It downloads the libretro project's whole list for a system and finds the
/// games in it on this device, by checksum, so no file, file name or checksum
/// is ever sent. Only a found game's cover is asked for, by its official name.
/// Nothing at all is requested while the setting is off. Lists and covers are
/// kept, so both go on working without a network.
class GameLookup extends ChangeNotifier {
  GameLookup(this._state, {this.fetch = httpBytes, ScopedFiles? files})
    : _files = files ?? createScopedFiles();

  final AppState _state;
  final ScopedFiles _files;

  /// How bytes are downloaded; tests replace it.
  ArtBytesFetcher fetch;

  static const _listAge = Duration(days: 30);
  static const _maxListBytes = 32 * 1024 * 1024;

  /// Unanswered requests in a row before a run gives up.
  static const _maxFailures = 3;

  /// Games looked at and games to look at, or null when nothing runs.
  (int, int)? get progress => _progress;
  (int, int)? _progress;

  bool get enabled => _state.settings[artLookupKey] == true;

  Future<void> _last = Future.value();

  /// Looks up the games with the ids in [only], or every game that has no
  /// title or cover yet. A second call waits for the first.
  Future<LookupResult> run({Set<String>? only}) {
    final result = _last.then((_) => _run(only));
    _last = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<LookupResult> _run(Set<String>? only) async {
    var titles = 0, covers = 0, failures = 0, done = 0;
    var offline = false;
    GameArtResolver.shared.sync(_state.settings);
    List<GameEntry> games() => [
      for (final g in _state.games)
        if (catalogNames.containsKey(g.system) &&
            (only == null || only.contains(g.id)))
          g,
    ];
    final open = <String, List<GameEntry>>{};
    for (final g in games()) {
      if (!g.matched) (open[g.system] ??= []).add(g);
    }
    final total = games().length;
    void step([int by = 1]) {
      _progress = (done += by, total);
      notifyListeners();
    }

    try {
      done = total - open.values.fold(0, (n, list) => n + list.length);
      step(0);
      for (final MapEntry(key: system, value: list) in open.entries) {
        if (!enabled) break;
        final path = await _list(system, refresh: only == null);
        if (path == null) {
          offline = true;
          step(list.length);
          continue;
        }
        final wanted = <String, List<int>>{};
        for (final g in list) {
          wanted[g.id] = await _files.withAccess(
            g.filePath,
            () => gameChecksums(g.filePath, g.extension),
          );
          step();
        }
        final found = await matchCatalog(path, wanted);
        titles += found.length;
        await _state.setMatches(found);
      }

      final bare = <String, List<GameEntry>>{};
      for (final g in games()) {
        if (g.catalogName.isNotEmpty &&
            GameArtResolver.shared.resolve(_request(g)) == null) {
          (bare[g.system] ??= []).add(g);
        }
      }
      final wanted = bare.values.fold(0, (n, list) => n + list.length);
      var asked = 0;
      for (final MapEntry(key: system, value: list) in bare.entries) {
        final path = await _list(system);
        // Many releases have no cover of their own; another one's will do.
        final others = path == null
            ? const <String, List<String>>{}
            : await otherReleases(path, {for (final g in list) g.catalogName});
        for (final g in list) {
          _progress = (asked++, wanted);
          notifyListeners();
          for (final name in [g.catalogName, ...?others[g.catalogName]]) {
            if (!enabled || failures == _maxFailures) break;
            final got = await fetchArtFor(
              _request(g, name: name),
              fetchBytes: fetch,
            );
            if (got == ArtFetchOutcome.failed) {
              failures++;
              break;
            }
            failures = 0;
            if (got == ArtFetchOutcome.saved) {
              covers++;
              break;
            }
          }
        }
      }
    } finally {
      _progress = null;
      notifyListeners();
    }
    return (
      titles: titles,
      covers: covers,
      offline: offline || failures == _maxFailures,
    );
  }

  static GameArtRequest _request(GameEntry g, {String? name}) => GameArtRequest(
    id: g.id,
    title: g.title,
    system: g.system,
    catalogName: name ?? g.catalogName,
  );

  /// The list for [system] on this device, downloaded first when it is not
  /// there or, with [refresh], old. Null when there is none to be had.
  Future<String?> _list(String system, {bool refresh = false}) async {
    final name = catalogNames[system];
    if (name == null) return null;
    final file = File(
      '${PlatformLocalDataDirProvider.path()}/catalogs/$name.rdb',
    );
    final here = file.existsSync();
    final old =
        here && DateTime.now().difference(file.lastModifiedSync()) > _listAge;
    if ((here && !(refresh && old)) || !enabled) return here ? file.path : null;
    try {
      final bytes = Uint8List.fromList(
        await fetch(
          Uri.https(
            'raw.githubusercontent.com',
            '/libretro/libretro-database/master/rdb/$name.rdb',
          ),
          const Duration(seconds: 20),
          _maxListBytes,
        ),
      );
      // A page of text or half a list must not replace a good one.
      await compute(_check, bytes);
      await file.parent.create(recursive: true);
      final part = File('${file.path}.part');
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(file.path);
      return file.path;
    } on Exception {
      return here ? file.path : null;
    }
  }

  static int _check(Uint8List bytes) => readCatalog(bytes).length;

  /// Games in the list for [game]'s system that go by [name], or null when
  /// the list is not on this device and cannot be downloaded.
  Future<List<CatalogGame>?> search(GameEntry game, String name) async {
    final path = await _list(game.system);
    return path == null ? null : searchCatalog(path, name);
  }

  /// The user says which game this is; null goes back to the file's own name.
  /// Later runs leave the choice alone.
  Future<void> choose(GameEntry game, CatalogGame? match) async {
    final art = GameArtResolver.shared;
    art.forget(_request(game));
    await _state.chooseMatch(game.id, match);
    final now = _state.games.where((g) => g.id == game.id).firstOrNull;
    if (now == null || match == null) return;
    // The new title may have a cover from an earlier choice.
    art.forget(_request(now));
    await run(only: {game.id});
  }
}
