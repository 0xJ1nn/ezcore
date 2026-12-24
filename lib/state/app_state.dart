// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../controls/package_layouts.dart';
import '../cores/core_registry.dart';
import '../models/cheat.dart';
import '../models/core_manifest.dart';
import '../models/game_collection.dart';
import '../models/game_entry.dart';
import '../services/local_data_dir.dart';
import '../services/mirrored_saves.dart';
import '../services/backup_folder.dart';
import '../services/core_discovery.dart';
import '../services/core_downloader.dart';
import '../services/core_options_resolver.dart';
import '../services/core_path_resolver.dart';
import '../services/core_staging.dart';
import '../services/repo_layout.dart';
import '../services/persistence_service.dart';
import '../services/content_importer.dart';
import '../services/game_archive.dart';
import '../services/game_catalog.dart';
import '../services/game_titles.dart';
import '../services/hash_verifier.dart';
import '../services/native_dirs.dart';
import '../version.dart';
import 'game_lookup.dart';
import 'save_sync.dart';

/// Whether [game]'s file is still here, using the same rule the rescan prune
/// applies: a file on disk is present; an entry whose file is gone still counts
/// as present when its folder was unplugged (i.e. it is not a registered ROM
/// folder that is still on disk). Pure — no widgets, no global state — so the
/// render path can decide art visibility from the entry alone.
bool contentPresentFor(GameEntry game, List<String> romFolders) {
  if (File(game.filePath).existsSync()) return true;
  final parent = Directory(game.filePath).parent.path;
  if (romFolders.contains(parent) && Directory(parent).existsSync()) {
    return false; // file gone and its folder is still here: pruned
  }
  return true; // unplugged drive: deliberately kept, still "present"
}

/// Summary of a [AppState.rescanRomFolders] pass.
class RescanReport {
  const RescanReport({
    this.added = 0,
    this.pruned = 0,
    this.relabeled = 0,
    this.foldersScanned = 0,
    this.cancelled = false,
  });

  final int added;
  final int pruned;

  /// Entries whose system/core label was corrected from a previous
  /// import pass (content identification landed later).
  final int relabeled;
  final int foldersScanned;
  final bool cancelled;

  bool get changed => added > 0 || pruned > 0 || relabeled > 0;
}

/// Application state: games, favorites, core choices, cheats, settings.
///
/// Default save/sync is [LocalSaveSyncProvider] backed by the platform
/// application-support directory; persistence uses [PersistenceService].
/// The in-memory providers remain available for tests and ephemeral
/// sessions via the named [AppState.ephemeral] constructor.
class AppState extends ChangeNotifier {
  /// Production constructor: uses [LocalSaveSyncProvider] and
  /// [PersistenceService] backed by the platform data directory.
  /// Pass the startup-resolved provider from `main()` on mobile; desktop
  /// resolves synchronously when omitted.
  factory AppState({
    LocalDataDirProvider? dirProvider,
    BackupFolderService? backupFolder,
  }) {
    final resolved = dirProvider ?? PlatformLocalDataDirProvider();
    final dir = Directory(resolved.localDataDirPath());
    final saves = LocalSaveSyncProvider(dir);
    final persistence = PersistenceService(resolved);
    return AppState.internal(
      persistence: persistence,
      saves: saves,
      backupFolder: backupFolder,
      coreDirProvider: resolved,
    );
  }

  /// Creates an in-memory state with no persistence — used by tests.
  /// [documentsProvider] roots the managed "ezCORE ROMs" folder at a
  /// caller-chosen directory (tests point it at a temp dir).
  factory AppState.ephemeral({
    Future<Directory> Function()? documentsProvider,
    BackupFolderService? backupFolder,
    LocalDataDirProvider? coreDirProvider,
  }) {
    return AppState.internal(
      persistence: null,
      saves: MemorySaveSyncProvider(),
      documentsProvider: documentsProvider,
      backupFolder: backupFolder,
      coreDirProvider: coreDirProvider,
    );
  }

  /// Test/injection constructor — accepts explicit persistence + saves.
  /// [downloader] swaps the on-demand core fetch seam for tests.
  @visibleForTesting
  AppState.internal({
    required this.persistence,
    required SaveSyncProvider saves,
    this.documentsProvider,
    BackupFolderService? backupFolder,
    CoreDownloader? downloader,
    LocalDataDirProvider? coreDirProvider,
  }) : _downloader =
           downloader ??
           CoreDownloader(
             dirs: coreDirProvider ?? PlatformLocalDataDirProvider(),
           ),
       // Null in ephemeral tests: cleanup never touches the developer's
       // real application-support directory unless a provider was supplied.
       _coreDirProvider = coreDirProvider,
       backupFolder = backupFolder ?? BackupFolderService.disabled(),
       _baseSaves = saves,
       _saves = saves;

  final CoreDownloader _downloader;
  final LocalDataDirProvider? _coreDirProvider;

  /// The folder this app keeps its own files in, when one was supplied: the
  /// shell asks it for the BIOS check. Null in ephemeral tests, which must
  /// never touch a developer's real directory.
  LocalDataDirProvider? get coreDirProvider => _coreDirProvider;

  /// Base directory for the managed "ezCORE ROMs" folder. Null in
  /// production: the platform Documents directory is resolved lazily at
  /// creation time (see [_romsBaseDir]).
  final Future<Directory> Function()? documentsProvider;

  /// The persistence service. Null when ephemeral.
  @visibleForTesting
  final PersistenceService? persistence;

  final CoreRegistry registry = CoreRegistry();

  /// Parsed `cores/release.json` — where on-demand core assets live.
  /// Null when the bundle predates hybrid delivery (hybrid core delivery); downloads
  /// then fail with an honest message instead of guessing a URL.
  CoreRelease? coreRelease;

  /// The core root resolved during [load] — the vault (or the bundled/dev
  /// fallback) that discovery scanned. Reused by [rediscoverCores] so
  /// packages installed after boot join the same scan.
  String? coreRootPath;

  /// Where the cores are inside the app, on a system that runs native code
  /// from there and nowhere else (iOS). Null on every other system.
  String? coresInApp;

  @visibleForTesting
  static bool runsCoresInApp = Platform.isIOS;

  /// Layouts shipped by installed core packages (controls as data), read from the
  /// same core root discovery scans.
  late final packageLayouts = PackageLayouts(() => coreRootPath);

  List<GameEntry> games = [];
  final Map<String, List<CheatEntry>> cheatsByGame = {};

  /// The provider the app started with, before any backup folder was found.
  /// Kept so a lost or revoked folder can put saves back on plain local
  /// storage without losing the original provider.
  final SaveSyncProvider _baseSaves;

  SaveSyncProvider _saves;

  /// Save/sync seam: local vault by default. Once a durable backup folder is
  /// resolved this becomes a mirror wrapper around that same vault, so
  /// callers never change. If no folder is available it stays plain local.
  SaveSyncProvider get saves => _saves;

  /// Saves found only in the backup folder. Kept in sync after background
  /// resolution so Settings can offer a restore without doing disk I/O.
  int _mirrorOnlySaveCount = 0;
  int get mirrorOnlySaveCount => _mirrorOnlySaveCount;

  bool _disposed = false;

  /// Per-device save backup location, resolved once in the background at
  /// boot. A failure here never blocks the app: saves keep using the local
  /// vault.
  final BackupFolderService backupFolder;

  bool loaded = false;
  String? loadError;
  Map<String, String> coreDiscoveryErrors = {};

  /// Persisted settings map (backed by PersistenceService).
  Map<String, dynamic> _settings = {};

  Map<String, dynamic> get settings => Map.unmodifiable(_settings);

  /// Stages bundled/dev cores into the local vault (verified copies), then
  /// returns the vault path when it holds anything. Never throws: staging
  /// failures surface per-core through discovery errors instead.
  Future<String?> _stagedVaultRoot() async {
    try {
      await CoreStagingService().ensureStaged(catalog: registry.catalog);
    } catch (_) {
      // Fall through to dev-checkout roots below.
    }
    final vault = CoreStagingService.vaultDir();
    if (!vault.existsSync()) return null;
    try {
      if (vault.listSync().isEmpty) return null;
    } catch (_) {
      return null;
    }
    return vault.path;
  }

  /// Release-bundle cores — the read-only fallback when staging hasn't
  /// populated the vault yet (or the vault was cleared):
  /// macOS `<app>/Contents/Resources/ezcore/cores`, Windows/Linux
  /// `<exeDir>/cores`.
  String? _bundledCoresRoot() {
    final roots = RepoLayout.bundledCoreRoots(
      executablePath: Platform.resolvedExecutable,
    );
    return roots.isEmpty ? null : roots.first;
  }

  Future<void> load() async {
    try {
      // Load the merged catalog (single file — reliable asset bundling)
      final catalogRaw = await rootBundle.loadString('cores/catalog.json');
      final catalog = json.decode(catalogRaw) as Map<String, dynamic>;
      // iOS bundles cores as signed frameworks inside the app. Signing
      // changes their bytes, so they differ from the build-time pin. The app
      // bundle signature is the trust root here: hash the shipped framework
      // at startup and use that as the pin for bundled cores.
      if (runsCoresInApp) {
        final bundleRoot = await MethodChannelNativeDirs().bundledCoresDir();
        coresInApp = bundleRoot;
        if (bundleRoot != null) {
          const verifier = DartHashVerifier();
          for (final entry in catalog.values) {
            final m = entry as Map<String, dynamic>;
            if (m['delivery']?['ios'] != 'bundled') continue;
            final id = m['id'] as String;
            final shipped = File(
              '$bundleRoot/${id}_libretro.framework/${id}_libretro.dylib',
            );
            if (!shipped.existsSync()) continue;
            (m['artifacts']
                    as Map<String, dynamic>)[CoreDiscovery.platformKey] =
                (await verifier.sha256File(shipped.path)).toLowerCase();
          }
        }
      }
      final manifests = <String, String>{};
      for (final entry in catalog.entries) {
        manifests[entry.key] = json.encode(entry.value);
      }
      final errors = registry.loadCatalog(manifests);
      if (errors.isNotEmpty) {
        loadError = errors.entries
            .map((e) => '${e.key}: ${e.value.join(', ')}')
            .join('; ');
      }
      registry.addListener(notifyListeners);

      // On-demand core release map (hybrid core delivery). Optional: absent from older
      // bundles, downloads then report "release metadata missing".
      try {
        final relRaw = await rootBundle.loadString('cores/release.json');
        coreRelease = CoreRelease.fromJson(
          json.decode(relRaw) as Map<String, dynamic>,
        );
      } catch (_) {
        coreRelease = null;
      }

      // Load persisted state from local storage
      final p = persistence;
      if (p != null) {
        final persisted = await p.load();
        games = List.of(persisted.games);
        cheatsByGame.clear();
        cheatsByGame.addAll(persisted.cheatsByGame);
        _settings = Map<String, dynamic>.from(persisted.settings);
      }
      final coreRoot =
          coresInApp ??
          _settings['coreDirectory'] as String? ??
          Platform.environment['EZCORE_CORES_DIR'] ??
          await _stagedVaultRoot() ??
          _bundledCoresRoot() ??
          RepoLayout.stagedCoresRoot(
            executablePath: Platform.resolvedExecutable,
          ) ??
          RepoLayout.coresRoot(executablePath: Platform.resolvedExecutable) ??
          RepoLayout.coresRoot() ??
          'native/cores';
      coreRootPath = coreRoot;
      final discovery = CoreDiscovery(Directory(coreRoot));
      await discovery.discover(registry);
      coreDiscoveryErrors = Map.unmodifiable(discovery.errors);
    } catch (e) {
      loadError = e.toString();
    }
    loaded = true;
    notifyListeners();
    // Backup discovery must never hold up the first frame or the library.
    unawaited(resolveBackupFolder());
  }

  /// Setting key for the Android folder grant, restored on each launch.
  static const backupFolderGrantKey = 'backupFolderGrant';

  /// Stable per-install id in a possibly shared backup folder. A reinstall
  /// gets a new id, so its saves can still be restored from the old copy.
  static const backupDeviceIdKey = 'backupDeviceId';
  static int _installCounter = 0;

  String _mirrorDeviceId = '';
  Future<void>? _deviceIdFuture;

  Future<void> _ensureMirrorDeviceId() =>
      _deviceIdFuture ??= _loadOrCreateMirrorDeviceId();

  Future<void> _loadOrCreateMirrorDeviceId() async {
    final raw = _settings[backupDeviceIdKey];
    if (raw is String && raw.isNotEmpty) {
      _mirrorDeviceId = raw;
      return;
    }
    _mirrorDeviceId =
        'install-${DateTime.now().microsecondsSinceEpoch}-${_installCounter++}';
    if (persistence != null) {
      await setSetting(backupDeviceIdKey, _mirrorDeviceId);
    }
  }

  /// Resolves the backup folder without blocking boot. A restored Android
  /// grant is applied first so the right locator is used. Every failure stays
  /// local: this method never throws and the first frame is never held up.
  Future<void> resolveBackupFolder() async {
    await _ensureMirrorDeviceId();
    final grant = _settings[backupFolderGrantKey];
    try {
      if (grant is String && grant.isNotEmpty) {
        await backupFolder.applyAndroidGrant(grant);
      } else {
        await backupFolder.resolveOnce();
      }
    } catch (_) {
      // Backup discovery is optional; keep the plain local provider.
    }
    _applySaveMirror();
    await _refreshMirrorOnlyCount();
    if (!_disposed) notifyListeners();
  }

  /// Points saves at a durable mirror when the resolved folder is usable,
  /// and back at the plain provider when it is not.
  void _applySaveMirror() {
    final status = backupFolder.status;
    _saves = status.available
        ? MirroredSaveSyncProvider(
            _baseSaves,
            Directory(status.path),
            appVersion: appVersion,
            deviceId: _mirrorDeviceId,
            onMirrorFailure: (reason) {
              if (_disposed) return;
              backupFolder.reportMirrorFailure(reason);
              notifyListeners();
            },
          )
        : _baseSaves;
  }

  /// Recomputes how many saves can be restored from the mirror. A broken
  /// mirror reports zero rather than an error.
  Future<void> _refreshMirrorOnlyCount() async {
    final provider = _saves;
    if (provider is! MirroredSaveSyncProvider) {
      _mirrorOnlySaveCount = 0;
      return;
    }
    try {
      _mirrorOnlySaveCount = (await provider.mirrorOnlySlots()).length;
    } catch (_) {
      _mirrorOnlySaveCount = 0;
    }
  }

  /// Copies saves found only in the backup into the local vault. Returns the
  /// number restored. No-op when no backup folder is in use.
  Future<int> restoreFromBackup() async {
    final provider = _saves;
    if (provider is! MirroredSaveSyncProvider) return 0;
    final restored = await provider.restoreFromMirror();
    await _refreshMirrorOnlyCount();
    if (!_disposed) notifyListeners();
    return restored;
  }

  /// Opens the system folder picker where one is needed and remembers the
  /// choice. Returns null when the person cancels or no picker exists.
  Future<BackupFolderStatus?> chooseBackupFolder() async {
    await _ensureMirrorDeviceId();
    final grant = await backupFolder.pickTree();
    if (grant == null || grant.isEmpty) return null;
    await setSetting(backupFolderGrantKey, grant);
    final status = await backupFolder.applyAndroidGrant(grant);
    _applySaveMirror();
    await _refreshMirrorOnlyCount();
    if (!_disposed) notifyListeners();
    return status;
  }

  /// Re-runs discovery over the core root resolved during [load]: registers
  /// user-installed packages staged after boot. Never throws — per-id
  /// failures surface through [coreDiscoveryErrors].
  Future<void> rediscoverCores() async {
    // A package just installed may have brought its own layouts.
    packageLayouts.invalidate();
    final root = coreRootPath;
    if (root == null) return;
    final discovery = CoreDiscovery(Directory(root));
    await discovery.discover(registry);
    coreDiscoveryErrors = Map.unmodifiable(discovery.errors);
    notifyListeners();
  }

  /// True when this OS fetches [m] on demand instead of bundling it.
  bool needsDownload(CoreManifest m) =>
      m.delivery[Platform.operatingSystem] == 'download';

  /// Prepares the download seam for a new install and clears any earlier
  /// cancellation request.
  void beginCoreDownload() => _downloader.resetCancellation();

  /// Requests that an in-flight core download stop after the current chunk.
  /// The download is refused with `CoreDownloadFailure.cancelled`.
  void cancelCoreDownload() => _downloader.cancelDownload();

  /// Why [m] cannot be installed here, or null when it can.
  ///
  /// A manifest that says `download` on a platform with no published asset is
  /// not installable: the Core Manager says so instead of offering a button
  /// that would fail. The sentence comes from the generated release map, so
  /// the message and the assets never disagree.
  String? coreUnavailableReason(CoreManifest m) {
    final key = CorePathResolver.currentPlatformKey();
    final delivery = m.delivery[Platform.operatingSystem];
    String plainAbsence() =>
        coreRelease?.unavailableMessage(key) ?? 'Not available on this device';
    if (delivery == null || delivery == 'absent') {
      return plainAbsence();
    }
    // A download core needs a published asset for this exact platform-arch.
    // The generator never lists an asset without a pin, so the asset map is
    // the single source of truth for what can actually be installed.
    if (delivery == 'download') {
      final release = coreRelease;
      if (release == null || release.assetName(key, m.id) == null) {
        return plainAbsence();
      }
      return null;
    }
    // Bundled cores install offline — except on a platform that publishes
    // no binaries at all (today: Windows). There is no verified build to
    // install there, so offering the button would be a lie.
    final release = coreRelease;
    if (m.artifacts[key] == null &&
        release != null &&
        !release.hasAssetsFor(key) &&
        release.unavailableMessage(key) != null) {
      return plainAbsence();
    }
    return null;
  }

  /// Adds a core to the registry. Download-delivery cores without a
  /// verified vault copy are fetched first (sha256-checked against the
  /// manifest pin inside [CoreDownloader]); everything else marks the
  /// already-staged copy as added. Throws [StateError] with a
  /// user-facing message on download failure — the registry is only
  /// told about verified bytes.
  Future<void> addCore(CoreManifest m) async {
    final key = CorePathResolver.currentPlatformKey();
    // Never register a core with a pin from a different platform: the pin
    // describes bytes that cannot exist here, so the install could never be
    // played. The Core Manager hides the button; this is the last gate.
    final pin = m.artifacts[key];
    if (pin == null) {
      throw CoreDownloadException(
        CoreDownloadFailure.noAssetForPlatform,
        'No verified ${m.name} build exists for this device.',
      );
    }
    final provider = _coreDirProvider;
    final inApp = coresInApp;
    if (inApp != null) {
      if (await CoreDiscovery(Directory(inApp)).verifiedPath(m) == null) {
        throw CoreDownloadException(
          CoreDownloadFailure.noAssetForPlatform,
          'No verified ${m.name} build exists for this device.',
        );
      }
    } else if (!needsDownload(m) && provider != null) {
      // A bundled core removed earlier has no vault copy left. Re-stage its
      // verified bytes from the app bundle before marking it installed again,
      // or the next launch would fail to find a core.
      final resolver = CorePathResolver(provider, const PlatformHashVerifier());
      if (await resolver.resolve(m) == null) {
        await CoreStagingService(dirs: provider).ensureStaged(catalog: [m]);
        if (await resolver.resolve(m) == null) {
          throw CoreDownloadException(
            CoreDownloadFailure.noAssetForPlatform,
            'No verified ${m.name} build exists for this device.',
          );
        }
      }
    }
    if (needsDownload(m)) {
      final resolver = CorePathResolver(
        provider ?? PlatformLocalDataDirProvider(),
        const PlatformHashVerifier(),
      );
      if (await resolver.resolve(m) == null) {
        final release = coreRelease;
        if (release == null) {
          throw CoreDownloadException(
            CoreDownloadFailure.noAssetForPlatform,
            'Release metadata is missing for this device.',
          );
        }
        beginCoreDownload();
        await _downloader.download(
          manifest: m,
          release: release,
          platformKey: key,
          registry: registry,
        );
        return; // verified + installed inside the downloader
      }
    }
    registry.install(m, expectedSha256: pin);
  }

  /// Uninstalls a core completely: verified artifact, pin sidecar, any
  /// half-downloaded part, and the registry's install/pin state. Games are
  /// kept; those that used this core move to another installed core that can
  /// open them, or are left unassigned so launch shows a clear message.
  ///
  /// File cleanup is skipped for ephemeral states with no directory provider
  /// so tests never touch a developer's real application-support directory.
  Future<void> removeCore(CoreManifest m) async {
    final provider = _coreDirProvider;
    if (provider != null) {
      final dir = await provider.localDataDir();
      final coreDir = Directory('${dir.path}/cores/${m.id}');
      try {
        if (coreDir.existsSync()) {
          await coreDir.delete(recursive: true);
        }
      } catch (_) {
        // A locked file must not leave the app in a worse state: the
        // registry is still updated below, and discovery never sees the core.
      }
    }
    registry.remove(m.id);
    for (final game in games.where((g) => g.coreId == m.id).toList()) {
      final replacement = registry.compatibleCores(game.extension).firstOrNull;
      setCore(game.id, replacement?.id ?? '');
    }
    notifyListeners();
  }

  /// Persists current state; await before reporting a durable UI operation.
  Future<void> persist() async {
    final p = persistence;
    if (p == null) return;
    await p.saveAll(
      PersistedState(
        games: games,
        cheatsByGame: cheatsByGame,
        settings: _settings,
      ),
    );
  }

  Future<void> _persist() => persist();

  // --- games ---
  void toggleFavorite(String id) {
    games = games
        .map((g) => g.id == id ? g.copyWith(favorite: !g.favorite) : g)
        .toList();
    notifyListeners();
    _persist();
  }

  /// Finds titles and covers for the library, when the user turned that on.
  late final GameLookup lookup = GameLookup(this);

  /// Takes over what a lookup found, by game id.
  Future<void> setMatches(Map<String, CatalogGame> found) async {
    if (found.isEmpty || _disposed) return;
    games = [
      for (final g in games)
        switch (found[g.id]) {
          final CatalogGame m when !g.matched => g.withMatch(
            title: m.title,
            catalogName: m.name,
            year: m.year,
            genre: m.genre,
          ),
          _ => g,
        },
    ];
    notifyListeners();
    await _persist();
  }

  /// The user's own answer to which game [id] is; null keeps the file's name.
  Future<void> chooseMatch(String id, CatalogGame? match) async {
    games = [
      for (final g in games)
        if (g.id != id)
          g
        else
          g.withMatch(
            title:
                match?.title ??
                gameTitle(filePath: g.filePath, headerTitle: g.headerTitle),
            catalogName: match?.name ?? '',
            year: match?.year,
            genre: match?.genre ?? '',
            chosen: true,
          ),
    ];
    notifyListeners();
    await _persist();
  }

  void setCore(String id, String coreId) {
    games = games
        .map((g) => g.id == id ? g.copyWith(coreId: coreId) : g)
        .toList();
    notifyListeners();
    _persist();
  }

  void addGame(GameEntry game) {
    games = [...games, game];
    notifyListeners();
    _persist();
  }

  /// Settings key of one game's recorded play time, in milliseconds.
  static String playtimeKey(String id) => 'playtime.$id';

  /// Milliseconds [id] has been played, or 0 when nothing is recorded.
  int playtimeFor(String id) {
    final raw = _settings[playtimeKey(id)];
    return raw is num ? raw.toInt() : 0;
  }

  /// Adds [ms] to [id]'s recorded play time. The value is written at once, so
  /// a crash can lose at most what the caller has not handed over yet.
  Future<void> addPlaytime(String id, int ms) async {
    if (ms <= 0) return;
    await setSetting(playtimeKey(id), playtimeFor(id) + ms);
  }

  void removeGame(String id) {
    games = games.where((g) => g.id != id).toList();
    // The game's saves stay in the vault, so its play time stays with them:
    // Undo (or adding the game back) finds both again.
    notifyListeners();
    _persist();
  }

  // --- collections ---
  static const collectionsKey = 'collections';

  /// The user's own lists of games, in the user's order.
  List<GameCollection> get collections {
    final raw = _settings[collectionsKey];
    return [
      if (raw is List)
        for (final entry in raw) ?GameCollection.fromJson(entry),
    ];
  }

  /// The games of [collection] that are in the library now.
  List<GameEntry> gamesIn(GameCollection collection) => [
    for (final g in games)
      if (collection.contains(g.id)) g,
  ];

  /// What is wrong with [name] for a collection, or null. The collection
  /// [except] may keep its own name.
  String? collectionNameProblem(String name, {String? except}) {
    final wanted = name.trim().toLowerCase();
    if (wanted.isEmpty) return 'Type a name.';
    final taken = collections.any(
      (c) => c.id != except && c.name.toLowerCase() == wanted,
    );
    return taken ? 'You already have a collection with this name.' : null;
  }

  Future<void> _setCollections(Iterable<GameCollection> all) =>
      setSetting(collectionsKey, [for (final c in all) c.toJson()]);

  /// Makes a collection called [name], with [gameId] in it if one is given.
  Future<void> addCollection(String name, {String? gameId}) => _setCollections([
    ...collections,
    GameCollection(
      id: DateTime.now().microsecondsSinceEpoch.toRadixString(36),
      name: name.trim(),
      gameIds: [?gameId],
    ),
  ]);

  Future<void> _changeCollection(
    String id,
    GameCollection Function(GameCollection) change,
  ) => _setCollections([
    for (final c in collections) c.id == id ? change(c) : c,
  ]);

  Future<void> renameCollection(String id, String name) =>
      _changeCollection(id, (c) => c.copyWith(name: name.trim()));

  Future<void> setInCollection(String id, String gameId, bool included) =>
      _changeCollection(
        id,
        (c) => c.copyWith(
          gameIds: [
            for (final g in c.gameIds)
              if (g != gameId) g,
            if (included) gameId,
          ],
        ),
      );

  /// Moves a collection [by] places in the user's order.
  Future<void> moveCollection(String id, int by) async {
    final all = collections;
    final from = all.indexWhere((c) => c.id == id);
    if (from < 0) return;
    final to = (from + by).clamp(0, all.length - 1);
    all.insert(to, all.removeAt(from));
    await _setCollections(all);
  }

  Future<void> deleteCollection(String id) =>
      _setCollections(collections.where((c) => c.id != id));

  void recordPlay(String id) {
    final now = DateTime.now().millisecondsSinceEpoch;
    games = games
        .map((g) => g.id == id ? g.copyWith(lastPlayedMs: now) : g)
        .toList();
    notifyListeners();
    _persist();
  }

  void setStateCount(String id, int count) {
    games = games
        .map((g) => g.id == id ? g.copyWith(stateCount: count) : g)
        .toList();
    notifyListeners();
    _persist();
  }

  // --- cheats ---
  List<CheatEntry> cheatsFor(String gameId) =>
      List.unmodifiable(cheatsByGame[gameId] ?? const []);

  void addCheat(String gameId, CheatEntry cheat) {
    cheatsByGame[gameId] = [...cheatsFor(gameId), cheat];
    _syncCheatCount(gameId);
    _persist();
  }

  void toggleCheat(String gameId, int index) {
    cheatsByGame[gameId] = cheatsFor(
      gameId,
    ).map((c) => c.index == index ? c.toggled() : c).toList();
    _syncCheatCount(gameId);
    _persist();
  }

  void deleteCheat(String gameId, int index) {
    cheatsByGame[gameId] = cheatsFor(
      gameId,
    ).where((c) => c.index != index).toList();
    _syncCheatCount(gameId);
    _persist();
  }

  void importCheats(String gameId, String chtText) {
    cheatsByGame[gameId] = parseCht(chtText);
    _syncCheatCount(gameId);
    _persist();
  }

  void _syncCheatCount(String gameId) {
    final on = cheatsFor(gameId).where((c) => c.enabled).length;
    games = games
        .map((g) => g.id == gameId ? g.copyWith(cheatsOn: on) : g)
        .toList();
    notifyListeners();
  }

  // --- ROM folders: watched roots, auto-scanned on launch + on demand ---
  static const romFoldersKey = 'romFolders';

  /// Folders the user registered via "Add ROM folder". Persisted in settings.
  List<String> get romFolders {
    final raw = _settings[romFoldersKey];
    if (raw is! List) return const [];
    return [
      for (final e in raw)
        if (e is String && e.isNotEmpty) e,
    ];
  }

  Future<void> addRomFolder(String path) async {
    final next = [...romFolders];
    if (!next.contains(path)) next.add(path);
    await setSetting(romFoldersKey, next);
  }

  Future<void> removeRomFolder(String path) async {
    await setSetting(romFoldersKey, [
      for (final p in romFolders)
        if (p != path) p,
    ]);
  }

  // --- managed "ezCORE ROMs" folder: one home for imported games ---

  /// Setting keys for the managed folder path and its one-time offer.
  static const romsFolderKey = 'ezcoreRomsFolder';
  static const romsFolderPromptKey = 'ezcoreRomsFolderPrompted';

  /// Where the managed folder goes when the player picks another place than
  /// Documents (null = the platform Documents directory).
  static const romsFolderBaseKey = 'ezcoreRomsFolderBase';

  /// Path of the managed folder, once the user opted in (null otherwise).
  String? get ezcoreRomsFolder {
    final raw = _settings[romsFolderKey];
    return raw is String && raw.isNotEmpty ? raw : null;
  }

  /// Whether the create-folder question has been answered (either way).
  bool get romsFolderPrompted => _settings[romsFolderPromptKey] == true;

  /// Base directory hosting the managed folder: injected seam in tests;
  /// production resolves the platform Documents directory (user-visible —
  /// the point of the folder is that the player can find it directly),
  /// with a `~/Documents` fallback where path_provider is unavailable.
  Future<Directory> _romsBaseDir() async {
    final inject = documentsProvider;
    if (inject != null) return inject();
    try {
      return await getApplicationDocumentsDirectory();
    } catch (_) {
      final home = Platform.environment['HOME'] ?? Directory.systemTemp.path;
      final docs = Directory('$home${Platform.pathSeparator}Documents');
      if (!docs.existsSync()) docs.createSync(recursive: true);
      return docs;
    }
  }

  /// Where the managed folder would be created right now, without creating
  /// it: the offer shows the full path before the player agrees.
  Future<String> plannedRomsFolderPath() async {
    final chosen = _settings[romsFolderBaseKey];
    final base = chosen is String && chosen.isNotEmpty
        ? Directory(chosen)
        : await _romsBaseDir();
    return '${base.path}${Platform.pathSeparator}ezCORE ROMs';
  }

  /// A cloud service that syncs [path] (its own folder, or one above it),
  /// or null for a plain local folder.
  ///
  /// A games folder inside a synced tree is copied to the cloud on every
  /// import and can be half-synced while a game reads it, so the offer warns
  /// instead of silently choosing it.
  static String? cloudServiceFor(String path) {
    final parts = path
        .split(RegExp(r'[\\/]'))
        .map((p) => p.toLowerCase().trim())
        .toList();
    const services = <(String, String)>[
      ('onedrive', 'OneDrive'),
      ('icloud drive', 'iCloud Drive'),
      ('mobile documents', 'iCloud Drive'),
      ('dropbox', 'Dropbox'),
      ('google drive', 'Google Drive'),
      ('googledrive', 'Google Drive'),
    ];
    for (final (needle, name) in services) {
      if (parts.any((p) => p == needle || p.startsWith('$needle '))) {
        return name;
      }
    }
    return null;
  }

  /// Puts the managed folder under [dir] instead of Documents. The folder
  /// itself is created by [createEzcoreRomsFolder], after the player agrees.
  Future<void> chooseRomsFolderBase(String dir) =>
      setSetting(romsFolderBaseKey, dir);

  /// Creates `<Documents>/ezCORE ROMs`, registers it as a watched ROM
  /// folder, and records the prompt as answered. Idempotent: repeat
  /// calls return the same path without duplicating watch entries.
  Future<String> createEzcoreRomsFolder() async {
    final dir = Directory(await plannedRomsFolderPath());
    if (!dir.existsSync()) dir.createSync(recursive: true);
    if (ezcoreRomsFolder != dir.path) {
      await setSetting(romsFolderKey, dir.path);
    }
    if (!romFolders.contains(dir.path)) await addRomFolder(dir.path);
    if (!romsFolderPrompted) await setSetting(romsFolderPromptKey, true);
    return dir.path;
  }

  /// Records a dismissed prompt — offered once, never nagged again.
  Future<void> declineEzcoreRomsFolder() =>
      setSetting(romsFolderPromptKey, true);

  /// Game files bigger than this stay where they are instead of being
  /// copied into the managed "ezCORE ROMs" folder: a disc image is many
  /// gigabytes, the copy would double it on a phone, and the file works in
  /// place. Matches the runtime's own ceiling for one content payload.
  static const int copyIntoRomsFolderMaxBytes = 512 * 1024 * 1024;

  /// Copies files in [paths] into the managed folder and returns the
  /// paths to import from. Identity for directories (scanned in place),
  /// missing paths (per-item errors must survive), files already
  /// inside the folder, and files larger than
  /// [copyIntoRomsFolderMaxBytes] (a disc image stays where it is and is
  /// scanned there). A same-name collision with identical content
  /// reuses the existing copy (SHA-256, not just size); different
  /// content gets a ` (2)` suffix. No-op without an opted-in folder.
  Future<List<String>> copyGamesIntoRomsFolder(Iterable<String> paths) async {
    final folder = ezcoreRomsFolder;
    if (folder == null) return paths.toList();
    final dir = Directory(folder);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final sep = Platform.pathSeparator;
    final inside = '$folder$sep';
    final hashes = const PlatformHashVerifier();
    final out = <String>[];
    for (final p in paths) {
      final src = File(p);
      if (p.startsWith(inside) ||
          !src.existsSync() ||
          FileSystemEntity.isDirectorySync(p) ||
          src.lengthSync() > copyIntoRomsFolderMaxBytes) {
        out.add(p);
        continue;
      }
      // A picker can hand back a path with either separator; the last
      // segment is the name regardless of which one the platform used.
      final name = p.split(RegExp(r'[\\/]')).last;
      var destPath = '$folder$sep$name';
      if (File(destPath).existsSync()) {
        final srcSha = await hashes.sha256File(p);
        if (srcSha == await hashes.sha256File(destPath)) {
          out.add(destPath); // already home with the same bytes
          continue;
        }
        final dot = name.lastIndexOf('.');
        final stem = dot > 0 ? name.substring(0, dot) : name;
        final ext = dot > 0 ? name.substring(dot) : '';
        var n = 2;
        destPath = '$folder$sep$stem ($n)$ext';
        while (File(destPath).existsSync() &&
            await hashes.sha256File(destPath) != srcSha) {
          n++;
          destPath = '$folder$sep$stem ($n)$ext';
        }
      }
      if (!File(destPath).existsSync()) await src.copy(destPath);
      out.add(destPath);
    }
    return out;
  }

  /// Re-scans every registered folder (recursive, core-matched) and adds
  /// anything new to the library. Also prunes entries whose file vanished
  /// while its folder still exists — but never prunes when the folder
  /// itself is gone (unplugged drive), so missing mounts can't wipe games.
  Future<RescanReport> rescanRomFolders() async {
    final folders = romFolders.where((p) => Directory(p).existsSync()).toList();
    if (folders.isEmpty || registry.catalog.isEmpty) {
      return const RescanReport();
    }
    final importer = ContentImporter(const PlatformHashVerifier());
    final catalog = {for (final m in registry.catalog) m.id: m};
    final known = games.map((g) => g.sha1).toSet();
    // Zips already in the library are not unpacked again on every start.
    final archives = {
      for (final g in games)
        if (GameArchive.holdsGame(g.filePath, g.extension)) g.filePath,
    };
    final added = <String>{};
    var scanned = 0;
    for (final folder in folders) {
      final scan = await importer.scanDirectory(
        folder,
        knownShas: known,
        catalog: catalog,
        knownArchives: archives,
      );
      for (final result in scan.results) {
        if (result.isSuccess && result.game != null) {
          addGame(result.game!);
          known.add(result.game!.sha1);
          added.add(result.game!.id);
        }
      }
      scanned++;
    }
    // Prune: remove games whose file is gone but folder still exists
    var pruned = 0;
    final liveRoots = romFolders.where((p) => Directory(p).existsSync());
    final livePaths = <String>{};
    for (final root in liveRoots) {
      final dir = Directory(root);
      if (!dir.existsSync()) continue;
      for (final entity in dir.listSync(recursive: true, followLinks: false)) {
        if (entity is File) livePaths.add(entity.path);
      }
    }
    final before = games.length;
    games = games.where((g) {
      if (livePaths.contains(g.filePath)) return true;
      // File gone — keep only when contentPresentFor says the folder is gone.
      return contentPresentFor(g, romFolders);
    }).toList();
    pruned += before - games.length;

    // Backfill file sizes recorded before the importer stored them, so
    // the game page shows real sizes instead of "unknown size".
    var sized = 0;
    games = games.map((g) {
      if (g.fileSize > 0) return g;
      final f = File(g.filePath);
      if (!f.existsSync()) return g;
      final length = f.lengthSync();
      if (length <= 0) return g;
      sized++;
      return g.copyWith(fileSize: length);
    }).toList();

    // Reconcile entries imported under older rules: re-identify content
    // and (a) drop files no core can actually play (a Doom WAD listed as
    // GameCube, a raw disc track listed as Dreamcast), (b) relabel a
    // wrong system/core, (c) dedupe the same content imported from two
    // paths (same id). Files whose image is gone stay untouched — an
    // unplugged drive must not wipe the library.
    var removed = 0;
    var relabeled = 0;
    final kept = <GameEntry>[];
    final seenIds = <String>{};
    for (final game in games) {
      final file = File(game.filePath);
      if (!file.existsSync()) {
        kept.add(game);
        continue;
      }
      if (seenIds.contains(game.id)) {
        removed++;
        continue; // exact duplicate (same sha -> same id)
      }
      seenIds.add(game.id);
      final identity = await importer.identifyFile(
        game.filePath,
        game.extension,
      );
      if (identity.rejected) {
        removed++;
        continue; // no core can play this file
      }
      var entry = game;
      final detected = identity.system;
      if (detected != null && detected != game.system) {
        // Relabel the system. Keep the remembered core when it can play
        // the detected system (the user may have chosen it); re-select
        // only when it cannot.
        final current = catalog[game.coreId];
        final currentCanPlay =
            current != null && current.systems.contains(detected);
        final core = currentCanPlay
            ? current
            : ContentImporter.selectCore(catalog, game.extension, detected);
        entry = game.copyWith(
          system: detected,
          coreId: core?.id ?? game.coreId,
        );
        relabeled++;
      }
      kept.add(entry);
    }
    games = kept;
    pruned += removed;

    if (added.isNotEmpty && lookup.enabled) {
      unawaited(lookup.run(only: added));
    }
    if (added.isNotEmpty || pruned > 0 || sized > 0 || relabeled > 0) {
      notifyListeners();
      await _persist();
    }
    return RescanReport(
      added: added.length,
      pruned: pruned,
      relabeled: relabeled,
      foldersScanned: scanned,
    );
  }

  // --- settings ---
  Future<void> setSetting(String key, dynamic value) async {
    _settings = {..._settings, key: value};
    notifyListeners();
    await _persist();
  }

  /// Persisted per-core option overrides: `{coreId: {optionKey: value}}`.
  static const coreOptionsKey = 'coreOptions';

  /// Persisted per-game option overrides: `{gameId: {optionKey: value}}`.
  static const gameCoreOptionsKey = 'gameCoreOptions';

  /// The option values to hand a core when [gameId] starts on [coreId].
  ///
  /// Resolved through [CoreOptionsResolver]: a per-game value beats a
  /// per-core value. Only keys someone actually set appear; everything else
  /// stays at the core's own default. A malformed persisted entry is skipped
  /// rather than thrown, because a bad preference must never block a game.
  Map<String, String> coreOptionsFor({
    required String coreId,
    required String gameId,
  }) {
    final resolver = CoreOptionsResolver();
    // The core layer is the manifest's recommendation overlaid by the user's
    // own per-core choice, so the user always wins over the manifest.
    final manifest = registry.catalog.where((m) => m.id == coreId);
    if (manifest.isNotEmpty) {
      manifest.first.defaultOptions.forEach(resolver.setCore);
    }
    _optionLayer(coreOptionsKey, coreId).forEach(resolver.setCore);
    _optionLayer(gameCoreOptionsKey, gameId).forEach(resolver.setGame);
    return {
      for (final e in resolver.resolveAll().entries) e.key: e.value.value,
    };
  }

  /// Sets (or, with a null [value], clears) a per-core option override.
  Future<void> setCoreOptionOverride(
    String coreId,
    String key,
    String? value,
  ) => _setOptionOverride(coreOptionsKey, coreId, key, value);

  /// Sets (or, with a null [value], clears) a per-game option override.
  Future<void> setGameCoreOptionOverride(
    String gameId,
    String key,
    String? value,
  ) => _setOptionOverride(gameCoreOptionsKey, gameId, key, value);

  Map<String, String> _optionLayer(String settingKey, String id) {
    final all = _settings[settingKey];
    if (all is! Map) return const {};
    final layer = all[id];
    if (layer is! Map) return const {};
    return {
      for (final e in layer.entries)
        if (e.key is String && e.value is String)
          e.key as String: e.value as String,
    };
  }

  Future<void> _setOptionOverride(
    String settingKey,
    String id,
    String key,
    String? value,
  ) async {
    final raw = _settings[settingKey];
    final all = <String, dynamic>{
      if (raw is Map)
        for (final e in raw.entries)
          if (e.key is String && e.value is Map) e.key as String: e.value,
    };
    final layer = Map<String, dynamic>.from(_optionLayer(settingKey, id));
    if (value == null) {
      layer.remove(key);
    } else {
      layer[key] = value;
    }
    if (layer.isEmpty) {
      all.remove(id);
    } else {
      all[id] = layer;
    }
    await setSetting(settingKey, all);
  }

  Future<void> removeSetting(String key) async {
    final next = Map<String, dynamic>.from(_settings)..remove(key);
    _settings = next;
    notifyListeners();
    await _persist();
  }

  // --- input: per-game remaps and turbo ---

  /// Persisted per-core controller remaps: `{coreId: {button: input}}`.
  static const inputRemapKey = 'inputRemap';

  /// Persisted per-game controller remaps: `{gameId: {button: input}}`.
  static const gameInputRemapKey = 'gameInputRemap';

  /// Persisted per-game turbo buttons: `{gameId: [button, ...]}`.
  static const gameTurboKey = 'gameTurbo';

  /// The remap to use for [gameId] on [coreId]: the game's own layer over the
  /// core's, over the defaults. Only saved entries appear.
  Map<String, String> inputRemapFor({
    required String coreId,
    required String gameId,
  }) => {
    ..._stringLayer(inputRemapKey, coreId),
    ..._stringLayer(gameInputRemapKey, gameId),
  };

  /// Sets (or, with a null [input], clears) one remap for a core or a game.
  Future<void> setInputRemap(
    String coreOrGameId,
    String button,
    String? input, {
    bool perGame = false,
  }) => _setLayerEntry(
    perGame ? gameInputRemapKey : inputRemapKey,
    coreOrGameId,
    button,
    input,
  );

  /// The buttons held as turbo for [gameId].
  List<String> turboFor(String gameId) {
    final raw = _settings[gameTurboKey];
    if (raw is! Map) return const [];
    final list = raw[gameId];
    if (list is! List) return const [];
    return [
      for (final b in list)
        if (b is String) b,
    ];
  }

  /// Turns turbo on or off for one button of one game.
  Future<void> setTurbo(String gameId, String button, bool on) async {
    final raw = _settings[gameTurboKey];
    final all = <String, dynamic>{
      if (raw is Map)
        for (final e in raw.entries)
          if (e.key is String && e.value is List) e.key as String: e.value,
    };
    final list = <String>{
      for (final b in turboFor(gameId))
        if (b != button) b,
      if (on) button,
    }.toList()..sort();
    if (list.isEmpty) {
      all.remove(gameId);
    } else {
      all[gameId] = list;
    }
    await setSetting(gameTurboKey, all);
  }

  Map<String, String> _stringLayer(String settingKey, String id) {
    final raw = _settings[settingKey];
    if (raw is! Map) return const {};
    final layer = raw[id];
    if (layer is! Map) return const {};
    return {
      for (final e in layer.entries)
        if (e.key is String && e.value is String)
          e.key as String: e.value as String,
    };
  }

  Future<void> _setLayerEntry(
    String settingKey,
    String id,
    String key,
    String? value,
  ) async {
    final raw = _settings[settingKey];
    final all = <String, dynamic>{
      if (raw is Map)
        for (final e in raw.entries)
          if (e.key is String && e.value is Map) e.key as String: e.value,
    };
    final layer = Map<String, dynamic>.from(_stringLayer(settingKey, id));
    if (value == null) {
      layer.remove(key);
    } else {
      layer[key] = value;
    }
    if (layer.isEmpty) {
      all.remove(id);
    } else {
      all[id] = layer;
    }
    await setSetting(settingKey, all);
  }

  @override
  void dispose() {
    _disposed = true;
    registry.removeListener(notifyListeners);
    super.dispose();
  }
}
