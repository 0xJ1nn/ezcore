// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:flutter/material.dart';

import '../adapters/adapters.dart';
import '../models/core_manifest.dart';
import '../models/game_entry.dart';
import '../services/bios_check.dart';
import '../services/external_runner_store.dart';
import '../services/system_labels.dart';
import '../state/app_state.dart';
import '../theme/symbols.dart';
import '../theme/tokens.dart';
import '../widgets/launch_error.dart';
import '../widgets/library_looks/look_theme.dart' show designBiosSystems;
import '../widgets/save_folder_sheets.dart';
import 'bios_screen.dart';
import 'external_session_screen.dart';
import 'player_screen.dart';
import 'settings_screen.dart';

/// The one place a game is started from, so every entry point (Resume, a
/// tile, the detail page) picks the core the same way.
///
/// The game's remembered core is used when it is still installed and opens
/// the file; otherwise an installed core for the game's system is picked
/// before falling back to the first installed core that opens the file, and
/// the choice is remembered. With [resume], play continues from the automatic
/// snapshot taken when the game was last left, when one exists — whatever core
/// the game runs on.
///
/// Launch is checked before anything starts: a missing core or a missing
/// user-supplied BIOS produces an error that names the fix and routes to
/// Systems. Nothing is downloaded and no store is implied.
Future<void> launchGame(
  BuildContext context,
  AppState state,
  GameEntry game, {
  bool resume = false,

  /// Load this save right after boot (from the game page's saves).
  String? slot,

  /// Routes the "Open Systems" / "See core details" action to the shell.
  VoidCallback? onOpenSystems,

  /// Routes the "Open External runners" action to Settings.
  VoidCallback? onOpenExternalRunners,
}) async {
  final compatible = state.registry.compatibleCores(game.extension);
  final systemCompatible = game.system.isEmpty
      ? compatible
      : compatible.where((m) => m.systems.contains(game.system)).toList();
  final libretroClaimsSystem =
      game.system.isNotEmpty &&
      state.registry.catalog.any(
        (m) => !m.blocked && m.systems.contains(game.system),
      );
  final matchingAdapters = state.externalRunners.candidatesForGame(
    filePath: game.filePath,
    extension: game.extension,
    system: game.system,
    libretroCatalogClaimsSystem: libretroClaimsSystem,
  );
  final useExternalAdapter =
      systemCompatible.isEmpty &&
      matchingAdapters.isNotEmpty &&
      (compatible.isEmpty ||
          state.externalRunners.matchesGameSystem(
            matchingAdapters,
            game.system,
          ));

  if (useExternalAdapter) {
    await _launchWithExternalAdapter(
      context,
      state,
      game,
      matchingAdapters: matchingAdapters,
      onOpenExternalRunners: onOpenExternalRunners,
    );
    return;
  }

  if (compatible.isEmpty) {
    final ext = game.extension.toLowerCase().replaceFirst('.', '');
    final available = state.registry.catalog
        .where((m) => m.extensions.any((e) => e.toLowerCase() == ext))
        .firstOrNull;
    final coreName = available?.name ?? 'required';
    final system = systemLabel(game.system);
    final route = await showLaunchError<String>(
      context,
      title: '$system isn’t installed',
      body:
          '${game.title} needs the $coreName core. Install it from Cores '
          'to play this game.',
      icon: Symbols.extensionOff,
      actions: const [
        LaunchErrorAction(
          label: 'Open Cores',
          value: 'systems',
          primary: true,
        ),
        LaunchErrorAction(label: 'Not now', value: 'cancel'),
      ],
    );
    if (route == 'systems') onOpenSystems?.call();
    return;
  }

  final current = compatible.where((m) => m.id == game.coreId);
  final effective = current.isNotEmpty
      ? current.first
      : systemCompatible.isNotEmpty
      ? _preferredForSystem(systemCompatible, game.system)
      : compatible.first;
  if (effective.id != game.coreId) {
    state.setCore(game.id, effective.id);
  }

  // A user-supplied dump is checked before boot, by presence only: this runs
  // on every launch, so nothing is hashed here. A checksum mismatch never
  // blocks (the file is there); only an absent required file does. The
  // library badge and this gate read the same design table, so a "Needs
  // BIOS" cover can never start without the dialog naming the file.
  final bios = await BiosCheck().check(effective);
  if (!context.mounted) return;
  // The catalog marks most dumps optional because their cores ship a free
  // fallback. The design still blocks the PlayStation launch until the
  // reader's own dump is present, so check those files unconditionally.
  final designBios = designBiosSystems.contains(game.system);
  final missing = designBios
      ? _missingDumps(effective.biosFiles, bios.systemDir)
      : [for (final f in bios.missingRequired) f.file.path];
  if (missing.isNotEmpty && (bios.required || designBios)) {
    // The design names the NTSC-U dump when a core accepts several regions.
    const preferred = 'scph5501.bin';
    final file = missing.contains(preferred) ? preferred : missing.first;
    final system = systemLabel(game.system);
    final route = await showLaunchError<String>(
      context,
      title: 'BIOS file needed',
      body:
          '${game.title} runs on the $system core, which needs $file. '
          'ezCORE never downloads BIOS files. Add the one dumped from your '
          'own console and it is checked, then put where the core looks for '
          'it.',
      icon: Symbols.memory,
      actions: const [
        LaunchErrorAction(label: 'Add BIOS file', value: 'bios', primary: true),
        LaunchErrorAction(label: 'Got it', value: 'ok'),
        LaunchErrorAction(label: 'See core details', value: 'systems'),
      ],
    );
    if (route == 'systems') onOpenSystems?.call();
    if (route == 'bios' && context.mounted) {
      await openBiosScreen(context, state, focusCoreId: effective.id);
    }
    return;
  }

  // Another device's newer save comes first, and may bring a newer snapshot.
  if (!await savesReady(context, state, game) || !context.mounted) return;

  if (resume && slot == null) {
    try {
      final slots = await state.saves.list(game.id);
      if (slots.any((s) => s.id == autoSlot)) slot = autoSlot;
    } catch (_) {
      // No readable snapshot: start fresh rather than fail to launch.
    }
  }
  state.recordPlay(game.id);
  if (!context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) =>
          PlayerScreen(gameId: game.id, state: state, initialSlot: slot),
    ),
  );
}

/// Launches [game] through a matching user-supplied external emulator adapter,
/// or displays one clear readiness dialog listing what the user must supply
/// locally before launching.
Future<void> _launchWithExternalAdapter(
  BuildContext context,
  AppState state,
  GameEntry game, {
  required List<EmulatorAdapter> matchingAdapters,
  VoidCallback? onOpenExternalRunners,
}) async {
  final store = state.externalRunners;
  final candidateIds = {for (final a in matchingAdapters) a.descriptor.id};
  final contentName = game.filePath.isNotEmpty
      ? game.filePath
      : 'game.${game.extension.replaceFirst('.', '')}';

  final allReports = (await store.inspectForContent(contentName))
      .where((r) => candidateIds.contains(r.descriptor.id))
      .toList();
  if (!context.mounted) return;

  final enabledReports = [
    for (final r in allReports)
      if (store.isEnabled(r.descriptor.id)) r,
  ];
  final readyReport = enabledReports.where((r) => r.ok).firstOrNull;

  if (readyReport != null) {
    final descriptor = readyReport.descriptor;
    final config = store.configFor(descriptor.id);
    final dataRoot = state.coreDirProvider?.localDataDirPath();
    final systemDir =
        config.systemDir ??
        (dataRoot != null ? '$dataRoot/system' : Directory.systemTemp.path);
    final saveDir =
        config.saveDir ??
        (dataRoot != null
            ? '$dataRoot/saves/${game.id}'
            : Directory.systemTemp.path);
    final configDir =
        config.configDir ??
        (dataRoot != null
            ? '$dataRoot/adapters/${descriptor.id}'
            : Directory.systemTemp.path);

    final request = LaunchRequest(
      contentPath: game.filePath,
      systemDir: systemDir,
      saveDir: saveDir,
      configDir: configDir,
      config: PerGameConfig(
        fullscreen: state.settings['startFullScreen'] == true,
      ),
    );

    state.recordPlay(game.id);
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ExternalSessionScreen(
          game: game,
          adapter: descriptor,
          platform: store.platform,
          request: request,
          manager: state.externalAdapters,
        ),
      ),
    );
    return;
  }

  // Pick the most actionable report to explain to the user.
  final AdapterReadinessReport primary;
  final bool allDisabled = enabledReports.isEmpty && allReports.isNotEmpty;
  if (enabledReports.isNotEmpty) {
    primary =
        enabledReports
            .where((r) => r.descriptor.supports(store.platform))
            .firstOrNull ??
        enabledReports.first;
  } else {
    primary = allReports.first;
  }

  final descriptor = primary.descriptor;
  final platformName = adapterPlatformLabel(store.platform);
  final unsupported = primary.issues.contains(
    ReadinessIssueKind.unsupportedPlatform,
  );

  final String title;
  final String body;
  final List<LaunchErrorAction<String>> actions;

  if (allDisabled) {
    title = '${descriptor.name} is disabled';
    body =
        '${game.title} uses the ${descriptor.name} external runner, which is '
        'currently turned off in Settings. Enable it in External runners to '
        'launch this game.';
    actions = const [
      LaunchErrorAction(
        label: 'Open External runners',
        value: 'external_runners',
        primary: true,
      ),
      LaunchErrorAction(label: 'Not now', value: 'cancel'),
    ];
  } else if (unsupported) {
    final reason =
        descriptor.platformReasons[store.platform] ??
        '${descriptor.name} is not supported on $platformName.';
    title = '${descriptor.name} is not available on $platformName';
    body = '${game.title} requires ${descriptor.name}. $reason';
    actions = const [
      LaunchErrorAction(label: 'Got it', value: 'cancel', primary: true),
    ];
  } else {
    final summary = describeAdapterReadiness(primary);
    final items = summary.details.map((line) => '• $line').join('\n');
    title = '${descriptor.name} setup needed';
    body =
        '${game.title} runs with your own installed ${descriptor.name} build. '
        'ezCORE never downloads emulators, firmware, or keys. Supply these '
        'locally in External runners:\n$items';
    actions = const [
      LaunchErrorAction(
        label: 'Open External runners',
        value: 'external_runners',
        primary: true,
      ),
      LaunchErrorAction(label: 'Not now', value: 'cancel'),
    ];
  }

  final route = await showLaunchError<String>(
    context,
    title: title,
    body: body,
    icon: Symbols.openWith,
    actions: actions,
  );
  if (route == 'external_runners') {
    if (onOpenExternalRunners != null) {
      onOpenExternalRunners();
    } else if (context.mounted) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            backgroundColor: Tokens.bg,
            appBar: AppBar(
              backgroundColor: Tokens.bg,
              foregroundColor: Tokens.text,
              elevation: 0,
              title: const Text(externalRunnersSettingsTab),
            ),
            body: SettingsScreen(
              state: state,
              initialTab: externalRunnersSettingsTab,
            ),
          ),
        ),
      );
    }
  }
}

/// BIOS presence for systems the design gates on a user-supplied dump, even
/// when the bundled core also has a free fallback. Mirrors [BiosCheck]'s
/// file/directory rule without changing its production behaviour.
List<String> _missingDumps(List<String> files, String systemDir) => [
  for (final name in files)
    if (!_hasDump('$systemDir/$name')) name,
];

bool _hasDump(String path) {
  if (File(path).existsSync()) return true;
  final dir = Directory(path);
  return dir.existsSync() && dir.listSync().any((entity) => entity is File);
}

/// Picks the core in [cores] that lists [system] earliest (nearest its main
/// system), falling back to [cores.first] when [system] is empty.
CoreManifest _preferredForSystem(List<CoreManifest> cores, String system) {
  if (system.isEmpty) return cores.first;
  var best = cores.first;
  var bestPlace = best.systems.indexOf(system);
  for (final core in cores.skip(1)) {
    final place = core.systems.indexOf(system);
    if (place >= 0 && (bestPlace < 0 || place < bestPlace)) {
      best = core;
      bestPlace = place;
    }
  }
  return best;
}

/// The snapshot slot the player writes when a game is left or backgrounded.
const autoSlot = 'auto';

/// The game played most recently, on any core, or null if none has been.
GameEntry? lastPlayed(List<GameEntry> games) {
  GameEntry? best;
  for (final g in games) {
    if (g.lastPlayedMs <= 0) continue;
    if (best == null || g.lastPlayedMs > best.lastPlayedMs) best = g;
  }
  return best;
}
