// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../state/save_sync.dart';

/// The picture saved with a snapshot, or [fallback] when it has none.
class SnapshotStill extends StatefulWidget {
  const SnapshotStill({
    super.key,
    required this.saves,
    required this.gameId,
    required this.slot,
    required this.fallback,
  });

  final SaveSyncProvider saves;
  final String gameId;
  final String slot;
  final Widget fallback;

  @override
  State<SnapshotStill> createState() => _SnapshotStillState();
}

class _SnapshotStillState extends State<SnapshotStill> {
  ui.Image? _still;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final png = await widget.saves.thumbnail(widget.gameId, widget.slot);
      if (png == null || png.isEmpty) return;
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() => _still = frame.image);
    } catch (_) {
      // An unreadable picture: the fallback stays.
    }
  }

  @override
  void dispose() {
    _still?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = _still;
    if (still == null) return widget.fallback;
    return RawImage(
      key: ValueKey('snapshot-still-${widget.slot}'),
      image: still,
      fit: BoxFit.cover,
    );
  }
}
