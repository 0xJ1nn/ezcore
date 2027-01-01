// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:file_selector/file_selector.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../adapters/adapters.dart';
import '../services/external_runner_store.dart';
import '../services/system_labels.dart';
import '../state/app_state.dart';
import '../theme/symbols.dart';
import '../theme/tokens.dart';

/// Settings tab identifier for the External runners section.
const externalRunnersSettingsTab = 'External runners';

/// Settings panel for configuring user-supplied external emulator runners and
/// declarative custom JSON adapter descriptors.
///
/// Paths are persisted locally and verified for existence only. ezCORE never
/// downloads, bundles, reads, or copies upstream emulator binaries, firmware,
/// or keys.
class ExternalRunnersPanel extends StatefulWidget {
  const ExternalRunnersPanel({
    super.key,
    required this.state,
    this.pickExecutable,
    this.pickUserFile,
    this.pickUserFolder,
    this.pickDescriptorJson,
  });

  final AppState state;

  /// Optional file picker override for choosing a local emulator executable.
  final Future<String?> Function(AdapterDescriptor descriptor)? pickExecutable;

  /// Optional file picker override for choosing a user-supplied firmware or key
  /// file path.
  final Future<String?> Function(
    AdapterDescriptor descriptor,
    UserFileRequirement requirement,
  )?
  pickUserFile;

  /// Optional folder picker override for choosing a user-supplied firmware or
  /// key directory path.
  final Future<String?> Function(
    AdapterDescriptor descriptor,
    UserFileRequirement requirement,
  )?
  pickUserFolder;

  /// Optional picker override returning raw JSON text for a custom adapter
  /// descriptor.
  final Future<String?> Function()? pickDescriptorJson;

  @override
  State<ExternalRunnersPanel> createState() => _ExternalRunnersPanelState();
}

class _ExternalRunnersPanelState extends State<ExternalRunnersPanel> {
  final Map<String, AdapterReadinessReport> _reports = {};
  final Set<String> _checking = {};
  String? _customImportError;

  AppState get _state => widget.state;
  ExternalRunnerStore get _store => _state.externalRunners;

  Future<void> _chooseExecutable(AdapterDescriptor descriptor) async {
    String? picked;
    if (widget.pickExecutable != null) {
      picked = await widget.pickExecutable!(descriptor);
    } else {
      final file = await openFile(
        confirmButtonText: 'Choose ${descriptor.name} executable',
      );
      picked = file?.path;
    }
    if (!mounted || picked == null || picked.trim().isEmpty) return;
    await _state.setExternalRunnerExecutable(descriptor.id, picked);
    if (mounted) {
      setState(() => _reports.remove(descriptor.id));
    }
  }

  Future<void> _clearExecutable(String adapterId) async {
    await _state.setExternalRunnerExecutable(adapterId, null);
    if (mounted) {
      setState(() => _reports.remove(adapterId));
    }
  }

  Future<void> _chooseUserFile(
    AdapterDescriptor descriptor,
    UserFileRequirement requirement, {
    required bool folder,
  }) async {
    String? picked;
    if (folder) {
      if (widget.pickUserFolder != null) {
        picked = await widget.pickUserFolder!(descriptor, requirement);
      } else {
        picked = await getDirectoryPath(
          confirmButtonText:
              'Choose ${userFileCategoryLabel(requirement.category)} folder',
        );
      }
    } else {
      if (widget.pickUserFile != null) {
        picked = await widget.pickUserFile!(descriptor, requirement);
      } else {
        final file = await openFile(
          confirmButtonText:
              'Choose ${userFileCategoryLabel(requirement.category)} file',
        );
        picked = file?.path;
      }
    }
    if (!mounted || picked == null || picked.trim().isEmpty) return;
    await _state.setExternalRunnerUserFile(
      descriptor.id,
      requirement.category,
      picked,
    );
    if (mounted) {
      setState(() => _reports.remove(descriptor.id));
    }
  }

  Future<void> _clearUserFile(String adapterId, String category) async {
    await _state.setExternalRunnerUserFile(adapterId, category, null);
    if (mounted) {
      setState(() => _reports.remove(adapterId));
    }
  }

  Future<void> _checkReadiness(String adapterId) async {
    if (_checking.contains(adapterId)) return;
    setState(() => _checking.add(adapterId));
    try {
      final report = await _store.inspect(adapterId);
      if (mounted) {
        setState(() => _reports[adapterId] = report);
      }
    } finally {
      if (mounted) {
        setState(() => _checking.remove(adapterId));
      }
    }
  }

  Future<void> _addCustomDescriptor() async {
    String? rawJson;
    try {
      if (widget.pickDescriptorJson != null) {
        rawJson = await widget.pickDescriptorJson!();
      } else {
        final file = await openFile(
          confirmButtonText: 'Import runner JSON',
          acceptedTypeGroups: const [
            XTypeGroup(label: 'JSON', extensions: ['json']),
          ],
        );
        if (file != null) {
          rawJson = await File(file.path).readAsString();
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _customImportError = 'Could not read the selected JSON file: $e';
        });
      }
      return;
    }
    if (!mounted || rawJson == null) return;
    try {
      await _state.addCustomExternalAdapterJson(rawJson);
      if (mounted) {
        setState(() => _customImportError = null);
      }
    } on FormatException catch (e) {
      if (mounted) {
        setState(() {
          _customImportError =
              'Invalid runner descriptor: ${e.message}';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _customImportError = 'Could not add custom runner: $e';
        });
      }
    }
  }

  Future<void> _removeCustomDescriptor(String adapterId) async {
    await _state.removeCustomExternalAdapter(adapterId);
    if (mounted) {
      setState(() => _reports.remove(adapterId));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _state,
      builder: (context, _) {
        final platform = _store.platform;
        final adapters = _store.adapters;
        final supported = <EmulatorAdapter>[];
        final unsupported = <EmulatorAdapter>[];
        for (final adapter in adapters) {
          if (adapter.descriptor.supports(platform)) {
            supported.add(adapter);
          } else {
            unsupported.add(adapter);
          }
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _IntroCard(
              onAddCustom: _addCustomDescriptor,
              error: _customImportError,
            ),
            const SizedBox(height: 12),
            for (final adapter in supported) ...[
              _RunnerCard(
                key: ValueKey('runner-card-${adapter.descriptor.id}'),
                descriptor: adapter.descriptor,
                platform: platform,
                config: _store.configFor(adapter.descriptor.id),
                isCustom: _store.isCustom(adapter.descriptor.id),
                checking: _checking.contains(adapter.descriptor.id),
                report: _reports[adapter.descriptor.id],
                onToggleEnabled: (enabled) => _state.setExternalRunnerEnabled(
                  adapter.descriptor.id,
                  enabled,
                ),
                onChooseExecutable: () => _chooseExecutable(adapter.descriptor),
                onClearExecutable: () => _clearExecutable(adapter.descriptor.id),
                onChooseUserFile: (req, {required bool folder}) =>
                    _chooseUserFile(adapter.descriptor, req, folder: folder),
                onClearUserFile: (category) =>
                    _clearUserFile(adapter.descriptor.id, category),
                onCheckReadiness: () => _checkReadiness(adapter.descriptor.id),
                onRemoveCustom: _store.isCustom(adapter.descriptor.id)
                    ? () => _removeCustomDescriptor(adapter.descriptor.id)
                    : null,
              ),
              const SizedBox(height: 10),
            ],
            if (unsupported.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                'NOT AVAILABLE ON ${adapterPlatformLabel(platform).toUpperCase()}',
                style: Tokens.eyebrow.copyWith(color: Tokens.muted),
              ),
              const SizedBox(height: 8),
              for (final adapter in unsupported) ...[
                _UnsupportedRunnerCard(
                  key: ValueKey('runner-card-${adapter.descriptor.id}'),
                  descriptor: adapter.descriptor,
                  platform: platform,
                  isCustom: _store.isCustom(adapter.descriptor.id),
                  onRemoveCustom: _store.isCustom(adapter.descriptor.id)
                      ? () => _removeCustomDescriptor(adapter.descriptor.id)
                      : null,
                ),
                const SizedBox(height: 8),
              ],
            ],
          ],
        );
      },
    );
  }
}

class _IntroCard extends StatelessWidget {
  const _IntroCard({required this.onAddCustom, this.error});

  final VoidCallback onAddCustom;
  final String? error;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Tokens.panel.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(Tokens.radiusMd),
        border: Border.all(color: Tokens.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Symbols.openWith, size: 18, color: Tokens.iconBlue),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'User-supplied external runners',
                  style: Tokens.body(
                    size: 16,
                    weight: FontWeight.w600,
                    color: Tokens.text,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Point ezCORE at standalone emulators or compatibility layers you '
            'installed yourself. ezCORE never downloads, bundles, or reads '
            'emulator binaries, firmware, or keys.',
            style: Tokens.body(size: 13.5, color: Tokens.muted, height: 1.5),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _ActionChip(
                label: 'Add custom runner (JSON)',
                icon: Symbols.add,
                primary: true,
                onTap: onAddCustom,
              ),
            ],
          ),
          if (error != null) ...[
            const SizedBox(height: 12),
            Container(
              key: const ValueKey('custom-adapter-error'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Tokens.danger.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(Tokens.radiusSm),
                border: Border.all(color: Tokens.danger.withValues(alpha: 0.45)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Symbols.error, size: 16, color: Tokens.dangerText),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      error!,
                      style: Tokens.body(
                        size: 13,
                        color: Tokens.dangerText,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _RunnerCard extends StatelessWidget {
  const _RunnerCard({
    super.key,
    required this.descriptor,
    required this.platform,
    required this.config,
    required this.isCustom,
    required this.checking,
    required this.report,
    required this.onToggleEnabled,
    required this.onChooseExecutable,
    required this.onClearExecutable,
    required this.onChooseUserFile,
    required this.onClearUserFile,
    required this.onCheckReadiness,
    this.onRemoveCustom,
  });

  final AdapterDescriptor descriptor;
  final AdapterPlatform platform;
  final StoredExternalRunnerConfig config;
  final bool isCustom;
  final bool checking;
  final AdapterReadinessReport? report;
  final ValueChanged<bool> onToggleEnabled;
  final VoidCallback onChooseExecutable;
  final VoidCallback onClearExecutable;
  final void Function(UserFileRequirement req, {required bool folder})
  onChooseUserFile;
  final ValueChanged<String> onClearUserFile;
  final VoidCallback onCheckReadiness;
  final VoidCallback? onRemoveCustom;

  @override
  Widget build(BuildContext context) {
    final support = descriptor.platforms[platform] ?? AdapterSupport.unsupported;
    final platformName = adapterPlatformLabel(platform);
    final system = systemLabel(descriptor.system);
    final exts = descriptor.extensions.toList()..sort();
    final summary = report != null ? describeAdapterReadiness(report!) : null;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Tokens.panel.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(Tokens.radiusMd),
        border: Border.all(color: Tokens.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          descriptor.name,
                          style: Tokens.body(
                            size: 16,
                            weight: FontWeight.w700,
                            color: Tokens.text,
                          ),
                        ),
                        _StatusBadge(
                          label: support == AdapterSupport.experimental
                              ? 'Experimental on $platformName'
                              : 'Supported on $platformName',
                          color: support == AdapterSupport.experimental
                              ? Tokens.warn
                              : Tokens.ok,
                        ),
                        if (isCustom)
                          const _StatusBadge(
                            label: 'Custom JSON',
                            color: Tokens.iconBlue,
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '$system · ${exts.join(', ')}',
                      style: Tokens.body(
                        size: 13,
                        color: Tokens.muted,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        'Licence: ${descriptor.license}',
                        if (descriptor.minUpstreamVersion != null)
                          'Minimum version: ${descriptor.minUpstreamVersion}',
                      ].join(' · '),
                      style: Tokens.body(
                        size: 12.5,
                        color: Tokens.muted.withValues(alpha: 0.85),
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Switch(
                    key: ValueKey('toggle-${descriptor.id}'),
                    value: config.enabled,
                    onChanged: onToggleEnabled,
                  ),
                  if (onRemoveCustom != null) ...[
                    const SizedBox(width: 4),
                    IconButton(
                      key: ValueKey('remove-custom-${descriptor.id}'),
                      tooltip: 'Remove custom runner',
                      onPressed: onRemoveCustom,
                      icon: const Icon(
                        Symbols.delete,
                        size: 18,
                        color: Tokens.dangerText,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
          if (support == AdapterSupport.experimental &&
              descriptor.platformReasons.containsKey(platform)) ...[
            const SizedBox(height: 8),
            Text(
              descriptor.platformReasons[platform]!,
              style: Tokens.body(size: 12.5, color: Tokens.warn, height: 1.4),
            ),
          ],
          const SizedBox(height: 14),
          _PathFieldRow(
            label: 'Executable',
            subtitle:
                'Local path to your installed ${descriptor.name} application.',
            path: config.executablePath,
            actions: [
              _ActionChip(
                label: 'Choose executable',
                icon: Symbols.folderOpen,
                onTap: onChooseExecutable,
              ),
              if (config.hasExecutable)
                _ActionChip(
                  key: ValueKey('clear-exe-${descriptor.id}'),
                  label: 'Clear',
                  onTap: onClearExecutable,
                ),
            ],
          ),
          for (final req in descriptor.userFiles.requirements) ...[
            const SizedBox(height: 10),
            _PathFieldRow(
              label:
                  '${userFileCategoryLabel(req.category)} '
                  '(${req.required ? 'required' : 'optional'})',
              subtitle: req.notes.isEmpty
                  ? 'User-supplied ${req.category} path.'
                  : req.notes,
              path: config.pathForCategory(req.category),
              actions: [
                _ActionChip(
                  label: 'Choose file',
                  icon: Symbols.description,
                  onTap: () => onChooseUserFile(req, folder: false),
                ),
                _ActionChip(
                  label: 'Choose folder',
                  icon: Symbols.folder,
                  onTap: () => onChooseUserFile(req, folder: true),
                ),
                if ((config.pathForCategory(req.category) ?? '').isNotEmpty)
                  _ActionChip(
                    key: ValueKey(
                      'clear-file-${descriptor.id}-${req.category}',
                    ),
                    label: 'Clear',
                    onTap: () => onClearUserFile(req.category),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _ActionChip(
                label: checking ? 'Checking…' : 'Check readiness',
                icon: Symbols.verified,
                primary: true,
                onTap: checking ? null : onCheckReadiness,
              ),
              if (!config.enabled)
                Text(
                  'Disabled for game launches',
                  style: Tokens.body(size: 12.5, color: Tokens.muted),
                ),
            ],
          ),
          if (summary != null) ...[
            const SizedBox(height: 12),
            _ReadinessBanner(summary: summary),
          ],
        ],
      ),
    );
  }
}

class _UnsupportedRunnerCard extends StatelessWidget {
  const _UnsupportedRunnerCard({
    super.key,
    required this.descriptor,
    required this.platform,
    required this.isCustom,
    this.onRemoveCustom,
  });

  final AdapterDescriptor descriptor;
  final AdapterPlatform platform;
  final bool isCustom;
  final VoidCallback? onRemoveCustom;

  @override
  Widget build(BuildContext context) {
    final platformName = adapterPlatformLabel(platform);
    final reason =
        descriptor.platformReasons[platform] ??
        'Not supported on $platformName.';
    final system = systemLabel(descriptor.system);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Tokens.panel.withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(Tokens.radiusMd),
        border: Border.all(color: Tokens.line),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      descriptor.name,
                      style: Tokens.body(
                        size: 15,
                        weight: FontWeight.w600,
                        color: Tokens.muted,
                      ),
                    ),
                    _StatusBadge(
                      label: 'Not supported on $platformName',
                      color: Tokens.muted,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '$system · Licence: ${descriptor.license}',
                  style: Tokens.body(size: 12.5, color: Tokens.muted),
                ),
                const SizedBox(height: 6),
                Text(
                  reason,
                  style: Tokens.body(
                    size: 13,
                    color: Tokens.muted.withValues(alpha: 0.9),
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
          if (isCustom && onRemoveCustom != null)
            IconButton(
              key: ValueKey('remove-custom-${descriptor.id}'),
              tooltip: 'Remove custom runner',
              onPressed: onRemoveCustom,
              icon: const Icon(
                Symbols.delete,
                size: 18,
                color: Tokens.dangerText,
              ),
            ),
        ],
      ),
    );
  }
}

class _PathFieldRow extends StatelessWidget {
  const _PathFieldRow({
    required this.label,
    required this.subtitle,
    required this.path,
    required this.actions,
  });

  final String label;
  final String subtitle;
  final String? path;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final trimmed = path?.trim() ?? '';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Tokens.bg.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(Tokens.radiusSm),
        border: Border.all(color: Tokens.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: Tokens.body(
              size: 13.5,
              weight: FontWeight.w600,
              color: Tokens.text,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: Tokens.body(size: 12, color: Tokens.muted, height: 1.35),
          ),
          const SizedBox(height: 6),
          Text(
            trimmed.isEmpty ? 'Not set' : trimmed,
            style: Tokens.mono(
              size: 12,
              color: trimmed.isEmpty ? Tokens.muted : Tokens.text,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 6, children: actions),
        ],
      ),
    );
  }
}

class _ReadinessBanner extends StatelessWidget {
  const _ReadinessBanner({required this.summary});

  final AdapterReadinessSummary summary;

  @override
  Widget build(BuildContext context) {
    final accent = summary.ready ? Tokens.ok : Tokens.warn;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(Tokens.radiusSm),
        border: Border.all(color: accent.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                summary.ready ? Symbols.checkCircle : Symbols.info,
                size: 16,
                color: accent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  summary.headline,
                  style: Tokens.body(
                    size: 13.5,
                    weight: FontWeight.w600,
                    color: accent,
                  ),
                ),
              ),
            ],
          ),
          for (final detail in summary.details) ...[
            const SizedBox(height: 4),
            Text(
              detail,
              style: Tokens.body(size: 12.5, color: Tokens.text, height: 1.4),
            ),
          ],
          if (summary.experimentalNotice != null) ...[
            const SizedBox(height: 4),
            Text(
              summary.experimentalNotice!,
              style: Tokens.body(size: 12.5, color: Tokens.warn, height: 1.4),
            ),
          ],
        ],
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(Tokens.radiusBadge),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: Tokens.body(
          size: 11.5,
          weight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

class _ActionChip extends StatelessWidget {
  const _ActionChip({
    super.key,
    required this.label,
    this.icon,
    this.primary = false,
    required this.onTap,
  });

  final String label;
  final IconData? icon;
  final bool primary;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final disabled = onTap == null;
    final bg = primary
        ? Tokens.accent.withValues(alpha: disabled ? 0.3 : 0.85)
        : Tokens.chipActiveBg;
    final border = primary
        ? Tokens.accentHi.withValues(alpha: disabled ? 0.3 : 0.7)
        : Tokens.lineStrong;
    final fg = primary
        ? Colors.white.withValues(alpha: disabled ? 0.6 : 1)
        : Tokens.text.withValues(alpha: disabled ? 0.5 : 1);

    return Semantics(
      button: true,
      enabled: !disabled,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(Tokens.radiusSm),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(Tokens.radiusSm),
            border: Border.all(color: border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 15, color: fg),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                style: Tokens.body(
                  size: 12.5,
                  weight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
