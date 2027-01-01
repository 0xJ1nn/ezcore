// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import '../adapters/descriptor.dart';
import '../models/core_manifest.dart';
import '../models/game_entry.dart';
import 'game_archive.dart';
import 'game_titles.dart';
import 'hash_verifier.dart';
import 'rom_validator.dart';
import 'system_labels.dart';

/// Result of a single file import attempt.
class ImportResult {
  const ImportResult({
    required this.filePath,
    this.game,
    this.skippedReason,
    this.error,
    this.system,
    this.refused = false,
  });

  final String filePath;

  /// The system found in the contents, known for a duplicate too.
  final String? system;

  /// True for a file that looks like a game but cannot be added, so the
  /// player is told why. Other files in a folder are passed over in silence.
  final bool refused;

  /// The same outcome for a file the player picked by hand, which always
  /// gets an answer.
  ImportResult get picked => game != null || refused
      ? this
      : ImportResult(
          filePath: filePath,
          skippedReason: skippedReason,
          error: error,
          system: system,
          refused: true,
        );

  /// Set when the file was successfully imported.
  final GameEntry? game;

  /// Set when the file was skipped (wrong extension, duplicate, etc).
  final String? skippedReason;

  /// Set when the file failed validation.
  final String? error;

  bool get isSuccess => game != null;
  bool get isSkipped => skippedReason != null;
  bool get isError => error != null;
}

/// Outcome of scanning a directory for import candidates.
class ImportScan {
  const ImportScan({
    required this.results,
    this.manifestError,
  });

  final List<ImportResult> results;

  /// Set when the manifest catalog could not be loaded.
  final String? manifestError;

  bool get hasError => manifestError != null;
  int get importedCount => results.where((r) => r.isSuccess).length;
  int get skippedCount => results.where((r) => r.isSkipped).length;
  int get errorCount => results.where((r) => r.isError).length;
}

/// Imports user-owned game files into the library.
///
/// The importer:
/// 1. Validates the file exists and is readable.
/// 2. Matches its extension against the core manifest catalog.
/// 3. Rejects files whose system is on hold (blocked cores).
/// 4. Hashes the file (SHA-256) for deduplication + integrity.
/// 5. Rejects duplicates (same hash already in library).
/// 6. Never rejects based on file name alone — the manifest is the source
///    of truth for which extensions map to which systems.
class ContentImporter {
  ContentImporter(this._hashVerifier, {RomValidator? romValidator})
      : _romValidator = romValidator ?? const RomValidator();
  final HashVerifier _hashVerifier;
  final RomValidator _romValidator;

  /// Imports a single file at [filePath].
  ///
  /// [knownShas] is the set of SHA-256 hashes already in the library; used
  /// to reject duplicates. [catalog] is the parsed core manifest catalog
  /// (id -> manifest) used to match extensions to systems.
  /// [knownTitles] maps those hashes to the titles the library already shows,
  /// so a game imported again under a different file name keeps its name.
  Future<ImportResult> importFile(
    String filePath, {
    required Set<String> knownShas,
    required Map<String, CoreManifest> catalog,
    Map<String, String> knownTitles = const {},
    Set<String> knownArchives = const {},
    List<AdapterDescriptor> externalAdapters = const [],
    Set<String> installedCoreIds = const {},
    String? platform,
  }) async {
    final file = File(filePath);
    if (!file.existsSync()) {
      return ImportResult(
        filePath: filePath,
        error: 'This file is no longer there.',
        refused: true,
      );
    }

    final ext = filePath.split('.').last.toLowerCase();
    final matchingCores = catalog.values.where(
      (m) => m.extensions.map((e) => e.toLowerCase()).contains(ext),
    );
    final matchingAdapters = externalAdapters
        .where(
          (a) =>
              a.delivery != DeliveryMode.absent &&
              a.handlesExtension(filePath),
        )
        .toList();
    if (matchingCores.isEmpty && matchingAdapters.isEmpty) {
      return ImportResult(
        filePath: filePath,
        skippedReason: 'ezCORE does not play .$ext files.',
      );
    }
    if (ext == 'zip') {
      if (knownArchives.contains(filePath)) return _duplicate(filePath, null);
      final zipped = await _importZipped(
        filePath,
        knownShas: knownShas,
        catalog: catalog,
        knownTitles: knownTitles,
        installedCoreIds: installedCoreIds,
        platform: platform,
      );
      if (zipped != null) return zipped;
    }
    // Nothing at all can play this extension: say why before reading bytes.
    final playableByExt = matchingCores.where((m) => !m.blocked).toList();
    if (playableByExt.isEmpty && matchingAdapters.isEmpty) {
      return ImportResult(
        filePath: filePath,
        skippedReason: _notYet(matchingCores.first.systems.firstOrNull ?? ext),
        refused: true,
      );
    }

    final allowWindowsPe = matchingAdapters.any(
      (a) => a.system.toLowerCase() == 'windows',
    );
    // Validate file content and identify the system from the bytes. A
    // wrong magic (or a non-ROM wearing the extension) is rejected; an
    // identity lets the importer pick a core of the *right* system when
    // several cores claim the same extension (e.g. .gb is claimed by
    // GB-first and GBA-first cores).
    final identity = await _romValidator.identify(
      filePath,
      ext,
      allowWindowsPe: allowWindowsPe,
    );
    if (identity.rejected) {
      return ImportResult(
        filePath: filePath,
        skippedReason: identity.rejectReason ?? RomValidator.notAGame,
        refused: true,
      );
    }

    // Hold cores: a file is refused only when the system its content
    // belongs to has no core that can run it. Deciding on the extension
    // alone refused an Atari 2600 .bin because a held Mega Drive core also
    // lists .bin, while the Atari core plays it fine.
    final system = identity.system;
    var playable = playableByExt;
    AdapterDescriptor? externalAdapter;
    if (system != null) {
      final forSystem = playableByExt.where((m) => m.systems.contains(system));
      if (forSystem.isNotEmpty) {
        playable = forSystem.toList();
      } else {
        final adapterForSystem = matchingAdapters
            .where((a) => a.system.toLowerCase() == system.toLowerCase())
            .firstOrNull;
        if (adapterForSystem != null) {
          playable = const [];
          externalAdapter = adapterForSystem;
        } else {
          final held =
              matchingCores.any((m) => m.blocked && m.systems.contains(system));
          if (held || system == 'arcade') {
            return ImportResult(
              filePath: filePath,
              skippedReason: _notYet(system),
              system: system,
              refused: true,
            );
          }
        }
      }
    } else if (playable.isEmpty && matchingAdapters.isNotEmpty) {
      externalAdapter = matchingAdapters.first;
    }

    final sha = (await _hashVerifier.sha256File(filePath)).toLowerCase();
    if (knownShas.contains(sha)) {
      return _duplicate(filePath, system ?? externalAdapter?.system);
    }

    final core = playable.isNotEmpty
        ? _selectCore(
            playable,
            identity.system,
            installedCoreIds: installedCoreIds,
            platform: platform,
          )
        : null;
    final label =
        system ??
        externalAdapter?.system ??
        (core != null && core.systems.isNotEmpty ? core.systems.first : ext);
    // The name a player reads, not the dump's file name: the library's own
    // title for this content first, then the cleaned file name, and the
    // cartridge header only when the file name is no title at all.
    final title = gameTitle(
      filePath: filePath,
      libraryTitle: knownTitles[sha] ?? '',
      headerTitle: identity.headerTitle,
    );
    final game = GameEntry(
      id: 'imp-$sha',
      title: title,
      system: label,
      filePath: filePath,
      extension: ext,
      fileSize: await file.length(),
      sha1: sha,
      coreId: core?.id ?? '',
      headerTitle: identity.headerTitle,
    );
    return ImportResult(filePath: filePath, game: game);
  }

  static const duplicateReason = 'Duplicate (already in library)';

  static ImportResult _duplicate(String filePath, String? system) =>
      ImportResult(
        filePath: filePath,
        skippedReason: duplicateReason,
        system: system,
      );

  static String _notYet(String system) =>
      '${systemLabel(system)} games cannot be played yet.';

  /// Imports the cartridge game inside a zip, or returns null when the zip is
  /// something else (a DOS or ScummVM set), which its core opens itself.
  ///
  /// The entry keeps the path of the player's zip but the ending, size and
  /// hash of the game inside: a zipped and an unzipped copy are one game.
  Future<ImportResult?> _importZipped(
    String zipPath, {
    required Set<String> knownShas,
    required Map<String, CoreManifest> catalog,
    required Map<String, String> knownTitles,
    Set<String> installedCoreIds = const {},
    String? platform,
  }) async {
    final temp = await Directory.systemTemp.createTemp('ezcore-zip-');
    try {
      final inner = await GameArchive.unpack(zipPath, temp);
      if (inner == null) return null;
      final result = await importFile(
        inner.path,
        knownShas: knownShas,
        catalog: catalog,
        knownTitles: knownTitles,
        installedCoreIds: installedCoreIds,
        platform: platform,
      );
      final game = result.game;
      if (game == null) {
        return ImportResult(
          filePath: zipPath,
          skippedReason: result.skippedReason ?? result.error,
          system: result.system,
          refused: result.skippedReason != duplicateReason,
        );
      }
      return ImportResult(
        filePath: zipPath,
        system: game.system,
        game: GameEntry(
          id: game.id,
          title: gameTitle(
            filePath: zipPath,
            libraryTitle: knownTitles[game.sha1] ?? '',
            headerTitle: game.headerTitle,
          ),
          system: game.system,
          filePath: zipPath,
          extension: game.extension,
          fileSize: game.fileSize,
          sha1: game.sha1,
          coreId: game.coreId,
          headerTitle: game.headerTitle,
        ),
      );
    } on ArchiveException catch (e) {
      return ImportResult(
        filePath: zipPath,
        skippedReason: e.message,
        refused: true,
      );
    } finally {
      try {
        await temp.delete(recursive: true);
      } on FileSystemException {
        // The system clears its own temporary folder.
      }
    }
  }

  /// Identifies an existing file's content without hashing or importing.
  ///
  /// Used by the library rescan to reconcile entries imported under older
  /// rules: fix a wrong system/core label, or drop files that are not
  /// playable ROM content for any bundled core.
  Future<RomIdentity> identifyFile(
    String filePath,
    String extension, {
    bool allowWindowsPe = false,
  }) async {
    if (!GameArchive.holdsGame(filePath, extension)) {
      return _romValidator.identify(
        filePath,
        extension,
        allowWindowsPe: allowWindowsPe,
      );
    }
    // The contents were checked when the zip was added; reading its list is
    // enough here and keeps a rescan of many zips quick.
    final inside = await GameArchive.inspect(filePath);
    if (inside.extension == extension) return const RomIdentity();
    return RomIdentity(rejectReason: inside.refusal ?? RomValidator.notAGame);
  }

  /// Picks the best core for [system] among [cores] claiming the file.
  ///
  /// Preference order:
  /// 1. cores whose system list contains the identified system,
  /// 2. installed cores ([installedCoreIds]), then cores deliverable on
  ///    [platform] (`delivery[platform] != 'absent'`), then any remaining
  ///    non-blocked core,
  /// 3. within the winning tier, the core that lists [system] earliest
  ///    (nearest its main system), or original catalog order otherwise.
  ///
  /// With no identified system, installed/deliverable preference still applies
  /// and ties follow catalog order.
  static CoreManifest _selectCore(
    List<CoreManifest> cores,
    String? system, {
    Set<String> installedCoreIds = const {},
    String? platform,
  }) {
    final os = platform ?? Platform.operatingSystem;
    final systemMatches = system == null
        ? const <CoreManifest>[]
        : cores.where((m) => m.systems.contains(system)).toList();
    final pool = systemMatches.isNotEmpty ? systemMatches : cores;

    final installed = pool
        .where((m) => installedCoreIds.contains(m.id))
        .toList();
    final deliverable = pool.where((m) => m.delivery[os] != 'absent').toList();
    final tier = installed.isNotEmpty
        ? installed
        : deliverable.isNotEmpty
        ? deliverable
        : pool;

    CoreManifest? best;
    for (final core in tier) {
      final place = core.systems.indexOf(system ?? '');
      if (place < 0) continue;
      if (best == null || place < best.systems.indexOf(system!)) best = core;
    }
    return best ?? tier.first;
  }

  /// Public wrapper over [_selectCore] for callers that know the catalog
  /// and the file extension (the rescan reconciler). Returns null when no
  /// core claims [extension].
  static CoreManifest? selectCore(
    Map<String, CoreManifest> catalog,
    String extension,
    String? system, {
    Set<String> installedCoreIds = const {},
    String? platform,
  }) {
    final matching = catalog.values
        .where((m) => m.extensions
            .map((e) => e.toLowerCase())
            .contains(extension.toLowerCase()))
        .toList();
    if (matching.isEmpty) return null;
    final playable = matching.where((m) => !m.blocked).toList();
    return _selectCore(
      playable.isNotEmpty ? playable : matching,
      system,
      installedCoreIds: installedCoreIds,
      platform: platform,
    );
  }

  /// Scans [dirPath] for import candidates.
  ///
  /// Returns an [ImportScan] listing each file's outcome. Does not mutate
  /// the library — the caller decides which results to accept.
  ///
  /// [onResult] is called for each file as it is checked, so a screen can
  /// show the count and the log while the scan is still running.
  ///
  /// Skips hidden directories, caches, SDKs, and other non-ROM dirs
  /// (see [shouldSkipDir]) to keep the scan fast.
  Future<ImportScan> scanDirectory(
    String dirPath, {
    required Set<String> knownShas,
    required Map<String, CoreManifest> catalog,
    Map<String, String> knownTitles = const {},
    void Function(ImportResult)? onResult,
    Set<String> knownArchives = const {},
    List<AdapterDescriptor> externalAdapters = const [],
    Set<String> installedCoreIds = const {},
    String? platform,
  }) async {
    final dir = Directory(dirPath);
    if (!dir.existsSync()) {
      return ImportScan(
        results: [],
        manifestError: 'Directory does not exist: $dirPath',
      );
    }

    final results = <ImportResult>[];
    await _scanRecursive(
      dir,
      knownShas,
      catalog,
      results,
      onResult,
      knownTitles,
      knownArchives,
      externalAdapters,
      installedCoreIds,
      platform,
    );
    return ImportScan(results: results);
  }

  /// Recursively scans [dir], skipping hidden/cached/system directories.
  Future<void> _scanRecursive(
    Directory dir,
    Set<String> knownShas,
    Map<String, CoreManifest> catalog,
    List<ImportResult> results,
    void Function(ImportResult)? onResult,
    Map<String, String> knownTitles,
    Set<String> knownArchives,
    List<AdapterDescriptor> externalAdapters,
    Set<String> installedCoreIds,
    String? platform,
  ) async {
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is Directory) {
        final dirName = entity.path.split(RegExp(r'[\\/]')).last;
        if (shouldSkipDir(dirName)) continue;
        await _scanRecursive(
          entity,
          knownShas,
          catalog,
          results,
          onResult,
          knownTitles,
          knownArchives,
          externalAdapters,
          installedCoreIds,
          platform,
        );
      } else if (entity is File) {
        final result = await importFile(
          entity.path,
          knownShas: knownShas,
          catalog: catalog,
          knownTitles: knownTitles,
          knownArchives: knownArchives,
          externalAdapters: externalAdapters,
          installedCoreIds: installedCoreIds,
          platform: platform,
        );
        results.add(result);
        onResult?.call(result);
        // A file accepted in this pass becomes "known" so a second copy
        // of the same content (same directory or a sibling folder in the
        // same scan) is reported as a duplicate instead of imported
        // twice. Without this, one scan could add both copies, and the
        // library showed the same game twice.
        final game = result.game;
        if (game != null && game.sha1.isNotEmpty) {
          knownShas.add(game.sha1);
        }
      }
    }
  }

  /// Default roots for a "scan everything" pass.
  ///
  /// Platform-aware: returns common ROM storage locations per OS.
  /// Never scans the entire home directory or system directories.
  ///
  /// - Linux: ~/Documents/ROMS, ~/ROMS, ~/Games, ~/Emulation
  /// - Windows: C:\Users\<user>\Documents\ROMS, C:\Users\<user>\Games, C:\ROMs
  /// - macOS: ~/Documents/ROMS, ~/ROMS, ~/Games, ~/Emulation
  /// - iOS: empty — sandboxed, no general storage access
  /// - Android: /sdcard/ROMS, /sdcard/Games, /storage/emulated/0/ROMS
  static List<String> driveRoots() {
    if (Platform.isIOS) return const [];

    final home = Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'];
    if (home == null || home.isEmpty) return const [];

    final candidates = <String>[];

    if (Platform.isAndroid) {
      // Android: common external-storage ROM locations
      candidates.addAll([
        '/sdcard/ROMS',
        '/sdcard/Roms',
        '/sdcard/roms',
        '/sdcard/Games',
        '/sdcard/games',
        '/storage/emulated/0/ROMS',
        '/storage/emulated/0/Games',
      ]);
    } else if (Platform.isWindows) {
      // Windows: user Documents + Games + root-level ROMs
      candidates.addAll([
        '$home\\Documents\\ROMS',
        '$home\\Documents\\Roms',
        '$home\\Documents\\roms',
        '$home\\Games',
        '$home\\games',
        '$home\\ROMs',
        '$home\\Roms',
        'C:\\ROMs',
        'C:\\ROMS',
        'C:\\Games',
      ]);
    } else {
      // Linux + macOS: common home-dir ROM locations
      candidates.addAll([
        '$home/Documents/ROMS',
        '$home/Documents/Roms',
        '$home/Documents/roms',
        '$home/ROMs',
        '$home/Roms',
        '$home/roms',
        '$home/Games',
        '$home/games',
        '$home/Emulation',
        '$home/emulation',
      ]);
    }

    final out = <String>[];
    for (final path in candidates) {
      final dir = Directory(path);
      if (dir.existsSync()) out.add(dir.path);
    }
    return out;
  }

  /// Returns `true` if [dirName] should be skipped during a scan.
  ///
  /// Skips hidden dirs (starting with `.`), caches, SDKs, and other
  /// non-ROM directories that would slow down the scan or produce
  /// false positives.
  static bool shouldSkipDir(String dirName) {
    // Hidden dirs (.git, .cache, .local, etc.)
    if (dirName.startsWith('.')) return true;

    // Caches and build artifacts
    if (dirName == 'node_modules' ||
        dirName == '__pycache__' ||
        dirName == '.pub-cache' ||
        dirName == '.gradle' ||
        dirName == '.dart_tool' ||
        dirName == 'build' ||
        dirName == 'target' ||
        dirName == '.Trash' ||
        dirName == 'Trash' ||
        dirName == '\$RECYCLE.BIN' ||
        dirName == 'System Volume Information') {
      return true;
    }

    // SDKs and system dirs (Android-specific)
    if (dirName == 'Android' || dirName == 'Sdk') return true;

    return false;
  }

  /// Directory names that are never descended into during a scan.
  static const skippedDirNames = {
    'node_modules',
    '__pycache__',
    '.git',
    '.hg',
    '.svn',
    '.cache',
    '.pub-cache',
    '.gradle',
    '.dart_tool',
    '.Trash',
    'Trash',
    '\$RECYCLE.BIN',
    'System Volume Information',
    'Android',
    'Sdk',
  };

}
