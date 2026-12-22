// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/core_manifest.dart';
import '../services/bios_check.dart';
import '../services/bios_installer.dart';
import '../services/local_data_dir.dart';
import '../services/system_labels.dart';
import '../state/app_state.dart';
import '../theme/symbols.dart';
import '../theme/tokens.dart';
import '../widgets/orbit_dialog.dart';
import '../widgets/orbit_widgets.dart';

/// The one BIOS screen: every system that needs a BIOS or firmware file, each
/// file with its state, the folder it goes in, and a way to add it.
///
/// Reached from Settings and from a launch that a missing file stopped. The
/// behaviour is the same on all five targets: the file is checked, then copied
/// into the app's own system folder under the name the core looks for. On iOS
/// and Android the file comes from the system file picker.
class BiosScreen extends StatefulWidget {
  const BiosScreen({
    super.key,
    required this.state,
    this.focusCoreId,
    this.initialDir,
    this.picker,
  });

  final AppState state;

  /// A core to scroll to and highlight (the one a launch was blocked on).
  final String? focusCoreId;

  /// Overrides the system folder (tests use a temp directory).
  final LocalDataDirProvider? initialDir;

  /// Opens one file; tests replace the platform picker.
  final Future<XFile?> Function()? picker;

  @override
  State<BiosScreen> createState() => _BiosScreenState();
}

class _BiosScreenState extends State<BiosScreen> {
  late final LocalDataDirProvider _dirs =
      widget.initialDir ?? PlatformLocalDataDirProvider();
  final _scroll = ScrollController();
  Map<String, BiosReport> _reports = const {};
  bool _loading = true;

  /// The last refusal, shown under the rows until it is answered.
  String? _pending;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Every core that declares system files or legacy BIOS names, checked.
  Future<void> _reload() async {
    final cores = widget.state.registry.catalog
        .where((m) => m.systemFiles.isNotEmpty || m.biosFiles.isNotEmpty)
        .toList();
    final check = BiosCheck(dirs: _dirs);
    final reports = <String, BiosReport>{};
    for (final core in cores) {
      reports[core.id] = await check.check(core);
    }
    if (!mounted) return;
    setState(() {
      _reports = reports;
      _loading = false;
    });
  }

  BiosReport? get _focused => _reports[widget.focusCoreId];

  @override
  Widget build(BuildContext context) {
    final ids = _reports.keys.toList();
    return Scaffold(
      backgroundColor: Tokens.bg,
      appBar: AppBar(
        backgroundColor: Tokens.bg,
        foregroundColor: Tokens.text,
        title: const Text('BIOS and firmware'),
        actions: [
          IconButton(
            tooltip: 'Check again',
            icon: const Icon(Symbols.refresh),
            onPressed: _loading ? null : _reload,
          ),
        ],
      ),
      body: SafeArea(
        child: _loading
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(48),
                  child: Text(
                    'Checking your files…',
                    style: Tokens.body(size: 13, color: Tokens.muted),
                  ),
                ),
              )
            : ids.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(48),
                  child: Text(
                    'No installed core needs a BIOS or firmware file.',
                    style: Tokens.body(size: 13, color: Tokens.muted),
                    textAlign: TextAlign.center,
                  ),
                ),
              )
            : ListView(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
                children: [
                  Text(
                    'Some cores need a BIOS or firmware file from a console '
                    'you own. ezCORE ships none and never downloads them. '
                    'Files stay on this device.',
                    style: Tokens.body(size: 13, color: Tokens.muted, height: 1.5),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '${_dirs.localDataDirPath()}/system',
                    key: const Key('bios-system-dir'),
                    style: Tokens.body(size: 12, color: Tokens.muted),
                  ),
                  const SizedBox(height: 16),
                  if (_pending != null)
                    Container(
                      key: const Key('bios-pending'),
                      margin: const EdgeInsets.only(bottom: 16),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Tokens.panel,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Tokens.warn),
                      ),
                      child: Text(
                        _pending!,
                        style: Tokens.body(size: 12, color: Tokens.warn),
                      ),
                    ),
                  for (final id in ids)
                    _coreCard(_reports[id]!, focused: id == widget.focusCoreId),
                ],
              ),
      ),
    );
  }

  Widget _coreCard(BiosReport report, {required bool focused}) {
    return Container(
      key: Key('bios-core-${report.coreId}'),
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      decoration: BoxDecoration(
        color: Tokens.panel,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: focused ? Tokens.warn : const Color(0x1ADDE6F4),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Symbols.memory, size: 18, color: focused ? Tokens.warn : Tokens.text),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  report.coreName.isEmpty ? report.coreId : report.coreName,
                  style: Tokens.body(size: 16, weight: FontWeight.w600, color: Tokens.text),
                ),
              ),
              Text(
                report.satisfied ? 'Ready' : 'Needs a file',
                style: Tokens.body(
                  size: 12,
                  color: report.satisfied ? Tokens.ok : Tokens.warn,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (final file in report.files)
            _fileRow(report, file),
        ],
      ),
    );
  }

  Widget _fileRow(BiosReport report, SystemFileReport entry) {
    final file = entry.file;
    final status = entry.status;
    final (label, color) = switch (status) {
      SystemFileStatus.found => ('Found', Tokens.ok),
      SystemFileStatus.missing => (
        entry.required || report.coreRequires
            ? 'Missing'
            : 'Missing (optional)',
        entry.required || report.coreRequires ? Tokens.warn : Tokens.muted,
      ),
      SystemFileStatus.wrongChecksum => ('Wrong checksum', Tokens.warn),
    };
    final system = file.system.isEmpty ? '' : ' · ${systemLabel(file.system)}';
    final folder = '${report.systemDir}/${file.path}';
    return Padding(
      key: Key('bios-row-${report.coreId}-${file.path}'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  file.path + system,
                  style: Tokens.body(size: 13, weight: FontWeight.w600, color: Tokens.text),
                ),
              ),
              Text(label, style: Tokens.body(size: 12, color: color)),
            ],
          ),
          if (file.note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                file.note,
                style: Tokens.body(size: 12, color: Tokens.muted, height: 1.4),
              ),
            ),
          if (status != SystemFileStatus.found)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                file.hasChecksum
                    ? 'Expected: ${biosExpectedLine(file)}'
                    : 'No published checksum; any file with this name is accepted',
                style: Tokens.body(size: 11, color: Tokens.muted),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: SelectableText(
              folder,
              style: Tokens.body(size: 11, color: Tokens.muted),
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              _SmallButton(
                label: 'Add file',
                icon: Symbols.uploadFile,
                onTap: () => _add(report, file),
              ),
              _SmallButton(
                label: 'Copy folder',
                icon: Symbols.folderOpen,
                onTap: () => _copyFolder(report.systemDir),
              ),
              if (status != SystemFileStatus.missing)
                _SmallButton(
                  label: 'Open folder',
                  icon: Symbols.folderOpen,
                  onTap: () => _openFolder(report.systemDir),
                ),
            ],
          ),
          const Divider(height: 20, color: Color(0x14DDE6F4)),
        ],
      ),
    );
  }

  Future<void> _copyFolder(String dir) async {
    await Clipboard.setData(ClipboardData(text: dir));
    if (mounted) orbitToast(context, 'Folder path copied');
  }

  /// Opens the system folder in the desktop file manager. Phones have no
  /// reachable folder, so the button is only offered on desktop.
  Future<void> _openFolder(String dir) async {
    if (Platform.isAndroid || Platform.isIOS) return;
    try {
      await Directory(dir).create(recursive: true);
      if (Platform.isMacOS) {
        await Process.start('open', [dir]);
      } else if (Platform.isWindows) {
        await Process.start('explorer', [dir]);
      } else {
        await Process.start('xdg-open', [dir]);
      }
    } catch (_) {
      if (mounted) orbitToast(context, 'Could not open the folder');
    }
  }

  Future<XFile?> _pick() async {
    if (widget.picker != null) return widget.picker!();
    try {
      return await openFile();
    } on Object {
      return null;
    }
  }

  Future<void> _add(BiosReport report, SystemFile file) async {
    final picked = await _pick();
    if (picked == null || !mounted) return;
    final installer = BiosInstaller(dirs: _dirs);
    var result = await installer.install(picked.path, file);
    if (!mounted) return;
    if (result.outcome == BiosInstallOutcome.wrongChecksum) {
      setState(() {
        _pending = result.message;
      });
      final ok = await showOrbitConfirmDialog(
        context,
        title: 'This file may not work',
        body:
            '${result.message}\n\nAdd it anyway as ${file.path}?',
        confirmLabel: 'Add anyway',
        cancelLabel: 'Cancel',
        danger: true,
      );
      if (!mounted) return;
      setState(() {
        _pending = null;
      });
      if (ok != true) return;
      result = await installer.install(picked.path, file, confirm: true);
      if (!mounted) return;
    }
    // Only a write is announced; a refusal is already on screen as the
    // confirm dialog or the row's own state.
    if (result.installed) {
      orbitToast(
        context,
        file.hasChecksum
            ? 'Added ${file.path} · checksum matches'
            : 'Added ${file.path}',
      );
    }
    await _reload();
    if (mounted && _focused != null) {
      final index = _reports.keys.toList().indexOf(widget.focusCoreId!);
      if (index > 0 && _scroll.hasClients) {
        await _scroll.animateTo(
          (index * 220).toDouble(),
          duration: Tokens.baseDur,
          curve: Tokens.ease,
        );
      }
    }
  }
}

class _SmallButton extends StatelessWidget {
  const _SmallButton({required this.label, required this.icon, required this.onTap});

  final String label;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: onTap,
    icon: Icon(icon, size: 15, color: Tokens.text),
    label: Text(label, style: Tokens.body(size: 12, color: Tokens.text)),
    style: TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      minimumSize: Size.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
  );
}
