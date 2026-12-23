// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../cores/cheat_code_builder.dart';
import '../models/memory_region.dart';
import '../services/memory_search.dart';
import '../theme/symbols.dart';
import '../theme/tokens.dart';
import '../widgets/tv_text.dart';
import '../widgets/orbit_widgets.dart';

/// What the cheat search needs from the running player.
///
/// The search reads memory between frames, so it pauses the session first and
/// lets the player resume from the panel: a value only changes while the game
/// runs, and that is exactly what "changed" and "unchanged" compare.
class MemorySearchHost {
  const MemorySearchHost({
    required this.capture,
    required this.setPaused,
    required this.isPaused,
  });

  /// A snapshot of the core's writable memory maps. Null when the session
  /// cannot read them (crash containment runs the core in another process).
  final Future<List<MemoryRegion>?> Function() capture;

  final Future<void> Function(bool paused) setPaused;
  final bool Function() isPaused;
}

/// Cheat search: find the address a visible value lives at, then keep or
/// narrow it until one address is left and save a code for it.
class MemorySearchScreen extends StatefulWidget {
  const MemorySearchScreen({
    super.key,
    required this.host,
    required this.gameTitle,
    required this.families,
    required this.onSave,
  });

  final MemorySearchHost host;
  final String gameTitle;

  /// Cheat families the running core declares, used to build a code for a
  /// found address.
  final List<String> families;

  /// Saves a built code as a cheat for this game and applies it.
  final Future<void> Function(String code, String label) onSave;

  @override
  State<MemorySearchScreen> createState() => _MemorySearchScreenState();
}

class _MemorySearchScreenState extends State<MemorySearchScreen> {
  final _session = MemorySearchSession();
  final _value = TextEditingController();
  MemoryWidth _width = MemoryWidth.dword;
  MemoryComparison _comparison = MemoryComparison.equal;
  bool _busy = false;
  String _message = 'Pause, scan for a value you can see, then narrow it down.';

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  bool get _paused => widget.host.isPaused();

  Future<void> _scan() async {
    if (_busy) return;
    if (!_comparison.needsValue && !_session.hasBaseline) {
      setState(() {
        _message =
            'Scan once with a value first (equal, greater or less), then '
            'compare changes with the next scan.';
      });
      return;
    }
    final text = _value.text.trim();
    int? typed;
    if (_comparison.needsValue) {
      typed = int.tryParse(
        text.toLowerCase().replaceFirst('0x', ''),
        radix: 16,
      );
      if (typed == null) {
        setState(() => _message = 'Enter the value in hex, for example 63.');
        return;
      }
    }
    setState(() {
      _busy = true;
      _message = 'Reading memory…';
    });
    try {
      if (!_paused) await widget.host.setPaused(true);
      final snapshot = await widget.host.capture();
      if (!mounted) return;
      if (snapshot == null) {
        setState(() {
          _message =
              'Crash protection runs this game in its own process, so its '
              'memory cannot be read here. Turn it off in Settings, then '
              'search again.';
        });
        return;
      }
      if (snapshot.isEmpty) {
        setState(() {
          _message =
              'This core publishes no memory map, so there is no address '
              'space to search.';
        });
        return;
      }
      final matches = _session.scan(
        snapshot,
        width: _width,
        comparison: _comparison,
        value: typed,
      );
      setState(() {
        _message = matches.isEmpty
            ? 'No matches. Reset the search and try another value.'
            : '${matches.length} match${matches.length == 1 ? '' : 'es'}'
                  '${_session.truncated ? ' (stopped at the limit: narrow it down)' : ''}.';
      });
    } on ArgumentError {
      // A comparison that cannot be answered (no value, no earlier scan) is
      // already refused above; this keeps a future caller honest.
      if (mounted) {
        setState(() => _message = 'That comparison needs an earlier scan.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _togglePause() async {
    final next = !_paused;
    await widget.host.setPaused(next);
    if (!mounted) return;
    setState(() {
      _message = next
          ? 'Paused. Scan again to compare.'
          : 'Playing. Change the value in the game, then pause and scan again.';
    });
  }

  Future<void> _save(MemoryMatch match) async {
    final family = buildableFamilyFor(widget.families);
    if (family == null) {
      setState(() {
        _message =
            'This core uses an encrypted cheat format, so the address and '
            'value are shown for you to write the code yourself.';
      });
      return;
    }
    final code = buildCheatCode(
      family: family,
      address: match.address,
      value: match.value,
      width: _width,
    );
    if (code == null) {
      setState(() {
        _message =
            'A $family code cannot write ${_width.label} values. Search '
            'another width and save that match.';
      });
      return;
    }
    await widget.onSave(code, 'Found at ${_hex(match.address, 8)}');
    if (mounted) orbitToast(context, 'Cheat added and applied');
  }

  @override
  Widget build(BuildContext context) {
    final matches = _session.matches;
    return TvTextFloor(
      child: Scaffold(
        backgroundColor: Tokens.bg,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
            // At a large text size the controls alone can fill a short window,
            // so the body scrolls rather than overflowing; the result list
            // keeps its own scroll inside that.
            child: CustomScrollView(
              slivers: [
                SliverToBoxAdapter(child: _toolbar(matches)),
                if (matches.isNotEmpty)
                  SliverList.builder(
                    key: const Key('memory-results'),
                    itemCount: matches.length,
                    itemBuilder: (context, index) {
                      final match = matches[index];
                      return ListTile(
                        dense: true,
                        key: Key('memory-result-${match.address}'),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 4,
                        ),
                        title: Text(
                          '0x${_hex(match.address, 8)}',
                          style: Tokens.mono(size: 13),
                        ),
                        subtitle: Text(
                          '${match.region} · ${_hex(match.value, _width.bytes * 2)}',
                          style: Tokens.body(size: 12, color: Tokens.muted),
                        ),
                        trailing: IconButton(
                          key: Key('memory-add-${match.address}'),
                          tooltip: 'Save as cheat',
                          icon: const Icon(
                            Symbols.addCircle,
                            color: Tokens.accent,
                          ),
                          onPressed: () => _save(match),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _toolbar(List matches) {
    final narrow =
        MediaQuery.sizeOf(context).width <
        520 * MediaQuery.textScalerOf(context).scale(1);
    final pause = _CheatSearchButton(
      key: const Key('memory-pause'),
      label: _paused ? 'Resume game' : 'Pause game',
      icon: _paused ? Symbols.playArrow : Symbols.pause,
      onPressed: _busy ? null : _togglePause,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              key: const Key('memory-back'),
              onPressed: () => Navigator.of(context).maybePop(),
              icon: const Icon(Symbols.arrowBack, color: Tokens.text),
              tooltip: 'Back',
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Cheat search',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Tokens.display(size: 22, ls: -0.6),
                  ),
                  Text(
                    widget.gameTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Tokens.body(size: 12, color: Tokens.muted),
                  ),
                ],
              ),
            ),
            if (!narrow) pause,
          ],
        ),
        if (narrow) ...[const SizedBox(height: 8), pause],
        const SizedBox(height: 12),
        // The controls wrap in any order; at a narrow width or a large text
        // size each one keeps its own line instead of overflowing.
        Wrap(
          spacing: 10,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OrbitSelect<MemoryWidth>(
              value: _width,
              options: MemoryWidth.values,
              labels: {for (final w in MemoryWidth.values) w: w.label},
              onChanged: (v) {
                if (v != null) setState(() => _width = v);
              },
            ),
            OrbitSelect<MemoryComparison>(
              value: _comparison,
              options: MemoryComparison.values,
              labels: {for (final c in MemoryComparison.values) c: c.label},
              onChanged: (v) {
                if (v != null) setState(() => _comparison = v);
              },
            ),
            SizedBox(
              // Grows with the text size so the hint always fits.
              width: math.max(
                160,
                160 * MediaQuery.textScalerOf(context).scale(1),
              ),
              child: TextField(
                key: const Key('memory-value'),
                controller: _value,
                style: Tokens.mono(size: 13),
                decoration: const InputDecoration(
                  hintText: 'Value (hex)',
                  isDense: true,
                  // The field's box is 45 px with isDense; the minimum
                  // keeps it a 48 px touch target.
                  constraints: BoxConstraints(minHeight: 48),
                ),
              ),
            ),
            _CheatSearchButton(
              key: const Key('memory-scan'),
              label: 'Scan',
              icon: Symbols.search,
              primary: true,
              onPressed: _busy ? null : _scan,
            ),
            _CheatSearchButton(
              label: 'Reset search',
              icon: Symbols.cancel,
              onPressed: _busy
                  ? null
                  : () {
                      _session.clear();
                      setState(
                        () => _message =
                            'Search reset. Scan for a value you can see.',
                      );
                    },
            ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          _message,
          key: const Key('memory-message'),
          style: Tokens.body(size: 12, color: Tokens.muted, height: 1.5),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

String _hex(int value, int digits) =>
    value.toRadixString(16).toUpperCase().padLeft(digits, '0');

class _CheatSearchButton extends StatelessWidget {
  const _CheatSearchButton({
    super.key,
    required this.label,
    required this.icon,
    this.primary = false,
    this.onPressed,
  });

  final String label;
  final IconData icon;
  final bool primary;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    if (primary) {
      return OrbitPrimary(
        label: label,
        icon: icon,
        onPressed: onPressed,
        minHeight: 48,
      );
    }
    return TextButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 18, color: Tokens.text),
      label: Text(label, style: Tokens.body(size: 13)),
      style: TextButton.styleFrom(
        foregroundColor: Tokens.text,
        backgroundColor: Tokens.panel,
        minimumSize: const Size(48, 48),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Tokens.radiusSm),
          side: const BorderSide(color: Tokens.line),
        ),
      ),
    );
  }
}
