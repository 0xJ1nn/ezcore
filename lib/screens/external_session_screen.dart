// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../adapters/adapters.dart';
import '../emu/external_session_backend.dart';
import '../models/game_entry.dart';
import '../theme/symbols.dart';
import '../theme/tokens.dart';

/// Active supervised session route for a user-supplied external emulator.
///
/// Launches the game through [ExternalSessionBackend], displays calm session
/// status while the external window runs, classifies unexpected exits, and
/// returns smoothly to the library when the session ends.
class ExternalSessionScreen extends StatefulWidget {
  const ExternalSessionScreen({
    super.key,
    required this.game,
    required this.adapter,
    required this.platform,
    required this.request,
    required this.manager,
  });

  final GameEntry game;
  final AdapterDescriptor adapter;
  final AdapterPlatform platform;
  final LaunchRequest request;
  final ExternalAdapterManager manager;

  @override
  State<ExternalSessionScreen> createState() => _ExternalSessionScreenState();
}

class _ExternalSessionScreenState extends State<ExternalSessionScreen> {
  late final ExternalSessionBackend _backend = ExternalSessionBackend(
    manager: widget.manager,
  );

  bool _starting = true;
  bool _closing = false;
  AdapterExit? _unexpectedExit;
  String? _launchError;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      await _backend.open(
        adapterId: widget.adapter.id,
        platform: widget.platform,
        request: widget.request,
      );
      if (!mounted) return;
      setState(() => _starting = false);
      final exit = await _backend.waitForExit();
      if (!mounted) return;
      if (exit.outcome == SessionOutcome.clean) {
        Navigator.of(context).pop();
        return;
      }
      setState(() => _unexpectedExit = exit);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _starting = false;
        _launchError = e.toString();
      });
    }
  }

  Future<void> _stopSession() async {
    if (_closing || !_backend.isActive) return;
    setState(() => _closing = true);
    try {
      await _backend.close();
    } catch (_) {
      // Exit handling in [_start] surfaces any unexpected termination.
    }
  }

  @override
  Widget build(BuildContext context) {
    final exit = _unexpectedExit;
    final error = _launchError;

    return PopScope(
      canPop: exit != null || error != null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _backend.isActive) {
          unawaited(_stopSession());
        }
      },
      child: Scaffold(
        backgroundColor: Tokens.bg,
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Container(
              margin: const EdgeInsets.all(24),
              padding: const EdgeInsets.all(28),
              decoration: BoxDecoration(
                color: Tokens.panel,
                borderRadius: BorderRadius.circular(Tokens.radiusDialog),
                border: Border.all(color: Tokens.lineStrong),
              ),
              child: exit != null
                  ? _UnexpectedExitView(
                      gameTitle: widget.game.title,
                      exit: exit,
                      onReturn: () => Navigator.of(context).pop(),
                    )
                  : error != null
                  ? _LaunchFailureView(
                      gameTitle: widget.game.title,
                      error: error,
                      onReturn: () => Navigator.of(context).pop(),
                    )
                  : _RunningView(
                      gameTitle: widget.game.title,
                      adapterName: widget.adapter.name,
                      starting: _starting,
                      closing: _closing,
                      onStop: _stopSession,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RunningView extends StatelessWidget {
  const _RunningView({
    required this.gameTitle,
    required this.adapterName,
    required this.starting,
    required this.closing,
    required this.onStop,
  });

  final String gameTitle;
  final String adapterName;
  final bool starting;
  final bool closing;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Align(
          alignment: Alignment.centerLeft,
          child: Icon(Symbols.openWith, size: 28, color: Tokens.iconBlue),
        ),
        const SizedBox(height: 14),
        Text(
          gameTitle,
          style: Tokens.display(size: 24, weight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Text(
          starting
              ? 'Starting $adapterName…'
              : closing
              ? 'Stopping $adapterName…'
              : 'Running in $adapterName. Close the external window to return '
                    'to ezCORE.',
          style: Tokens.body(size: 14, color: Tokens.muted, height: 1.5),
        ),
        const SizedBox(height: 24),
        FilledButton(
          onPressed: starting || closing ? null : onStop,
          style: FilledButton.styleFrom(
            backgroundColor: Tokens.accent,
            foregroundColor: Colors.white,
            minimumSize: const Size.fromHeight(48),
          ),
          child: Text(closing ? 'Stopping…' : 'Stop session'),
        ),
      ],
    );
  }
}

class _UnexpectedExitView extends StatelessWidget {
  const _UnexpectedExitView({
    required this.gameTitle,
    required this.exit,
    required this.onReturn,
  });

  final String gameTitle;
  final AdapterExit exit;
  final VoidCallback onReturn;

  @override
  Widget build(BuildContext context) {
    final message = ExternalSessionEndedException(
      exit.classification,
      stderrTail: exit.stderrTail,
    ).toString();

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Align(
          alignment: Alignment.centerLeft,
          child: Icon(Symbols.error, size: 28, color: Tokens.warn),
        ),
        const SizedBox(height: 14),
        Text(
          '$gameTitle stopped unexpectedly',
          style: Tokens.display(size: 22, weight: FontWeight.w600),
        ),
        const SizedBox(height: 10),
        Text(
          message,
          style: Tokens.body(size: 14, color: Tokens.muted, height: 1.5),
        ),
        const SizedBox(height: 24),
        FilledButton(
          onPressed: onReturn,
          style: FilledButton.styleFrom(
            backgroundColor: Tokens.accent,
            foregroundColor: Colors.white,
            minimumSize: const Size.fromHeight(48),
          ),
          child: const Text('Back to library'),
        ),
      ],
    );
  }
}

class _LaunchFailureView extends StatelessWidget {
  const _LaunchFailureView({
    required this.gameTitle,
    required this.error,
    required this.onReturn,
  });

  final String gameTitle;
  final String error;
  final VoidCallback onReturn;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Align(
          alignment: Alignment.centerLeft,
          child: Icon(Symbols.error, size: 28, color: Tokens.dangerText),
        ),
        const SizedBox(height: 14),
        Text(
          'Could not start $gameTitle',
          style: Tokens.display(size: 22, weight: FontWeight.w600),
        ),
        const SizedBox(height: 10),
        Text(
          error,
          style: Tokens.body(size: 14, color: Tokens.muted, height: 1.5),
        ),
        const SizedBox(height: 24),
        FilledButton(
          onPressed: onReturn,
          style: FilledButton.styleFrom(
            backgroundColor: Tokens.accent,
            foregroundColor: Colors.white,
            minimumSize: const Size.fromHeight(48),
          ),
          child: const Text('Back to library'),
        ),
      ],
    );
  }
}
