// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'services/bios_check.dart';
import 'services/game_art.dart';
import 'services/gamepad.dart';
import 'services/haptics.dart';
import 'services/local_data_dir.dart';
import 'services/player_window.dart';
import 'services/ui_sounds.dart';
import 'state/app_state.dart';
import 'state/input_mode.dart';
import 'support/entitlement.dart';
import 'support/purchase_store.dart';
import 'screens/core_manager_screen.dart';
import 'screens/home_screen.dart';
import 'screens/import_screen.dart';
import 'screens/onboarding_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/vault_screen.dart';
import 'selftest/selftest_startup.dart';
import 'theme/accessibility.dart';
import 'theme/layout.dart';
import 'brand/brand_mark.dart';
import 'theme/tokens.dart';
import 'update/update_service.dart';
import 'widgets/fade_indexed_stack.dart';
import 'widgets/nav_slot.dart';
import 'widgets/orbit_chrome.dart';
import 'widgets/orbit_nav.dart';
import 'widgets/orbit_widgets.dart';
import 'widgets/pad_navigator.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Pins the mobile app-support dir before anything resolves paths.
  final dirProvider = await PlatformLocalDataDirProvider.resolve();
  // A self-check replaces the shell in debug and profile builds. Release
  // builds and ordinary launches take the same path on every platform.
  if (await runStartupSelftest(dirProvider) != null) return;
  // Best-effort daily check for download builds. Store builds do nothing.
  UpdateService.instance.maybeCheckAtStartup();
  runApp(EmuApp(dirProvider: dirProvider));
}

/// The shell's one keyboard hook. [FocusOwner] keeps ownership of arrows and
/// held repeat; Enter/Space and Esc/Backspace are the keyboard's select and
/// back cues (§6). [UiSounds] applies the "never over a game" gate, so this can
/// sit above every screen without a per-screen call site.
KeyEventResult shellKeyEvent(KeyEvent event, [UiSounds? sounds]) {
  final result = FocusOwner.shared.onKey(event);
  if (event is KeyDownEvent) {
    final key = event.logicalKey;
    final feedback = sounds ?? UiSounds.shared;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      unawaited(feedback.play(UiCue.select));
    } else if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.backspace) {
      unawaited(feedback.play(UiCue.back));
    }
  }
  return result;
}

/// Shows first run in place of the shell on a new library.
///
/// The gate waits for loading so a library restored from disk never flashes
/// the walkthrough. Finishing first run saves its answer in [AppState], which
/// rebuilds this gate straight into the shell.
class FirstRunGate extends StatelessWidget {
  const FirstRunGate({super.key, required this.state, required this.shell});

  final AppState state;
  final WidgetBuilder shell;

  @override
  Widget build(BuildContext context) {
    if (!state.loaded) {
      return const Scaffold(
        backgroundColor: Tokens.bg,
        body: Center(child: CircularProgressIndicator(color: Tokens.accent)),
      );
    }
    if (OnboardingScreen.shouldShow(state)) {
      return OnboardingScreen(state: state);
    }
    return shell(context);
  }
}

/// Carries the persisted accessibility preferences from [AppState] into the
/// [MediaQuery] every screen below [MaterialApp] already reads. Settings is
/// the only writer; this is the one place that applies the values app-wide.
class AccessibilityBridge extends StatelessWidget {
  const AccessibilityBridge({
    super.key,
    required this.state,
    required this.child,
  });

  final AppState state;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => AccessibilityScope(
        reducedMotion: normalizeReducedMotion(state.settings['reduceMotion']),
        textScale: normalizeTextScale(state.settings['textScale']) / 100,
        child: child,
      ),
    );
  }
}

/// ezCORE — Orbit console shell (final-01).
/// Five layout families: desktop, tablet landscape/portrait, and phone
/// landscape/portrait. All but phone portrait use the command rail; phone
/// portrait uses the bottom command bar.
class EmuApp extends StatefulWidget {
  const EmuApp({super.key, required this.dirProvider});
  final LocalDataDirProvider dirProvider;

  @override
  State<EmuApp> createState() => _EmuAppState();
}

class _EmuAppState extends State<EmuApp> {
  late final AppState state;
  late final Entitlement entitlement;
  final _navigatorKey = GlobalKey<NavigatorState>();
  void Function()? _cancelPad;
  late final AppLifecycleListener _lifecycle;

  /// F11 fills the screen from anywhere. macOS keeps its own shortcut.
  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.f11 ||
        !PlayerWindow.hasFullScreen ||
        defaultTargetPlatform == TargetPlatform.macOS) {
      return false;
    }
    unawaited(const PlayerWindow().toggleFullScreen());
    return true;
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    state = AppState(dirProvider: widget.dirProvider);
    state.addListener(_syncInputMode);
    state.addListener(_syncAccessibility);
    _syncAccessibility();
    // The cue bridge belongs to the app, not to whichever screen happens to
    // be mounted: move/edge come from FocusOwner, select/back from the pad,
    // and keyboard select/back from [shellKeyEvent] below.
    UiSounds.shared.attachGlobalBridge();
    Haptics.shared.attachTo(UiSounds.shared);
    _cancelPad = GamepadService.shared.onConnection((connected, name) {
      InputMode.shared.notePad(connected ? name : null);
    });
    InputMode.shared.notePad(GamepadService.shared.connectedPad);
    _lifecycle = AppLifecycleListener(
      onResume: () => unawaited(state.sync.refresh()),
    );
    entitlement = Entitlement(
      store: InAppPurchaseStore(),
      storage: AppStateSupportStorage(state),
    );
    state.load().then((_) async {
      await entitlement.start();
      _syncInputMode();
      _syncAccessibility();
      _rescanWatchedFolders();
    });
  }

  /// The persisted "TV mode" setting (and any other input override) is the
  /// single source the modifier layer reads when it resolves a window.
  void _syncInputMode() {
    InputMode.shared.syncFromSettings(state.settings);
  }

  /// Reconciles the gates that live outside a screen. Settings is the only
  /// writer of these preferences; the root owns the readers so the bridge is
  /// correct before Settings has ever been visited.
  void _syncAccessibility() {
    UiSounds.shared.sync(state.settings);
    Haptics.shared.sync(state.settings);
    MotionPreference.shared.sync(state.settings);
    GameArtResolver.shared.sync(state.settings);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    state.removeListener(_syncInputMode);
    state.removeListener(_syncAccessibility);
    Haptics.shared.detach();
    UiSounds.shared.detachGlobalBridge();
    _cancelPad?.call();
    _lifecycle.dispose();
    entitlement.dispose();
    super.dispose();
  }

  /// Issue #14: after startup load, best-effort rescan of watched ROM
  /// folders — new files appear in the library without manual import.
  Future<void> _rescanWatchedFolders() async {
    try {
      await state.rescanRomFolders();
    } catch (_) {
      // Startup rescan is best-effort; per-folder failures stay isolated.
    }
    await state.sync.run();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navigatorKey,
      navigatorObservers: [focusRouteObserver],
      // A controller drives every menu (d-pad focus, A select, B back).
      // Esc goes back anywhere; a running game handles Esc itself (its
      // pause menu) before this sees it. The Focus bridge makes arrow keys
      // go through the one focus owner, including its held-repeat timing.
      builder: (context, child) => AccessibilityBridge(
        state: state,
        child: Focus(
          canRequestFocus: false,
          onKeyEvent: (node, event) => shellKeyEvent(event),
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): () =>
                  _navigatorKey.currentState?.maybePop(),
            },
            child: PadNavigator(navigatorKey: _navigatorKey, child: child!),
          ),
        ),
      ),
      title: 'ezCORE',
      debugShowCheckedModeBanner: false,
      theme: Tokens.theme(),
      home: Listener(
        onPointerHover: (_) => InputMode.shared.notePointer(),
        onPointerDown: (_) => InputMode.shared.notePointer(),
        child: ListenableBuilder(
          listenable: state,
          builder: (context, _) {
            if (state.loadError != null && kReleaseMode == false) {
              if (state.registry.catalog.isEmpty) {
                return Scaffold(
                  backgroundColor: Tokens.bg,
                  body: Center(
                    child: Padding(
                      padding: EdgeInsets.all(Tokens.pad),
                      child: Text(
                        'Core catalog failed to load:\n${state.loadError}',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                );
              }
            }
            return FirstRunGate(
              state: state,
              shell: (_) => ListenableBuilder(
                listenable: InputMode.shared,
                builder: (context, _) =>
                    Shell(state: state, entitlement: entitlement),
              ),
            );
          },
        ),
      ),
    );
  }
}

class Shell extends StatefulWidget {
  const Shell({super.key, required this.state, this.entitlement});
  final AppState state;
  final Entitlement? entitlement;

  @override
  State<Shell> createState() => _ShellState();
}

/// The OS: four spaces — Library (home), Systems (cores), Capsule (every
/// save) and Settings — under one top bar (the ezCORE lockup and a status
/// corner). A rail on wide screens, a bottom bar on phones in portrait; keys
/// 1–4 switch space, Esc goes back.
class _ShellState extends State<Shell> {
  String page = 'library';

  /// The page id of this build, for widgets that need it after [page] has
  /// moved on (the top row is built once, the page switcher below it).

  final _libraryFilter = ValueNotifier<String?>(null);

  /// One node per bar stop (the four spaces, then Add games), so the bar is a
  /// row of real focus stops and the owner can hand focus between it and the
  /// page.
  final _barFocus = List.generate(
    orbitNavStops.length + 1,
    (i) => FocusNode(
      debugLabel: i < orbitNavStops.length
          ? 'bar ${orbitNavStops[i].label}'
          : 'bar Add games',
    ),
  );
  OrbitNavPlacement _barEdge = OrbitNavPlacement.top;

  /// The last scroll position seen per page, so a list scrolling up by any
  /// amount brings the bar back.
  double? _lastScroll;

  /// True while a list on an upright phone has scrolled down more than 24 px:
  /// the bar then slims to 58 px. A scroll up, the top, or a page change
  /// clears it.
  bool _slim = false;

  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0) return false;
    // A screen reader needs every name at every moment: no slimming then.
    if (MediaQuery.maybeAccessibleNavigationOf(context) ?? false) return false;
    if (n is ScrollStartNotification) _lastScroll = n.metrics.pixels;
    if (n is ScrollUpdateNotification &&
        n.metrics.axis == Axis.vertical &&
        n.metrics.hasContentDimensions) {
      final last = _lastScroll ?? n.metrics.pixels;
      _lastScroll = n.metrics.pixels;
      final down = n.metrics.pixels > last + 0.5;
      final up = n.metrics.pixels < last - 0.5;
      final next = n.metrics.pixels > 24 && !up ? (_slim || down) : false;
      if (next != _slim) setState(() => _slim = next);
    }
    return false;
  }

  /// Systems in the library that need a system file this device lacks: the
  /// amber dot on the bar. Zero means no dot.
  int _biosNeeded = 0;

  @override
  void initState() {
    super.initState();
    _attachBar(OrbitNavPlacement.top);
    widget.state.addListener(_checkSystemFiles);
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkSystemFiles());
  }

  /// Presence is cheap and nothing is read unless a file is actually absent,
  /// so this runs when the library or the installed cores change.
  Future<void> _checkSystemFiles() async {
    final dirs = widget.state.coreDirProvider;
    if (dirs == null || !mounted) return;
    final count = await systemsNeedingSystemFiles(
      librarySystems: widget.state.games.map((g) => g.system),
      installed: widget.state.registry.installedCores,
      dirs: dirs,
    );
    if (mounted && count != _biosNeeded) setState(() => _biosNeeded = count);
  }

  /// Changing destination restores that destination's remembered focus on
  /// the frame after the new page is on screen.
  void _go(String p) {
    setState(() {
      page = p;
      _slim = false;
      _lastScroll = null;
    });
    final index = orbitNavStops.indexWhere((s) => s.id == p);
    FocusOwner.shared.selectBarStop(index < 0 ? 0 : index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) FocusOwner.shared.setScreen(p);
    });
  }

  /// Opens Settings directly on a chosen section (e.g. External runners).
  final ValueNotifier<String?> _settingsTab = ValueNotifier<String?>(null);

  /// The fifth destination, shared by the phone bar, the pad-first rail and
  /// digit 5: Add games is a route, not another page of the shell.
  void _openAddGames() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => ImportScreen(state: widget.state)),
    );
  }

  void _openSettingsTab(String tab) {
    _settingsTab.value = null;
    _settingsTab.value = tab;
    _go('settings');
  }

  /// Cores → Show games: the library filtered to that core's system (the
  /// first of its systems that has games, else its first system).
  void _browseCore(String coreId) {
    final core = widget.state.registry.catalog
        .where((m) => m.id == coreId)
        .firstOrNull;
    if (core == null) return _go('library');
    final withGames = core.systems.where(
      (s) => widget.state.games.any((g) => g.system == s),
    );
    _libraryFilter.value = null; // a repeat request must still notify
    _libraryFilter.value = withGames.isNotEmpty
        ? withGames.first
        : core.systems.first;
    _go('library');
  }

  /// Tells the focus owner where the bar stands and which stop is current.
  void _attachBar(OrbitNavPlacement placement) {
    _barEdge = placement;
    final selected = orbitNavStops.indexWhere((s) => s.id == page);
    FocusOwner.shared.attachBar(
      _barFocus,
      edge: switch (placement) {
        OrbitNavPlacement.top => OrbitFocusEdge.top,
        OrbitNavPlacement.bottom => OrbitFocusEdge.bottom,
        OrbitNavPlacement.side => OrbitFocusEdge.side,
      },
      selected: selected < 0 ? 0 : selected,
    );
  }

  @override
  void dispose() {
    widget.state.removeListener(_checkSystemFiles);
    FocusOwner.shared.detachRail(_barFocus.first);
    for (final node in _barFocus) {
      node.dispose();
    }
    _libraryFilter.dispose();
    _settingsTab.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final modifier = Layout.modifierOf(context);
    final tv = Layout.isTv(modifier);
    final ultrawide = Layout.isUltrawide(modifier);
    final placement = navPlacementFor(
      media.size,
      media.orientation,
      bpCompact: Tokens.bpCompact,
      bpShortHeight: Tokens.bpShortHeight,
    );
    if (placement != _barEdge) {
      // A resized or rotated window moves the bar; the page, its focus and
      // its scroll position stay (the same widgets, a new place).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _attachBar(placement);
      });
    }
    // The floating bar stands over the page, so the page is told how much of
    // its foot is covered. The top row and the side bar take their own space.
    final floating = placement == OrbitNavPlacement.bottom;
    final barFoot = OrbitNavMetrics.footGap(media.viewPadding.bottom);
    final covered = floating ? OrbitNavMetrics.phoneBarHeight + barFoot : 0.0;

    // A scroll on the page slims the bar only where it floats at the bottom.
    Widget page = NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: _page(),
    );
    // The safe area below has already kept the page clear of the notch.
    page = MediaQuery(
      data: media.copyWith(
        padding: EdgeInsets.only(bottom: covered),
        viewPadding: EdgeInsets.only(bottom: covered),
      ),
      child: page,
    );

    // The bar stands in the middle of the row with the lockup on its left and
    // the status corner on its right. When the row runs out of room the
    // status gives up its words, then the lockup becomes the mark.
    Widget topRow(double width) {
      final text = MediaQuery.textScalerOf(context).scale(14) / 14;
      final clock = 52.0 * text;
      final least =
          (clock > BrandMark.widthFor(28) ? clock : BrandMark.widthFor(28)) +
          16;
      final bar = OrbitNavFit.wide(context, width - least * 2).width;
      final corner = (width - bar) / 2 - 16;
      return SizedBox(
        height: OrbitNavMetrics.barHeight,
        child: Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                // The TV library floats its own title into this place.
                child: tv && this.page == 'library'
                    ? const SizedBox.shrink()
                    : corner >= BrandLockup.widthFor(30)
                    ? const BrandLockup(height: 30)
                    : const BrandMark(height: 28),
              ),
            ),
            SizedBox(width: bar, child: _navBar(placement)),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: OrbitStatus(clockOnly: tv || corner < 300 * text),
              ),
            ),
          ],
        ),
      );
    }

    Widget body = Stack(
      children: [
        Ambient(motion: widget.state.settings['motion'] != false),
        SafeArea(
          // The floating bar and the page under it reach into the gesture area
          // on their own terms.
          bottom: !floating,
          left: true,
          right: true,
          top: true,
          child: switch (placement) {
            // The TV library needs every pixel of height for its shelf, so
            // there the row stands over the page, beside its title. Every
            // other page starts below the row.
            OrbitNavPlacement.top => Stack(
              children: [
                Positioned.fill(
                  top: tv && this.page == 'library'
                      ? 0
                      : 12 + OrbitNavMetrics.barHeight,
                  child: page,
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      Tokens.osPad(media.size.width),
                      12,
                      Tokens.osPad(media.size.width),
                      0,
                    ),
                    child: LayoutBuilder(
                      builder: (context, c) => topRow(c.maxWidth),
                    ),
                  ),
                ),
              ],
            ),
            OrbitNavPlacement.bottom => Stack(
              children: [
                Positioned.fill(
                  child: Column(
                    children: [
                      // The smallest phones keep the height for the games.
                      if (media.size.height >= 640)
                        const Padding(
                          padding: EdgeInsets.only(top: 12),
                          child: BrandLockup(height: 22),
                        ),
                      Expanded(child: page),
                    ],
                  ),
                ),
                // What scrolls under the bar fades into the background.
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: covered + 34,
                  child: const IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0x00060B14), Color(0xF0060B14)],
                          stops: [0, 0.72],
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: barFoot,
                  child: _navBar(placement),
                ),
              ],
            ),
            OrbitNavPlacement.side => Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: OrbitNavMetrics.edge,
                  ),
                  child: Center(child: _navBar(placement)),
                ),
                Expanded(child: page),
              ],
            ),
          },
        ),
      ],
    );
    if (tv) {
      body = Padding(
        padding: EdgeInsets.only(right: Layout.safeArea(modifier)),
        child: body,
      );
    }
    if (ultrawide) {
      body = Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: Layout.contentMaxWidth(modifier),
          ),
          child: body,
        ),
      );
    }
    body = InputAwareViewport(child: body);

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.digit1): () => _go('library'),
        const SingleActivator(LogicalKeyboardKey.digit2): () => _go('cores'),
        const SingleActivator(LogicalKeyboardKey.digit3): () => _go('capsule'),
        const SingleActivator(LogicalKeyboardKey.digit4): () => _go('settings'),
        const SingleActivator(LogicalKeyboardKey.digit5): _openAddGames,
      },
      child: Focus(
        autofocus: true,
        skipTraversal: true,
        child: Scaffold(backgroundColor: Tokens.bg, body: body),
      ),
    );
  }

  Widget _navBar(OrbitNavPlacement placement) => OrbitNav(
    page: page,
    onGo: _go,
    onAddGames: _openAddGames,
    placement: placement,
    badge: _biosNeeded > 0,
    badgeCount: _biosNeeded,
    highContrast: MediaQuery.highContrastOf(context),
    focusNodes: _barFocus,
    slim: _slim,
  );

  Widget _page() {
    final index = switch (page) {
      'cores' => 1,
      'capsule' => 2,
      'settings' => 3,
      _ => 0,
    };
    return FadeIndexedStack(
      index: index,
      children: [
        HomeScreen(
          state: widget.state,
          onOpenCores: () => _go('cores'),
          onOpenExternalRunners: () =>
              _openSettingsTab(externalRunnersSettingsTab),
          filterRequests: _libraryFilter,
        ),
        CoreManagerScreen(state: widget.state, onBrowseCore: _browseCore),
        VaultScreen(state: widget.state),
        SettingsScreen(
          state: widget.state,
          tabRequests: _settingsTab,
          entitlement: widget.entitlement,
        ),
      ],
    );
  }
}
