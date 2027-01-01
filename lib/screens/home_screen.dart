// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/game_collection.dart';
import '../models/game_entry.dart';
import '../services/human_time.dart';
import '../services/system_labels.dart';
import '../state/app_state.dart';
import '../state/input_mode.dart';
import '../theme/layout.dart';
import '../theme/symbols.dart';
import '../theme/tokens.dart';
import '../widgets/collection_view.dart' show libraryViewKey;
import '../widgets/collections_sheet.dart';
import '../widgets/context_menu.dart';
import '../widgets/cover_flow.dart';
import '../widgets/empty_library.dart';
import '../widgets/focus_glow.dart';
import '../widgets/game_dock.dart';
import '../widgets/library_header.dart';
import '../widgets/library_looks/grid_look.dart';
import '../widgets/library_looks/list_look.dart';
import '../widgets/library_looks/look_picker_sheet.dart';
import '../widgets/library_looks/look_theme.dart';
import '../widgets/library_looks/look_toast.dart';
import '../widgets/library_looks/shelf_look.dart';
import '../widgets/library_looks/wall_look.dart';
import '../widgets/library_skeleton.dart';
import '../widgets/orbit_chrome.dart' show OrbitKeyHints;
import '../widgets/orbit_overlays.dart';
import '../widgets/orbit_widgets.dart';
import '../widgets/pad_navigator.dart' show FocusOwner, MainControl;
import '../widgets/search_overlay.dart';
import 'cheats_screen.dart';
import 'game_detail_screen.dart';
import 'import_screen.dart';
import 'launch.dart';

/// Library, the home screen: the collection header, the system chips, one of
/// five looks for the same games, and the selected game's dock (§8.1).
///
/// The default look is the 3D shelf. It opens on the game played last, so
/// Resume is always one press away. Search, filters, sort, the look switch,
/// favourites, details, cheats and removal all stay reachable on every size;
/// the dock and header fold down to one line as the window shrinks.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.state,
    this.onOpenCores,
    this.onOpenExternalRunners,
    this.filterRequests,
    this.loading = false,
  });

  final AppState state;

  /// Other screens ask for a filter here (Cores → Show games sends a
  /// system id); the library applies it when it changes.
  final ValueNotifier<String?>? filterRequests;

  /// Opens the Cores destination (from the empty state).
  final VoidCallback? onOpenCores;

  /// Opens Settings → External runners when an external adapter needs setup.
  final VoidCallback? onOpenExternalRunners;

  /// Shows the collection-reading skeleton instead of the library. A host
  /// that loads the collection itself sets this while that work is in flight.
  final bool loading;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

enum _Sort {
  recent('Recently played'),
  title('A–Z'),
  system('By system');

  const _Sort(this.label);
  final String label;
}

/// Filter ids that are not a system id.
const _favoritesTab = 'favorites';
const _allTab = 'all';
const _collectionTab = 'collection:';

/// The id the shelf registers with the single focus owner. A row-end bump and
/// the dock's "back up to the selected cover" both aim at this node.
const _shelfFocusId = 'library-shelf';

/// Letters that open search with that character pre-filled (§4.2). Q, E, P and
/// V keep their own library actions; 1–4 stay with the shell's destinations.
const _searchLetterKeys = <(LogicalKeyboardKey, String)>[
  (LogicalKeyboardKey.keyA, 'a'),
  (LogicalKeyboardKey.keyB, 'b'),
  (LogicalKeyboardKey.keyC, 'c'),
  (LogicalKeyboardKey.keyD, 'd'),
  (LogicalKeyboardKey.keyF, 'f'),
  (LogicalKeyboardKey.keyG, 'g'),
  (LogicalKeyboardKey.keyH, 'h'),
  (LogicalKeyboardKey.keyI, 'i'),
  (LogicalKeyboardKey.keyJ, 'j'),
  (LogicalKeyboardKey.keyK, 'k'),
  (LogicalKeyboardKey.keyL, 'l'),
  (LogicalKeyboardKey.keyM, 'm'),
  (LogicalKeyboardKey.keyN, 'n'),
  (LogicalKeyboardKey.keyO, 'o'),
  (LogicalKeyboardKey.keyR, 'r'),
  (LogicalKeyboardKey.keyS, 's'),
  (LogicalKeyboardKey.keyT, 't'),
  (LogicalKeyboardKey.keyU, 'u'),
  (LogicalKeyboardKey.keyW, 'w'),
  (LogicalKeyboardKey.keyX, 'x'),
  (LogicalKeyboardKey.keyY, 'y'),
  (LogicalKeyboardKey.keyZ, 'z'),
  (LogicalKeyboardKey.digit0, '0'),
  (LogicalKeyboardKey.digit5, '5'),
  (LogicalKeyboardKey.digit6, '6'),
  (LogicalKeyboardKey.digit7, '7'),
  (LogicalKeyboardKey.digit8, '8'),
  (LogicalKeyboardKey.digit9, '9'),
];

/// The order the design lists system chips in (§8.1): Nintendo handhelds and
/// consoles by generation, then the other platforms.
const _systemChipOrder = <String>[
  'nes',
  'snes',
  'n64',
  'gb',
  'gbc',
  'gba',
  'nds',
  'psx',
  'dc',
  'psp',
  'genesis',
  'saturn',
  'arcade',
  'atari2600',
  'pce',
  'tg16',
  'pcecd',
  'sms',
  'gg',
  'ngc',
];

/// Which shell of the library to draw. Derived from [Layout] plus the height:
/// the 3D shelf needs vertical room, so a short desktop window uses the shelf
/// rows instead (§10).
enum _LibraryShape {
  desktop,
  tablet,
  tabletPortrait,

  /// An unfolded foldable: the hinge splits the grid from the selected game's
  /// detail so picking a cover never navigates away (Devices 1e).
  foldable,
  phonePortrait,
  phoneLandscape,

  /// A window smaller than a phone: only the title, the games and one action
  /// row. No chrome is worth keeping at 320×192.
  mini,
}

/// The display order used by the device frames (Devices.dc.html): the shelf
/// opens on the last-played game and its neighbours sit on either side in
/// this order. Games a user adds outside the reference collection keep their
/// own order and are appended, so nothing is ever dropped.
const _deviceOrder = <String>[
  'tidal',
  'turbo',
  'starfall',
  'aurora',
  'lanterns',
  'cinder',
  'iron',
  'orbit',
  'comet',
  'spire',
  'glass',
  'neon',
  'ember',
];

/// Puts games in the device frame's shelf order without dropping unknown ids.
List<GameEntry> _inDeviceOrder(List<GameEntry> games) {
  final rank = {for (final id in _deviceOrder) id: _deviceOrder.indexOf(id)};
  final known = <GameEntry>[];
  final other = <GameEntry>[];
  for (final game in games) {
    (rank.containsKey(game.id) ? known : other).add(game);
  }
  known.sort((a, b) => rank[a.id]!.compareTo(rank[b.id]!));
  return [...known, ...other];
}

class _HomeScreenState extends State<HomeScreen> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'library search');
  // _allTab, _favoritesTab, _collectionTab and an id, or a system id
  String _filter = _allTab;
  _Sort _sort = _Sort.recent;
  String? _selectedId;
  bool _phoneSearchOpen = false;
  bool _optionsOpen = false;
  late LibraryLook _lastLook;
  final _viewChipKey = GlobalKey();
  final _screenFocus = FocusNode(debugLabel: 'library screen');
  final _shelfFocus = FocusNode(debugLabel: 'library shelf');

  AppState get state => widget.state;

  LibraryLook get _look =>
      LibraryLook.fromSetting(state.settings[libraryViewKey]);

  void _setLook(LibraryLook look) =>
      state.setSetting(libraryViewKey, look.value);

  /// The four measured looks share one selected game and one set of actions.
  LookActions _lookActions(List<GameEntry> games) => LookActions(
    games: games,
    selectedId: _selectedId,
    state: state,
    onTap: _onShelfTap,
    dockId: _selected(games)?.id,
    onFocus: (g) {
      if (g.id != _selectedId) _select(g);
    },
  );

  @override
  void initState() {
    super.initState();
    // Open on the game played last (§2). An explicit filter or sort later
    // clears it, so the shelf then starts at the first game in view.
    _selectedId = lastPlayed(widget.state.games)?.id;
    _lastLook = _look;
    widget.filterRequests?.addListener(_applyRequest);
    _search.addListener(_onSearchChanged);
    state.addListener(_onLookChanged);
    // The 3D shelf is one focusable, owned by the same owner as every other
    // control. Up from the dock comes back here, and a row end bumps it.
    FocusOwner.shared.register(_shelfFocusId, _shelfFocus);
    FocusOwner.shared.setSelectedCover(_shelfFocus);
  }

  /// Every path to a new look — V, the header switch, the phone picker,
  /// Settings — confirms the choice with the same small pill (§8.1).
  void _onLookChanged() {
    final look = _look;
    if (look == _lastLook) return;
    _lastLook = look;
    if (!mounted) return;
    // The cover flow owns autofocus in the default look; when it is replaced
    // the screen needs focus back or the next V would have nowhere to land.
    _screenFocus.requestFocus();
    // A phone opens the look picker sheet instead; a toast under that sheet
    // would only cover the covers (Devices 4b).
    final size = MediaQuery.sizeOf(context);
    if (Layout.ofSize(size, MediaQuery.orientationOf(context)) ==
        OrbitLayout.phonePortrait) {
      return;
    }
    showLibraryLookToast(context, look.label);
  }

  void _applyRequest() {
    final f = widget.filterRequests?.value;
    if (f != null && mounted) {
      setState(() {
        _filter = f;
        _search.clear();
        _selectedId = null;
      });
    }
  }

  void _onSearchChanged() {
    if (mounted) setState(() => _selectedId = null);
  }

  @override
  void dispose() {
    widget.filterRequests?.removeListener(_applyRequest);
    _search.removeListener(_onSearchChanged);
    state.removeListener(_onLookChanged);
    FocusOwner.shared.unregister(_shelfFocusId, _shelfFocus);
    _search.dispose();
    _searchFocus.dispose();
    _screenFocus.dispose();
    _shelfFocus.dispose();
    super.dispose();
  }

  /// The compact header's search button: opens the inline field, or closes
  /// it and clears the query.
  void _togglePhoneSearch() => setState(() {
    _phoneSearchOpen = !_phoneSearchOpen;
    if (!_phoneSearchOpen) {
      _search.clear();
      _searchFocus.unfocus();
    } else {
      _searchFocus.requestFocus();
    }
  });

  /// Escape in the search field clears it and goes back to the games.
  Widget _escapeSearch(Widget field) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.escape): () {
        _search.clear();
        setState(() => _phoneSearchOpen = false);
        _screenFocus.requestFocus();
        _selectAfterFrame();
      },
    },
    child: field,
  );

  /// A player on keys or a pad comes back to the game they left. Its cover may
  /// have moved to another row, and the focus would go to the navigation bar.
  void _selectAfterFrame() {
    if (InputMode.shared.lastSource == OrbitInputSource.pointer) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) FocusOwner.shared.focusMain();
    });
  }

  void _openImport() => Navigator.of(
    context,
  ).push(MaterialPageRoute(builder: (_) => ImportScreen(state: state)));

  Future<void> _openDetail(GameEntry g) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GameDetailScreen(gameId: g.id, state: state),
      ),
    );
    if (mounted) _selectAfterFrame();
  }

  void _openCheats(GameEntry g) => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => CheatsScreen(gameId: g.id, state: state),
    ),
  );

  Future<void> _play(GameEntry g) async {
    // Coming back from a game lands on the cover it was started from, with
    // its updated picture and play time -- not on whatever was selected
    // before.
    setState(() => _selectedId = g.id);
    await launchGame(
      context,
      state,
      g,
      resume: g.lastPlayedMs > 0,
      onOpenSystems: widget.onOpenCores,
      onOpenExternalRunners: widget.onOpenExternalRunners,
    );
    if (!mounted) return;
    setState(() {});
    _selectAfterFrame();
  }

  List<GameEntry> _visible() {
    final q = _search.text.trim().toLowerCase();
    final collection = _collection;
    final out = state.games.where((g) {
      switch (_filter) {
        case _allTab:
          break;
        case _favoritesTab:
          if (!g.favorite) return false;
        case _ when collection != null:
          if (!collection.contains(g.id)) return false;
        default:
          if (g.system != _filter) return false;
      }
      if (q.isEmpty) return true;
      return g.title.toLowerCase().contains(q) ||
          systemLabel(g.system).toLowerCase().contains(q);
    }).toList();
    int byTitle(GameEntry a, GameEntry b) =>
        a.title.toLowerCase().compareTo(b.title.toLowerCase());
    int byPlay(GameEntry a, GameEntry b) {
      final c = b.lastPlayedMs.compareTo(a.lastPlayedMs);
      return c != 0 ? c : byTitle(a, b);
    }

    out.sort(switch (_sort) {
      _Sort.recent => byPlay,
      _Sort.title => byTitle,
      _Sort.system => (a, b) {
        final c = systemLabel(a.system).compareTo(systemLabel(b.system));
        return c != 0 ? c : byTitle(a, b);
      },
    });
    return out;
  }

  /// The selected game: the one the dock describes.
  GameEntry? _selected(List<GameEntry> visible) {
    if (visible.isEmpty) return null;
    final byId = _selectedId == null
        ? null
        : visible.where((g) => g.id == _selectedId).firstOrNull;
    if (byId != null) return byId;
    // A new filter or sort: start at the first game in the new order.
    return visible.first;
  }

  void _select(GameEntry g) => setState(() => _selectedId = g.id);

  /// The collection the library shows, or null.
  GameCollection? get _collection => state.collections
      .where((c) => _filter == '$_collectionTab${c.id}')
      .firstOrNull;

  void _show(String filter) => setState(() {
    _filter = filter;
    _selectedId = null;
  });

  /// A long press or right click on a chip: a collection's own menu.
  void _openChipMenu(String id) {
    if (!id.startsWith(_collectionTab)) return;
    showCollectionMenu(
      context,
      state: state,
      id: id.substring(_collectionTab.length),
    );
  }

  /// Everything the library can show, for the families that draw no chips.
  Future<void> _chooseFilter() async {
    final choice = await showOrbitOptionsSheet<String>(
      context,
      title: 'Show',
      items: [
        for (final chip in _chips())
          OrbitSheetItem(
            label: chip.label,
            icon: chip.id == _filter
                ? Symbols.check
                : switch (chip.id) {
                    _allTab => Symbols.apps,
                    _favoritesTab => Symbols.favorite,
                    final id when id.startsWith(_collectionTab) =>
                      Symbols.folderSpecial,
                    _ => Symbols.videogameAsset,
                  },
            value: chip.id,
            note: '${chip.count}',
            lit: chip.id == _filter,
          ),
        const OrbitSheetItem(
          label: 'Edit collections',
          icon: Symbols.tune,
          value: _editCollections,
        ),
      ],
    );
    if (!mounted || choice == null) return;
    if (choice == _editCollections) {
      await showCollections(context, state: state);
    } else {
      _show(choice);
    }
  }

  static const _editCollections = 'edit-collections';

  List<LibraryFilterChip> _chips({bool phone = false}) {
    final games = state.games;
    final counts = <String, int>{};
    for (final g in games) {
      counts[g.system] = (counts[g.system] ?? 0) + 1;
    }
    final systems = counts.keys.toList()
      ..sort((a, b) {
        final ia = _systemChipOrder.indexOf(a);
        final ib = _systemChipOrder.indexOf(b);
        if (ia >= 0 || ib >= 0) {
          if (ia < 0) return 1;
          if (ib < 0) return -1;
          return ia.compareTo(ib);
        }
        return systemLabel(a).compareTo(systemLabel(b));
      });
    if (phone) {
      // The phone frame leads with the handheld systems it shows first
      // (All games, Favorites, GBA, SNES, NDS…), without counts.
      const preferred = [
        'gba',
        'snes',
        'nds',
        'gb',
        'gbc',
        'nes',
        'n64',
        'psx',
        'dc',
        'psp',
      ];
      systems.sort((a, b) {
        final ia = preferred.indexOf(a);
        final ib = preferred.indexOf(b);
        if (ia >= 0 || ib >= 0) {
          if (ia < 0) return 1;
          if (ib < 0) return -1;
          return ia.compareTo(ib);
        }
        return systemLabel(a).compareTo(systemLabel(b));
      });
    }
    return [
      LibraryFilterChip(id: _allTab, label: 'All games', count: games.length),
      LibraryFilterChip(
        id: _favoritesTab,
        label: 'Favorites',
        count: games.where((g) => g.favorite).length,
      ),
      for (final c in state.collections)
        LibraryFilterChip(
          id: '$_collectionTab${c.id}',
          label: c.name,
          count: state.gamesIn(c).length,
        ),
      for (final s in systems)
        LibraryFilterChip(id: s, label: systemCode(s), count: counts[s] ?? 0),
    ];
  }

  _LibraryShape _shape(Size screen, double height) {
    // The family comes from the whole window (the shell already chose the
    // rail from it); only the content height decides the short-window and
    // miniature variants.
    final family = Layout.ofSize(
      screen,
      screen.width >= screen.height
          ? Orientation.landscape
          : Orientation.portrait,
    );
    if (height < 300) return _LibraryShape.mini;
    // A window shorter than a phone's content band has no room for a header
    // and a full dock: it gets the miniature library, like 320x192.
    if (height < 380 && screen.width < 560) return _LibraryShape.mini;
    // An unfolded foldable is a wide portrait window: the hinge splits list
    // from detail (Devices 1e). A taller tablet portrait keeps one pane.
    if (family == OrbitLayout.tabletPortrait &&
        screen.width >= 900 &&
        screen.width <= 1200 &&
        screen.width / screen.height >= 0.85) {
      return _LibraryShape.foldable;
    }
    // The 3D shelf needs room for its cover, reflection, header and dock. A
    // short desktop window (1180×820 gives the content 744 px) gets the
    // tablet's shelf rows instead, exactly as device frame 1d shows. A
    // handheld has no filter row and a one-line dock, so its 1280×800 screen
    // keeps the shelf.
    final handheld = Layout.isHandheld(Layout.modifierOf(context));
    if (family == OrbitLayout.desktop && height < (handheld ? 640 : 780)) {
      return _LibraryShape.tablet;
    }
    return switch (family) {
      OrbitLayout.desktop => _LibraryShape.desktop,
      OrbitLayout.tablet => _LibraryShape.tablet,
      OrbitLayout.tabletPortrait => _LibraryShape.tabletPortrait,
      OrbitLayout.phonePortrait => _LibraryShape.phonePortrait,
      OrbitLayout.phoneLandscape => _LibraryShape.phoneLandscape,
    };
  }

  bool get _typing => _searchFocus.hasFocus;

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        for (final a in librarySearchActivators) a: () => _openSearch(),
        for (final e in _searchLetterKeys)
          SingleActivator(e.$1): () => _openSearch(letter: e.$2),
        const SingleActivator(LogicalKeyboardKey.keyQ): _quickOptions,
        const SingleActivator(LogicalKeyboardKey.keyE): _quickDetails,
        const SingleActivator(LogicalKeyboardKey.keyV): _cycleLook,
        const SingleActivator(LogicalKeyboardKey.bracketLeft): () =>
            _cycleFilter(-1),
        const SingleActivator(LogicalKeyboardKey.bracketRight): () =>
            _cycleFilter(1),
      },
      child: Focus(
        // A focusable root keeps the screen's shortcuts (`/`, V, Q…) live
        // even on families with no header tools, before the shelf takes over.
        focusNode: _screenFocus,
        autofocus: true,
        skipTraversal: true,
        // The header's key names appear the moment a key is pressed, so the
        // screen rebuilds with the input mode as well as the library.
        child: ListenableBuilder(
          listenable: Listenable.merge([state, InputMode.shared]),
          builder: (context, _) => Listener(
            // Right-click is the pointer's route to the same actions as X on
            // a pad, drawn as a menu at the pointer (Devices 4d).
            behavior: HitTestBehavior.translucent,
            onPointerDown: (event) {
              if (event.buttons & kSecondaryButton != 0) {
                _openContextMenu(event.position);
              }
            },
            // The dock stands above the shell's floating bar.
            child: Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.paddingOf(context).bottom,
              ),
              child: LayoutBuilder(
                builder: (context, c) => _body(c.maxWidth, c.maxHeight),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// `/` and ⌘K open the full search overlay on every family. A letter or
  /// digit opens it with that character already typed (§4.2). The overlay
  /// returns the game the player picked, which opens its detail page.
  Future<void> _openSearch({String? letter}) async {
    if (letter != null && _typing) return;
    final picked = await showSearchOverlay(
      context,
      games: state.games,
      initialQuery: letter ?? '',
    );
    if (!mounted) return;
    if (picked == null) return _selectAfterFrame();
    _openDetail(picked);
  }

  void _quickOptions() {
    if (_typing) return;
    final selected = _selected(_visible());
    if (selected != null) _openOptions(selected);
  }

  void _quickDetails() {
    if (_typing) return;
    final selected = _selected(_visible());
    if (selected != null) _openDetail(selected);
  }

  void _cycleLook() {
    if (_typing) return;
    _setLook(_look.next);
  }

  void _cycleFilter(int step) {
    if (_typing) return;
    final chips = _chips();
    final at = chips.indexWhere((c) => c.id == _filter);
    final next = ((at < 0 ? 0 : at) + step) % chips.length;
    setState(() {
      _filter = chips[next < 0 ? next + chips.length : next].id;
      _selectedId = null;
    });
  }

  Widget _body(double width, double height) {
    // The collection on show was deleted.
    if (_filter.startsWith(_collectionTab) && _collection == null) {
      _filter = _allTab;
    }
    if (widget.loading) return const LibrarySkeleton();
    final games = state.games;
    if (games.isEmpty) {
      final phone =
          Layout.ofSize(
            MediaQuery.sizeOf(context),
            MediaQuery.orientationOf(context),
          ) ==
          OrbitLayout.phonePortrait;
      return EmptyLibrary(
        phone: phone,
        onAddGames: _openImport,
        onOpenSystems: widget.onOpenCores,
      );
    }
    final modifier = Layout.modifierOf(context);
    final shape = _shape(MediaQuery.sizeOf(context), height);
    final visible = _visible();
    final selected = _selected(visible);
    // A TV has no pointer: when its window is too short for the 3D shelf plus
    // the header and dock, the shelf rows take its place rather than letting
    // the dock cut the cover.

    // The unfolded foldable is its own two-pane layout, not a scaled phone
    // shelf: the grid stays put while the detail pane follows the selection.
    if (shape == _LibraryShape.foldable) {
      return _foldable(visible, selected);
    }

    final look = _resolvedLook(shape);
    final phonePortrait = shape == _LibraryShape.phonePortrait;
    final compactLook = phonePortrait || shape == _LibraryShape.mini;
    final chips = _chips(phone: phonePortrait);

    if (visible.isEmpty) {
      return _scaffold(
        shape: shape,
        width: width,
        modifier: modifier,
        chips: chips,
        selected: selected,
        content: _noMatch(),
      );
    }

    // Every family draws the look the player picked: the same five looks
    // exist on a phone, a tablet and a desktop (§8.1, §10). Shelf rows stay
    // the tablet's reading of the default look only.
    final legacy =
        shape == _LibraryShape.tablet ||
        shape == _LibraryShape.tabletPortrait ||
        shape == _LibraryShape.phoneLandscape;
    final content = switch (look) {
      LibraryLook.flow => _coverFlow(shape, visible, modifier, height: height),
      LibraryLook.wall =>
        legacy
            ? _wall(shape, visible)
            : WallLook(actions: _lookActions(visible), compact: compactLook),
      LibraryLook.shelf =>
        shape == _LibraryShape.tablet || shape == _LibraryShape.tabletPortrait
            ? _shelfRows(
                visible,
                showHeaders: shape != _LibraryShape.phoneLandscape,
                continueAspect: shape == _LibraryShape.tabletPortrait
                    ? 0.72
                    : 1.5,
                deviceFrame: true,
                landscape: shape == _LibraryShape.tablet,
              )
            : ShelfLook(actions: _lookActions(visible), compact: compactLook),
      // Grid and List always draw the look the player chose: their covers
      // keep their shape and the page scrolls, on a tablet as on a phone.
      LibraryLook.grid => GridLook(
        actions: _lookActions(visible),
        compact: compactLook,
      ),
      LibraryLook.list => ListLook(
        actions: _lookActions(visible),
        compact: compactLook,
      ),
    };

    return _scaffold(
      shape: shape,
      width: width,
      modifier: modifier,
      chips: chips,
      selected: selected,
      content: content,
    );
  }

  /// Unfolded foldable (Devices 1e): a cover grid on one side of the hinge and
  /// the selected game's detail on the other, so selecting never navigates
  /// away. The selection is shared with the one-pane families.
  Widget _foldable(List<GameEntry> visible, GameEntry? selected) {
    // The unfolded frame opens on the last-played game, then walks through the
    // other recent ones before the rest of the collection (Devices 1e).
    final byId = {for (final g in visible) g.id: g};
    final ordered = <GameEntry>[
      for (final id in const [
        'lanterns',
        'aurora',
        'starfall',
        'tidal',
        'turbo',
        'cinder',
        'iron',
        'orbit',
        'comet',
      ])
        if (byId.containsKey(id)) byId[id]!,
    ];
    for (final g in visible) {
      if (!ordered.any((o) => o.id == g.id)) ordered.add(g);
    }
    final game = selected ?? (ordered.isEmpty ? null : ordered.first);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          flex: 5,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
                child: LibraryTitle(
                  title: _filter == _allTab
                      ? 'Library'
                      : _chips().firstWhere((c) => c.id == _filter).label,
                  onChoose: _chooseFilter,
                  count: visible.length,
                  titleSize: 20,
                  countSize: 12,
                ),
              ),
              Expanded(
                child: GridView.builder(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 16,
                    crossAxisSpacing: 12,
                    childAspectRatio: 0.72,
                  ),
                  itemCount: ordered.length,
                  itemBuilder: (context, i) => _foldCover(ordered[i]),
                ),
              ),
            ],
          ),
        ),
        Container(width: 1, color: Tokens.lineStrong),
        Expanded(
          flex: 4,
          child: game == null
              ? const SizedBox.shrink()
              : SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 28, 20, 24),
                  child: _foldDetail(game),
                ),
        ),
      ],
    );
  }

  Widget _foldCover(GameEntry game) {
    return FocusGlow(
      onTap: () => _select(game),
      radius: Tokens.radiusCover,
      semanticLabel: game.title,
      semanticHint: 'Show details',
      child: Stack(
        fit: StackFit.expand,
        children: [
          GameCover(
            gameId: game.id,
            title: balanceCoverTitle(game.title),
            systemId: game.system,
            year: game.year,
            favorite: game.favorite,
            radius: Tokens.radiusCover,
            contentPresent: contentPresentFor(game, state.romFolders),
          ),
          if (game.id == _selectedId)
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(Tokens.radiusCover),
                  border: Border.all(color: Tokens.accent, width: 2),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _foldDetail(GameEntry game) {
    final badge = Container(
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: Tokens.systemLabelBg,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: Tokens.systemLabelBd),
      ),
      child: Center(
        widthFactor: 1,
        child: Text(
          '${systemLabel(game.system).toUpperCase()}'
          '${game.year == null ? '' : ' · ${game.year}'}',
          style: Tokens.systemLabel.copyWith(
            color: Tokens.systemLabelFg,
            height: null,
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: SizedBox(
            width: 118,
            height: 158,
            child: GameCover(
              gameId: game.id,
              title: balanceCoverTitle(game.title),
              systemId: game.system,
              year: game.year,
              favorite: game.favorite,
              radius: 8,
              contentPresent: contentPresentFor(game, state.romFolders),
            ),
          ),
        ),
        const SizedBox(height: 18),
        Align(alignment: Alignment.centerLeft, child: badge),
        const SizedBox(height: 10),
        Text(
          game.title,
          style: Tokens.display(size: 26, weight: FontWeight.w600, height: 1),
        ),
        const SizedBox(height: 8),
        Text(
          _foldMeta(game),
          style: Tokens.body(size: 13, color: Tokens.muted, height: null),
        ),
        const SizedBox(height: 18),
        OrbitPrimary(
          label: game.lastPlayedMs > 0 ? 'Resume' : 'Play',
          icon: Symbols.playArrow,
          onPressed: () => _play(game),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            Expanded(child: _foldSnapshot('Auto', 'when you stopped')),
            const SizedBox(width: 10),
            Expanded(child: _foldSnapshot('Slot 1', 'Yesterday')),
          ],
        ),
        const SizedBox(height: 10),
        SizedBox(width: 150, child: _foldSnapshot('Slot 2', '3 days ago')),
      ],
    );
  }

  /// The foldable pane leads with recorded playtime when we have it (handoff
  /// dock meta "2008 · 14h 22m played"), falling back to the last-played age
  /// the one-line docks use. The desktop dock's own line stays unchanged.
  String _foldMeta(GameEntry game) {
    final playtime = playtimeLabel(state, game.id);
    final when = playtime != null
        ? '$playtime played'
        : game.lastPlayedMs > 0
        ? lastPlayedLabel(game.lastPlayedMs)
        : 'Not played yet';
    return '$when${game.stateCount > 0 ? ' · ${game.stateCount} snapshots' : ''}';
  }

  Widget _foldSnapshot(String label, String time) {
    return Container(
      height: 74,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF142633),
        borderRadius: BorderRadius.circular(Tokens.radiusMd),
        border: Border.all(color: Tokens.lineStrong),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: Tokens.body(size: 12, weight: FontWeight.w700, height: null),
          ),
          const Spacer(),
          Text(
            time,
            style: Tokens.body(size: 11, color: Tokens.muted, height: null),
          ),
        ],
      ),
    );
  }

  /// Tablets keep the 3D look only when they have the room for it; otherwise
  /// the default (flow) becomes the shelf rows §10 asks for. A phone held
  /// sideways still gets the short 3D shelf (frame 1b), so it stays in flow.
  LibraryLook _resolvedLook(_LibraryShape shape) {
    final look = _look;
    if (look != LibraryLook.flow) return look;
    return switch (shape) {
      _LibraryShape.tablet || _LibraryShape.tabletPortrait => LibraryLook.shelf,
      _ => look,
    };
  }

  /// Room the 3D shelf's frame and its glow take around the front cover,
  /// so the cover is never cut by the row above it.
  static const double _shelfFrameRoom = 14;

  /// The desktop cover: 270×360, or as tall as the shelf can show with its
  /// frame, glow and reflection whole.
  static Size _desktopCover(double height) {
    final h = ((height - _shelfFrameRoom * 2) / 1.15).clamp(150.0, 360.0);
    return Size(h * 0.75, h);
  }

  /// Whether the 3D shelf is drawn as a fan. A TV window too short for the
  /// fan, the header and the dock draws the shelf rows instead, so the cover
  /// is never cut by the dock.
  bool _fanFits(_LibraryShape shape, double height) {
    if (shape != _LibraryShape.desktop) return true;
    if (!Layout.isTv(Layout.modifierOf(context))) return true;
    return height >= 560;
  }

  /// The shared frame: title/tools/chips, then the look, then the dock.
  Widget _scaffold({
    required _LibraryShape shape,
    required double width,
    required LayoutModifier modifier,
    required List<LibraryFilterChip> chips,
    required GameEntry? selected,
    required Widget content,
  }) {
    final desktop = shape == _LibraryShape.desktop;
    final mini = shape == _LibraryShape.mini;
    final tv = Layout.isTv(modifier);
    final handheld = Layout.isHandheld(modifier);
    final ultrawide = Layout.isUltrawide(modifier);
    final padFirst = tv || handheld;
    final keyboard = InputMode.shared.keyboardUsed;
    final phone =
        shape == _LibraryShape.phonePortrait ||
        shape == _LibraryShape.phoneLandscape;
    final pad = mini ? 12.0 : (phone ? 20.0 : 48.0);
    final dockPad = ultrawide
        ? 0.0
        : mini
        ? 10.0
        : shape == _LibraryShape.desktop ||
              shape == _LibraryShape.tablet ||
              shape == _LibraryShape.tabletPortrait
        ? 44.0
        : (shape == _LibraryShape.phoneLandscape ? 24.0 : 16.0);
    // The OS bar is 76 px tall in the design (§7.2); the shell's compact bar
    // ends higher, so the screen adds the difference before the title.
    // With 36 here the title lands at 88 and the shelf content at 236,
    // exactly as the 1440×900 reference.
    final top = mini ? 6.0 : (desktop ? 36.0 : 18.0);
    // A 320 px phone shares its one header row with three 48 px tools, so
    // the title steps down one size there.
    final tightPhone = phone && MediaQuery.sizeOf(context).width < 360;
    final titleSize = mini || tightPhone
        ? 22.0
        : (phone ? Tokens.screenTitle * (28 / 44) : Tokens.screenTitle);
    // The short rhythm (tablet landscape) and the sideways phone drop the
    // chips and tools entirely; only the desktop and upright phone keep the
    // chip row, and only the desktop shows the counts inside it (§10).
    // The phone's Grid and List frames give the whole screen to the covers;
    // the chips only stay in the featured (flow) layout (Devices 4a/4b).
    final phoneFullScreen =
        shape == _LibraryShape.phonePortrait &&
        (_look == LibraryLook.grid || _look == LibraryLook.list);
    // A 10-foot, ultrawide or handheld window has no mouse to discover tools
    // with: the header stays at the title and count the device frames show.
    // A sideways phone and a tablet keep one compact row of them (search and
    // the look), because a thumb or a pointer is what uses those families.
    final compactTools =
        !padFirst &&
        !ultrawide &&
        (shape == _LibraryShape.phoneLandscape ||
            shape == _LibraryShape.tablet ||
            shape == _LibraryShape.tabletPortrait);
    final showChips =
        !mini &&
        !phoneFullScreen &&
        !padFirst &&
        !ultrawide &&
        (shape == _LibraryShape.desktop ||
            shape == _LibraryShape.phonePortrait);
    final showTools =
        !mini &&
        !padFirst &&
        !ultrawide &&
        (shape == _LibraryShape.desktop ||
            shape == _LibraryShape.phonePortrait ||
            compactTools);
    // A phone shorter than 620 px (and every other short family) has no
    // room for a stacked dock under the cover: one line keeps the cover
    // whole, with the heart and the system line moved into More.
    final shortPhone =
        shape == _LibraryShape.phonePortrait &&
        MediaQuery.sizeOf(context).height < 700;
    // The 3D shelf and Wall draw a big cover above the dock; Grid and List
    // draw small ones, so there the dock is the only place a title appears.
    final inlineCover =
        _resolvedLook(shape) == LibraryLook.flow ||
        _resolvedLook(shape) == LibraryLook.wall;
    final dockMode = tv
        ? GameDockMode.full
        : handheld || ultrawide || shortPhone
        ? GameDockMode.oneLine
        : switch (shape) {
            _LibraryShape.desktop => GameDockMode.full,
            _LibraryShape.phonePortrait =>
              phoneFullScreen ? GameDockMode.oneLine : GameDockMode.stacked,
            _LibraryShape.mini => GameDockMode.mini,
            _ => GameDockMode.oneLine,
          };
    final bottomSpace = switch (shape) {
      _LibraryShape.phonePortrait => 14.0,
      _LibraryShape.phoneLandscape => 14.0,
      _LibraryShape.mini => 6.0,
      _ => 82.0,
    };
    final gapAfterChips = mini ? 6.0 : (desktop ? 30.0 : 16.0);
    // The measured desktop puts the chip row at y=168: 13 px lower than the
    // old shell, with the content band still starting at y=236 (§8.1).
    final gapAfterHeader = mini ? 6.0 : (desktop ? 28.0 : 14.0);

    final shown = chips.where((c) => c.id == _filter).firstOrNull;
    final title = LibraryTitle(
      title: showChips || _filter == _allTab || shown == null
          ? 'Library'
          : shown.label,
      onChoose: showTools && !showChips ? _chooseFilter : null,
      count: showChips || shown == null ? state.games.length : shown.count,
      titleSize: titleSize,
      countSize: desktop ? 16 : 14,
      showCount: !mini && shape != _LibraryShape.tabletPortrait,
      compactCount: shape == _LibraryShape.phonePortrait,
    );

    final tools = !showTools
        ? const SizedBox.shrink()
        : mini
        ? const SizedBox.shrink()
        : desktop
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _escapeSearch(
                LibrarySearchField(
                  controller: _search,
                  focusNode: _searchFocus,
                  onChanged: (_) {},
                  width: 240,
                  height: 46,
                ),
              ),
              const SizedBox(width: 12),
              LibraryLookSwitch(value: _look, onChanged: _setLook, height: 46),
            ],
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _RoundToolButton(
                icon: _phoneSearchOpen ? Symbols.close : Symbols.search,
                tooltip: _phoneSearchOpen ? 'Close search' : 'Search',
                onPressed: _togglePhoneSearch,
              ),
              // One look button on every compact family: a pill naming the
              // current look, which opens the picker (design 4a). The five-way
              // segmented switch is the desktop reference's control.
              const SizedBox(width: 8),
              // The pill is the look control (design 4a); a second look
              // button beside it would do the same thing twice. It carries
              // the view key, so the title's long-press sort menu has an
              // anchor when no V chip is drawn.
              LookPill(
                key: _viewChipKey,
                value: _look,
                onPressed: _openViewMenu,
              ),
            ],
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(pad, top, pad, 0),
          child: LayoutBuilder(
            builder: (context, row) {
              // A narrow phone cannot fit the title and three controls on one
              // line: the title keeps the row and the tools take the next one
              // instead of squeezing the title into "L…". The width a title
              // needs grows with the text scale.
              final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
              final narrow = !desktop && row.maxWidth < 300 * scale;
              // The tightest phone keeps title and tools on one row by
              // drawing the look as its icon alone; anywhere wider the look
              // keeps its name.
              // Below a very large text size the three tools still fit one
              // row; past it the title keeps the row alone.
              final tight = narrow && phone && scale < 1.5;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: desktop
                        ? CrossAxisAlignment.start
                        : CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        // The phone look picker holds only the five looks
                        // (Devices 4b); sorting stays in the header through a
                        // long press on the title, so the header itself
                        // matches the design.
                        child: GestureDetector(
                          // Sort lives in the look menu, opened by a long press
                          // on the title; the menu is anchored on the view
                          // control, or on the title itself when none is drawn.
                          onLongPress: _showSortMenu,
                          // On the tightest phone the title shares one row
                          // with three 48 px tools: it stops growing before
                          // it would push them off (never below 12 px).
                          child: tight
                              ? MediaQuery.withClampedTextScaling(
                                  maxScaleFactor: 1.3,
                                  child: title,
                                )
                              : title,
                        ),
                      ),
                      SizedBox(width: phone ? 6 : 16),
                      if (!narrow || tight)
                        if (desktop)
                          // The segmented switch is the look control; the V
                          // chip beside it is only a key name, so it appears
                          // once a keyboard has been used.
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                tools,
                                if (keyboard) ...[
                                  const SizedBox(width: 12),
                                  LibraryViewChip(
                                    key: _viewChipKey,
                                    onPressed: _openViewMenu,
                                  ),
                                ],
                              ],
                            ),
                          )
                        else if (tight)
                          // All three tools stay; only the look drops its name.
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _RoundToolButton(
                                icon: _phoneSearchOpen
                                    ? Symbols.close
                                    : Symbols.search,
                                tooltip: _phoneSearchOpen
                                    ? 'Close search'
                                    : 'Search',
                                onPressed: _togglePhoneSearch,
                              ),
                              const SizedBox(width: 4),
                              LookPill(
                                value: _look,
                                onPressed: _openViewMenu,
                                iconOnly: true,
                              ),
                            ],
                          )
                        else
                          tools,
                    ],
                  ),
                  if (narrow && !tight && showTools)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: tools,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
        if (!desktop && _phoneSearchOpen) ...[
          Padding(
            padding: EdgeInsets.fromLTRB(pad, 10, pad, 0),
            child: _escapeSearch(
              LibrarySearchField(
                controller: _search,
                focusNode: _searchFocus,
                onChanged: (_) {},
                width: double.infinity,
                height: 42,
                autofocus: true,
                showShortcut: false,
              ),
            ),
          ),
        ],
        if (showChips) ...[
          SizedBox(height: gapAfterHeader),
          LibraryChips(
            chips: chips,
            selectedId: _filter,
            onSelected: _show,
            onMenu: _openChipMenu,
            height: desktop ? 38 : (phone ? 32 : 36),
            fontSize: desktop ? 14 : 13,
            showCounts: desktop,
            padding: EdgeInsets.only(left: phone ? pad : 44, right: 44),
          ),
        ],
        SizedBox(height: gapAfterChips),
        Expanded(child: content),
        if (selected != null) ...[
          SizedBox(height: mini ? 6 : (phone ? 12 : 20)),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: dockPad),
            child: GameDock(
              game: selected,
              mode: dockMode,
              height: shape == _LibraryShape.tabletPortrait ? 112 : null,
              compactActions: shortPhone,
              showBadgeOnOneLine: shape == _LibraryShape.tabletPortrait,
              showGlyph: shape != _LibraryShape.tablet,
              detailsWithLabel: shape == _LibraryShape.tablet,
              // A short phone's one-line dock carries the title and the actions
              // only; the system and size lines live in More.
              showMeta: !tv && !shortPhone,
              showFavorite:
                  !tv &&
                  !handheld &&
                  !ultrawide &&
                  shape != _LibraryShape.phoneLandscape &&
                  shape != _LibraryShape.tabletPortrait,
              showDetails: !handheld && !ultrawide,
              showMore:
                  !tv &&
                  !handheld &&
                  !ultrawide &&
                  !phoneFullScreen &&
                  shape != _LibraryShape.tablet &&
                  shape != _LibraryShape.tabletPortrait &&
                  // On a short phone in Grid or List the title is what stays
                  // and More steps aside (a long press on the card opens it).
                  !(shortPhone && !inlineCover),
              // A short phone's one-line dock keeps the title only where the
              // look has no big cover above it; on the 3D shelf the cover
              // already shows the title, so Resume takes the room instead.
              showTitle: !shortPhone || !inlineCover,
              glyphConfirm: padFirst
                  ? 'A'
                  : keyboard
                  ? 'Enter'
                  : null,
              glyphDetails: padFirst
                  ? 'Y'
                  : keyboard
                  ? 'E'
                  : null,
              onResume: () => _play(selected),
              onDetails: () => _openDetail(selected),
              onFavorite: () => state.toggleFavorite(selected.id),
              onMore: () => _openOptions(selected),
            ),
          ),
        ],
        // The desktop reference keeps the shortcut row in this band under
        // the dock. Other families need the space for the command bar.
        SizedBox(
          height: bottomSpace,
          child: desktop
              ? Align(
                  alignment: Alignment.bottomRight,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 44, bottom: 14),
                    child: OrbitKeyHints(
                      padHints: handheld
                          ? const [
                              (glyph: 'A', label: 'Resume'),
                              (glyph: 'Y', label: 'Details'),
                              (glyph: 'X', label: 'Options'),
                              (glyph: 'L1△', label: 'System'),
                            ]
                          : null,
                      hints: _optionsOpen
                          ? const [
                              (['Enter'], 'Select'),
                              (['Esc'], 'Close'),
                            ]
                          : const [
                              (['Enter'], 'Resume'),
                              (['E'], 'Details'),
                              (['Q'], 'Options'),
                              (['[ ]'], 'System'),
                              (['V'], 'Look'),
                            ],
                    ),
                  ),
                )
              : null,
        ),
      ],
    );
  }

  /// V / the View chip. On a phone the looks open as a bottom sheet with a
  /// miniature of each one (Devices 4b); everywhere else a menu keeps the
  /// looks and the sorts together so every action stays reachable.
  Future<void> _openViewMenu() async {
    final size = MediaQuery.sizeOf(context);
    final layout = Layout.ofSize(size, MediaQuery.orientationOf(context));
    // On a phone (either way up) the looks open as the picker sheet with a
    // miniature of each one (Devices 4a/4b); everywhere else a menu keeps the
    // looks and the sorts together so every action stays reachable.
    if (Layout.isPhone(layout)) {
      final look = await showLookPickerSheet(context, value: _look);
      if (!mounted || look == null) return;
      _setLook(look);
      return;
    }
    final box = _viewChipKey.currentContext?.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null) return;
    final value = await showMenu<String>(
      context: context,
      color: Tokens.toastBg,
      position: RelativeRect.fromRect(
        box.localToGlobal(Offset.zero) & box.size,
        Offset.zero & overlay.size,
      ),
      items: [
        for (final look in LibraryLook.values)
          PopupMenuItem(
            value: 'look:${look.value}',
            height: 44,
            child: _MenuRow(
              icon: look.icon,
              label: look.label,
              selected: look == _look,
            ),
          ),
        const PopupMenuDivider(),
        for (final sort in _Sort.values)
          PopupMenuItem(
            value: 'sort:${sort.name}',
            height: 44,
            child: _MenuRow(
              icon: Symbols.tune,
              label: 'Sort: ${sort.label}',
              selected: sort == _sort,
            ),
          ),
      ],
    );
    if (!mounted || value == null) return;
    _applyMenuValue(value);
  }

  Future<void> _showSortMenu() async {
    final box =
        (_viewChipKey.currentContext ?? context).findRenderObject()
            as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null) return;
    final value = await showMenu<String>(
      context: context,
      color: Tokens.toastBg,
      position: RelativeRect.fromRect(
        box.localToGlobal(Offset.zero) & box.size,
        Offset.zero & overlay.size,
      ),
      items: [
        for (final sort in _Sort.values)
          PopupMenuItem(
            value: 'sort:${sort.name}',
            height: 44,
            child: _MenuRow(
              icon: Symbols.tune,
              label: 'Sort: ${sort.label}',
              selected: sort == _sort,
            ),
          ),
      ],
    );
    if (!mounted || value == null) return;
    _applyMenuValue(value);
  }

  void _applyMenuValue(String value) {
    final parts = value.split(':');
    if (parts.length != 2) return;
    if (parts.first == 'look') {
      _setLook(LibraryLook.fromSetting(parts.last));
    } else {
      setState(() {
        _sort = _Sort.values.firstWhere(
          (s) => s.name == parts.last,
          orElse: () => _Sort.recent,
        );
        _selectedId = null;
      });
    }
  }

  /// Q, long-press or the dock's ⋯: the selected game's options (§9).
  Future<void> _openOptions(GameEntry game) async {
    final played = game.lastPlayedMs > 0;
    setState(() => _optionsOpen = true);
    final action = await showOrbitOptionsSheet<String>(
      context,
      title: game.title,
      subtitle: '${systemLabel(game.system)} · ${fileSizeLabel(game.fileSize)}',
      items: [
        OrbitSheetItem(
          label: played ? 'Resume' : 'Play',
          icon: Symbols.playArrow,
          value: 'resume',
        ),
        OrbitSheetItem(
          label: 'Details and snapshots',
          icon: Symbols.info,
          value: 'details',
        ),
        OrbitSheetItem(
          label: game.favorite ? 'Remove from favorites' : 'Add to favorites',
          icon: Symbols.favorite,
          value: 'favorite',
        ),
        const OrbitSheetItem(
          label: 'Collections',
          icon: Symbols.folderSpecial,
          value: 'collections',
        ),
        OrbitSheetItem(label: 'Cheats', icon: Symbols.bolt, value: 'cheats'),
        OrbitSheetItem(
          label: 'Remove from library',
          icon: Symbols.delete,
          value: 'remove',
          danger: true,
        ),
      ],
    );
    if (!mounted) return;
    setState(() => _optionsOpen = false);
    if (action == null) return;
    await _applyGameAction(game, action);
  }

  /// A right-click opens the same actions at the pointer instead of as a
  /// sheet. The keyboard hints in the menu teach the mouse-only shortcuts.
  Future<void> _openContextMenu(Offset at) async {
    if (_typing || widget.loading || state.games.isEmpty) return;
    final selected = _selected(_visible());
    if (selected == null) return;
    final played = selected.lastPlayedMs > 0;
    final action = await showContextMenuAt<String>(
      context,
      at,
      items: [
        ContextMenuItem(
          label: played ? 'Resume' : 'Play',
          icon: Symbols.playArrow,
          value: 'resume',
          shortcut: 'Enter',
        ),
        ContextMenuItem(
          label: 'Details and snapshots',
          icon: Symbols.info,
          value: 'details',
          shortcut: 'E',
        ),
        ContextMenuItem(
          label: selected.favorite
              ? 'Remove from favorites'
              : 'Add to favorites',
          icon: Symbols.favorite,
          value: 'favorite',
          shortcut: 'F',
        ),
        ContextMenuItem(
          label: 'Collections',
          icon: Symbols.folderSpecial,
          value: 'collections',
        ),
        ContextMenuItem(label: 'Cheats', icon: Symbols.bolt, value: 'cheats'),
        ContextMenuItem(
          label: 'Show file',
          icon: Symbols.folderOpen,
          value: 'file',
        ),
        ContextMenuItem(
          label: 'Remove from library',
          icon: Symbols.delete,
          value: 'remove',
          shortcut: 'Del',
          danger: true,
        ),
      ],
    );
    if (!mounted || action == null) return;
    await _applyGameAction(selected, action);
  }

  /// The one dispatcher for the sheet, the pointer menu and the dock's ⋯.
  Future<void> _applyGameAction(GameEntry game, String action) async {
    switch (action) {
      case 'resume':
        _play(game);
      case 'details':
        _openDetail(game);
      case 'favorite':
        state.toggleFavorite(game.id);
      case 'collections':
        await showGameCollections(context, state: state, game: game);
      case 'cheats':
        _openCheats(game);
      case 'file':
        showOrbitToast(context, message: game.filePath, aboveDock: true);
      case 'remove':
        await _confirmRemove(game);
    }
  }

  /// Removal is confirmed with the safe choice focused, then offers Undo for
  /// six seconds at the index it left from (§2, §9).
  Future<void> _confirmRemove(GameEntry game) async {
    final ok = await showOrbitConfirmDialog(
      context,
      title: 'Remove ${game.title}?',
      body:
          'This removes the game from your library. The file on this '
          'device is not touched, so you can add it again at any time.',
      confirmLabel: 'Remove',
      cancelLabel: 'Keep it',
    );
    if (!mounted || !ok) return;
    state.removeGame(game.id);
    if (!mounted) return;
    setState(() => _selectedId = null);
    showOrbitToast(
      context,
      aboveDock: true,
      message: 'Removed ${game.title}',
      icon: Symbols.delete,
      undoGlyph: 'Y',
      onUndo: () => state.addGame(game),
    );
  }

  /// The 3D shelf: 270×360 covers on a 1500 px perspective, the focused one
  /// forward and its neighbours turned 58° away (§8.1).
  Widget _coverFlow(
    _LibraryShape shape,
    List<GameEntry> visible,
    LayoutModifier modifier, {
    double height = double.infinity,
  }) {
    if (!_fanFits(shape, height)) {
      return _shelfRows(visible, showHeaders: true, continueAspect: 1.5);
    }
    // The shelf opens on the last-played game with the previously played one
    // to its left and the next family member to its right (Devices 1a/1b,
    // 1f–1h), so focus always has neighbours on both sides.
    var games = _inDeviceOrder(visible);
    if (Layout.isUltrawide(modifier) && games.length > 1) {
      // The ultrawide frame leads with the older games so the last-played one
      // sits in the middle of the arc rather than at its left edge.
      games = [games.last, ...games.take(games.length - 1)];
    }
    final selected = _selected(games);
    final index = selected == null
        ? 0
        : games
              .indexWhere((g) => g.id == selected.id)
              .clamp(0, games.length - 1);
    return LayoutBuilder(
      builder: (context, c) {
        final Size size;
        switch (shape) {
          case _LibraryShape.desktop:
            size = Layout.isUltrawide(modifier)
                ? const Size(360, 480)
                : _desktopCover(c.maxHeight);
          case _LibraryShape.phonePortrait:
            // Frame 1a: one wide featured cover with two neighbours peeking.
            // The cover fits both the width and the height left above the
            // dock, including its reflection, and always leaves the shelf's
            // own frame and glow a margin (a 320x568 phone has little).
            final w = (c.maxWidth * 0.565).clamp(150.0, 250.0);
            final h = w / 0.86;
            final room = (c.maxHeight - _shelfFrameRoom * 2) / 1.11;
            final fit = room < h ? room : h;
            size = Size(
              (fit * 0.86).clamp(60.0, 250.0),
              fit.clamp(70.0, 291.0),
            );
          case _LibraryShape.phoneLandscape:
            // Frame 1b: a short shelf, about 157×183 on an 844×390 window.
            final h = (c.maxHeight * 0.86).clamp(150.0, 184.0);
            size = Size(h * 0.86, h);
          case _LibraryShape.tablet:
          case _LibraryShape.tabletPortrait:
          case _LibraryShape.foldable:
            final h = (c.maxHeight * 0.66).clamp(150.0, 300.0);
            size = Size(h * 0.75, h);
          case _LibraryShape.mini:
            final h = (c.maxHeight * 0.80).clamp(40.0, 120.0);
            size = Size(h * 0.75, h);
        }
        final flow = Semantics(
          container: true,
          label: 'Game ${index + 1} of ${games.length}',
          child: MainControl(
            child: CoverFlow(
              count: games.length,
              index: index,
              itemSize: size,
              focusNode: _shelfFocus,
              reflection: true,
              autofocus: true,
              semanticLabel: 'Games',
              angle: shape == _LibraryShape.phonePortrait
                  ? 50
                  : shape == _LibraryShape.phoneLandscape
                  ? 55
                  : 58,
              neighbours: modifier != LayoutModifier.none
                  ? Layout.coverNeighbours(modifier)
                  : shape == _LibraryShape.phonePortrait
                  ? 2
                  : shape == _LibraryShape.phoneLandscape
                  ? 3
                  : 6,
              spread: shape == _LibraryShape.phonePortrait
                  ? 0.19
                  : shape == _LibraryShape.phoneLandscape
                  ? 0.43
                  : 104 / 270,
              onIndexChanged: (i) {
                if (i >= 0 && i < games.length) {
                  _select(games[i]);
                }
              },
              onActivate: (i) => _openDetail(games[i]),
              itemBuilder: (context, i, front) => GameCover(
                gameId: games[i].id,
                title: balanceCoverTitle(games[i].title),
                systemId: games[i].system,
                year: games[i].year,
                favorite: games[i].favorite,
                radius: 7,
                contentPresent: contentPresentFor(games[i], state.romFolders),
              ),
            ),
          ),
        );
        if (shape != _LibraryShape.phonePortrait) {
          // The fan paints its outer neighbours past the content edges (the
          // stack does not clip), which on a sideways phone puts covers over
          // the rail. The content area is the bound (frame 1b).
          return ClipRect(child: flow);
        }
        // The dots belong directly under the front cover, not at the foot of
        // the content area: mirror the shelf's own vertical centring.
        final coverTop = (c.maxHeight - size.height * 1.11) / 2;
        return Stack(
          children: [
            Positioned.fill(child: flow),
            Positioned(
              left: 0,
              right: 0,
              top: coverTop + size.height + 4,
              child: _PageDots(count: games.length, index: index),
            ),
          ],
        );
      },
    );
  }

  /// Wall: the same shelf at a flatter angle and poster-sized covers (§8.1).
  Widget _wall(_LibraryShape shape, List<GameEntry> visible) {
    return LayoutBuilder(
      builder: (context, c) {
        final h = (c.maxHeight * 0.74).clamp(150.0, 260.0);
        final size = Size(h * 0.75, h);
        final selected = _selected(visible);
        final index = selected == null
            ? 0
            : visible
                  .indexWhere((g) => g.id == selected.id)
                  .clamp(0, visible.length - 1);
        return MainControl(
          child: CoverFlow(
            count: visible.length,
            index: index,
            itemSize: size,
            focusNode: _shelfFocus,
            frontScale: 1.02,
            angle: 34,
            spread: 104 / 270,
            reflection: false,
            autofocus: true,
            semanticLabel: 'Games wall',
            onIndexChanged: (i) {
              if (i >= 0 && i < visible.length) _select(visible[i]);
            },
            onActivate: (i) => _openDetail(visible[i]),
            itemBuilder: (context, i, front) => GameCover(
              gameId: visible[i].id,
              title: balanceCoverTitle(visible[i].title),
              systemId: visible[i].system,
              year: visible[i].year,
              favorite: visible[i].favorite,
              radius: 7,
              contentPresent: contentPresentFor(visible[i], state.romFolders),
            ),
          ),
        );
      },
    );
  }

  /// Shelf (§8.1): "Continue playing" wide cards, then a row of tall covers
  /// per family of system.
  Widget _shelfRows(
    List<GameEntry> visible, {
    required bool showHeaders,
    required double continueAspect,
    bool deviceFrame = false,
    bool landscape = false,
  }) {
    final byId = {for (final g in visible) g.id: g};
    // The device frames lay out a fixed set of rows (Devices 1c/1d). When a
    // collection has those games, use that order; otherwise group the user's
    // own games the same way from what they actually have.
    List<GameEntry> pick(List<String> ids) => [
      for (final id in ids)
        if (byId.containsKey(id)) byId[id]!,
    ];
    late final List<GameEntry> continueGames;
    late final List<GameEntry> handheldGames;
    late final List<GameEntry> consoleGames;
    if (deviceFrame &&
        {
          'lanterns',
          'aurora',
          'starfall',
          'tidal',
          'cinder',
        }.every(byId.containsKey)) {
      continueGames = pick(['lanterns', 'aurora', 'starfall', 'tidal']);
      handheldGames = landscape
          ? pick(['cinder', 'orbit', 'comet', 'ember', 'starfall', 'aurora'])
          : pick(['cinder', 'orbit', 'comet', 'ember']);
      consoleGames = pick(['turbo', 'iron', 'spire', 'glass']);
    } else {
      final played = [
        for (final g in visible)
          if (g.lastPlayedMs > 0) g,
      ]..sort((a, b) => b.lastPlayedMs.compareTo(a.lastPlayedMs));
      continueGames = played.take(4).toList();
      final continueIds = {for (final g in continueGames) g.id};
      final rest = [
        for (final g in visible)
          if (!continueIds.contains(g.id)) g,
      ];
      const handheld = {
        'gb',
        'gbc',
        'gba',
        'nds',
        'psp',
        'gg',
        '3ds',
        'switch',
      };
      handheldGames = [
        for (final g in rest)
          if (handheld.contains(g.system)) g,
      ];
      consoleGames = [
        for (final g in rest)
          if (!handheld.contains(g.system)) g,
      ];
    }

    final actions = _lookActions(visible);
    return CustomScrollView(
      slivers: [
        if (continueGames.isNotEmpty) ...[
          if (showHeaders) _sectionHeader('Continue playing'),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 44),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 4,
                mainAxisSpacing: 14,
                crossAxisSpacing: 14,
                childAspectRatio: continueAspect,
              ),
              itemCount: continueGames.length,
              itemBuilder: (context, i) => actions.focusable(
                continueGames[i],
                _ContinueCard(
                  game: continueGames[i],
                  selected: continueGames[i].id == _selectedId,
                  contentPresent: contentPresentFor(
                    continueGames[i],
                    state.romFolders,
                  ),
                  onTap: () {
                    _select(continueGames[i]);
                    _play(continueGames[i]);
                  },
                ),
              ),
            ),
          ),
        ],
        if (handheldGames.isNotEmpty) ...[
          if (showHeaders) _sectionHeader('Handhelds'),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 44),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 168,
                mainAxisSpacing: 18,
                crossAxisSpacing: 18,
                childAspectRatio: 0.67,
              ),
              itemCount: handheldGames.length,
              itemBuilder: (context, i) => actions.focusable(
                handheldGames[i],
                _ShelfTile(
                  game: handheldGames[i],
                  selected: handheldGames[i].id == _selectedId,
                  contentPresent: contentPresentFor(
                    handheldGames[i],
                    state.romFolders,
                  ),
                  onTap: () => _onShelfTap(handheldGames[i]),
                ),
              ),
            ),
          ),
        ],
        if (consoleGames.isNotEmpty) ...[
          if (showHeaders) _sectionHeader('Home consoles'),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 44),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 168,
                mainAxisSpacing: 18,
                crossAxisSpacing: 18,
                childAspectRatio: 0.67,
              ),
              itemCount: consoleGames.length,
              itemBuilder: (context, i) => actions.focusable(
                consoleGames[i],
                _ShelfTile(
                  game: consoleGames[i],
                  selected: consoleGames[i].id == _selectedId,
                  contentPresent: contentPresentFor(
                    consoleGames[i],
                    state.romFolders,
                  ),
                  onTap: () => _onShelfTap(consoleGames[i]),
                ),
              ),
            ),
          ),
        ],
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }

  void _onShelfTap(GameEntry g) {
    if (g.id == _selectedId) {
      _play(g);
    } else {
      _select(g);
    }
  }

  Widget _sectionHeader(String title) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(44, 18, 44, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [Text(title, style: Tokens.sectionTitle)],
      ),
    ),
  );

  /// Why nothing shows, and what to do about it.
  Widget _noMatch() => Align(
    alignment: Alignment.topLeft,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(48, 32, 48, 0),
      child: Text(
        _search.text.trim().isNotEmpty
            ? 'No games match. Try another filter or search.'
            : switch (_filter) {
                _favoritesTab =>
                  'No favorites yet. Tap ♡ on a game to keep it here.',
                _ when _collection != null =>
                  'No games here yet. Open a game\'s options and choose '
                      'Collections to add it.',
                _ => 'No games match. Try another filter or search.',
              },
        style: Tokens.body(size: 14, color: Tokens.muted),
      ),
    ),
  );
}

/// Where you are on a short shelf: a small run of dots, the current one a
/// wider accent pill (Devices 1a). The accessible position is already on the
/// shelf's semantics container, so these are purely visual.
class _PageDots extends StatelessWidget {
  const _PageDots({required this.count, required this.index});

  final int count;
  final int index;

  @override
  Widget build(BuildContext context) {
    if (count <= 1) return const SizedBox(height: 11);
    const shown = 7;
    final visible = count < shown ? count : shown;
    final start = count <= shown
        ? 0
        : (index - shown ~/ 2).clamp(0, count - visible).toInt();
    return SizedBox(
      height: 20,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var k = 0; k < visible; k++)
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: start + k == index ? 20 : 5,
              height: 5,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(3),
                color: start + k == index
                    ? Tokens.accent
                    : const Color(0x40DDE6F4),
                boxShadow: start + k == index
                    ? const [BoxShadow(color: Color(0x80007BFF), blurRadius: 8)]
                    : null,
              ),
            ),
        ],
      ),
    );
  }
}

/// One row of the View menu: icon, label, and a check on the current choice.
class _MenuRow extends StatelessWidget {
  const _MenuRow({
    required this.icon,
    required this.label,
    required this.selected,
  });

  final IconData icon;
  final String label;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 18, color: selected ? Tokens.text : Tokens.muted),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            label,
            style: Tokens.body(
              size: 13,
              weight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? Tokens.text : Tokens.muted,
              height: null,
            ),
          ),
        ),
        if (selected)
          const Icon(Symbols.check, size: 16, color: Tokens.accentHi),
      ],
    );
  }
}

/// A round icon control for the compact header (search / view).
class _RoundToolButton extends StatelessWidget {
  const _RoundToolButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onPressed,
            customBorder: const CircleBorder(),
            // The drawn circle is 40; the touch area is the 48 px minimum.
            child: SizedBox(
              width: 48,
              height: 48,
              child: Center(
                child: Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color(0x8C060A11),
                    border: Border.all(color: const Color(0x2BFFFFFF)),
                  ),
                  child: Icon(icon, size: 20, color: Tokens.text),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Continue playing: a wide card with the game's art and its title on it.
class _ContinueCard extends StatelessWidget {
  const _ContinueCard({
    required this.game,
    required this.selected,
    required this.contentPresent,
    required this.onTap,
  });

  final GameEntry game;
  final bool selected;
  final bool contentPresent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return FocusGlow(
      onTap: onTap,
      radius: 7,
      lift: 1.02,
      semanticLabel: game.title,
      semanticHint: 'Resume',
      child: Stack(
        fit: StackFit.expand,
        children: [
          GameCover(
            gameId: game.id,
            title: balanceCoverTitle(game.title),
            systemId: game.system,
            year: game.year,
            favorite: game.favorite,
            radius: 7,
            contentPresent: contentPresent,
          ),
          if (selected)
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(7),
                  border: Border.all(color: Tokens.accent, width: 2),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A tall cover on the shelf: the art, its title and the system's code.
class _ShelfTile extends StatelessWidget {
  const _ShelfTile({
    required this.game,
    required this.selected,
    required this.contentPresent,
    required this.onTap,
  });

  final GameEntry game;
  final bool selected;
  final bool contentPresent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return FocusGlow(
      onTap: onTap,
      radius: 7,
      lift: 1.02,
      semanticLabel: game.title,
      semanticHint: 'Open details',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                GameCover(
                  gameId: game.id,
                  title: balanceCoverTitle(game.title),
                  systemId: game.system,
                  year: game.year,
                  favorite: game.favorite,
                  radius: 7,
                  contentPresent: contentPresent,
                ),
                if (selected)
                  IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(color: Tokens.accent, width: 2),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 7),
          Text(
            systemLabel(game.system).toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Tokens.body(
              size: 11,
              weight: FontWeight.w600,
              color: Tokens.muted,
              height: null,
            ),
          ),
        ],
      ),
    );
  }
}
