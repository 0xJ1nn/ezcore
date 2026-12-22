// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import '../models/core_manifest.dart';

/// Copies a shared save an older version kept in the system folder into a
/// game's own save folder, once, before the core starts.
///
/// A core that used to keep every game's saves in one file in the system
/// folder (a Dreamcast VMU card, for one) now keeps one per game in the save
/// folder. Without the copy, a player who updates starts with an empty card
/// and their saves look lost.
///
/// The rule is the same for every entry of the manifest's `save_carry_over`:
/// when the game has no copy yet and the old file exists, copy it under the
/// name the core looks for -- never move it, never change it, never overwrite
/// an existing copy. Every game may receive the same copy, because the old
/// file holds all games' saves and the core picks its own out of it.
class SaveCarryOverService {
  const SaveCarryOverService();

  /// Carries [manifest]'s shared saves into [gameSaveDir], reading the old
  /// ones from [systemDir]. [contentStem] is the content's file name without
  /// its extension, substituted for `%s` in an entry's target name. Returns
  /// the files it copied, empty when there was nothing to do. A failure is
  /// reported through [onError] and never stops the game: a playable session
  /// is better than none.
  Future<List<File>> carry({
    required CoreManifest manifest,
    required Directory systemDir,
    required Directory gameSaveDir,
    required String contentStem,
    void Function(String reason)? onError,
  }) async {
    final copied = <File>[];
    for (final entry in manifest.saveCarryOver) {
      final source = File('${systemDir.path}/${entry.dir}/${entry.file}');
      final target = File(
        '${gameSaveDir.path}/${entry.to.replaceAll('%s', contentStem)}',
      );
      try {
        if (!await source.exists()) continue;
        if (await target.exists()) continue;
        await target.parent.create(recursive: true);
        await source.copy(target.path);
        copied.add(target);
      } catch (error) {
        onError?.call('carrying over ${entry.dir}/${entry.file}: $error');
      }
    }
    return copied;
  }
}
