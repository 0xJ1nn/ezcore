// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../cores/core_registry.dart';
import '../models/core_manifest.dart';
import '../services/core_downloader.dart';
import '../services/core_package_installer.dart';
import '../services/core_path_resolver.dart';
import '../services/system_labels.dart';
import '../state/app_state.dart';
import '../theme/layout.dart';
import '../theme/tokens.dart';
import '../widgets/hardware_art.dart';
import '../widgets/orbit_widgets.dart';
import '../widgets/scroll_fade.dart';
import '../widgets/tv_text.dart';
import 'core_options_screen.dart';

/// One system heading and the cores that play it.
class SystemCoreGroup {
  const SystemCoreGroup({
    required this.systemId,
    required this.title,
    required this.cores,
  });

  final String systemId;
  final String title;
  final List<CoreManifest> cores;
}

/// Groups [cores] by primary system using human-readable display names.
///
/// Within each system group, cores sort alphabetically by name. Groups sort
/// alphabetically by display title, or in room-facing order on TV.
List<SystemCoreGroup> groupCoresBySystem(
  List<CoreManifest> cores, {
  bool tvOrder = false,
}) {
  final bySystem = <String, List<CoreManifest>>{};
  for (final m in cores) {
    final sys = m.systems.isNotEmpty ? m.systems.first : '';
    bySystem.putIfAbsent(sys, () => []).add(m);
  }
  final groups = <SystemCoreGroup>[
    for (final entry in bySystem.entries)
      SystemCoreGroup(
        systemId: entry.key,
        title: entry.key.isEmpty ? 'Other' : systemLabel(entry.key),
        cores: List<CoreManifest>.of(entry.value)
          ..sort((a, b) => a.name.compareTo(b.name)),
      ),
  ];
  if (tvOrder) {
    const order = ['nds', 'snes', 'gba', 'gb', 'n64', 'psx', 'psp', 'nes'];
    int rank(SystemCoreGroup g) {
      final i = order.indexOf(g.systemId);
      return i >= 0 ? i : order.length;
    }

    groups.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : a.title.compareTo(b.title);
    });
  } else {
    groups.sort((a, b) => a.title.compareTo(b.title));
  }
  return groups;
}

/// Cores — the cores that play your games, grouped by system.
///
/// Shows only installed cores and cores that can actually install on this
/// device (hiding held cores and cores with no build here). Cards, phone rows
/// and the detail panel all read from one unified status model.
class CoreManagerScreen extends StatefulWidget {
  const CoreManagerScreen({
    super.key,
    required this.state,
    this.onBrowseCore,
    this.isIOS,
    this.pickPackageFile,
    this.packageVaultOverride,
  });
  final AppState state;

  /// Shows the library for a core's games.
  final ValueChanged<String>? onBrowseCore;

  /// Whether this device is an iPhone/iPad. Defaults to the running platform;
  /// tests set it to check the iOS-only explanation without an Apple host.
  final bool? isIOS;

  /// Optional file picker override for tests. Defaults to picking `.ezcore` or
  /// `.zip` package files via `file_selector`.
  final Future<String?> Function()? pickPackageFile;

  /// Optional vault root override for package installation tests.
  final Directory? packageVaultOverride;

  @override
  State<CoreManagerScreen> createState() => _CoreManagerScreenState();
}

class _CoreManagerScreenState extends State<CoreManagerScreen> {
  bool _installedView = true;
  String? _selectedId;

  /// Core currently being installed or downloaded (single-flight).
  ///
  /// A notifier (rather than a plain field) so a modal core sheet can follow
  /// install progress while it is open: the sheet lives in its own route and
  /// does not rebuild with this screen.
  final ValueNotifier<String?> _busy = ValueNotifier<String?>(null);

  /// Last refused download per core. Its plain sentence becomes the card's
  /// status line and the text of the install dialog until the next attempt.
  final Map<String, CoreDownloadFailure> _downloadFailures = {};

  String? get _busyId => _busy.value;

  set _busyId(String? id) => _busy.value = id;

  AppState get state => widget.state;
  CoreRegistry get registry => state.registry;

  List<CoreManifest> get _installedCores => [
    for (final m in registry.catalog)
      if (registry.isInstalled(m.id)) m,
  ];

  List<CoreManifest> get _availableCores => [
    for (final m in registry.catalog)
      if (!registry.isInstalled(m.id) && state.isCoreInstallable(m)) m,
  ];

  List<CoreManifest> get _visible =>
      _installedView ? _installedCores : _availableCores;

  @override
  void dispose() {
    _busy.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final layout = Layout.of(context);
    final tv = Layout.isTv(Layout.modifierOf(context));
    final phone = layout == OrbitLayout.phonePortrait;
    return TvTextFloor(
      child: ListenableBuilder(
        listenable: state,
        builder: (context, _) => LayoutBuilder(
          builder: (context, c) {
            // One layout, five families: phone portrait turns the card grid into
            // a list; every other family keeps the grid.
            final showPanel =
                layout == OrbitLayout.desktop ||
                (layout == OrbitLayout.tablet && c.maxWidth >= 1000);
            // The 10-foot layout keeps a 64 px title-safe margin.
            final safe = Layout.safeArea(Layout.modifierOf(context));
            final side = phone
                ? 18.0
                : (Layout.isPhone(layout) ? 20.0 : 44.0) + safe;
            final top = phone ? 18.0 : (Layout.isShort(layout) ? 20.0 : 36.0);
            // Under the shell's floating bar the list runs on to the window's
            // edge and ends above the bar (see _listFoot).
            final bottom = showPanel
                ? 84.0
                : MediaQuery.paddingOf(context).bottom > 0
                ? 0.0
                : (Layout.isPhone(layout) ? 16.0 : 32.0);
            final groups = groupCoresBySystem(_visible, tvOrder: tv);
            final flat = [for (final g in groups) ...g.cores];
            final selected = showPanel && flat.isNotEmpty
                ? flat.where((m) => m.id == _selectedId).firstOrNull ??
                      flat.first
                : null;
            // Width the grid actually gets beside the detail panel.
            final gridWidth = showPanel
                ? (c.maxWidth - side * 2 - 380 - 24).clamp(0.0, 830.0)
                : c.maxWidth - side * 2;
            final content = _content(
              groups,
              selected,
              layout: layout,
              showPanel: showPanel,
              columns: _columnsFor(gridWidth, phone: phone),
            );
            final body = Padding(
              padding: EdgeInsets.fromLTRB(side, top, side, bottom),
              child: content,
            );
            if (!showPanel) return body;
            return Padding(
              padding: EdgeInsets.fromLTRB(side, top, side, bottom),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 830),
                        child: content,
                      ),
                    ),
                  ),
                  const SizedBox(width: 24),
                  SizedBox(
                    width: 380,
                    child: selected == null
                        ? const SizedBox.shrink()
                        : _CoreDetail(
                            key: ValueKey(selected.id),
                            manifest: selected,
                            state: state,
                            busy: _busyId == selected.id,
                            actions: this,
                          ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  /// The empty room under the last card: [rest], or enough to scroll it clear
  /// of the shell's floating bar.
  double _listFoot(double rest) {
    final covered = MediaQuery.paddingOf(context).bottom;
    return covered > 0 ? covered + 16 : rest;
  }

  /// Card columns for a given grid width. Phone portrait is a list.
  int _columnsFor(double width, {required bool phone}) {
    if (phone) return 1;
    if (width < 360) return 1;
    if (width < 560) return 2;
    if (width < 780) return 3;
    return 4;
  }

  Widget _content(
    List<SystemCoreGroup> groups,
    CoreManifest? selected, {
    required OrbitLayout layout,
    required bool showPanel,
    required int columns,
  }) {
    final phone = layout == OrbitLayout.phonePortrait;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.only(left: phone ? 0 : 4),
          child: _header(small: Layout.isPhone(layout)),
        ),
        SizedBox(height: phone ? 16 : (Layout.isShort(layout) ? 12 : 15)),
        _tabs(),
        SizedBox(height: phone ? 14 : (Layout.isShort(layout) ? 16 : 22)),
        Expanded(
          child: phone
              ? _list(groups, _selectedId)
              : _grid(
                  groups,
                  selected,
                  wide: showPanel,
                  compact: Layout.isShort(layout),
                  columns: columns,
                ),
        ),
      ],
    );
  }

  Widget _header({required bool small}) {
    final ios = widget.isIOS ?? Platform.isIOS;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Cores',
          style: Tokens.displayScreen.copyWith(
            // Phones hold the ×0.85 type scale: 44 → 37.4.
            fontSize: small ? Tokens.screenTitle * 0.85 : Tokens.screenTitle,
          ),
        ),
        if (ios) ...[
          const SizedBox(height: 8),
          // Not a setting and not a promise: on iOS every core ships inside
          // the app, so there is nothing to download and no toggle to offer.
          Text(
            'Every core here is included with the app; Apple does not allow '
            'downloading cores.',
            style: Tokens.body(size: 13, color: Tokens.muted, height: 1.5),
          ),
        ],
      ],
    );
  }

  Widget _tabs() {
    final installed = _installedCores.length;
    final available = _availableCores.length;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _CoresTab(
            label: 'Installed',
            count: installed,
            active: _installedView,
            onTap: () => setState(() {
              _installedView = true;
              _selectedId = null;
            }),
          ),
          const SizedBox(width: 8),
          _CoresTab(
            label: 'Available',
            count: available,
            active: !_installedView,
            onTap: () => setState(() {
              _installedView = false;
              _selectedId = null;
            }),
          ),
        ],
      ),
    );
  }

  Widget _groupHeader(SystemCoreGroup group, {bool first = false}) {
    return Padding(
      key: Key('system-group-${group.systemId}'),
      padding: EdgeInsets.only(top: first ? 0 : 20, bottom: 10),
      child: Row(
        children: [
          Flexible(
            child: Text(
              group.title,
              style: Tokens.display(
                size: 15,
                weight: FontWeight.w600,
                color: Tokens.text,
                height: 1.2,
              ),
            ),
          ),
          if (group.cores.length > 1) ...[
            const SizedBox(width: 8),
            Text(
              '${group.cores.length} cores',
              style: Tokens.body(size: 12.5, color: Tokens.muted, height: 1.2),
            ),
          ],
        ],
      ),
    );
  }

  Widget _grid(
    List<SystemCoreGroup> groups,
    CoreManifest? selected, {
    required bool wide,
    required bool compact,
    required int columns,
  }) {
    if (groups.isEmpty) {
      return Align(alignment: Alignment.topLeft, child: _emptyMessage(compact));
    }
    // The card's text block grows with the text size, so its fixed height
    // follows: at 1.0 it is the design's 236 px, and larger text scales it.
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    return CustomScrollView(
      slivers: [
        for (var g = 0; g < groups.length; g++) ...[
          SliverToBoxAdapter(
            child: _groupHeader(groups[g], first: g == 0),
          ),
          SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisExtent: 236 * (textScale > 1 ? textScale : 1),
              mainAxisSpacing: 16,
              crossAxisSpacing: 16,
            ),
            delegate: SliverChildBuilderDelegate((context, i) {
              final m = groups[g].cores[i];
              final busy = _busyId == m.id;
              final status = coreStatus(m, busy: busy);
              return _CoreCard(
                manifest: m,
                title: coreTitle(m),
                status: status,
                showCheck: !busy && status.info.kind == CoreStatusKind.ready,
                busy: busy,
                selected: wide && selected?.id == m.id,
                onTap: () => _open(m, wide),
              );
            }, childCount: groups[g].cores.length),
          ),
        ],
        SliverPadding(
          padding: EdgeInsets.only(bottom: _listFoot(compact ? 8 : 24)),
        ),
      ],
    );
  }

  /// Phone portrait: the grid becomes a grouped list of rows.
  ///
  /// Rows carry the name and the coloured status only — tapping a row opens
  /// the same detail as the desktop panel, as a bottom sheet.
  Widget _list(List<SystemCoreGroup> groups, String? selectedId) {
    if (groups.isEmpty) {
      return Align(alignment: Alignment.topLeft, child: _emptyMessage(true));
    }
    final items = <Widget>[];
    for (var g = 0; g < groups.length; g++) {
      final group = groups[g];
      items.add(_groupHeader(group, first: g == 0));
      for (var i = 0; i < group.cores.length; i++) {
        final m = group.cores[i];
        final busy = _busyId == m.id;
        items.add(
          Padding(
            padding: EdgeInsets.only(
              bottom: i == group.cores.length - 1 ? 0 : 10,
            ),
            child: _CoreRow(
              key: ValueKey('row-${m.id}'),
              manifest: m,
              title: coreTitle(m),
              status: coreStatus(m, busy: busy),
              busy: busy,
              selected: selectedId == m.id,
              onTap: () => _openSheet(m),
            ),
          ),
        );
      }
    }
    return ListView(
      padding: EdgeInsets.only(bottom: _listFoot(8)),
      children: items,
    );
  }

  String _emptyAvailableText() {
    final key = CorePathResolver.currentPlatformKey();
    final hasHiddenUnavailable = registry.catalog.any(
      (m) =>
          !registry.isInstalled(m.id) &&
          !m.blocked &&
          state.coreUnavailableReason(m) != null,
    );
    if (hasHiddenUnavailable) {
      final platformMsg = state.coreRelease?.unavailableMessage(key);
      if (platformMsg != null && platformMsg.isNotEmpty) return platformMsg;
      return 'No additional cores are available for this device.';
    }
    return 'Every core available for this device is installed.';
  }

  Widget _emptyMessage(bool compact) {
    final available = !_installedView;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          available
              ? _emptyAvailableText()
              : 'No cores installed yet. Pick one from Available, or install '
                    'one from a file.',
          style: Tokens.body(size: 13, color: Tokens.muted, height: 1.6),
        ),
        if (available) ...[
          const SizedBox(height: 16),
          SizedBox(
            width: compact ? double.infinity : 260,
            child: _PanelButton(
              label: 'Install core from file',
              icon: Icons.folder_open_outlined,
              onPressed: installPackageFlow,
            ),
          ),
        ],
      ],
    );
  }

  /// Opens [m]: beside the grid on wide screens, as its own page elsewhere.
  void _open(CoreManifest m, bool wide) {
    if (wide) {
      setState(() => _selectedId = m.id);
    } else {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => Scaffold(
            backgroundColor: Tokens.bg,
            appBar: AppBar(backgroundColor: Colors.transparent),
            body: SafeArea(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 380),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: ListenableBuilder(
                      listenable: Listenable.merge([state, _busy]),
                      builder: (context, _) => _CoreDetail(
                        manifest: m,
                        state: state,
                        busy: _busyId == m.id,
                        actions: this,
                      ),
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

  /// Phones: the detail is a bottom sheet (the desktop panel's content), so the
  /// list stays in view behind it.
  Future<void> _openSheet(CoreManifest m) {
    setState(() => _selectedId = m.id);
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Tokens.bg.withValues(alpha: 0.6),
      builder: (sheetContext) => SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * 0.86,
        child: ListenableBuilder(
          listenable: Listenable.merge([state, _busy]),
          builder: (context, _) => _CoreDetail(
            manifest: m,
            state: state,
            busy: _busyId == m.id,
            actions: this,
            inSheet: true,
          ),
        ),
      ),
    );
  }

  // ---- one unified status model for cards, rows and detail panel ----

  /// The single status source for [m]. Cards, phone rows and the detail panel
  /// all render from this value so they never disagree.
  ({CoreStatusInfo info, Color color}) coreStatus(
    CoreManifest m, {
    bool busy = false,
  }) {
    final info = registry.resolveStatus(
      m,
      needsDownload: state.needsDownload(m),
      unavailableReason: state.coreUnavailableReason(m),
      busy: busy,
      failureMessage: _downloadFailures[m.id]?.sentence,
    );
    final color = switch (info.kind) {
      CoreStatusKind.ready => Tokens.ok,
      CoreStatusKind.needsBios || CoreStatusKind.downloadFailed => Tokens.warn,
      CoreStatusKind.installing ||
      CoreStatusKind.updateAvailable ||
      CoreStatusKind.downloadable => Tokens.systemLabelFg,
      CoreStatusKind.bundled ||
      CoreStatusKind.blocked ||
      CoreStatusKind.unavailable => Tokens.muted,
    };
    return (info: info, color: color);
  }

  String trustLabel(CoreManifest m) =>
      registry.isUserPackage(m.id) ? 'Unverified' : 'Verified';

  // ---- actions ----

  Future<void> installPackageFlow() async {
    if (_busyId != null) return;
    final String? pickedPath;
    if (widget.pickPackageFile != null) {
      pickedPath = await widget.pickPackageFile!();
    } else {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'ezCORE core package',
            extensions: ['ezcore', 'zip'],
          ),
        ],
      );
      pickedPath = file?.path;
    }
    if (pickedPath == null || !mounted) return;

    final installer = PackageInstaller();
    setState(() => _busyId = 'package');
    PackageInstallReport check;
    try {
      // Single-pass validation without staging a single byte.
      check = await installer.installPath(
        pickedPath,
        userConsented: false,
        vaultOverride: widget.packageVaultOverride,
      );
    } catch (_) {
      if (mounted) {
        setState(() => _busyId = null);
        await _showPackageFailure(
          'Could not install this core: the package file could not be opened.',
        );
      }
      return;
    }
    if (!mounted) return;
    setState(() => _busyId = null);

    if (check.refusedCode != 'consent_required') {
      await _showPackageFailure(check.userMessage);
      return;
    }

    final displayName = check.coreName ?? check.coreId ?? 'this core';
    final consented = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Tokens.panel,
        title: Text('Install $displayName?', style: Tokens.display(size: 20)),
        content: Text(
          'This installs emulator code from a package file on this device. '
          'Cores installed this way are labelled Unverified: the project has '
          'not reviewed them, they never update by themselves, and they run '
          'only because you chose to install them. Your games and saves are '
          'not touched.',
          style: Tokens.body(size: 13, color: Tokens.muted, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Install'),
          ),
        ],
      ),
    );
    if (consented != true || !mounted) return;

    setState(() => _busyId = check.coreId ?? 'package');
    try {
      final report = await installer.installPath(
        pickedPath,
        userConsented: true,
        vaultOverride: widget.packageVaultOverride,
      );
      if (!mounted) return;
      if (report.ok) {
        orbitToast(context, report.userMessage);
        await state.rediscoverCores();
      } else {
        await _showPackageFailure(report.userMessage);
      }
    } catch (_) {
      if (mounted) {
        await _showPackageFailure('Could not install this core.');
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _showPackageFailure(String message) {
    final navigator = Navigator.of(context);
    return showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Tokens.panel,
        title: Text('Could not install core', style: Tokens.display(size: 20)),
        content: Text(
          message,
          style: Tokens.body(size: 13, color: Tokens.muted, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => navigator.pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  /// The install dialog shows the same plain sentence as the status line,
  /// with no raw HTTP or filesystem detail.
  Future<void> showInstallFailure(CoreManifest m, CoreDownloadFailure failure) {
    final navigator = Navigator.of(context);
    return showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Tokens.panel,
        title: Text(
          'Could not install ${coreTitle(m)}',
          style: Tokens.display(size: 20),
        ),
        content: Text(
          failure.sentence,
          style: Tokens.body(size: 13, color: Tokens.muted, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => navigator.pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> install(CoreManifest m) async {
    if (_busyId != null) return;
    final downloads = state.needsDownload(m);
    setState(() {
      _busyId = m.id;
      _downloadFailures.remove(m.id);
    });
    try {
      await state.addCore(m);
      if (mounted) {
        orbitToast(
          context,
          downloads
              ? '${coreTitle(m)} downloaded and verified'
              : '${coreTitle(m)} is ready',
        );
      }
    } catch (e) {
      if (e is CoreDownloadException) {
        if (!mounted) return;
        setState(() {
          _busyId = null;
          _downloadFailures[m.id] = e.failure;
        });
        await showInstallFailure(m, e.failure);
      } else if (mounted) {
        orbitToast(context, e.toString().replaceFirst('StateError: ', ''));
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> confirmRemove(CoreManifest m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Tokens.panel,
        title: Text('Remove ${m.name}?', style: Tokens.display(size: 20)),
        content: Text(
          'Your games and saves stay. You can install this core again any '
          'time.',
          style: Tokens.body(size: 13, color: Tokens.muted, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Tokens.danger),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await state.removeCore(m);
    if (!mounted) return;
    setState(() => _downloadFailures.remove(m.id));
    orbitToast(context, '${m.name} removed — games and saves kept');
  }

  void showGames(CoreManifest m) {
    final nav = Navigator.of(context);
    if (nav.canPop()) nav.pop();
    widget.onBrowseCore?.call(m.id);
  }
}

/// One pill of the Installed / Available switch.
class _CoresTab extends StatelessWidget {
  const _CoresTab({
    required this.label,
    required this.count,
    required this.active,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final foreground = active ? Colors.white : Tokens.muted;
    return Semantics(
      button: true,
      selected: active,
      label: '$label, $count',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(19),
          child: Container(
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            decoration: Tokens.chipPill(active: active),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: Tokens.body(
                    size: 14,
                    weight: FontWeight.w600,
                    color: foreground,
                    height: 1,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '$count',
                  style: Tokens.body(
                    size: 14,
                    color: foreground.withValues(alpha: 0.6),
                    height: 1,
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

/// Phone portrait: one core as a full-width list row.
///
/// 56 px art thumb, the system name, a coloured status line and a trailing
/// state icon; an installing row draws its progress bar along the bottom edge.
class _CoreRow extends StatefulWidget {
  const _CoreRow({
    super.key,
    required this.manifest,
    required this.title,
    required this.status,
    required this.busy,
    required this.selected,
    required this.onTap,
  });

  final CoreManifest manifest;
  final String title;
  final ({CoreStatusInfo info, Color color}) status;
  final bool busy;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_CoreRow> createState() => _CoreRowState();
}

class _CoreRowState extends State<_CoreRow> {
  bool _hover = false;
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final lit = widget.selected || _hover || _focus;
    return Semantics(
      button: true,
      selected: widget.selected,
      label: '${widget.title}. ${widget.status.info.label}',
      child: FocusableActionDetector(
        onShowHoverHighlight: (v) => setState(() => _hover = v),
        onShowFocusHighlight: (v) => setState(() => _focus = v),
        mouseCursor: SystemMouseCursors.click,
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
          behavior: HitTestBehavior.opaque,
          child: AnimatedContainer(
            duration: Tokens.fastDur,
            curve: Tokens.ease,
            // The design's 76 px row; it grows with the text so a wrapped
            // name or status is never squeezed out.
            constraints: const BoxConstraints(minHeight: 76),
            clipBehavior: Clip.antiAlias,
            decoration:
                (lit ? Tokens.coreCardSelectedDecor : Tokens.coreCardDecor)
                    .copyWith(borderRadius: BorderRadius.circular(16)),
            child: Stack(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 10, 14, 10),
                  child: Row(
                    children: [
                      SizedBox.square(
                        dimension: 56,
                        child: CoreConsoleArt(
                          systems: widget.manifest.systems,
                          radius: 10,
                          showLabel: false,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              widget.title,
                              maxLines: 4,
                              overflow: TextOverflow.ellipsis,
                              style: Tokens.body(
                                size: 17,
                                weight: FontWeight.w600,
                                color: Colors.white,
                                height: 1.15,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              widget.status.info.label,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Tokens.body(
                                size: 13,
                                weight: FontWeight.w600,
                                color: widget.status.color,
                                height: 1.15,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      ExcludeSemantics(child: _trailing()),
                    ],
                  ),
                ),
                if (widget.busy)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: LinearProgressIndicator(
                      minHeight: 4,
                      color: Tokens.accent,
                      backgroundColor: Tokens.systemLabelBg,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _trailing() {
    if (widget.busy) {
      return SizedBox.square(
        dimension: 22,
        child: CircularProgressIndicator(
          strokeWidth: 2.2,
          color: Tokens.systemLabelFg,
        ),
      );
    }
    if (widget.status.info.kind == CoreStatusKind.ready) {
      return const Icon(Icons.check_circle, size: 22, color: Tokens.ok);
    }
    if (widget.status.info.kind == CoreStatusKind.needsBios ||
        widget.status.info.kind == CoreStatusKind.downloadFailed) {
      return const Icon(Icons.warning_rounded, size: 22, color: Tokens.warn);
    }
    return const SizedBox.shrink();
  }
}

/// A core as a console card: art, system, core with friendly version, and
/// unified status.
class _CoreCard extends StatefulWidget {
  const _CoreCard({
    required this.manifest,
    required this.title,
    required this.status,
    required this.showCheck,
    required this.busy,
    required this.selected,
    required this.onTap,
  });

  final CoreManifest manifest;
  final String title;
  final ({CoreStatusInfo info, Color color}) status;
  final bool showCheck;
  final bool busy;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_CoreCard> createState() => _CoreCardState();
}

class _CoreCardState extends State<_CoreCard> {
  bool _hover = false;
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final tv = Layout.isTv(Layout.modifierOf(context));
    // A 10-foot screen has no pointer: hover must never light a second card.
    final lit = widget.selected || (!tv && _hover) || _focus;
    final ver = displayCoreVersion(widget.manifest.version);
    final subtitle = ver.isEmpty
        ? widget.manifest.name
        : '${widget.manifest.name} $ver';
    return Semantics(
      button: true,
      selected: widget.selected,
      label: '${widget.title}. ${widget.status.info.label}',
      child: FocusableActionDetector(
        onShowHoverHighlight: (v) => setState(() => _hover = v),
        onShowFocusHighlight: (v) => setState(() => _focus = v),
        mouseCursor: SystemMouseCursors.click,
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
          behavior: HitTestBehavior.opaque,
          child: AnimatedContainer(
            duration: Tokens.fastDur,
            curve: Tokens.ease,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(Tokens.radiusCoreCard),
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF1B2A3D), Color(0xFF0C1522)],
                stops: [0.0, 0.65],
              ),
              border: lit ? null : Border.all(color: const Color(0x24DDE6F4)),
              boxShadow: lit ? (tv ? Tokens.halo3 : Tokens.halo) : null,
            ),
            child: Stack(
              children: [
                Positioned(
                  left: 14,
                  right: 14,
                  top: 14,
                  height: 118,
                  child: CoreConsoleArt(systems: widget.manifest.systems),
                ),
                if (widget.showCheck)
                  Positioned(
                    right: 20,
                    top: 20,
                    child: ExcludeSemantics(
                      child: Icon(
                        Icons.check_circle,
                        size: 22,
                        color: Tokens.ok,
                      ),
                    ),
                  ),
                Positioned(
                  left: 18,
                  right: 18,
                  top: 146,
                  bottom: 14,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.start,
                    children: [
                      Flexible(
                        child: Text(
                          widget.title,
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                          style: Tokens.body(
                            size: 16,
                            weight: FontWeight.w700,
                            color: Colors.white,
                            height: 1.15,
                          ),
                        ),
                      ),
                      const SizedBox(height: 7),
                      Text(
                        subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Tokens.body(
                          size: 13,
                          color: Tokens.muted,
                          height: 1,
                        ),
                      ),
                      const SizedBox(height: 7),
                      Text(
                        widget.status.info.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Tokens.body(
                          size: 13,
                          weight: FontWeight.w600,
                          color: widget.status.color,
                          height: 1,
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.busy)
                  const Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: LinearProgressIndicator(
                      minHeight: 4,
                      color: Tokens.accent,
                      backgroundColor: Colors.transparent,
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

/// The green outline "Verified" pill (amber for an unverified package).
class _TrustPill extends StatelessWidget {
  const _TrustPill({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final verified = label == 'Verified';
    final color = verified ? Tokens.ok : Tokens.warn;
    return Container(
      height: 24,
      padding: const EdgeInsets.symmetric(horizontal: 9),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        label,
        style: Tokens.body(
          size: 12,
          weight: FontWeight.w600,
          color: color,
          height: 1,
        ),
      ),
    );
  }
}

/// A 50 px panel button: primary fill or quiet secondary.
class _PanelButton extends StatelessWidget {
  const _PanelButton({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.primary = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final foreground = primary ? Colors.white : Tokens.text;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: Opacity(
        opacity: enabled ? 1 : 0.4,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(Tokens.radiusPrimary),
            child: Container(
              height: 50,
              decoration: primary
                  ? Tokens.primaryButton()
                  : Tokens.secondaryButton(),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 20, color: foreground),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Tokens.body(
                        size: 15,
                        weight: FontWeight.w700,
                        color: foreground,
                        height: 1,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Everything about one core and every action on it, reading from the same
/// unified status model as the card.
class _CoreDetail extends StatelessWidget {
  const _CoreDetail({
    super.key,
    required this.manifest,
    required this.state,
    required this.busy,
    required this.actions,
    this.inSheet = false,
  });

  final CoreManifest manifest;
  final AppState state;
  final bool busy;
  final _CoreManagerScreenState actions;

  /// Phones present this content in a bottom sheet rather than the side panel.
  final bool inSheet;

  @override
  Widget build(BuildContext context) {
    final m = manifest;
    final status = actions.coreStatus(m, busy: busy);
    final installed = state.registry.isInstalled(m.id);
    final trust = actions.trustLabel(m);
    final exts = m.extensions.map((e) => '.$e').join(' ');
    final ver = displayCoreVersion(m.version);
    final coreLine = ver.isEmpty ? m.name : '${m.name} $ver';

    Widget fact(String label, String value, {Color? color}) => Container(
      padding: const EdgeInsets.symmetric(vertical: 11),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Color(0x0FDDE6F4))),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 92,
            child: Text(
              label,
              style: Tokens.body(size: 13.5, color: Tokens.muted, height: 1.45),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              style: Tokens.body(
                size: 13.5,
                color: color ?? Tokens.text,
                height: 1.45,
              ),
            ),
          ),
        ],
      ),
    );

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: inSheet
          ? Tokens.sheetDecor
          : Tokens.panelGlass.copyWith(
              border: Border.all(color: Tokens.lineStrong),
            ),
      child: OrbitScrollFade(
        fadeColor: const Color(0xFF0C1522),
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            24,
            inSheet ? 16 : 24,
            24,
            24 + (inSheet ? MediaQuery.paddingOf(context).bottom : 0),
          ),
          children: [
            if (inSheet) ...[
              Center(
                child: Container(
                  width: 44,
                  height: 5,
                  decoration: BoxDecoration(
                    color: Tokens.lineStrong,
                    borderRadius: BorderRadius.circular(Tokens.radiusPill),
                  ),
                ),
              ),
              const SizedBox(height: 18),
            ],
            SizedBox(height: 170, child: CoreConsoleArt(systems: m.systems)),
            const SizedBox(height: 14),
            Text(
              coreTitle(m),
              style: Tokens.displayPanel.copyWith(color: Colors.white),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Flexible(
                  child: Text(
                    coreLine,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Tokens.body(
                      size: 14,
                      color: Tokens.muted,
                      height: 1,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                _TrustPill(label: trust),
              ],
            ),
            const SizedBox(height: 18),
            if (installed) ...[
              if (status.info.canUpdate) ...[
                _PanelButton(
                  label: busy ? 'Updating…' : 'Update',
                  icon: Icons.system_update_alt,
                  primary: true,
                  onPressed: busy ? null : () => actions.install(m),
                ),
                const SizedBox(height: 8),
              ],
              _PanelButton(
                label: 'Show games',
                icon: Icons.grid_view,
                primary: !status.info.canUpdate,
                onPressed: () => actions.showGames(m),
              ),
              const SizedBox(height: 8),
              _PanelButton(
                label: 'Core options',
                icon: Icons.tune,
                onPressed: () =>
                    showCoreOptionsSheet(context, state: state, coreId: m.id),
              ),
              const SizedBox(height: 8),
              _PanelButton(
                label: 'Remove',
                icon: Icons.delete_outline,
                onPressed: busy ? null : () => actions.confirmRemove(m),
              ),
            ] else ...[
              _PanelButton(
                label: busy
                    ? (state.needsDownload(m)
                          ? 'Cancel download'
                          : 'Installing…')
                    : 'Install',
                icon: busy && state.needsDownload(m)
                    ? Icons.close
                    : Icons.download,
                primary: true,
                onPressed: busy
                    ? (state.needsDownload(m) ? state.cancelCoreDownload : null)
                    : (!status.info.canInstall
                          ? null
                          : () => actions.install(m)),
              ),
              const SizedBox(height: 8),
              _PanelButton(
                label: 'Install core from file',
                icon: Icons.folder_open_outlined,
                onPressed: busy ? null : actions.installPackageFlow,
              ),
            ],
            const SizedBox(height: 20),
            Container(
              decoration: const BoxDecoration(
                border: Border(top: BorderSide(color: Color(0x1ADDE6F4))),
              ),
              child: Column(
                children: [
                  fact('Status', status.info.label, color: status.color),
                  fact('Plays', exts.isEmpty ? '—' : exts),
                  fact('Licence', m.license.isEmpty ? '—' : m.license),
                  fact(
                    'BIOS',
                    m.biosRequired
                        ? 'Required: ${m.biosFiles.join(', ')}. You supply these '
                              'from hardware you own.'
                        : 'Not required',
                    color: m.biosRequired && installed ? Tokens.warn : null,
                  ),
                  fact('Source', status.info.source),
                  fact(
                    'Trust',
                    trust == 'Verified'
                        ? 'Built and checked by the ezCORE project.'
                        : 'Installed by you from a file. Not reviewed by the '
                              'project and never updated automatically.',
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Add-on systems whose hardware is implied by a base system's name.
const _addOnSystems = <String, String>{
  'Famicom Disk System': 'Nintendo Entertainment System',
};

/// A core is named by what it plays: "Game Boy Advance, Game Boy". A label
/// that is only another name of one already listed is dropped ("PC Engine /
/// TurboGrafx-16" already says "TurboGrafx-16"); a label merely containing
/// another ("Game Boy" in "Game Boy Advance") is a different system and
/// stays. Long lists end in "+N".
String coreTitle(CoreManifest m) {
  final labels = m.systems.map(systemLabel).toList();
  final present = labels.toSet();
  final kept = <String>[];
  final names = <String>{};
  for (final label in labels) {
    if (names.contains(label)) continue;
    final base = _addOnSystems[label];
    if (base != null && present.contains(base)) continue;
    kept.add(label);
    names
      ..add(label)
      ..addAll(label.split(' / ').map((n) => n.trim()));
  }
  if (kept.length <= 3) return kept.join(', ');
  return '${kept.take(3).join(', ')} +${kept.length - 3}';
}
