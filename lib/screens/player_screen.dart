// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../controls/control_layout.dart';
import '../controls/control_overlay.dart';
import '../controls/layout_editor.dart';
import '../controls/layout_store.dart';
import '../controls/phone_controls.dart';
import '../controls/retro_keys.dart';
import '../controls/stage_backdrop.dart';
import '../emu/core_session_backend.dart';
import '../emu/player_controller.dart';
import '../emu/play_clock.dart';
import '../emu/stuck_game.dart';
import '../emu/turbo_pulse.dart';
import '../emu/process_session_backend.dart';
import '../models/game_entry.dart';
import '../services/player_window.dart';
import '../services/bios_check.dart';
import '../services/core_discovery.dart';
import '../services/core_staging.dart';
import '../services/core_system_data.dart';
import '../services/cover_art.dart';
import '../services/gamepad.dart';
import '../services/game_archive.dart';
import '../services/human_time.dart';
import '../services/local_data_dir.dart';
import '../services/pad_mapping.dart';
import '../services/repo_layout.dart';
import '../services/runtime_loader.dart';
import '../services/scoped_files.dart';
import '../services/system_labels.dart';
import '../state/app_state.dart';
import '../state/folder_sync.dart';
import '../state/save_sync.dart';
import '../theme/layout.dart';
import '../theme/symbols.dart';
import '../theme/tokens.dart';
import '../widgets/collections_sheet.dart';
import '../widgets/controllers_sheet.dart';
import '../widgets/orbit_overlays.dart';
import '../widgets/orbit_widgets.dart';
import '../widgets/pad_navigator.dart';
import '../widgets/snapshot_menu.dart';
import '../widgets/tv_text.dart';
import 'cheats_screen.dart';
import 'memory_search_screen.dart';

/// The autosave slot's id (see `launch.dart`; repeated here so this screen
/// does not import the launcher that opens it).
const _autoSlot = 'auto';

/// Capture/test seam: a fixed picture and session so the design-parity
/// harness can render the stage without booting a native core.
///
/// Production leaves this null and every pixel comes from the running
/// session — the same seam [ImportScreen] uses for its scripted scan.
@visibleForTesting
class PlayerPreview {
  const PlayerPreview({
    this.frame,
    this.thumbnail,
    this.sessionMinutes = 0,
    this.touchControls,

    /// Whether the previewed core can save. Tests pass false to render the
    /// pause menu of a core with no save states at all.
    this.saveStates = true,

    /// Runs the session for a scripted save. Production leaves this null and
    /// the real worker opens through the launch path.
    this.backend,

    /// Capture seam for a scripted save. Production leaves this null and the
    /// live frame is encoded; tests use it to script a capture that fails.
    this.captureStill,
  });

  /// The picture a core would have produced.
  final ui.Image? frame;

  /// A still for the pause sheet, where the design shows a 4:3 thumbnail
  /// rather than the game's own shape. Falls back to [frame].
  final ui.Image? thumbnail;

  /// Minutes this session has been running, for the pause panel's subtitle.
  final int sessionMinutes;

  /// Forces the touch layer on or off, so the capture pass can render the
  /// phone states on a desktop test runner.
  final bool? touchControls;

  /// Whether the previewed core can save; see [PlayerPreview.saveStates].
  final bool saveStates;

  /// The session a scripted save talks to; see [PlayerPreview].
  final CoreSessionBackend? backend;

  /// The still a scripted save captures in place of the live frame; see
  /// [PlayerPreview].
  final Future<Uint8List?> Function(ui.Image? frame)? captureStill;
}

/// Orbit Player — a black stage with the game picture on it, a glass HUD
/// chip that fades after five seconds, and the "Take a breather" pause layer
/// (the picture recedes, the menu arrives). All emulation wiring preserved:
/// verified core launch, worker frames, PCM, pause, quick-save, fast-forward,
/// screenshot, touch pad, cheats, save/load, reset.
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.gameId,
    required this.state,
    this.initialSlot,
    this.preview,
  });
  final String gameId;
  final AppState state;

  /// Save slot to restore right after boot (Resume, or a chosen save).
  final String? initialSlot;

  /// Capture/test seam; see [PlayerPreview].
  final PlayerPreview? preview;

  /// Test seam: the acceptance harness sets this to keep the controller the
  /// screen creates, so it can read the run loop's statistics. Production
  /// leaves it null.
  static PlayerController Function()? debugPlayerFactory;

  /// Test seam: builds the play clock with a controllable time source, so a
  /// test can advance time without waiting for it. Production leaves it null
  /// and the clock measures real elapsed time.
  static PlayClock Function(Future<void> Function(int ms) sink)?
  debugPlayClockFactory;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen>
    with WidgetsBindingObserver {
  final player = PlayerScreen.debugPlayerFactory?.call() ?? PlayerController();
  final _scoped = createScopedFiles();
  final _gamepads = GamepadService.shared;
  VoidCallback? _cancelPad;
  VoidCallback? _cancelAxis;
  VoidCallback? _cancelConnection;
  VoidCallback? _cancelActivity;

  /// The controllers last seen, to say which one came or went.
  late var _knownPads = _gamepads.players.pads;

  /// The player is using a controller right now: one is connected, or one has
  /// sent input since the last touch. Touch controls step aside while it is,
  /// unless the player asked to keep them.
  bool _padInUse = false;

  /// Whether a connected controller hides the touch overlay (default on).
  bool get _hideTouchWithPad =>
      widget.state.settings['hideTouchWithPad'] as bool? ?? true;

  /// Staged vault cores (populated at startup by [CoreStagingService]).
  static String? _vaultCoresRoot() {
    final vault = CoreStagingService.vaultDir();
    return vault.existsSync() ? vault.path : null;
  }

  /// Release-bundle cores — the read-only fallback when staging hasn't run
  /// (or the vault was cleared): macOS `<app>/Contents/Resources/ezcore/cores`.
  static String? _bundledCoresRoot() {
    final roots = RepoLayout.bundledCoreRoots(
      executablePath: Platform.resolvedExecutable,
    );
    return roots.isEmpty ? null : roots.first;
  }

  bool get paused => player.paused;
  bool get fastForward => player.fastForward;
  bool get slowMotion => player.slowMotion;

  /// A session the UI can draw: a real one, or the capture's preview.
  bool get _running => player.running || widget.preview != null;

  /// Whether a snapshot can be taken at all. A real session reports it from
  /// the core; the capture seam supplies it so the no-saves state is
  /// renderable in a test.
  bool get _canSave => widget.preview?.saveStates ?? player.canSaveStates;

  /// The picture on the stage, from the core or the capture fixture.
  ui.Image? get _frame => player.frame ?? widget.preview?.frame;

  /// On-screen controls. On by default where touch is the main input,
  /// off on desktop (keyboard and pads); the player can flip it any time.
  bool padVisible = true;
  final _overlayKey = GlobalKey<ControlOverlayState>();
  late final _layouts = LayoutStore(widget.state);
  bool _menuOpen = false;
  bool _menuWasPaused = false;
  final _stageFocus = FocusNode(debugLabel: 'player-stage');
  final _resumeFocus = FocusNode(debugLabel: 'pause-resume');
  List<SaveSlot> _slots = const [];

  /// The still captured with each save, decoded for the snapshot cards.
  /// Slots without a still keep the design's striped placeholder.
  final Map<String, ui.Image> _stills = {};

  /// Bumped by each still load so a slower earlier read cannot paint over a
  /// newer one.
  int _stillLoad = 0;

  /// Slots the player pinned, for this game. A pinned snapshot is never
  /// overwritten by a save and its card shows a lock.
  Set<String> _locked = const {};

  String? _launchToast;
  Timer? _toastTimer;
  Timer? _hudTimer;
  Timer? _flashTimer;
  bool _flash = false;
  bool _hudVisible = true;

  /// Counts the time the game really runs into its recorded play time: paused,
  /// backgrounded or in the menu does not count, fast-forward counts real
  /// time. It writes about once a minute, so a crash loses at most a minute.
  late final _playClock =
      PlayerScreen.debugPlayClockFactory?.call(_recordPlaytime) ??
      PlayClock(sink: _recordPlaytime);

  /// The app is in front. A game left in the background is not being played.
  bool _inFront = true;

  /// The app paused the game because the player looked away, so the app also
  /// lets it go on. A pause the player chose is left alone.
  bool _pausedByApp = false;
  final _awake = ScreenAwake();
  final _window = const PlayerWindow();
  bool _fullScreen = false;
  String? launchError;
  bool leaving = false;
  late final Future<void> opening;

  bool _disposing = false;

  Future<void> _recordPlaytime(int ms) {
    if (_disposing) {
      final done = Completer<void>();
      // Defer AppState notification past widget teardown so listeners do not
      // trigger markNeedsBuild while the widget tree is locked.
      scheduleMicrotask(() async {
        try {
          await widget.state.addPlaytime(widget.gameId, ms);
          done.complete();
        } catch (e, st) {
          done.completeError(e, st);
        }
      });
      return done.future;
    }
    return widget.state.addPlaytime(widget.gameId, ms);
  }

  /// Starts or stops the play clock to match the session: it runs only while
  /// the game does, and so does the hold on the display.
  void _syncPlayClock() {
    final live =
        _inFront &&
        player.running &&
        !player.paused &&
        !leaving &&
        launchError == null;
    if (live) {
      _playClock.start();
      _awake.playing();
    } else {
      unawaited(_playClock.stop());
      if (_inFront && player.running && !leaving && launchError == null) {
        _awake.paused();
      } else {
        _awake.release();
      }
    }
  }

  @override
  void initState() {
    super.initState();
    player.applyFrameLoopSetting(widget.state.settings);
    // A core that ends its own main loop (ScummVM after a game is left) asks
    // the frontend to shut down; leaving the game screen is what that means
    // here, through the same exit path as the pause menu's Leave.
    player.onCoreShutdown = () => unawaited(_exit());
    WidgetsBinding.instance.addObserver(this);
    player.addListener(_refresh);
    // The game owns the controller while it runs; the menu navigator
    // gets it back while the pause menu or an editor is open.
    padNavigationEnabled.value = false;
    _cancelPad = _gamepads.onButton(_onPad);
    _cancelAxis = _gamepads.onAxis((e) {
      final r = e.retro;
      if (r == null || _menuOpen) return;
      _action(
        () => player.analog(e.port, r.$1, r.$2, (e.value * 32767).round()),
      );
    });
    // A connected controller makes the touch overlay redundant, so it hides
    // unless the player turned that off. Disconnecting brings it back, and so
    // does touching the picture. A platform that only reports the pad's first
    // input counts that input as connected.
    _gamepads.players
      ..newGame()
      ..addListener(_onPadsChanged);
    _padInUse = _gamepads.connectedPad != null;
    _cancelConnection = _gamepads.onConnection((connected, _) {
      if (!mounted) return;
      setState(() => _padInUse = connected);
    });
    _cancelActivity = _gamepads.onActivity(() {
      if (!mounted || _padInUse) return;
      setState(() => _padInUse = true);
    });
    padVisible =
        widget.preview?.touchControls ??
        widget.state.settings['touchOverlay'] as bool? ??
        (Platform.isAndroid || Platform.isIOS);
    final previewBackend = widget.preview?.backend;
    if (previewBackend != null) player.useBackend(previewBackend);
    _restartHudTimer();
    // A phone's own bars stay away during a game; a swipe shows them.
    unawaited(
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
    );
    if (widget.state.settings['startFullScreen'] == true) {
      unawaited(_window.setFullScreen(true));
    }
    unawaited(_loadSlots());
    opening = widget.preview != null ? Future<void>.value() : _launch();
    if (widget.preview != null) {
      final game = widget.state.games
          .where((g) => g.id == widget.gameId)
          .firstOrNull;
      _showLaunchToast(
        widget.initialSlot != null
            ? 'Picked up where you left off'
            : 'Starting ${game?.title ?? 'game'}',
      );
    }
  }

  void _refresh() {
    // A game that finished loading behind another app waits for the player.
    if (!_inFront) _pauseForApp();
    _syncPlayClock();
    if (mounted) setState(() {});
  }

  bool get launching =>
      launchError == null &&
      player.error == null &&
      !_running &&
      _frame == null;

  /// The HUD chip shows itself for five seconds after the picture appears.
  void _restartHudTimer() {
    _hudTimer?.cancel();
    if (!_hudVisible) setState(() => _hudVisible = true);
    _hudTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _hudVisible = false);
    });
  }

  /// Reloads the snapshot list. [withStills] waits for the stills too, for a
  /// caller that must show the saved picture before it answers the player.
  Future<void> _loadSlots({bool withStills = false}) async {
    try {
      final slots = await widget.state.saves.list(widget.gameId);
      // Autosave, then the numbered slots newest-first, then recovered
      // crash-safe snapshots at the end of the strip.
      int rank(SaveSlot s) => s.id == _autoSlot ? 0 : 1;
      slots.sort((a, b) {
        final byRank = rank(a).compareTo(rank(b));
        if (byRank != 0) return byRank;
        final aCrash = a.id.startsWith('crash');
        final bCrash = b.id.startsWith('crash');
        if (aCrash != bCrash) return aCrash ? 1 : -1;
        if (a.id == 'slot0' && b.id != 'slot0') return -1;
        if (b.id == 'slot0' && a.id != 'slot0') return 1;
        return b.modified.compareTo(a.modified);
      });
      if (!mounted) return;
      setState(() => _slots = slots);
      _locked = await widget.state.saves.locked(widget.gameId);
      if (!mounted) return;
      // Stills decode on their own; the strip must paint from the listing
      // without waiting for a picture to arrive.
      if (withStills) {
        await _loadStills(slots);
      } else {
        unawaited(_loadStills(slots));
      }
    } catch (_) {
      // The strip is display metadata; a read failure must not block play.
    }
  }

  /// Decodes the still captured with each save into [_stills]. A slot the
  /// provider has no still for is left out; its card keeps the striped
  /// placeholder the design uses for an empty slot.
  Future<void> _loadStills(List<SaveSlot> slots) async {
    final token = ++_stillLoad;
    final decoded = <String, ui.Image>{};
    for (final slot in slots) {
      try {
        final png = await widget.state.saves.thumbnail(widget.gameId, slot.id);
        if (png == null || png.isEmpty) continue;
        final codec = await ui.instantiateImageCodec(png);
        try {
          final frame = await codec.getNextFrame();
          decoded[slot.id] = frame.image;
        } finally {
          codec.dispose();
        }
      } catch (_) {
        // A still that will not decode leaves the design's placeholder.
      }
    }
    // A newer load has already been asked for, or the screen is gone: this
    // answer is stale, and showing it would replace fresher pictures.
    if (!mounted || token != _stillLoad) {
      for (final image in decoded.values) {
        image.dispose();
      }
      return;
    }
    final dropped = [
      for (final entry in _stills.entries)
        if (!identical(decoded[entry.key], entry.value)) entry.value,
    ];
    setState(() {
      _stills
        ..clear()
        ..addAll(decoded);
    });
    // The cards rebuild against the map now in state; the handles it no
    // longer holds are released once that paint is done.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final image in dropped) {
        image.dispose();
      }
    });
  }

  Future<void> _launch() async {
    // From now on the save files belong to the core.
    widget.state.sync.playing = widget.gameId;
    try {
      final game = widget.state.games.firstWhere((g) => g.id == widget.gameId);
      final manifests = widget.state.registry.catalog.where(
        (m) => m.id == game.coreId,
      );
      if (manifests.isEmpty) {
        throw StateError('Selected core is not in the catalog');
      }
      final manifest = manifests.single;
      if (!manifest.extensions.contains(game.extension)) {
        throw StateError('Core does not support this content');
      }
      final bios = await BiosCheck().check(manifest);
      if (!bios.satisfied) {
        final first =
            bios.missingRequired.firstOrNull ?? bios.missing.firstOrNull;
        throw StateError(
          first == null
              ? bios.guidance
              : 'Missing BIOS for ${manifest.id}: ${first.file.path}. '
                    'Add it from the BIOS screen, then try again.',
        );
      }
      final root =
          widget.state.coresInApp ??
          widget.state.settings['coreDirectory'] as String? ??
          Platform.environment['EZCORE_CORES_DIR'] ??
          _vaultCoresRoot() ??
          _bundledCoresRoot() ??
          RepoLayout.stagedCoresRoot(
            executablePath: Platform.resolvedExecutable,
          ) ??
          RepoLayout.coresRoot(executablePath: Platform.resolvedExecutable) ??
          RepoLayout.coresRoot() ??
          'native/cores';
      final corePath = await CoreDiscovery(
        Directory(root),
      ).verifiedPath(manifest);
      if (corePath == null) {
        throw StateError('No verified core installed for this platform');
      }
      // Sandboxed hosts grant ROM access only while held (macOS bookmarks;
      // passthrough elsewhere). The worker copies ROM bytes at open, so
      // holding for the open call is sufficient.
      await _scoped.withAccess(game.filePath, () async {
        if (!await File(game.filePath).exists()) {
          throw StateError('Content file does not exist');
        }
        if (!mounted || leaving) return;
        final data = await PlatformLocalDataDirProvider().localDataDir();
        final content = await openContent(game, data);
        final system = await Directory(
          '${data.path}/system',
        ).create(recursive: true);
        // The core's own data (core system data: Dolphin's Sys, PPSSPP's assets),
        // copied from beside the installed core once per core version.
        final systemData = await copySystemData(
          from: Directory('${File(corePath).parent.path}/system'),
          to: system,
          coreId: manifest.id,
          version: manifest.version,
          declared: manifest.systemData,
          biosFiles: manifest.biosFiles,
        );
        if (systemData.errors.isNotEmpty) {
          throw StateError(
            "This core's own data files are missing or invalid "
            '(${systemData.errors.first}). Reinstall the core.',
          );
        }
        for (final w in systemData.warnings) {
          debugPrint('ezcore: $w');
        }
        // Per-game SRAM dir: cores name battery files freely (some use
        // fixed names), so a shared dir would corrupt saves across games.
        final saves = await Directory(
          '${data.path}/sram/${game.id}',
        ).create(recursive: true);
        if (!mounted || leaving) return;
        final runtimeRef = await resolveRuntimeRef();
        // Crash protection (crash containment): off by default. When on, the core
        // runs in a separate helper process, so a crash ends only the game.
        // Loud, not silent, when the helper is missing: the user asked for
        // protection, so never quietly run without it.
        if (widget.state.settings['crashContainment'] == true) {
          final host = resolveCoreHostPath(runtimeRef);
          if (host == null) {
            throw StateError(
              'Crash protection is on, but its helper (ezcore_core_host) '
              'is not installed beside the runtime. Turn it off in '
              'Settings > Emulation, or reinstall ezCORE.',
            );
          }
          player.useBackend(ProcessSessionBackend(hostPath: host));
        }
        await player.open(
          runtimeRef: runtimeRef,
          corePath: corePath,
          contentPath: content.absolute.path,
          systemDir: system.path,
          saveDir: saves.path,
          coreOptions: widget.state.coreOptionsFor(
            coreId: manifest.id,
            gameId: game.id,
          ),
          // A core that used to keep every game's saves in the system folder
          // gets them copied into this game's own folder by the runtime, so an
          // update does not look like a lost save. The old files stay.
          saveCarryOver: [
            for (final e in manifest.saveCarryOver)
              (dir: e.dir, file: e.file, to: e.to),
          ],
          // The game's text language and the name it greets the player with.
          // English and no name until the player sets them.
          language:
              int.tryParse('${widget.state.settings['language'] ?? '0'}') ?? 0,
          username: '${widget.state.settings['username'] ?? ''}',
        );
      });
      // Only a session that actually started counts as a play. This runs after
      // an await, so its AppState notification cannot land during a build.
      widget.state.recordPlay(game.id);
      if (!mounted || leaving) return;
      // Session-start prefs (documented in Settings → Audio/Emulation).
      final prefs = widget.state.settings;
      player.muted = prefs['muted'] == true;
      player.volume =
          int.tryParse('${prefs['volume'] ?? '80'}')?.clamp(0, 100) ?? 80;
      player.fastSpeed =
          int.tryParse('${prefs['ffFrames'] ?? '4'}')?.clamp(1, 8) ?? 4;
      _syncPlayClock();
      await _applyCheats();
      if (_keyboardFirst && mounted) {
        orbitToast(
          context,
          'Keyboard and mouse go to the game. F12 opens the menu.',
        );
      }
      final slot = widget.initialSlot;
      if (slot != null && mounted && !leaving) {
        await _action(() => player.restore(widget.state.saves, game.id, slot));
      }
      if (mounted) {
        _showLaunchToast(
          slot != null
              ? 'Picked up where you left off'
              : 'Starting ${game.title}',
        );
        await _loadSlots();
      }
    } catch (e) {
      if (mounted) setState(() => launchError = 'Launch failed: $e');
    }
  }

  void _showLaunchToast(String message) {
    _toastTimer?.cancel();
    setState(() => _launchToast = message);
    _toastTimer = Timer(const Duration(milliseconds: 2600), () {
      if (mounted) setState(() => _launchToast = null);
    });
  }

  /// Pushes stored cheats into the live session. Silent unless the runtime
  /// cannot dispatch an index or the call itself fails.
  Future<void> _applyCheats() async {
    if (!mounted || leaving || !player.running) return;
    final game = widget.state.games.firstWhere((g) => g.id == widget.gameId);
    final cheats = widget.state.cheatsFor(game.id);
    if (cheats.isEmpty) return;
    try {
      final notDispatched = await player.applyCheats(cheats);
      if (notDispatched.isNotEmpty && mounted) {
        orbitToast(
          context,
          '${notDispatched.length} cheat(s) could not be dispatched',
        );
      }
    } catch (e) {
      if (mounted) orbitToast(context, 'Cheats did not apply: $e');
    }
  }

  Future<void> _refreshStateCount() async {
    try {
      final slots = await widget.state.saves.list(widget.gameId);
      widget.state.setStateCount(widget.gameId, slots.length);
    } catch (_) {
      // Count is display metadata; a listing failure must not break saves.
    }
  }

  Future<void> _action(
    Future<void> Function() operation, [
    String? success,
  ]) async {
    try {
      await operation();
      if (mounted && success != null) orbitToast(context, success);
    } catch (e) {
      if (mounted) orbitToast(context, e.toString());
    }
  }

  Future<void> _exit() async {
    if (leaving) return;
    leaving = true;
    _syncPlayClock();
    await opening;
    if (widget.state.settings['autosave'] != false) {
      await _autoSave();
    }
    await _action(player.close);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  void didChangeMetrics() {
    // F11 or the system can switch full screen while the menu shows it.
    if (_menuOpen && PlayerWindow.hasFullScreen) unawaited(_readFullScreen());
  }

  void _pauseForApp() {
    if (!player.running || player.paused || leaving) return;
    _pausedByApp = true;
    unawaited(_action(() => player.setPaused(true)));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _inFront = state == AppLifecycleState.resumed;
    if (_inFront && _pausedByApp) {
      _pausedByApp = false;
      if (!_menuOpen && !leaving) {
        unawaited(_action(() => player.setPaused(false)));
      }
    }
    _syncPlayClock();
    if (!_inFront) {
      // The worker's pause path releases every button, so the poller's view
      // of what it has emitted is now stale: forget it here or a control
      // still held on return produces no transition and never re-sent.
      _gamepads.forgetHeld();
      _pauseForApp();
      if (widget.state.settings['autosave'] != false) {
        unawaited(
          _autoSave().whenComplete(() {
            // The player may go on on another device now.
            if (state == AppLifecycleState.hidden) {
              unawaited(widget.state.sync.run(game: widget.gameId));
            }
          }),
        );
      }
    }
  }

  @override
  void dispose() {
    _disposing = true;
    padNavigationEnabled.value = true;
    leaving = true;
    _cancelPad?.call();
    _cancelAxis?.call();
    _cancelConnection?.call();
    _cancelActivity?.call();
    _gamepads.players.removeListener(_onPadsChanged);
    _turboPulse.stop();
    _hudTimer?.cancel();
    _toastTimer?.cancel();
    _flashTimer?.cancel();
    unawaited(_playClock.stop());
    _playClock.dispose();
    _awake.release();
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    for (final image in _stills.values) {
      image.dispose();
    }
    _stills.clear();
    _stageFocus.dispose();
    _resumeFocus.dispose();
    WidgetsBinding.instance.removeObserver(this);
    player.removeListener(_refresh);
    player.onCoreShutdown = null;
    unawaited(_release(player, opening, widget.state.sync, widget.gameId));
    super.dispose();
  }

  static Future<void> _release(
    PlayerController player,
    Future<void> opening,
    FolderSync sync,
    String game,
  ) async {
    await opening;
    player.dispose();
    try {
      await player.close();
    } on StuckGameException {
      return; // The core may still write to its save files.
    } catch (_) {
      // Reported where the game was closed.
    }
    sync.gameClosed(game);
  }

  Future<void> _screenshot() async {
    final image = await player.still();
    if (image == null) throw StateError('No video frame yet');
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) throw StateError('PNG encoding failed');
      final data = await PlatformLocalDataDirProvider().localDataDir();
      final folder = await Directory(
        '${data.path}/screenshots',
      ).create(recursive: true);
      final file = File(
        '${folder.path}/${DateTime.now().microsecondsSinceEpoch}.png',
      );
      await file.writeAsBytes(bytes.buffer.asUint8List(), flush: true);
      // Pin a copy as this game's cover so the library shows real captures.
      try {
        final game = widget.state.games.firstWhere(
          (g) => g.id == widget.gameId,
        );
        await pinCover(game.id, bytes.buffer.asUint8List());
      } catch (_) {
        // Cover pinning is best-effort; the screenshot itself is saved.
      }
      if (mounted) orbitToast(context, 'Screenshot saved');
    } finally {
      image.dispose();
    }
  }

  Future<void> _saveMoment() async {
    final now = DateTime.now();
    final stamp =
        '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}';
    // The numbered slot is the one the row names; the quick slot follows it.
    // A pinned slot is never overwritten, so a locked quick slot is left
    // alone and only the numbered snapshot is written.
    final quickLocked = _locked.contains('slot0');
    final overwritten = _slots.any((s) => s.id == 'slot0') && !quickLocked
        ? await widget.state.saves.download(widget.gameId, 'slot0')
        : null;
    final before = _slots.map((s) => s.id).toSet();
    // One encode serves both slots the save writes. A still that cannot be
    // captured leaves the save itself untouched.
    final still = await _captureStill();
    if (!quickLocked) {
      await player.save(widget.state.saves, widget.gameId, 'slot0');
    }
    await player.save(widget.state.saves, widget.gameId, 'slot-$stamp');
    if (still != null) {
      for (final slot in [if (!quickLocked) 'slot0', 'slot-$stamp']) {
        try {
          await widget.state.saves.putThumbnail(widget.gameId, slot, still);
        } catch (_) {
          // A save without its still is the behaviour before stills existed.
        }
      }
    }
    await _refreshStateCount();
    await _loadSlots(withStills: true);
    _flashSaved();
    if (!mounted) return;
    // The answer, at once: the picture is in the row (the reload above decoded
    // it) and the toast names the slot and the moment.
    final slot =
        _slots.where((s) => s.id == 'slot-$stamp').firstOrNull ??
        _slots.where((s) => s.id == 'slot0').firstOrNull;
    final label = slot == null ? 'your snapshot' : _slotLabel(slot).$1;
    _announce(
      'Saved to $label, just now',
      // Only an overwritten slot can be put back: keep the bytes it had.
      undo: overwritten != null ? () => _undoSave(overwritten, before) : null,
    );
  }

  /// Puts an overwritten quick slot back the way it was, and removes the new
  /// numbered snapshot the same save wrote.
  Future<void> _undoSave(Uint8List previous, Set<String> before) async {
    try {
      await widget.state.saves.upload(widget.gameId, 'slot0', previous);
      for (final slot in _slots.map((s) => s.id)) {
        if (!before.contains(slot) && slot != 'slot0') {
          await widget.state.saves.remove(widget.gameId, slot);
        }
      }
      await _loadSlots();
      await _refreshStateCount();
      if (mounted) _announce('Save undone');
    } catch (e) {
      if (mounted) _announce('Could not undo the save: $e');
    }
  }

  /// The current picture as PNG bytes. The frame is cloned before encoding
  /// and the clone released, because the player disposes its own handle. A
  /// missing frame, or an encode that fails, is not an error: the save goes
  /// on without a still.
  Future<Uint8List?> _captureStill() async {
    final scripted = widget.preview?.captureStill;
    if (scripted != null) {
      try {
        return await scripted(_frame);
      } catch (_) {
        return null;
      }
    }
    ui.Image? copy;
    try {
      copy = await player.still() ?? widget.preview?.frame?.clone();
      if (copy == null) return null;
      final data = await copy.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List();
    } catch (_) {
      return null;
    } finally {
      copy?.dispose();
    }
  }

  /// The design's shutter: the picture goes white at 40% and fades back out.
  /// The overlay lives inside [_frameCard] so it follows the frame's own
  /// recede and clip.
  void _flashSaved() {
    if (!mounted) return;
    _flashTimer?.cancel();
    setState(() => _flash = true);
    _flashTimer = Timer(const Duration(milliseconds: 200), () {
      if (mounted) setState(() => _flash = false);
    });
  }

  /// Shows an in-game answer at the bottom of the stage, with Undo when the
  /// action can be taken back. It uses the Orbit toast so every answer looks
  /// the same, and stays six seconds while Undo is offered.
  void _announce(
    String message, {
    VoidCallback? undo,
    String undoLabel = 'Undo',
    IconData icon = Symbols.bookmarkAdded,
  }) {
    if (!mounted) return;
    showOrbitToast(
      context,
      message: message,
      icon: icon,
      onUndo: undo,
      undoLabel: undoLabel,
    );
  }

  Future<void> _autoSave() async {
    if (!_canSave ||
        !player.running ||
        player.error != null ||
        launchError != null) {
      return;
    }
    try {
      await player.save(widget.state.saves, widget.gameId, _autoSlot);
      await _refreshStateCount();
      // The autosave keeps the picture the player leaves on, and the
      // library's cover follows it: the cover they started from shows where
      // they got to when they come back.
      final still = await _captureStill();
      if (still != null) {
        try {
          await widget.state.saves.putThumbnail(
            widget.gameId,
            _autoSlot,
            still,
          );
        } catch (_) {
          // A save without its still is the behaviour before stills existed.
        }
        await pinCover(widget.gameId, still);
      }
    } catch (_) {
      // Autosave is best-effort; explicit saves still report errors.
    }
  }

  void _buzz() {
    if (widget.state.settings['haptics'] == false) return;
    try {
      unawaited(HapticFeedback.lightImpact());
    } catch (_) {
      // No haptics channel on this platform; touch still works.
    }
  }

  /// One per player: Select on one controller and Start on another are two
  /// people playing, not a call for the menu.
  final _chords = <int, PadChord>{};
  late final _padMap = PadMapping(
    widget.state,
    coreId:
        widget.state.games
            .where((g) => g.id == widget.gameId)
            .firstOrNull
            ?.coreId ??
        '',
    gameId: widget.gameId,
  );

  /// Buttons the game holds as turbo: each press of one is pulsed, so a
  /// held fire button repeats instead of firing once. Per game, persisted.
  late final Set<String> _turbo = widget.state.turboFor(widget.gameId).toSet();

  /// Repeats a held turbo button on the port it came from.
  late final _turboPulse = TurboPulse(
    turbo: _turbo,
    release: (code, port) => _sendTurbo(code, port, false),
    press: (code, port) => _sendTurbo(code, port, true),
  );

  void _sendTurbo(String code, int port, bool pressed) {
    final id = _padMap.retroIdFor(code, player: port);
    if (id == null) return;
    _action(() => player.button(id, pressed, port: port));
  }

  /// Says which controller arrived, and as which player, or which one left.
  void _onPadsChanged() {
    final players = _gamepads.players;
    final now = players.pads;
    final came = now.where((p) => !_knownPads.contains(p)).firstOrNull;
    final left = _knownPads.where((p) => !now.contains(p)).firstOrNull;
    _knownPads = now;
    if (!mounted) return;
    setState(() {});
    if (came != null) {
      final number = players.playerOf(came.slot) + 1;
      _announce(
        '${players.labelOf(came)} is player $number',
        icon: Symbols.sportsEsports,
      );
    } else if (left != null) {
      _announce('${left.name} disconnected', icon: Symbols.sportsEsports);
    }
  }

  /// Controller input during play, through the user's button mapping.
  /// Select + Start together opens the pause menu (see [PadChord]), and the
  /// event's own port decides which player it drives, so a second pad is
  /// player two instead of a second copy of player one.
  void _onPad(GamepadEvent e) {
    final chord = _chords.putIfAbsent(e.port, PadChord.new);
    switch (chord.feed(e.code, e.pressed)) {
      case ChordResult.openMenu:
        for (final b in PadChord.buttons) {
          final id = _padMap.retroIdFor(b, player: e.port);
          if (id != null) _action(() => player.button(id, false, port: e.port));
        }
        unawaited(_openMenu());
        return;
      case ChordResult.swallow:
        return;
      case ChordResult.pass:
        break;
    }
    if (_menuOpen) return;
    // Settings can give a controller button to a host action. While it is
    // bound the button belongs to that action, press or release, and the game
    // never sees it.
    final quickSave = _boundButton('quickSaveButton');
    final fastForwardButton = _boundButton('fastForwardButton');
    if (e.code == quickSave || e.code == fastForwardButton) {
      if (e.pressed) {
        if (e.code == quickSave) {
          if (_canSave) unawaited(_action(_saveMoment));
        } else {
          unawaited(_hostInput('fast_forward'));
        }
      }
      return;
    }
    final id = _padMap.retroIdFor(e.code, player: e.port);
    if (id == null) return;
    if (_turbo.contains(e.code)) {
      // Turbo pulses a held button: the pulse repeats it until the player
      // lets go.
      if (e.pressed) {
        _turboPulse.down(e.code, e.port);
      } else {
        _turboPulse.up(e.code, e.port);
      }
      return;
    }
    _action(() => player.button(id, e.pressed, port: e.port));
  }

  /// The controller button bound to a host action in Settings, or null when
  /// the binding is unset.
  String? _boundButton(String key) {
    final raw = widget.state.settings[key];
    return raw is String && padButtons.contains(raw) ? raw : null;
  }

  Future<void> _hostInput(String input) async {
    switch (input) {
      case 'menu':
        await _openMenu();
      case 'fast_forward':
        setState(() => player.fastForward = !fastForward);
    }
  }

  /// Keyboard-and-mouse systems (DOS, adventures, computers): every key
  /// goes to the core and the pause menu moves from Esc to F12.
  bool get _keyboardFirst {
    final g = widget.state.games
        .where((g) => g.id == widget.gameId)
        .firstOrNull;
    return g != null && keyboardFirstSystems.contains(g.system);
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    // The app's own key, everywhere in the app; see main.dart.
    if (event.logicalKey == LogicalKeyboardKey.f11) {
      return KeyEventResult.handled;
    }
    final kbFirst = _keyboardFirst;
    final menuKey = kbFirst
        ? LogicalKeyboardKey.f12
        : LogicalKeyboardKey.escape;
    if (event.logicalKey == menuKey) {
      if (event is KeyDownEvent) {
        if (_menuOpen) {
          unawaited(_closeMenu());
        } else {
          unawaited(_openMenu());
        }
      }
      return KeyEventResult.handled;
    }
    // The pause menu owns the keyboard while it is open: arrows move focus,
    // Enter selects, Esc closes. Nothing reaches the core.
    if (_menuOpen) return KeyEventResult.ignored;
    // P pauses on console systems (handoff §4.2). A core that reads the
    // keyboard keeps every key, so keyboard-first systems skip this.
    if (!kbFirst && event.logicalKey == LogicalKeyboardKey.keyP) {
      if (event is KeyDownEvent) unawaited(_openMenu());
      return KeyEventResult.handled;
    }
    if (event is KeyRepeatEvent) return KeyEventResult.handled;
    final down = event is KeyDownEvent;
    // Every key reaches a core that reads the keyboard; cores that don't,
    // ignore it.
    final retroKey = retroKeys[event.logicalKey];
    if (retroKey != null) {
      final ch = down ? (event.character?.runes.firstOrNull ?? 0) : 0;
      _action(
        () => player.key(
          retroKey,
          down,
          character: ch,
          modifiers: retroModifiers(),
        ),
      );
    }
    // Console games also get the keyboard as a pad.
    int? padId;
    if (!kbFirst) {
      padId = {
        LogicalKeyboardKey.arrowUp: 4,
        LogicalKeyboardKey.arrowDown: 5,
        LogicalKeyboardKey.arrowLeft: 6,
        LogicalKeyboardKey.arrowRight: 7,
        LogicalKeyboardKey.keyZ: 0,
        LogicalKeyboardKey.keyX: 8,
        LogicalKeyboardKey.keyA: 1,
        LogicalKeyboardKey.keyS: 9,
        LogicalKeyboardKey.keyQ: 10,
        LogicalKeyboardKey.keyW: 11,
        LogicalKeyboardKey.enter: 3,
        LogicalKeyboardKey.shiftRight: 2,
      }[event.logicalKey];
      if (padId != null) _action(() => player.button(padId!, down));
    }
    return retroKey != null || padId != null
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  int _mouseButtons = 0;

  /// Mouse over the game: motion and buttons go to the core's mouse, and the
  /// cursor position drives its pointer. Touch on the picture (when the
  /// on-screen controls are hidden) drives the pointer too.
  void _onMouse(PointerEvent e, ScreenSpec screen, Size size) {
    if (_menuOpen) return;
    final frame = _frame;
    if (frame == null || !_running) return;
    final isMouse = e.kind == PointerDeviceKind.mouse;
    if (isMouse && e.delta != Offset.zero) {
      _action(() => player.mouseMove(e.delta.dx.round(), e.delta.dy.round()));
    }
    if (isMouse) {
      const ids = {
        kPrimaryMouseButton: 2,
        kSecondaryMouseButton: 3,
        kMiddleMouseButton: 6,
      };
      final now = e is PointerUpEvent || e is PointerCancelEvent
          ? 0
          : e.buttons;
      for (final MapEntry(key: bit, value: id) in ids.entries) {
        if ((now & bit) != (_mouseButtons & bit)) {
          _action(() => player.mouseButton(id, (now & bit) != 0));
        }
      }
      _mouseButtons = now;
    }
    final turned = player.rotation % 2 == 1;
    final displayAspect = turned
        ? frame.height / frame.width
        : frame.width / frame.height;
    final at = frameCoordinate(screen, size, displayAspect, e.localPosition);
    if (at != null) {
      // The picture is drawn turned, so a point picked on the displayed
      // picture is turned back into the core's own buffer coordinates.
      final inFrame = unturnFramePoint(at, player.rotation);
      final (x, y) = toPointer(inFrame);
      final pressed =
          e is! PointerUpEvent &&
          e is! PointerCancelEvent &&
          (isMouse ? (e.buttons & kPrimaryMouseButton) != 0 : e.down);
      _action(() => player.pointer(x, y, pressed));
    }
  }

  bool get _reduceMotion {
    if (widget.state.settings['motion'] == false) return true;
    return MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final game = widget.state.games.firstWhere((g) => g.id == widget.gameId);
    return TvTextFloor(
      child: PopScope(
        canPop: false,
        // Back (gesture or button) opens the pause menu; leaving the game is
        // a deliberate choice there, so a stray swipe never loses progress.
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (_menuOpen) {
            unawaited(_closeMenu());
          } else {
            unawaited(_openMenu());
          }
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Focus(
            focusNode: _stageFocus,
            autofocus: true,
            // Arrows in the pause menu must not land on the picture behind it.
            skipTraversal: true,
            onKeyEvent: _onKey,
            child: SafeArea(
              // The 10-foot layout keeps its 64 px title-safe area, so no
              // control or label sits in an edge a TV may crop.
              minimum: EdgeInsets.all(
                Layout.safeArea(Layout.modifierOf(context)),
              ),
              child: LayoutBuilder(
                builder: (context, c) => _stage(game, c.biggest),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Where the picture lands, in stage coordinates, for this build.
  ({Rect box, ScreenSpec screen}) _placement(
    Size size,
    ControlLayout layout,
    bool showControls,
    OrbitLayout family,
  ) {
    final frame = _frame;
    if (frame == null) {
      return (
        box: Offset.zero & size,
        screen: const ScreenSpec(rect: NormRect(0, 0, 1, 1)),
      );
    }
    // A turned picture is laid out by its displayed shape, not its buffer
    // shape: a quarter turn swaps width and height, so a vertical arcade
    // game's box is tall rather than wide.
    final turned = player.rotation % 2 == 1;
    final frameWidth = turned ? frame.height : frame.width;
    final frameHeight = turned ? frame.width : frame.height;
    ScreenSpec specFor(
      Rect box, {
      int split = 1,
      String arrange = 'stacked',
      double gap = 0,
    }) => ScreenSpec(
      rect: NormRect(
        box.left / size.width,
        box.top / size.height,
        box.width / size.width,
        box.height / size.height,
      ),
      split: split,
      arrange: arrange,
      gap: gap,
    );
    // Phone portrait: the picture runs edge to edge and keeps the game's
    // own shape. With the touch controls visible it sits above their band.
    if (family == OrbitLayout.phonePortrait) {
      // Design 2a: both screens run edge to edge across the phone, controls
      // below them. So the scale is the full width, capped only where the
      // touch controls begin (nothing may run under them) and, with no
      // controls, at 70% of the height so the picture stays above the HUD.
      final pinned = showControls || _menuOpen;
      final top = size.height * 0.0664;
      if (showControls && !_placesItself(layout, family)) {
        return _drawnPlacement(size, layout, frameWidth, frameHeight, family);
      }
      final lowest = showControls
          ? _controlsBand(layout, size).top
          : size.height * 0.70 + top;
      var scale = math.min(
        size.width / frameWidth,
        math.max(0.0, lowest - top - 2.0) / frameHeight,
      );
      if (showControls) {
        final free = _drawnPlacement(
          size,
          layout,
          frameWidth,
          frameHeight,
          family,
        );
        if (scale * frameWidth < free.box.width * 0.6) {
          return free;
        }
      }
      // Centred when the height cap makes it narrower, never pinned to the
      // left edge.
      final w = frameWidth * scale;
      final box = Rect.fromLTWH(
        (size.width - w) / 2,
        pinned ? top : (size.height - frameHeight * scale) / 2,
        w,
        frameHeight * scale,
      );
      return (
        box: box,
        screen: specFor(
          box,
          split: layout.screen.split,
          arrange: 'stacked',
          gap: 0.01,
        ),
      );
    }
    // Controls on: the picture goes where the board puts it, and the touch layer
    // may lie over it. That is the player's own choice when they moved the
    // controls (the layout editor) or when the core ships its own board (a
    // package layout): the automatic placement is tuned to the built-in
    // boards, and a board it was not drawn for can leave no room at all.
    final auto = _placesItself(layout, family);
    if (showControls && !auto) {
      return _drawnPlacement(size, layout, frameWidth, frameHeight, family);
    }
    // Built-in boards, controls on: the picture takes the free middle of
    // them, never a rectangle a control sits on. The design's whole-number
    // scale is kept whenever it fits; otherwise the picture gives way by a
    // smaller scale before a control ever overlaps it. The safety net: if
    // that would make the picture under 60% of the size the board gives it,
    // the board's own placement is used instead.
    if (showControls) {
      final band = _sideGutters(layout, size);
      final room = math.max(0.0, band.right - band.left);
      final tall = math.max(0.0, band.bottom);
      final fit = math.min(room / frameWidth, tall / frameHeight);
      final scale = _pictureScale(fit);
      final free = _drawnPlacement(
        size,
        layout,
        frameWidth,
        frameHeight,
        family,
      );
      if (scale * frameWidth < free.box.width * 0.6) return free;
      final w = frameWidth * scale;
      final h = frameHeight * scale;
      final box = Rect.fromLTWH(
        (band.left + band.right - w) / 2,
        math.max(0.0, (tall - h) / 2),
        w,
        h,
      );
      return (
        box: box,
        screen: specFor(
          box,
          split: layout.screen.split,
          arrange: layout.screen.arrange,
          gap: layout.screen.gap,
        ),
      );
    }
    // Desktop and tablet: the largest integer scale that fits, centred.
    // Only a frame larger than the stage falls back to a fractional fit.
    final fit = math.min(size.width / frameWidth, size.height / frameHeight);
    final scale = fit >= 1 ? fit.floorToDouble() : fit;
    final box = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: frameWidth * scale,
      height: frameHeight * scale,
    );
    return (box: box, screen: specFor(box));
  }

  /// Whether the app places the controls and the picture itself. It does for
  /// its own boards, and on a phone for a core's board too, whose controls
  /// are moved onto the phone board there. A board the player saved, or one a
  /// core ships for a larger window, is used exactly as it is drawn.

  bool _placesItself(ControlLayout layout, OrbitLayout family) {
    if (_layouts.custom(layout.id) != null) return false;
    if (Layout.isPhone(family)) return true;
    final game = widget.state.games
        .where((g) => g.id == widget.gameId)
        .firstOrNull;
    if (game == null) return true;
    return widget.state.packageLayouts.layoutFor(
          game.coreId,
          game.system,
          portrait: layout.orientation == LayoutOrientation.portrait,
        ) ==
        null;
  }

  /// The placement a board brings along, used where the automatic one is not: the
  /// layout's own screen rectangle on larger windows, the largest centred fit
  /// on phones. A control may lie over it: the board is the player's.
  ({Rect box, ScreenSpec screen}) _drawnPlacement(
    Size size,
    ControlLayout layout,
    int frameWidth,
    int frameHeight,
    OrbitLayout family,
  ) {
    if (!Layout.isPhone(family)) {
      return (
        box: layout.screen.rect.resolve(size.width, size.height),
        screen: layout.screen,
      );
    }
    final fit = math.min(size.width / frameWidth, size.height / frameHeight);
    final scale = fit >= 1 ? fit.floorToDouble() : fit;
    final box = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: frameWidth * scale,
      height: frameHeight * scale,
    );
    return (
      box: box,
      screen: ScreenSpec(
        rect: NormRect(
          box.left / size.width,
          box.top / size.height,
          box.width / size.width,
          box.height / size.height,
        ),
        split: layout.screen.split,
        arrange: layout.screen.arrange,
        gap: layout.screen.gap,
      ),
    );
  }

  /// The picture's scale for a fit of [fit] (the largest that fits at all).
  ///
  /// The design asks for the largest whole-number scale, so pixels stay
  /// square and crisp; but when the whole scale leaves more than a sixth of
  /// the room unused (a 2x picture in a space that would take 2.7x) the
  /// picture is as large as fits instead. It never exceeds [fit], so it never
  /// reaches a control.
  static double _pictureScale(double fit) {
    if (fit < 1) return fit;
    final whole = fit.floorToDouble();
    return whole >= fit * (1 - 0.15) ? whole : fit;
  }

  /// The free band between the touch controls on a sideways phone, in stage
  /// coordinates: right of the d-pad (and shoulders), left of the face
  /// cluster, above the bottom row of pills. The controls keep the gutters;
  /// the picture gets the middle.
  ({double left, double right, double bottom}) _sideGutters(
    ControlLayout layout,
    Size size,
  ) {
    double rightEdge = 0, leftEdge = size.width, bottomEdge = size.height;
    for (final c in layout.controls) {
      final r = c.rect.resolve(size.width, size.height);
      switch (c.id) {
        case 'dpad' || 'l' || 'l2' || 'z':
          rightEdge = math.max(rightEdge, r.right);
        case 'a' ||
            'b' ||
            'x' ||
            'y' ||
            'r' ||
            'r2' ||
            'triangle' ||
            'square' ||
            'circle' ||
            'cross' ||
            'ga' ||
            'gb' ||
            'gc' ||
            'i' ||
            'ii' ||
            'fire':
          leftEdge = math.min(leftEdge, r.left);
      }
      // The bottom row of pills (Select, Menu, Start) caps the picture from
      // below; the shoulders sit at the top and do not.
      if (c.id == 'select' || c.id == 'menu' || c.id == 'start') {
        bottomEdge = math.min(bottomEdge, r.top);
      }
    }
    // A little breathing room so a thumb resting on the d-pad's edge does
    // not also land on the picture.
    return (left: rightEdge + 8, right: leftEdge - 8, bottom: bottomEdge - 4);
  }

  /// The top edge of the touch controls on an upright phone: the lowest a
  /// full-width picture may reach without running under them.
  Rect _controlsBand(ControlLayout layout, Size size) {
    var top = size.height;
    for (final c in layout.controls) {
      final r = c.rect.resolve(size.width, size.height);
      top = math.min(top, r.top);
    }
    return Rect.fromLTRB(0, top, size.width, size.height);
  }

  Widget _stage(GameEntry game, Size size) {
    final portrait = size.height > size.width;
    final family = Layout.ofSize(
      size,
      portrait ? Orientation.portrait : Orientation.landscape,
    );
    final layout = _layouts.resolve(
      game.system,
      portrait: portrait,
      coreId: game.coreId,
    );
    final controlsLayout = _placesItself(layout, family)
        ? phoneControls(layout, portrait: family == OrbitLayout.phonePortrait)
        : layout;
    final showControls =
        padVisible &&
        _running &&
        !_menuOpen &&
        !(_padInUse && _hideTouchWithPad);
    final frame = _frame;
    final failed = launchError ?? player.error;
    final place = _placement(size, controlsLayout, showControls, family);
    // The painter works inside the picture's own box, so split screens
    // (a DS) keep their arrangement at any scale.
    final localSpec = ScreenSpec(
      rect: const NormRect(0, 0, 1, 1),
      split: place.screen.split,
      arrange: place.screen.arrange,
      gap: place.screen.gap,
    );
    final kind = switch (family) {
      OrbitLayout.phonePortrait => _PauseKind.sheet,
      OrbitLayout.phoneLandscape => _PauseKind.compact,
      _ => _PauseKind.panel,
    };
    final modifier = Layout.modifierOf(context);
    final tv = Layout.isTv(modifier);
    final metrics = _PauseMetrics.of(kind, size, tv: tv);
    final reduce = _reduceMotion;
    final phone = Layout.isPhone(family);
    final hasMenuControl = controlsLayout.controls.any((c) => c.id == 'menu');

    // Mouse always; touch only when the on-screen controls are hidden (the
    // overlay owns touch otherwise, and routes picture touches itself). With
    // a pad in use, a touch on the picture brings the overlay back for the
    // rest of the session, so the controls are hidden, never unreachable.
    void route(PointerEvent e) {
      if (e.kind == PointerDeviceKind.mouse || !showControls) {
        if (e.kind == PointerDeviceKind.touch &&
            !showControls &&
            padVisible &&
            _padInUse &&
            _hideTouchWithPad) {
          setState(() => _padInUse = false);
        }
        _onMouse(e, place.screen, size);
      }
    }

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        _restartHudTimer();
        route(e);
      },
      onPointerMove: route,
      onPointerHover: route,
      onPointerUp: route,
      onPointerCancel: route,
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: _menuOpen ? 1 : 0),
        duration: reduce ? const Duration(milliseconds: 160) : Tokens.moveDur,
        curve: Tokens.ease,
        builder: (context, t, _) {
          final dimmed = t > 0.001;
          return Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: StageBackdrop(
                  phone: phone,
                  landscape: family == OrbitLayout.phoneLandscape,
                ),
              ),
              if (frame != null && !phone && !player.usingTexture)
                Positioned.fill(
                  child: CustomPaint(
                    painter: _AmbientPainter(frame, dimmed ? 0.2 : 0.25),
                  ),
                ),
              if (frame != null)
                _frameCard(
                  size,
                  place.box,
                  localSpec,
                  frame,
                  metrics,
                  t,
                  reduce,
                ),
              if (frame == null || failed != null)
                Positioned.fromRect(
                  rect: place.box,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: failed != null
                          ? Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  failed,
                                  textAlign: TextAlign.center,
                                  style: Tokens.body(
                                    size: 13,
                                    color: Tokens.danger,
                                  ),
                                ),
                                const SizedBox(height: 16),
                                OrbitSecondary(
                                  label: 'Back to library',
                                  onPressed: _exit,
                                ),
                              ],
                            )
                          : launching
                          ? const CircularProgressIndicator(
                              color: Tokens.accent,
                            )
                          : Text(
                              'Waiting for video…',
                              style: Tokens.body(size: 12, color: Tokens.muted),
                            ),
                    ),
                  ),
                ),
              if (showControls)
                Positioned.fill(
                  child: ControlOverlay(
                    key: _overlayKey,
                    layout: controlsLayout,
                    onInput: (input, pressed) {
                      final id = retroPadId(input);
                      if (id != null) _action(() => player.button(id, pressed));
                    },
                    onHostInput: _hostInput,
                    onTouch: _buzz,
                    toFrame: (p, sz) => frame == null
                        ? null
                        : frameCoordinate(
                            place.screen,
                            sz,
                            player.rotation % 2 == 1
                                ? frame.height / frame.width
                                : frame.width / frame.height,
                            p,
                          ),
                    onPicture: (at, pressed) {
                      final (x, y) = toPointer(
                        unturnFramePoint(at, player.rotation),
                      );
                      _action(() => player.pointer(x, y, pressed));
                    },
                  ),
                ),
              if (showControls && family == OrbitLayout.phoneLandscape)
                _LandscapeActionBar(layout: controlsLayout, size: size),
              if (!showControls || !hasMenuControl)
                Positioned(
                  left: family == OrbitLayout.phonePortrait ? 0 : 28,
                  right: family == OrbitLayout.phonePortrait ? 0 : null,
                  top: family == OrbitLayout.phonePortrait ? 12 : 24,
                  child: IgnorePointer(
                    ignoring: !_hudVisible || dimmed,
                    child: AnimatedOpacity(
                      duration: reduce
                          ? const Duration(milliseconds: 160)
                          : Tokens.ambientDur,
                      opacity: _hudVisible && !dimmed ? 1 : 0,
                      child: Center(
                        heightFactor: 1,
                        child: _PlayerHud(
                          glyph: _pauseGlyph,
                          onTap: _openMenu,
                          compact: family == OrbitLayout.phonePortrait,
                        ),
                      ),
                    ),
                  ),
                ),
              if (fastForward || player.audioError != null)
                Positioned(
                  top: 72,
                  left: 28,
                  child: Text(
                    player.audioError ?? 'Fast-forward',
                    style: Tokens.body(
                      size: 12,
                      color: player.audioError != null
                          ? Tokens.danger
                          : Tokens.muted,
                    ),
                  ),
                ),
              if (player.speed > 1 && !dimmed)
                Positioned(
                  top: family == OrbitLayout.phonePortrait ? 12 : 24,
                  right: 28,
                  child: _SpeedPill(
                    speed: player.speed,
                    reached: player.reachedSpeed,
                    onTap: () => setState(() => player.fastForward = false),
                  ),
                ),
              if (t > 0)
                _pauseLayer(
                  game,
                  size,
                  place.box,
                  metrics,
                  t,
                  reduce: reduce,
                  tv: tv,
                ),
              if (!_menuOpen)
                Positioned(
                  top: family == OrbitLayout.phonePortrait ? 56 : 28,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: Center(
                      child: AnimatedSwitcher(
                        duration: Tokens.baseDur,
                        child: _launchToast == null
                            ? const SizedBox.shrink()
                            : _PlayerToast(
                                key: ValueKey(_launchToast),
                                message: _launchToast!,
                              ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  /// The key the pause action answers to, in the input's own glyphs.
  String get _pauseGlyph =>
      GamepadService.shared.connectedPad != null ? '+' : 'P';

  /// The native texture shows the runtime's own frame on desktop; other
  /// targets keep painting the decoded frame from the worker packet.
  Widget _videoPicture(ui.Image image, ScreenSpec local) {
    final id = player.textureId;
    if (id != null) {
      // The texture is the runtime's own frame, so a core that asked for
      // rotation gets the same turn here as a painted frame. libretro
      // counts counter-clockwise, RotatedBox clockwise.
      final turns = (4 - player.rotation % 4) % 4;
      final texture = Texture(
        key: const Key('player-texture-image'),
        textureId: id,
        filterQuality: FilterQuality.none,
      );
      if (turns == 0) return texture;
      return RotatedBox(quarterTurns: turns, child: texture);
    }
    return CustomPaint(
      painter: GamePicturePainter(image, local, rotation: player.rotation),
    );
  }

  Widget _frameCard(
    Size stage,
    Rect base,
    ScreenSpec local,
    ui.Image image,
    _PauseMetrics metrics,
    double t,
    bool reduce,
  ) {
    // Android presents through the runtime-owned surface. The widget samples
    // that surface directly; the one-pixel [image] only drives stage layout.
    final texture = player.video.view(key: const Key('player-texture'));
    if (texture != null) {
      return Positioned.fromRect(
        key: const Key('player-frame'),
        rect: base,
        child: Container(
          decoration: BoxDecoration(
            color: Colors.black,
            borderRadius: BorderRadius.circular(18 * t),
          ),
          clipBehavior: Clip.antiAlias,
          child: texture,
        ),
      );
    }
    if (metrics.kind == _PauseKind.sheet) {
      final target = metrics.sheetFrame(stage);
      final rect = Rect.lerp(base, target, t)!;
      final thumb = widget.preview?.thumbnail ?? image;
      return Positioned.fromRect(
        key: const Key('player-frame'),
        rect: rect,
        child: Transform(
          key: const Key('player-frame-tilt'),
          alignment: Alignment.center,
          // CSS `perspective(600px) rotateX(-10deg)`: the sheet's top edge
          // recedes a little, so the still reads as a tilted card.
          transform: Matrix4.identity()
            ..setEntry(3, 2, 1 / 600)
            ..rotateX(reduce ? 0 : -10 * math.pi / 180 * t),
          child: Container(
            decoration: BoxDecoration(
              color: Colors.black,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0x332A353A)),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x99000000),
                  offset: Offset(0, 18),
                  blurRadius: 42,
                ),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              fit: StackFit.expand,
              children: [
                _videoPicture(image, local),
                Opacity(
                  opacity: t.clamp(0.0, 1.0),
                  child: CustomPaint(painter: _CoverPicturePainter(thumb)),
                ),
                _shutterFlash(),
              ],
            ),
          ),
        ),
      );
    }
    final target = metrics.recede(base, stage, t, reduce: reduce);
    final offset = target.center - base.center;
    final radius = 18 * t;
    Widget card = Container(
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(radius),
        border: t > 0.001 ? Border.all(color: const Color(0xFF2A353A)) : null,
        boxShadow: t > 0.001
            ? [
                BoxShadow(
                  color: Color.lerp(
                    Colors.transparent,
                    const Color(0xE6000000),
                    t,
                  )!,
                  offset: const Offset(-30, 50),
                  blurRadius: 90,
                  spreadRadius: -24,
                ),
              ]
            : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [_videoPicture(image, local), _shutterFlash()],
      ),
    );
    if (t > 0.001) {
      // The whole card recedes: the picture keeps its own pixels and the
      // layer is scaled, so it stays clean instead of re-sampling nearest.
      // Translation stays outside the perspective: CSS applies it after
      // the projection, so the card's centre lands where it was aimed.
      card = Transform.translate(
        offset: offset,
        child: Transform(
          key: const Key('player-frame-recede'),
          alignment: Alignment.center,
          transform: _recedeMatrix(target.scale, target.tilt),
          child: card,
        ),
      );
    }
    return Positioned.fromRect(
      key: const Key('player-frame'),
      rect: base,
      child: card,
    );
  }

  /// The design's shutter: the picture flashes white the moment the snapshot
  /// is taken, then fades back to the game. Reduced motion holds the flash at
  /// 40% and drops the fade.
  Widget _shutterFlash() {
    final peak = _reduceMotion ? 0.4 : 1.0;
    return IgnorePointer(
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: _flash ? peak : 0),
        // On with the save itself; only the return to the game is a fade.
        duration: _flash || _reduceMotion ? Duration.zero : Tokens.fastDur,
        curve: Tokens.ease,
        builder: (context, value, _) => value <= 0
            ? const SizedBox.shrink()
            : ColoredBox(
                key: const Key('player-flash'),
                color: Colors.white.withValues(alpha: value),
              ),
      ),
    );
  }

  /// CSS `scale(...) perspective(1600px) rotateY(θ)` over the card's own
  /// centre.
  static Matrix4 _recedeMatrix(double scale, double tilt) => Matrix4.identity()
    ..scaleByDouble(scale, scale, 1, 1)
    ..setEntry(3, 2, 1 / 1600)
    ..rotateY(tilt);

  // ---- Pause ----

  String _coreName(GameEntry game) {
    final manifest = widget.state.registry.catalog
        .where((m) => m.id == game.coreId)
        .firstOrNull;
    if (manifest != null && manifest.name.isNotEmpty) return manifest.name;
    if (game.coreId.isNotEmpty) return game.coreId;
    return 'No core';
  }

  /// Milliseconds this game has really been played: what was recorded before
  /// this session plus what this session's play clock has counted but not yet
  /// handed over.
  int get _sessionMs =>
      widget.state.playtimeFor(widget.gameId) + _playClock.pendingMs;

  int get _sessionMinutes =>
      widget.preview?.sessionMinutes ?? _sessionMs ~/ 60000;

  List<_MenuEntry> _menuEntries(GameEntry game, {required bool wide}) {
    final on = widget.state.cheatsFor(game.id).where((c) => c.enabled).length;
    final saved = _slots.length;
    // A core with no save states cannot take a snapshot, so the two rows stay
    // in place (the menu keeps its shape) and say why, instead of failing
    // after a tap with a Dart error string.
    final saves = _canSave;
    // The order follows how often a row is used: playing, keeping, restoring,
    // then the rest.
    return [
      const _MenuEntry('resume', Symbols.playArrow, 'Resume', 'Resume'),
      _MenuEntry(
        'save',
        Symbols.bookmarkAdd,
        'Save snapshot',
        'Save',
        hint: saves ? null : 'No saves',
        enabled: _running && saves,
      ),
      _MenuEntry(
        'load',
        Symbols.history,
        'Load snapshot',
        'Load',
        hint: !saves ? 'No saves' : (saved == 1 ? '1 saved' : '$saved saved'),
        enabled: _running && saves && saved > 0,
      ),
      _MenuEntry(
        'speed',
        Symbols.fastForward,
        'Speed',
        'Speed',
        // The 1x / 2x / 4x buttons beside the label already show the value,
        // so the row carries no separate hint that could collide with them.
        enabled: _running,
        // The row is one stop for keys and pads; the chips are for a pointer.
        chooser: ExcludeFocus(child: _speedChooser()),
        onStep: _stepSpeed,
      ),
      _MenuEntry(
        'cheats',
        Symbols.bolt,
        'Cheats',
        'Cheats',
        hint: on > 0 ? '$on on' : null,
      ),
      _MenuEntry(
        'controls',
        Symbols.tune,
        'Controls',
        'Controls',
        hint: _padsHint,
      ),
      if (wide && PlayerWindow.hasFullScreen)
        _MenuEntry(
          'fullscreen',
          Symbols.resize,
          'Full screen',
          'Full screen',
          hint: _fullScreen ? 'On' : 'Off',
        ),
      _MenuEntry(
        'restart',
        Symbols.restartAlt,
        'Restart game',
        'Restart',
        enabled: _running,
      ),
      const _MenuEntry('quit', Symbols.logout, 'Quit to library', 'Quit'),
    ];
  }

  /// Who plays with what, beside the Controls row.
  String? get _padsHint {
    final players = _gamepads.players;
    final pads = players.pads;
    return switch (pads.length) {
      0 => null,
      1 =>
        'Player ${players.playerOf(pads.first.slot) + 1} · ${pads.first.name}',
      final n => '$n controllers',
    };
  }

  /// The speed buttons beside the Speed row: 1x, 2x and 4x, side by side.
  /// Left and right step between them, a tap picks one, and either way the
  /// speed applies at once and the menu stays open.
  Widget _speedChooser({double height = 48, bool fill = false}) {
    // The chips share whatever width the row gives them, filling it exactly:
    // each one gets its third, so "1x" / "2x" / "4x" stay on one line at any
    // text size instead of wrapping or being pushed out of the button. In an
    // unbounded row (the wide panel scrolls horizontally) they keep their own
    // 48 px width instead: a flexible child cannot fill an endless row.
    return LayoutBuilder(
      builder: (context, c) {
        final bounded = c.hasBoundedWidth && fill;
        final chips = [
          for (final speed in PlayerController.speeds) ...[
            if (speed > PlayerController.speeds.first) const SizedBox(width: 2),
            _SpeedChip(
              speed: speed,
              chosen: player.speed == speed,
              height: height,
              fill: bounded,
              onTap: _running ? () => _chooseSpeed(speed) : null,
              onStep: _running ? _stepSpeed : null,
            ),
          ],
        ];
        if (!bounded) {
          return Row(mainAxisSize: MainAxisSize.min, children: chips);
        }
        // The chips divide the width the row really has: the gaps stay their
        // own size and each chip takes an equal share of the rest. A chip is
        // clipped to its share, so its contents can never push the row wider,
        // whatever the text size.
        return Row(
          children: [
            // The list alternates chip, gap, chip...: the chips take shares,
            // the gaps keep their own width.
            for (var i = 0; i < chips.length; i++)
              i.isEven ? Expanded(child: ClipRect(child: chips[i])) : chips[i],
          ],
        );
      },
    );
  }

  /// The Speed row as a full-width strip, for the phone panels whose grid
  /// cells are too narrow to hold three choices beside a label. Styled like
  /// the row or tile it replaces.
  Widget _speedStrip({
    required bool sheet,
    bool showLabel = true,
    bool fill = false,
  }) {
    final enabled = _running;
    final foreground = enabled
        ? Tokens.text
        : Tokens.muted.withValues(alpha: 0.5);
    return Semantics(
      label: 'Speed, ${player.speed} times',
      child: Container(
        key: const ValueKey('pause-row-speed'),
        height: sheet ? 62 : 46,
        padding: EdgeInsets.fromLTRB(sheet ? 14 : 14, 0, sheet ? 14 : 12, 0),
        decoration: BoxDecoration(
          color: const Color(0xFF192433),
          borderRadius: BorderRadius.circular(sheet ? 10 : 12),
          border: Border.all(
            color: enabled ? const Color(0xFF35404E) : const Color(0x2235404E),
          ),
        ),
        child: Row(
          children: [
            // A narrow strip is icon-less: the three labels need the width
            // more than the icon, and "Speed" is read out by its semantics.
            if (showLabel) ...[
              Icon(
                Symbols.fastForward,
                size: sheet ? 18 : 20,
                color: foreground,
                fill: 1,
              ),
              SizedBox(width: sheet ? 10 : 16),
            ],
            // A narrow strip (the phone sheet, the landscape panel's half
            // row) is icon and chips only: "Speed" is read out rather than
            // drawn, because a word squeezed to an ellipsis says less than the
            // row already does. The wide panel's full-width row keeps it.
            if (showLabel)
              Expanded(
                flex: 2,
                child: Text(
                  'Speed',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Tokens.body(
                    size: sheet ? 13 : 15,
                    weight: FontWeight.w600,
                    color: foreground,
                    height: null,
                  ),
                ),
              ),
            const SizedBox(width: 6),
            // The chips keep a 48 px height everywhere (and a 48 px width where
            // the row is wide enough); on a narrow strip they are narrower.
            // Align gives them the whole remaining width to divide, so the
            // strip is exactly as wide as its row allows.
            Expanded(
              flex: 3,
              child: Align(
                alignment: Alignment.centerRight,
                child: _speedChooser(height: sheet ? 48 : 40, fill: fill),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Picks a speed. 1x is normal play; 2x and 4x turn fast-forward on at that
  /// speed, and the choice is the one the hold/toggle bindings use later.
  void _chooseSpeed(int speed) {
    setState(() {
      if (speed <= 1) {
        player.fastForward = false;
      } else {
        player.fastSpeed = speed;
        player.fastForward = true;
      }
    });
    // The speed the hold/toggle bindings use is the last one chosen, and it is
    // remembered for the next session.
    if (player.speed > 1) {
      unawaited(widget.state.setSetting('ffFrames', '${player.speed}'));
    }
  }

  /// One step along the Speed row: right is faster, left slower, and the
  /// choice wraps at either end.
  void _stepSpeed(int step) {
    final speeds = PlayerController.speeds;
    final at = speeds.indexOf(player.speed);
    final next = ((at < 0 ? 0 : at) + step) % speeds.length;
    _chooseSpeed(speeds[next < 0 ? next + speeds.length : next]);
  }

  Widget _pauseLayer(
    GameEntry game,
    Size size,
    Rect base,
    _PauseMetrics metrics,
    double t, {
    required bool reduce,
    required bool tv,
  }) {
    final entries = _menuEntries(game, wide: metrics.kind == _PauseKind.panel);
    final system = systemLabels[game.system] ?? game.system;
    final core = _coreName(game);
    final minute = _sessionMinutes;
    final subtitle = '$system · $core · session $minute min';
    final last = _slots.isEmpty ? null : _slots.first;
    final autosave = last == null
        ? null
        : 'autosaved ${lastPlayedLabel(last.modified.millisecondsSinceEpoch).toLowerCase()}';
    final compactSubtitle =
        'Session $minute min${autosave == null ? '' : ' · $autosave'}';
    final slide = reduce ? 0.0 : 14 * (1 - t);
    final opacity = reduce ? 1.0 : t.clamp(0.0, 1.0);
    final pad = GamepadService.shared.connectedPad != null || tv;
    final hint = _HintRow(
      hints: pad
          ? const [('A', 'Select'), ('B', 'Resume')]
          : const [('Enter', 'Select'), ('Esc', 'Resume')],
    );

    final strip = _SnapshotStrip(
      slots: tv ? _slots.take(3).toList() : _slots,
      stills: _stills,
      style: switch (metrics.kind) {
        _PauseKind.panel => _SnapStyle.wide,
        _PauseKind.compact => _SnapStyle.compact,
        _PauseKind.sheet => _SnapStyle.sheet,
      },
      cardWidth: metrics.cardWidth,
      cardHeight: metrics.cardHeight,
      headingSize: metrics.kind == _PauseKind.sheet ? 15 : 18,
      gap: switch (metrics.kind) {
        _PauseKind.panel => 16.0,
        _PauseKind.compact => 11.0,
        _PauseKind.sheet => 12.0,
      },
      onLoad: _loadSlot,
      onMenu: _snapshotMenu,
      locked: _locked,
      enabled: _canSave,
    );

    final Widget panel = switch (metrics.kind) {
      _PauseKind.panel => _PausePanel(
        width: metrics.panelWidth,
        title: game.title,
        subtitle: subtitle,
        entries: entries,
        onAction: _menuAction,
        resumeFocus: _resumeFocus,
      ),
      _PauseKind.compact => _PauseCompactPanel(
        width: metrics.panelWidth,
        title: game.title,
        entries: entries,
        onAction: _menuAction,
        resumeFocus: _resumeFocus,
        speedStrip: _speedStrip(sheet: false, showLabel: false, fill: true),
      ),
      _PauseKind.sheet => _PauseSheet(
        title: game.title,
        subtitle: compactSubtitle,
        entries: entries,
        onAction: _menuAction,
        resumeFocus: _resumeFocus,
        strip: strip.block(),
        speedStrip: _speedStrip(sheet: true, showLabel: false, fill: true),
      ),
    };

    final snapshotHeading = metrics.kind == _PauseKind.panel && !tv
        ? Positioned(
            left: metrics.panelWidth + 50,
            top: metrics.stripTop - 3,
            right: 48,
            child: strip.heading(),
          )
        : const Positioned(
            left: 0,
            top: 0,
            width: 0,
            height: 0,
            child: SizedBox.shrink(),
          );
    final snapshotCards = metrics.kind == _PauseKind.panel
        ? Positioned(
            left: tv ? null : metrics.panelWidth + 50,
            width: tv ? 3 * metrics.cardWidth + 2 * 16 : null,
            top: metrics.stripTop + (tv ? 0 : 30),
            right: 48,
            child: strip.cards(),
          )
        : const SizedBox.shrink();

    return IgnorePointer(
      ignoring: !_menuOpen,
      child: Opacity(
        opacity: opacity,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            if (metrics.kind == _PauseKind.panel) ...[
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: metrics.panelWidth,
                child: Transform.translate(
                  offset: Offset(0, slide),
                  child: panel,
                ),
              ),
              snapshotHeading,
              snapshotCards,
              Positioned(right: 44, bottom: 20, child: hint),
            ],
            if (metrics.kind == _PauseKind.compact) ...[
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: metrics.panelWidth,
                child: Transform.translate(
                  offset: Offset(0, slide),
                  child: panel,
                ),
              ),
              Positioned(
                left: metrics.recededRect(base, size, reduce: reduce).left - 5,
                top: metrics.stripTop,
                right: 45,
                height: metrics.cardHeight,
                child: strip.cards(),
              ),
            ],
            if (metrics.kind == _PauseKind.sheet)
              Positioned(
                left: 0,
                right: 0,
                top: metrics.sheetTop,
                bottom: 0,
                child: Transform.translate(
                  offset: Offset(0, slide),
                  child: panel,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _openMenu() async {
    if (_menuOpen || leaving) return;
    _overlayKey.currentState?.releaseAll();
    // Pausing releases every button host-side, so the poller's emitted set
    // goes stale; forget it or a control still held on resume is never
    // re-sent.
    _gamepads.forgetHeld();
    _menuWasPaused = player.paused && !_pausedByApp;
    _pausedByApp = false;
    if (player.running && !player.paused) {
      await _action(() => player.setPaused(true));
    }
    _syncPlayClock();
    if (!mounted) return;
    // The menu opens at once; the snapshot strip fills in behind it.
    unawaited(_loadSlots());
    if (PlayerWindow.hasFullScreen) unawaited(_readFullScreen());
    padNavigationEnabled.value = true;
    _hudTimer?.cancel();
    setState(() {
      _menuOpen = true;
      _hudVisible = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _menuOpen) _resumeFocus.requestFocus();
    });
  }

  Future<void> _readFullScreen() async {
    final on = await _window.isFullScreen();
    if (mounted) setState(() => _fullScreen = on);
  }

  /// Closes the pause layer. [resume] false leaves the session paused (the
  /// player is leaving or a dialog takes over).
  Future<void> _closeMenu({bool resume = true}) async {
    if (!_menuOpen) return;
    setState(() => _menuOpen = false);
    padNavigationEnabled.value = false;
    if (resume && player.running && !_menuWasPaused) {
      await _action(() => player.setPaused(false));
    }
    _syncPlayClock();
    if (mounted) {
      _stageFocus.requestFocus();
      _restartHudTimer();
    }
  }

  Future<void> _menuAction(String id) async {
    final game = widget.state.games.firstWhere((g) => g.id == widget.gameId);
    switch (id) {
      case 'resume':
        await _closeMenu();
      case 'save':
        if (!_canSave) {
          await _closeMenu();
          return;
        }
        await _action(_saveMoment);
        await _closeMenu();
      case 'load':
        if (!_canSave) {
          await _closeMenu();
          return;
        }
        await _action(
          () =>
              player.restore(widget.state.saves, widget.gameId, _loadSlotId()),
          'Snapshot loaded',
        );
        await _closeMenu();
      case 'speed':
        // The row carries its own 1x / 2x / 4x buttons, so choosing the row
        // itself does nothing; a left or right steps the speed.
        setState(() {});
      case 'cheats':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => CheatsScreen(
              gameId: widget.gameId,
              state: widget.state,
              onCheatsChanged: _applyCheats,
              // The search reads the running core's memory; it is offered
              // only while a session is live.
              memorySearch: player.running
                  ? MemorySearchHost(
                      capture: player.captureMemory,
                      setPaused: player.setPaused,
                      isPaused: () => player.paused,
                    )
                  : null,
            ),
          ),
        );
        padNavigationEnabled.value = true;
        if (mounted) setState(() {});
      case 'fullscreen':
        await _window.setFullScreen(!_fullScreen);
        if (mounted) setState(() => _fullScreen = !_fullScreen);
      case 'controls':
        await _controlsSheet(game);
      case 'restart':
        await _restartGame(game);
      case 'quit':
        await _quitFlow(game);
    }
  }

  /// The save the player made last. The strip lists the autosave first however
  /// old it is, so its order does not answer this.
  String _loadSlotId() {
    if (_slots.isEmpty) return 'slot0';
    return _slots
        .reduce((a, b) => b.modified.isAfter(a.modified) ? b : a)
        .id;
  }

  Future<void> _loadSlot(SaveSlot slot) async {
    await _loadWithUndo(slot.id);
    await _closeMenu();
  }

  /// The card's menu: Load, Rename, Lock, Delete -- the same rows the game
  /// page and the Capsule offer for the same card.
  Future<void> _snapshotMenu(SaveSlot slot) async {
    final locked = _locked.contains(slot.id);
    final action = await showSnapshotMenu(context, slot: slot, locked: locked);
    if (!mounted || action == null) return;
    switch (action) {
      case SnapshotAction.load:
        await _loadSlot(slot);
      case SnapshotAction.rename:
        final name = await askSnapshotName(context, slot);
        if (name == null || !mounted) return;
        final renamed = await widget.state.saves.rename(
          widget.gameId,
          slot.id,
          name,
        );
        await _loadSlots();
        if (mounted) {
          orbitToast(
            context,
            renamed == null
                ? 'That name is already used, or cannot be kept'
                : 'Renamed to $renamed',
          );
        }
      case SnapshotAction.lock:
        await widget.state.saves.setLocked(widget.gameId, slot.id, !locked);
        await _loadSlots();
        if (mounted) {
          orbitToast(context, locked ? 'Snapshot unlocked' : 'Snapshot locked');
        }
      case SnapshotAction.delete:
        if (!await confirmSnapshotDelete(context, slot)) return;
        await widget.state.saves.remove(widget.gameId, slot.id);
        await _refreshStateCount();
        await _loadSlots();
    }
  }

  /// Loads [slot] and offers "Undo load" for six seconds: the state from the
  /// moment before the load is kept, so the player can go back to it.
  Future<void> _loadWithUndo(String slot) async {
    final before = await _captureState();
    try {
      await player.restore(widget.state.saves, widget.gameId, slot);
    } catch (e) {
      if (mounted) orbitToast(context, e.toString());
      return;
    }
    if (!mounted) return;
    final label = _slotLabelOf(slot);
    _announce(
      'Loaded $label',
      undo: before == null ? null : () => _undoLoad(before, label),
      undoLabel: 'Undo load',
    );
  }

  /// The running core's state, or null when it cannot be read (no state
  /// support, or a backend that does not expose it).
  Future<Uint8List?> _captureState() async {
    try {
      return await player.captureState();
    } catch (_) {
      return null;
    }
  }

  /// Puts back the moment before a load.
  Future<void> _undoLoad(Uint8List before, String label) async {
    try {
      await player.restoreState(before);
      if (mounted) _announce('Back to the moment before loading $label');
    } catch (e) {
      if (mounted) _announce('Could not undo the load: $e');
    }
  }

  /// One slot's design name, from its id alone.
  String _slotLabelOf(String id) =>
      _slotLabel(SaveSlot(id: id, modified: DateTime.now(), size: 0)).$1;

  /// Load, reset, controls and screenshot live behind the Controls row, so
  /// the pause menu itself stays exactly the design's seven rows.
  Future<void> _controlsSheet(GameEntry game) async {
    final choice = await showOrbitOptionsSheet<String>(
      context,
      title: 'Controls',
      subtitle: 'This session',
      items: [
        const OrbitSheetItem(
          label: 'Controllers and players',
          icon: Symbols.sportsEsports,
          value: 'players',
        ),
        const OrbitSheetItem(
          label: 'Collections',
          icon: Symbols.folderSpecial,
          value: 'collections',
        ),
        OrbitSheetItem(
          label: padVisible
              ? 'Hide on-screen controls'
              : 'Show on-screen controls',
          icon: Symbols.sportsEsports,
          value: 'touch',
        ),
        OrbitSheetItem(
          label: 'Edit on-screen layout',
          icon: Symbols.tune,
          value: 'edit',
        ),
        OrbitSheetItem(
          label: fastForward ? 'Normal speed' : 'Fast-forward',
          icon: Symbols.fastForward,
          value: 'ff',
          enabled: _running,
        ),
        OrbitSheetItem(
          label: slowMotion ? 'Normal speed' : 'Slow motion',
          icon: Symbols.hourglassTop,
          value: 'slow',
          enabled: _running && player.usingNativeLoop,
        ),
        OrbitSheetItem(
          label: 'Turbo buttons',
          icon: Symbols.bolt,
          value: 'turbo',
          enabled: _running,
        ),
        OrbitSheetItem(
          label: 'Remap this game',
          icon: Symbols.sportsEsports,
          value: 'remap',
          enabled: _padName != null,
        ),
        OrbitSheetItem(
          label: 'Restart game',
          icon: Symbols.restartAlt,
          value: 'restart',
          enabled: _running,
        ),
        OrbitSheetItem(
          label: 'Take screenshot',
          icon: Symbols.photoCamera,
          value: 'shot',
          enabled: player.frame != null,
        ),
      ],
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'players':
        await showControllersSheet(context, gamepads: _gamepads);
        if (mounted) setState(() {});
      case 'collections':
        await showGameCollections(context, state: widget.state, game: game);
      case 'touch':
        setState(() => padVisible = !padVisible);
        await widget.state.setSetting('touchOverlay', padVisible);
      case 'edit':
        final size = MediaQuery.sizeOf(context);
        await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) => LayoutEditorScreen(
              store: _layouts,
              system: game.system,
              portrait: size.height > size.width,
              coreId: game.coreId,
              frame: _frame,
            ),
          ),
        );
        padNavigationEnabled.value = true;
        if (mounted) setState(() {});
      case 'ff':
        setState(() => player.fastForward = !fastForward);
      case 'slow':
        setState(() => player.slowMotion = !slowMotion);
      case 'turbo':
        await _turboSheet();
      case 'remap':
        await _remapSheet();
      case 'restart':
        await _restartGame(game);
      case 'shot':
        await _action(_screenshot);
    }
  }

  /// The connected pad's name, for the sheets that listen for a button.
  String? get _padName => GamepadService.shared.connectedPad;

  /// Remaps one RetroPad input of this game to the next pad button pressed.
  /// The choice is saved for this game only, over the core's and the global
  /// mapping, so two games on one core can disagree.
  Future<void> _remapSheet() async {
    final choice = await showOrbitOptionsSheet<String>(
      context,
      title: 'Remap this game',
      subtitle: 'Press the button you want for each input',
      items: [
        for (final input in retroPadInputs)
          OrbitSheetItem(
            label: '$input · ${padButtonLabel(_padMap.buttonFor(input))}',
            icon: Symbols.sportsEsports,
            value: input,
          ),
      ],
    );
    if (!mounted || choice == null) return;
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.transparent,
      builder: (_) => _RemapListener(padName: _padName),
    );
    if (!mounted || picked == null) return;
    await widget.state.setInputRemap(
      widget.gameId,
      picked,
      choice,
      perGame: true,
    );
    if (mounted) setState(() {});
  }

  /// Which pad buttons repeat while held, for this game. Each one toggles on
  /// its own sheet tap and is saved at once, so the choice survives the
  /// session and applies the next time this game opens.
  Future<void> _turboSheet() async {
    final choice = await showOrbitOptionsSheet<String>(
      context,
      title: 'Turbo buttons',
      subtitle: 'Held buttons that repeat, for this game',
      items: [
        for (final button in padButtons)
          OrbitSheetItem(
            label:
                '${padButtonLabel(button)} · ${_turbo.contains(button) ? 'turbo' : 'normal'}',
            icon: _turbo.contains(button)
                ? Symbols.bolt
                : Symbols.sportsEsports,
            value: button,
          ),
      ],
    );
    if (!mounted || choice == null) return;
    final on = !_turbo.contains(choice);
    await widget.state.setTurbo(widget.gameId, choice, on);
    setState(() {
      if (on) {
        _turbo.add(choice);
      } else {
        _turbo.remove(choice);
        _turboPulse.drop(choice);
      }
    });
  }

  Future<void> _restartGame(GameEntry game) async {
    final keeps = _canSave;
    final ok = await showOrbitDialog<bool>(
      context,
      title: 'Restart ${game.title}?',
      body: keeps
          ? 'Starts from the title screen. A snapshot of this moment is kept '
                'in your time capsule first.'
          : 'Starts from the title screen. This core has no save states, so '
                'the moment you are in is not kept.',
      icon: Symbols.restartAlt,
      actions: const [
        OrbitDialogAction(label: 'Keep playing', value: false),
        OrbitDialogAction(
          label: 'Restart',
          value: true,
          kind: OrbitDialogActionKind.primary,
        ),
      ],
    );
    if (ok != true || !mounted) return;
    if (_running && keeps) await _action(_saveMoment);
    await _action(player.reset);
    if (mounted) {
      orbitToast(
        context,
        keeps
            ? 'Restarted · this moment kept as a snapshot'
            : 'Restarted from the title screen',
      );
    }
    await _closeMenu();
  }

  Future<void> _quitFlow(GameEntry game) async {
    final keeps = _canSave;
    final ok = await showOrbitDialog<bool>(
      context,
      title: 'Back to the library?',
      body: keeps
          ? 'ezCORE takes a snapshot of ${game.title} as you leave, so you’ll '
                'pick up exactly here next time.'
          : 'This core has no save states, so ${game.title} starts from the '
                'beginning next time.',
      icon: Symbols.logout,
      actions: const [
        OrbitDialogAction(label: 'Keep playing', value: false),
        OrbitDialogAction(
          label: 'Quit to library',
          value: true,
          kind: OrbitDialogActionKind.primary,
        ),
      ],
    );
    if (ok != true || !mounted) return;
    await _closeMenu(resume: false);
    await _exit();
  }
}

// ---------------------------------------------------------------------------
// Pause layer pieces
// ---------------------------------------------------------------------------

enum _PauseKind { panel, compact, sheet }

/// The design's three pause shapes: a 470 panel beside the receded picture,
/// a narrow landscape panel with a two-column menu, and a phone sheet.
class _PauseMetrics {
  const _PauseMetrics({
    required this.kind,
    required this.panelWidth,
    required this.sheetTop,
    required this.stripTop,
    required this.cardWidth,
    required this.cardHeight,
    this.tv = false,
  });

  final _PauseKind kind;
  final double panelWidth;
  final double sheetTop;
  final double stripTop;
  final double cardWidth;
  final double cardHeight;
  final bool tv;

  static _PauseMetrics of(_PauseKind kind, Size size, {bool tv = false}) =>
      switch (kind) {
        _PauseKind.panel => _PauseMetrics(
          kind: kind,
          panelWidth: math.min(470, size.width * 0.5),
          sheetTop: 0,
          stripTop: size.height * (tv ? 0.80 : 0.7133),
          cardWidth: 198,
          cardHeight: tv ? 90 : 112,
          tv: tv,
        ),
        _PauseKind.compact => _PauseMetrics(
          kind: kind,
          panelWidth: (size.width * 0.498).clamp(320.0, 520.0),
          sheetTop: 0,
          stripTop: size.height * 0.749,
          cardWidth: 103,
          cardHeight: 56,
        ),
        _PauseKind.sheet => _PauseMetrics(
          kind: kind,
          panelWidth: size.width,
          sheetTop: size.height * 0.409,
          stripTop: 0,
          cardWidth: 108,
          cardHeight: 59,
        ),
      };

  /// The phone sheet's picture: a 4:3 still above the sheet, not the game's
  /// own shape.
  Rect sheetFrame(Size stage) {
    final width = stage.width * 0.7256;
    final height = width * 207 / 283;
    return Rect.fromLTWH(
      (stage.width - width) / 2,
      stage.height * 0.0806,
      width,
      height,
    );
  }

  /// Where the picture goes while the menu is open, and how big.
  ({Offset center, double scale, double tilt}) recede(
    Rect base,
    Size stage,
    double t, {
    required bool reduce,
  }) {
    switch (kind) {
      case _PauseKind.panel:
        // The TV frame sits immediately to the right of the menu and lower in
        // the room-facing layout, with three snapshot cards under it.
        final scale = tv ? 0.7 : (reduce ? 0.6 : 0.56);
        final center = tv
            ? Offset(stage.width * 0.683, stage.height * 0.48)
            : Offset(stage.width * 0.7292, stage.height * 0.333);
        return (
          center: Offset.lerp(base.center, center, t)!,
          scale: 1 + (scale - 1) * t,
          tilt: reduce || tv ? 0 : 8 * math.pi / 180 * t,
        );
      case _PauseKind.compact:
        final scale = math.min(
          0.68,
          (stage.width - panelWidth - 60) / base.width,
        );
        final w = base.width * scale;
        final target = Offset(stage.width - 44 - w / 2, stage.height * 0.410);
        return (
          center: Offset.lerp(base.center, target, t)!,
          scale: 1 + (scale - 1) * t,
          tilt: reduce ? 0 : 8 * math.pi / 180 * t,
        );
      case _PauseKind.sheet:
        return (center: base.center, scale: 1, tilt: 0);
    }
  }

  /// The card's box once receded — the landscape strip lines up with it.
  Rect recededRect(Rect base, Size stage, {required bool reduce}) {
    final r = recede(base, stage, 1, reduce: reduce);
    return Rect.fromCenter(
      center: r.center,
      width: base.width * r.scale,
      height: base.height * r.scale,
    );
  }
}

class _MenuEntry {
  const _MenuEntry(
    this.id,
    this.icon,
    this.label,
    this.shortLabel, {
    this.hint,
    this.enabled = true,
    this.chooser,
    this.onStep,
  });

  final String id;
  final IconData icon;
  final String label;
  final String shortLabel;
  final String? hint;
  final bool enabled;

  /// A row that carries its own choices instead of opening something: the
  /// Speed row shows 1x / 2x / 4x side by side.
  final Widget? chooser;

  /// Left (-1) and right (1) on the focused row.
  final ValueChanged<int>? onStep;
}

/// One pause row: 54 px on the wide panel, 46 on a phone.
class _MenuButton extends StatefulWidget {
  const _MenuButton({
    required this.entry,
    required this.onTap,
    this.autofocus = false,
    this.focusNode,
    this.shortLabel = false,
    this.height = 54,
    this.iconSize = 20,
    this.labelSize = 17,
    this.hintSize = 13,
    this.padding = const EdgeInsets.fromLTRB(20, 0, 16, 0),
    this.showHint = true,
  });

  final _MenuEntry entry;
  final VoidCallback onTap;
  final bool autofocus;
  final FocusNode? focusNode;
  final bool shortLabel;
  final double height;
  final double iconSize;
  final double labelSize;
  final double hintSize;
  final EdgeInsets padding;
  final bool showHint;

  @override
  State<_MenuButton> createState() => _MenuButtonState();
}

class _MenuButtonState extends State<_MenuButton> {
  bool _focus = false;
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final e = widget.entry;
    final active = e.enabled && (_focus || _hover);
    final decoration = e.enabled && active
        ? BoxDecoration(
            color: const Color(0xFF2E3A4B),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Tokens.accent, width: 2),
            boxShadow: [
              BoxShadow(
                color: Tokens.accent.withValues(alpha: 0.55),
                blurRadius: 22,
                spreadRadius: 2,
              ),
              const BoxShadow(
                color: Color(0x59007BFF),
                offset: Offset(0, 4),
                blurRadius: 24,
                spreadRadius: 2,
              ),
            ],
          )
        : BoxDecoration(
            color: e.enabled
                ? const Color(0xFF192433)
                : const Color(0xFF141D29),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: e.enabled
                  ? const Color(0xFF35404E)
                  : const Color(0x2235404E),
            ),
          );
    final foreground = e.enabled
        ? Tokens.text
        : Tokens.muted.withValues(alpha: 0.5);
    return Semantics(
      button: true,
      enabled: e.enabled,
      label: e.label,
      child: FocusableActionDetector(
        enabled: e.enabled,
        autofocus: widget.autofocus,
        focusNode: widget.focusNode,
        mouseCursor: e.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onFocusChange: (value) => setState(() => _focus = value),
        onShowHoverHighlight: (value) => setState(() => _hover = value),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              if (e.enabled) widget.onTap();
              return null;
            },
          ),
          if (e.onStep case final onStep?)
            DirectionalFocusIntent: CallbackAction<DirectionalFocusIntent>(
              onInvoke: (intent) {
                switch (intent.direction) {
                  case TraversalDirection.left:
                    onStep(-1);
                  case TraversalDirection.right:
                    onStep(1);
                  case final direction:
                    FocusManager.instance.primaryFocus?.focusInDirection(
                      direction,
                    );
                }
                return null;
              },
            ),
        },
        child: GestureDetector(
          onTap: e.enabled ? widget.onTap : null,
          behavior: HitTestBehavior.opaque,
          child: AnimatedContainer(
            key: ValueKey('pause-row-${e.id}'),
            duration: Tokens.fastDur,
            curve: Tokens.ease,
            height: widget.height,
            padding: widget.padding,
            decoration: decoration,
            child: LayoutBuilder(
              builder: (context, box) => Row(
                children: [
                  Icon(
                    e.icon,
                    size: widget.iconSize,
                    color: foreground,
                    fill: 1,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Text(
                      widget.shortLabel ? e.shortLabel : e.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Tokens.body(
                        size: widget.labelSize,
                        weight: FontWeight.w500,
                        color: foreground,
                        height: null,
                      ),
                    ),
                  ),
                  if (e.hint != null && widget.showHint)
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: box.maxWidth * 0.6),
                      child: Text(
                        e.hint!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Tokens.body(
                          size: widget.hintSize,
                          weight: FontWeight.w400,
                          color: const Color(0xFF98A1AF),
                          height: null,
                        ),
                      ),
                    ),
                  if (e.chooser != null) e.chooser!,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One choice in the Speed row: a 1x / 2x / 4x segment. The chosen one is lit
/// like a focused row; a tap applies it at once.
///
/// Left and right on the focused chip step the speed instead of moving the
/// focus to the next chip: the three are one control, not three buttons. Up
/// and down still leave the row.

class _SpeedChip extends StatefulWidget {
  const _SpeedChip({
    required this.speed,
    required this.chosen,
    required this.onTap,
    this.onStep,
    this.height = 48,
    this.fill = false,
  });

  final int speed;
  final bool chosen;
  final VoidCallback? onTap;
  final double height;

  /// Whether the chip fills the width it is given (see [_speedChooser]).
  final bool fill;

  /// Steps the speed by -1 or 1: left and right on a keys or pad focus.
  final ValueChanged<int>? onStep;

  @override
  State<_SpeedChip> createState() => _SpeedChipState();
}

class _SpeedChipState extends State<_SpeedChip> {
  bool _focus = false;
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.chosen || _focus || _hover;
    return Semantics(
      button: true,
      selected: widget.chosen,
      label: '${widget.speed} times speed',
      child: FocusableActionDetector(
        enabled: widget.onTap != null,
        mouseCursor: widget.onTap == null
            ? SystemMouseCursors.basic
            : SystemMouseCursors.click,
        onFocusChange: (value) => setState(() => _focus = value),
        onShowHoverHighlight: (value) => setState(() => _hover = value),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap?.call();
              return null;
            },
          ),
          // One path for keys and pad: both ask to move the focus, and here
          // left and right change the speed instead.
          DirectionalFocusIntent: CallbackAction<DirectionalFocusIntent>(
            onInvoke: (intent) {
              final step = switch (intent.direction) {
                TraversalDirection.left => -1,
                TraversalDirection.right => 1,
                _ => 0,
              };
              if (step == 0 || widget.onStep == null) {
                final node = Focus.of(context);
                node.focusInDirection(intent.direction);
              } else {
                widget.onStep!(step);
              }
              return null;
            },
          ),
        },
        child: GestureDetector(
          onTap: widget.onTap,
          behavior: HitTestBehavior.opaque,
          child: SizedBox(
            // In a row that shares its width the chip fills its share exactly;
            // in an endless row (the wide panel scrolls) it keeps its own size.
            width: widget.fill ? double.infinity : 48,
            height: widget.height,
            child: AnimatedContainer(
              key: ValueKey('speed-chip-${widget.speed}'),
              duration: Tokens.fastDur,
              curve: Tokens.ease,
              // It fills its share of the row exactly; the label inside scales
              // down to fit rather than widening the box.
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: widget.chosen
                    ? const Color(0xFF2E3A4B)
                    : active
                    ? const Color(0xFF223042)
                    : const Color(0xFF192433),
                borderRadius: BorderRadius.circular(10),
                // A one-pixel border even when chosen: a thicker one would take
                // width the label needs on a narrow strip (the fill and the
                // accent ring still mark the choice).
                border: Border.all(
                  color: widget.chosen
                      ? Tokens.accent
                      : const Color(0xFF35404E),
                ),
              ),
              // One line, always: a wrapped "1x" is two lines tall and reads
              // as a 1 over an x. The chip is its third of the row, so the
              // label scales down rather than wrapping or overrunning it.
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '${widget.speed}x',
                  maxLines: 1,
                  softWrap: false,
                  style: Tokens.body(
                    size: 14,
                    weight: FontWeight.w600,
                    color: widget.onTap == null
                        ? Tokens.muted.withValues(alpha: 0.5)
                        : widget.chosen
                        ? Colors.white
                        : Tokens.text,
                    height: null,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PausePanel extends StatelessWidget {
  const _PausePanel({
    required this.width,
    required this.title,
    required this.subtitle,
    required this.entries,
    required this.onAction,
    required this.resumeFocus,
  });

  final double width;
  final String title;
  final String subtitle;
  final List<_MenuEntry> entries;
  final ValueChanged<String> onAction;
  final FocusNode resumeFocus;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xF017263A), Color(0xF50B1421)],
          stops: [0, 0.65],
        ),
        border: Border(right: BorderSide(color: Color(0xFF28323F))),
        boxShadow: [
          BoxShadow(
            color: Color(0x80000000),
            offset: Offset(18, 0),
            blurRadius: 60,
          ),
        ],
      ),
      child: ClipRect(
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(32, 56, 32, 32),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Tokens.display(
                      size: 34,
                      weight: FontWeight.w600,
                      ls: -0.02 * 34,
                      color: Colors.white,
                      height: 1.05,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Tokens.body(
                      size: 14,
                      color: Tokens.muted,
                      height: 1.3,
                    ),
                  ),
                  const SizedBox(height: 29),
                  for (var i = 0; i < entries.length; i++) ...[
                    if (i > 0) SizedBox(height: i == 1 ? 9 : 6),
                    _MenuButton(
                      entry: entries[i],
                      autofocus: i == 0,
                      focusNode: i == 0 ? resumeFocus : null,
                      onTap: () => onAction(entries[i].id),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Phone landscape: a narrower panel, a two-column menu, Quit apart.
class _PauseCompactPanel extends StatelessWidget {
  const _PauseCompactPanel({
    required this.width,
    required this.title,
    required this.entries,
    required this.onAction,
    required this.resumeFocus,
    required this.speedStrip,
  });

  final double width;
  final String title;
  final List<_MenuEntry> entries;
  final ValueChanged<String> onAction;
  final FocusNode resumeFocus;

  /// The Speed row, drawn full width under the grid: three choices do not
  /// fit a grid cell at this size.
  final Widget speedStrip;

  @override
  Widget build(BuildContext context) {
    final grid = entries.where((e) => e.id != 'speed').toList();
    Widget cell(_MenuEntry e, {bool autofocus = false}) => _MenuButton(
      entry: e,
      autofocus: autofocus,
      focusNode: autofocus ? resumeFocus : null,
      shortLabel: true,
      height: 48,
      iconSize: 20,
      labelSize: 15,
      hintSize: 12,
      padding: const EdgeInsets.fromLTRB(14, 0, 12, 0),
      showHint: false,
      onTap: () => onAction(e.id),
    );
    return Container(
      width: width,
      padding: const EdgeInsets.fromLTRB(54, 22, 22, 20),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xF017263A), Color(0xF50B1421)],
          stops: [0, 0.65],
        ),
        border: Border(right: BorderSide(color: Color(0xFF28323F))),
        boxShadow: [
          BoxShadow(
            color: Color(0x80000000),
            offset: Offset(18, 0),
            blurRadius: 60,
          ),
        ],
      ),
      child: ClipRect(
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Tokens.display(
                    size: 26,
                    weight: FontWeight.w600,
                    ls: -0.02 * 26,
                    color: Colors.white,
                    height: 1.05,
                  ),
                ),
                const SizedBox(height: 10),
                // Pairs, and the Speed strip fills the half left over by an
                // odd last row (Quit), so no row is half empty.
                for (var i = 0; i < grid.length; i += 2) ...[
                  if (i > 0) const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(child: cell(grid[i], autofocus: i == 0)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: i + 1 < grid.length
                            ? cell(grid[i + 1])
                            : speedStrip,
                      ),
                    ],
                  ),
                ],
                if (grid.length.isEven) ...[
                  const SizedBox(height: 8),
                  speedStrip,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Phone portrait: the pause menu becomes a sheet; the picture stays above.
class _PauseSheet extends StatefulWidget {
  const _PauseSheet({
    required this.title,
    required this.subtitle,
    required this.entries,
    required this.onAction,
    required this.resumeFocus,
    required this.strip,
    required this.speedStrip,
  });

  final String title;
  final String subtitle;
  final List<_MenuEntry> entries;
  final ValueChanged<String> onAction;
  final FocusNode resumeFocus;

  /// Heading plus snapshot cards, laid out by the stage (it owns the slots).
  final Widget strip;

  /// The Speed row, drawn beside the one row left over: three choices do not
  /// fit one grid column.
  final Widget speedStrip;

  @override
  State<_PauseSheet> createState() => _PauseSheetState();
}

class _PauseSheetState extends State<_PauseSheet> {
  final _scroll = ScrollController();
  bool _more = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onScroll());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Whether there is more sheet below the fold. While there is, a fade at
  /// the bottom edge is the sign that the sheet scrolls: on a short phone the
  /// snapshot strip would otherwise sit out of sight with nothing to hint
  /// that it exists.
  void _onScroll() {
    if (!_scroll.hasClients) return;
    final more = _scroll.offset < _scroll.position.maxScrollExtent - 1;
    if (more != _more) setState(() => _more = more);
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.title;
    final subtitle = widget.subtitle;
    final entries = widget.entries;
    final onAction = widget.onAction;
    final resumeFocus = widget.resumeFocus;
    final strip = widget.strip;
    final grid = entries.where((e) => e.id != 'speed').toList();
    final speedStrip = widget.speedStrip;
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xF217263A), Color(0xFA0A121E)],
          stops: [0, 0.7],
        ),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: Color(0x2BDDE6F4))),
        boxShadow: [
          BoxShadow(
            color: Color(0x99000000),
            offset: Offset(0, -18),
            blurRadius: 46,
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        child: SafeArea(
          top: false,
          child: Stack(
            children: [
              SingleChildScrollView(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(22, 10, 20, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 44,
                        height: 5,
                        decoration: BoxDecoration(
                          color: Tokens.text.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                    const SizedBox(height: 9),
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Tokens.display(
                        size: 29,
                        weight: FontWeight.w600,
                        ls: -0.02 * 29,
                        color: Colors.white,
                        height: 1.05,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Tokens.body(size: 12, color: Tokens.muted),
                    ),
                    const SizedBox(height: 7),
                    // Rows of three, and the Speed strip (two columns) shares
                    // the last row with the one row left over -- Quit -- so
                    // nothing stands alone and the snapshot cards keep their
                    // room.
                    for (var i = 0; i < grid.length; i += 3) ...[
                      if (i > 0) const SizedBox(height: 8),
                      Row(
                        children: [
                          // The last row is Quit in one column and the Speed
                          // strip across the other two, so the strip's right
                          // edge lines up with the row above it.
                          if (i + 1 == grid.length) ...[
                            Expanded(
                              child: _SheetAction(
                                entry: grid[i],
                                onTap: () => onAction(grid[i].id),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(flex: 2, child: speedStrip),
                          ] else
                            for (var k = 0; k < 3; k++) ...[
                              if (k > 0) const SizedBox(width: 12),
                              Expanded(
                                child: _SheetAction(
                                  entry: grid[i + k],
                                  autofocus: i + k == 0,
                                  focusNode: i + k == 0 ? resumeFocus : null,
                                  onTap: () => onAction(grid[i + k].id),
                                ),
                              ),
                            ],
                        ],
                      ),
                    ],
                    const SizedBox(height: 7),
                    strip,
                  ],
                ),
              ),
              if (_more)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 36,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            const Color(0x000A121E),
                            const Color(0xFA0A121E),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One big touch target in the phone sheet's grid.

class _SheetAction extends StatefulWidget {
  const _SheetAction({
    required this.entry,
    required this.onTap,
    this.autofocus = false,
    this.focusNode,
  });

  final _MenuEntry entry;
  final VoidCallback onTap;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  State<_SheetAction> createState() => _SheetActionState();
}

class _SheetActionState extends State<_SheetAction> {
  bool _focus = false;
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final e = widget.entry;
    final active = e.enabled && (_focus || _hover);
    return Semantics(
      button: true,
      enabled: e.enabled,
      label: e.label,
      child: FocusableActionDetector(
        enabled: e.enabled,
        autofocus: widget.autofocus,
        focusNode: widget.focusNode,
        mouseCursor: e.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onFocusChange: (value) => setState(() => _focus = value),
        onShowHoverHighlight: (value) => setState(() => _hover = value),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              if (e.enabled) widget.onTap();
              return null;
            },
          ),
        },
        child: GestureDetector(
          onTap: e.enabled ? widget.onTap : null,
          behavior: HitTestBehavior.opaque,
          child: AnimatedContainer(
            key: ValueKey('pause-sheet-${e.id}'),
            duration: Tokens.fastDur,
            curve: Tokens.ease,
            constraints: const BoxConstraints(minHeight: 74),
            decoration: active
                ? BoxDecoration(
                    color: const Color(0xFF2E3A4B),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Tokens.accent, width: 2),
                    boxShadow: [
                      BoxShadow(
                        color: Tokens.accent.withValues(alpha: 0.55),
                        blurRadius: 22,
                        spreadRadius: 2,
                      ),
                      const BoxShadow(
                        color: Color(0x59007BFF),
                        offset: Offset(0, 4),
                        blurRadius: 24,
                        spreadRadius: 2,
                      ),
                    ],
                  )
                : BoxDecoration(
                    color: e.enabled
                        ? const Color(0xFF192433)
                        : const Color(0xFF141D29),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: e.enabled
                          ? const Color(0xFF35404E)
                          : const Color(0x2235404E),
                    ),
                  ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  e.icon,
                  size: 18,
                  fill: 1,
                  color: e.enabled
                      ? Tokens.text
                      : Tokens.muted.withValues(alpha: 0.5),
                ),
                const SizedBox(height: 6),
                Text(
                  e.shortLabel,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: Tokens.body(
                    size: 13,
                    weight: FontWeight.w600,
                    color: e.enabled
                        ? Tokens.text
                        : Tokens.muted.withValues(alpha: 0.5),
                    height: 1.1,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// How a snapshot card reads, per the design's three placements.
enum _SnapStyle {
  /// Wide strip: ring tag for autosave, label and time underneath.
  wide,

  /// Phone sheet: the plain label bottom-left on the picture.
  sheet,

  /// Phone landscape: the same plain label along the bottom of the picture.
  compact,
}

/// "Snapshots": the heading and the cards, in the design's three placements.
class _SnapshotStrip {
  const _SnapshotStrip({
    required this.slots,
    required this.stills,
    required this.style,
    required this.cardWidth,
    required this.cardHeight,
    required this.headingSize,
    required this.gap,
    required this.onLoad,
    required this.onMenu,
    required this.locked,
    required this.enabled,
  });

  final List<SaveSlot> slots;

  /// The still captured with each save, by slot id. A slot with no entry is
  /// a placeholder: the design's striped card.
  final Map<String, ui.Image> stills;
  final _SnapStyle style;
  final double cardWidth;
  final double cardHeight;
  final double headingSize;
  final double gap;
  final ValueChanged<SaveSlot> onLoad;

  /// Opens the card's Load / Rename / Lock / Delete menu.
  final ValueChanged<SaveSlot> onMenu;

  /// Slots the player pinned; their cards show a lock.
  final Set<String> locked;

  /// False for a core with no save states: there is nothing to show, and a
  /// "Snapshots" heading would promise something the core cannot do.
  final bool enabled;

  Widget heading() => enabled
      ? Text(
          'Snapshots',
          style: Tokens.display(
            size: headingSize,
            weight: FontWeight.w600,
            ls: 0,
            color: Colors.white,
            height: 1,
          ),
        )
      : const SizedBox.shrink();

  /// Heading over the cards, for the phone sheet.
  Widget block() => enabled
      ? Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [heading(), const SizedBox(height: 16), cards()],
        )
      : const SizedBox.shrink();

  Widget cards() => enabled
      ? SizedBox(
          height: cardHeight + (style == _SnapStyle.wide ? 32 : 0),
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            itemCount: slots.length,
            separatorBuilder: (_, _) => SizedBox(width: gap),
            itemBuilder: (context, i) => _SnapshotCard(
              key: ValueKey('snapshot-${slots[i].id}'),
              slot: slots[i],
              still: stills[slots[i].id],
              width: cardWidth,
              height: cardHeight,
              style: style,
              locked: locked.contains(slots[i].id),
              onTap: () => onLoad(slots[i]),
              onMenu: () => onMenu(slots[i]),
            ),
          ),
        )
      : const SizedBox.shrink();
}

class _SnapshotCard extends StatefulWidget {
  const _SnapshotCard({
    super.key,
    required this.slot,
    required this.still,
    required this.width,
    required this.height,
    required this.style,
    required this.locked,
    required this.onTap,
    required this.onMenu,
  });

  final SaveSlot slot;

  /// The still saved with this snapshot, or null for the striped placeholder.
  final ui.Image? still;
  final double width;
  final double height;
  final _SnapStyle style;

  /// Pinned: the card shows a lock and the menu offers Unlock.
  final bool locked;
  final VoidCallback onTap;

  /// Long press, right click or the options button: the card's menu.
  final VoidCallback onMenu;

  @override
  State<_SnapshotCard> createState() => _SnapshotCardState();
}

class _SnapshotCardState extends State<_SnapshotCard> {
  bool _hover = false;
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final (label, tag, tagColor) = _slotLabel(widget.slot);
    // Wide strip: a ring tag for autosave/recovered, the label underneath.
    // Phones: the plain label sits bottom-left on the tile's own dark wash.
    final when = _slotWhen(widget.slot);
    final active = _hover || _focus;
    final phone = widget.style != _SnapStyle.wide;
    return Semantics(
      button: true,
      label: '${widget.locked ? 'Locked. ' : ''}$label, $when',
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onFocusChange: (value) => setState(() => _focus = value),
        onShowHoverHighlight: (value) => setState(() => _hover = value),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
        },
        child: GestureDetector(
          onTap: widget.onTap,
          // A long press or a right click opens the card's menu, and so does
          // the options button the card grows while it is hovered or focused.
          onLongPress: widget.onMenu,
          onSecondaryTap: widget.onMenu,
          behavior: HitTestBehavior.opaque,
          child: SizedBox(
            width: widget.width,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AnimatedContainer(
                  duration: Tokens.fastDur,
                  curve: Tokens.ease,
                  width: widget.width,
                  height: widget.height,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(phone ? 8 : 10),
                    boxShadow: active ? Tokens.halo : Tokens.ring,
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(phone ? 8 : 10),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (widget.still case final still?)
                          RawImage(
                            key: ValueKey('snapshot-still-${widget.slot.id}'),
                            image: still,
                            fit: BoxFit.cover,
                          )
                        else
                          DecoratedBox(
                            decoration: BoxDecoration(
                              border: Border.all(
                                color: const Color(0xFF1F5564),
                                width: 1.5,
                              ),
                              borderRadius: BorderRadius.circular(
                                phone ? 8 : 10,
                              ),
                            ),
                            child: CustomPaint(
                              key: ValueKey(
                                'snapshot-placeholder-${widget.slot.id}',
                              ),
                              painter: const _SnapshotStripesPainter(),
                            ),
                          ),
                        if (phone)
                          const Positioned.fill(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.bottomCenter,
                                  end: Alignment.center,
                                  colors: [
                                    Color(0xB3000000),
                                    Color(0x00000000),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        if (phone)
                          Positioned(
                            left: 8,
                            bottom: 8,
                            child: Text(
                              tag ?? label,
                              style: Tokens.body(
                                size: 12,
                                weight: FontWeight.w600,
                                color: Colors.white,
                                height: null,
                              ),
                            ),
                          )
                        else if (tag != null)
                          Positioned(
                            left: 8,
                            top: 7,
                            child: Container(
                              height: 23,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                              ),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: const Color(0xFF05151F),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                tag,
                                style: Tokens.body(
                                  size: 12,
                                  weight: FontWeight.w600,
                                  color: tagColor,
                                  height: null,
                                ),
                              ),
                            ),
                          ),
                        // A pinned snapshot says so on its picture, and the
                        // options button appears only while the card is in use.
                        if (widget.locked)
                          Positioned(
                            right: 8,
                            top: 7,
                            child: Semantics(
                              label: 'Locked',
                              child: Icon(
                                Symbols.lock,
                                key: ValueKey(
                                  'snapshot-lock-${widget.slot.id}',
                                ),
                                size: 16,
                                color: Tokens.text,
                                fill: 1,
                              ),
                            ),
                          ),
                        if (active)
                          Positioned(
                            right: 4,
                            bottom: 4,
                            child: _CardOptionsButton(
                              slot: widget.slot,
                              onTap: widget.onMenu,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                SizedBox(height: widget.style == _SnapStyle.wide ? 9 : 0),
                if (widget.style == _SnapStyle.wide)
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: label,
                          style: Tokens.body(
                            size: 14,
                            weight: FontWeight.w600,
                            color: Tokens.text,
                            height: null,
                          ),
                        ),
                        TextSpan(
                          text: ' · $when',
                          style: Tokens.body(
                            size: 14,
                            weight: FontWeight.w400,
                            color: Tokens.muted,
                            height: null,
                          ),
                        ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The small options button on a snapshot card: it appears while the card is
/// hovered or focused and opens the same menu as a long press or right click.
class _CardOptionsButton extends StatelessWidget {
  const _CardOptionsButton({required this.slot, required this.onTap});

  final SaveSlot slot;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Snapshot options',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          key: ValueKey('snapshot-options-${slot.id}'),
          // A thumb-sized target even though the dot drawn is small.
          width: 48,
          height: 48,
          alignment: Alignment.center,
          child: Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              color: const Color(0xCC05151F),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0x66DDE6F4)),
            ),
            child: const Icon(Symbols.moreHoriz, size: 16, color: Tokens.text),
          ),
        ),
      ),
    );
  }
}

/// Autosave, the quick slot and recovered snapshots read as the design's
/// four cards; anything else is a numbered snapshot of its moment.
(String, String?, Color) _slotLabel(SaveSlot slot) {
  if (slot.id == _autoSlot) return ('Autosave', 'Auto', Tokens.systemLabelFg);
  if (slot.id == 'slot0') return ('Slot 1', null, Colors.white);
  if (slot.id == 'slot1') return ('Slot 2', null, Colors.white);
  if (slot.id.startsWith('crash')) {
    return ('Recovered', 'Crash-safe', Tokens.warn);
  }
  return ('Snapshot', null, Colors.white);
}

/// The design writes "Yesterday 21:30" rather than only the relative day,
/// and "Last week" for a recovered snapshot older than a week.
String _slotWhen(SaveSlot slot) {
  if (slot.id == _autoSlot) return 'when you stopped';
  final then = slot.modified;
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(then.year, then.month, then.day);
  final days = today.difference(day).inDays;
  if (days == 1) {
    final hh = then.hour.toString().padLeft(2, '0');
    final mm = then.minute.toString().padLeft(2, '0');
    return 'Yesterday $hh:$mm';
  }
  if (days >= 7 && days < 14) return 'Last week';
  return lastPlayedLabel(slot.modified.millisecondsSinceEpoch);
}

/// The pause footer: what the keys do here, in the design's pill chips.
class _HintRow extends StatelessWidget {
  const _HintRow({required this.hints});
  final List<(String, String)> hints;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < hints.length; i++) ...[
            if (i > 0) const SizedBox(width: 24),
            Container(
              constraints: const BoxConstraints(minWidth: 26),
              height: 24,
              padding: const EdgeInsets.symmetric(horizontal: 7),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: const Color(0xFF17242A),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFF3E484E)),
              ),
              child: Text(
                hints[i].$1,
                style: Tokens.display(
                  size: 12,
                  weight: FontWeight.w600,
                  ls: 0,
                  color: Tokens.text,
                  height: 1,
                ),
              ),
            ),
            const SizedBox(width: 9),
            Text(
              hints[i].$2,
              style: Tokens.body(
                size: 14,
                weight: FontWeight.w400,
                color: Tokens.muted,
                height: null,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The landscape board's Select / Menu / Start row. The rectangles still
/// belong to [ControlOverlay] and keep their hit areas; this draws the
/// design's 32 px pills with a pause glyph on Menu.
class _LandscapeActionBar extends StatelessWidget {
  const _LandscapeActionBar({required this.layout, required this.size});

  final ControlLayout layout;
  final Size size;

  @override
  Widget build(BuildContext context) {
    // A player's own board or a core package's need not have every pill.
    Rect? rect(String id) {
      final c = layout.controls.where((c) => c.id == id).firstOrNull;
      return c?.rect.resolve(size.width, size.height);
    }

    Widget chip(Rect r, {IconData? icon, required String label}) =>
        Positioned.fromRect(
          // The drawn pill is small; the hit area around it is a finger.
          rect: ControlOverlayState.hitRect(r),
          child: IgnorePointer(
            child: Center(
              child: SizedBox(
                width: r.width,
                height: r.height,
                child: Container(
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: const Color(0x5517263A),
                    borderRadius: BorderRadius.circular(r.height / 2),
                    border: Border.all(
                      color: const Color(0x66DDE6F4),
                      width: 1.5,
                    ),
                  ),
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (icon != null) ...[
                            Icon(icon, size: 12, color: Tokens.text, fill: 0),
                            const SizedBox(width: 6),
                          ],
                          Text(
                            label,
                            style: Tokens.display(
                              size: 14,
                              weight: FontWeight.w600,
                              ls: 0,
                              color: Tokens.text,
                              height: 1,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
    return Positioned.fill(
      child: IgnorePointer(
        child: Opacity(
          opacity: layout.opacity,
          child: Stack(
            children: [
              if (rect('select') case final r?) chip(r, label: 'Select'),
              if (rect('menu') case final r?)
                chip(r, icon: Symbols.pause, label: 'Menu'),
              if (rect('start') case final r?) chip(r, label: 'Start'),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlayerHud extends StatelessWidget {
  const _PlayerHud({
    required this.glyph,
    required this.onTap,
    this.compact = false,
  });
  final String glyph;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      key: const Key('player-hud'),
      button: true,
      label: 'Menu',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        // The drawn chip is 32 or 40 high; the hit area keeps the plate's
        // measured height and grows to a 48 px touch target around it, so a
        // thumb can hit it without hunting for the exact pill.
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Center(
            heightFactor: 1,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(compact ? 16 : 12),
              child: BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                child: Container(
                  height: compact ? 32 : 40,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F2029),
                    borderRadius: BorderRadius.circular(compact ? 16 : 12),
                    border: Border.all(color: const Color(0xFF26343D)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (compact)
                        const Icon(
                          Symbols.pause,
                          size: 14,
                          color: Tokens.text,
                          fill: 0,
                        )
                      else
                        Container(
                          constraints: const BoxConstraints(minWidth: 26),
                          height: 26,
                          padding: const EdgeInsets.symmetric(horizontal: 7),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: const Color(0xFF232F39),
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: Text(
                            glyph,
                            style: Tokens.display(
                              size: 13,
                              weight: FontWeight.w600,
                              ls: 0,
                              color: Colors.white,
                              height: 1,
                            ),
                          ),
                        ),
                      const SizedBox(width: 8),
                      Text(
                        'Menu',
                        style: Tokens.body(
                          size: compact ? 13 : 15,
                          weight: compact ? FontWeight.w600 : FontWeight.w500,
                          color: Colors.white,
                          height: null,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The striped still the design uses for snapshots and the pause sheet.
class _SnapshotStripesPainter extends CustomPainter {
  const _SnapshotStripesPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.clipRect(rect);
    canvas.drawRect(rect, Paint()..color = const Color(0xFF003846));
    final stripe = Paint()..color = const Color(0xFF004957);
    const period = 21.0;
    for (var x = -size.height; x < size.width + size.height; x += period) {
      final band = Path()
        ..moveTo(x, 0)
        ..lineTo(x + period / 2, 0)
        ..lineTo(x + period / 2 - size.height, size.height)
        ..lineTo(x - size.height, size.height)
        ..close();
      canvas.drawPath(band, stripe);
    }
  }

  @override
  bool shouldRepaint(_SnapshotStripesPainter oldDelegate) => false;
}

/// Draws a frame into a box the way `BoxFit.cover` would: the picture keeps
/// its proportions and the overflow is cropped, never stretched.
class _CoverPicturePainter extends CustomPainter {
  _CoverPicturePainter(this.image);
  final ui.Image image;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final w = image.width.toDouble(), h = image.height.toDouble();
    final scale = math.max(size.width / w, size.height / h);
    final src = Rect.fromCenter(
      center: Offset(w / 2, h / 2),
      width: size.width / scale,
      height: size.height / scale,
    );
    canvas.drawImageRect(
      image,
      src,
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  @override
  bool shouldRepaint(_CoverPicturePainter old) => old.image != image;
}

/// The speed shown while playing: a small glass pill in the stage's own style,
/// reading "2x" or, when the core cannot keep the chosen speed, "4x · 2.4x
/// reached". A tap returns to normal speed.
class _SpeedPill extends StatelessWidget {
  const _SpeedPill({
    required this.speed,
    required this.reached,
    required this.onTap,
  });

  final int speed;

  /// What the core actually reached, when it was measured.
  final double? reached;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final short = reached != null && reached! < speed - 0.15;
    final text = short
        ? '$speed× · ${reached!.toStringAsFixed(1)}× reached'
        : '$speed×';
    return Semantics(
      button: true,
      label: short
          ? '$speed times speed asked, ${reached!.toStringAsFixed(1)} reached. Return to normal speed'
          : '$speed times speed. Return to normal speed',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          key: const Key('speed-pill'),
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: const Color(0xFF0F2029),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFF26343D)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Symbols.fastForward,
                size: 16,
                color: Tokens.text,
                fill: 1,
              ),
              const SizedBox(width: 8),
              Text(
                text,
                style: Tokens.body(
                  size: 13,
                  weight: FontWeight.w600,
                  color: Colors.white,
                  height: null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The launch notice: a 52 px pill that sits under the top edge, not the
/// bottom-anchored toast used elsewhere.
class _PlayerToast extends StatelessWidget {
  const _PlayerToast({super.key, required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      label: message,
      child: Container(
        height: 52,
        padding: const EdgeInsets.symmetric(horizontal: 21),
        decoration: BoxDecoration(
          color: const Color(0xFF101C24),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFF2A3944)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Symbols.bookmarkAdded,
              size: 18,
              color: Color(0xFF3B9CED),
              fill: 1,
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                message,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Tokens.body(
                  size: 15,
                  weight: FontWeight.w500,
                  color: const Color(0xFFE8EEF2),
                  height: null,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The blurred, saturated copy of the picture that lights the stage edges.
class _AmbientPainter extends CustomPainter {
  _AmbientPainter(this.image, this.opacity);
  final ui.Image image;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final scale = math.max(
      size.width / image.width,
      size.height / image.height,
    );
    final dst = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: image.width * scale,
      height: image.height * scale,
    );
    final paint = Paint()
      ..filterQuality = FilterQuality.low
      ..imageFilter = ui.ImageFilter.blur(
        sigmaX: 70,
        sigmaY: 70,
        tileMode: TileMode.clamp,
      )
      ..colorFilter = ui.ColorFilter.matrix(_saturation(1.3, opacity));
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      dst,
      paint,
    );
  }

  @override
  bool shouldRepaint(_AmbientPainter old) =>
      old.image != image || old.opacity != opacity;
}

/// A saturation matrix with an opacity multiplier in the alpha row.
List<double> _saturation(double s, double alpha) {
  const lumR = 0.2126;
  const lumG = 0.7152;
  const lumB = 0.0722;
  final inv = 1 - s;
  return [
    lumR * inv + s, lumG * inv, lumB * inv, 0, 0, //
    lumR * inv, lumG * inv + s, lumB * inv, 0, 0, //
    lumR * inv, lumG * inv, lumB * inv + s, 0, 0, //
    0, 0, 0, alpha, 0, //
  ];
}

/// The "listening" sheet for a per-game remap: it takes over the bottom of the
/// screen until a pad button arrives, so it is unmistakable that the app is
/// waiting for a button, not a tap. Pops with the button's code.
class _RemapListener extends StatefulWidget {
  const _RemapListener({required this.padName});

  final String? padName;

  @override
  State<_RemapListener> createState() => _RemapListenerState();
}

class _RemapListenerState extends State<_RemapListener> {
  Timer? _timeout;
  VoidCallback? _cancel;

  @override
  void initState() {
    super.initState();
    _timeout = Timer(const Duration(seconds: 6), () {
      if (mounted) Navigator.of(context).pop();
    });
    _cancel = GamepadService.shared.onButton((e) {
      if (!e.pressed || !padButtons.contains(e.code)) return;
      _timeout?.cancel();
      if (mounted) Navigator.of(context).pop(e.code);
    });
  }

  @override
  void dispose() {
    _timeout?.cancel();
    _cancel?.call();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pad = widget.padName == null || widget.padName!.isEmpty
        ? 'your controller'
        : widget.padName!;
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 30),
        decoration: const BoxDecoration(
          color: Color(0xFF0B111B),
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
          border: Border(top: BorderSide(color: Tokens.lineStrong)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Symbols.sportsEsports, size: 40, color: Tokens.accent),
            const SizedBox(height: 16),
            Text(
              'Press a button',
              textAlign: TextAlign.center,
              style: Tokens.display(
                size: 23,
                weight: FontWeight.w600,
                ls: -0.69,
                height: 1.15,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Listening on $pad. Cancels in 6 s if nothing is pressed.',
              textAlign: TextAlign.center,
              style: Tokens.body(size: 15, color: Tokens.muted, height: 1.5),
            ),
          ],
        ),
      ),
    );
  }
}
