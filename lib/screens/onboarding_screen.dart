// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../brand/brand_mark.dart';
import '../cores/core_registry.dart';
import '../models/core_manifest.dart';
import '../services/core_downloader.dart';
import '../services/gamepad.dart';
import '../state/app_state.dart';
import '../theme/symbols.dart';
import '../theme/tokens.dart';
import '../widgets/collection_view.dart' show libraryViewKey;
import '../widgets/disc_path.dart';
import '../widgets/hardware_art.dart';
import '../widgets/library_header.dart' show LibraryLook;
import '../widgets/onboarding_look_picker.dart';
import '../widgets/tv_text.dart';
import 'core_manager_screen.dart' show coreTitle, groupCoresBySystem;
import 'import_screen.dart';

/// A five-step first run for a new library: the mark, the controller, the
/// collection look, systems to set up (installing chosen cores), and the games
/// folder.
///
/// First run sits outside the shell, so it has no top bar or navigation bar;
/// the planet limb and the step dots are the only chrome. It appears once,
/// while the library is empty and the person has not finished or dismissed
/// it. Answering the last step saves [completeKey], so a later empty library
/// opens straight into the normal Library.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({
    super.key,
    required this.state,
    this.initialStep = 0,
  });

  /// Persisted setting that records a finished first run.
  static const completeKey = 'onboardingComplete';

  /// First run is due when there are no games yet and it was never finished.
  static bool shouldShow(AppState state) =>
      state.games.isEmpty && state.settings[completeKey] != true;

  final AppState state;

  /// Step to open on. Production starts at the mark; previews of later steps
  /// can open directly at one.
  final int initialStep;

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  static const _stepCount = 5;

  late int _step;
  late LibraryLook _look;

  /// Cores selected by the user to install during step 3.
  final Set<String> _selectedCoreIds = {};

  /// Core currently being installed or downloaded during step 3.
  String? _installingCoreId;

  /// Whether a batch install is in progress on step 3.
  bool _installing = false;

  /// Plain-language failure message per core from the last install attempt.
  final Map<String, String> _coreErrors = {};

  @override
  void initState() {
    super.initState();
    _step = widget.initialStep.clamp(0, _stepCount - 1).toInt();
    _look = LibraryLook.fromSetting(widget.state.settings[libraryViewKey]);
  }

  List<CoreManifest> get _setupCores {
    final groups = groupCoresBySystem(widget.state.availableCatalog);
    return [for (final g in groups) ...g.cores];
  }

  List<CoreManifest> get _pendingSelection => [
    for (final m in _setupCores)
      if (_selectedCoreIds.contains(m.id) &&
          !widget.state.registry.isInstalled(m.id))
        m,
  ];

  void _goTo(int step) {
    if (!mounted) return;
    setState(() => _step = step.clamp(0, _stepCount - 1));
  }

  void _toggleCore(CoreManifest m) {
    if (_installing || widget.state.registry.isInstalled(m.id)) return;
    setState(() {
      _coreErrors.remove(m.id);
      if (!_selectedCoreIds.add(m.id)) {
        _selectedCoreIds.remove(m.id);
      }
    });
  }

  Future<void> _installSelectedCores() async {
    if (_installing) return;
    final targets = _pendingSelection;
    if (targets.isEmpty) {
      _goTo(4);
      return;
    }
    setState(() {
      _installing = true;
      for (final m in targets) {
        _coreErrors.remove(m.id);
      }
    });
    var anyFailed = false;
    for (final m in targets) {
      if (!mounted) return;
      setState(() => _installingCoreId = m.id);
      try {
        await widget.state.addCore(m);
        if (!mounted) return;
        setState(() {
          _selectedCoreIds.remove(m.id);
        });
      } catch (e) {
        anyFailed = true;
        if (!mounted) return;
        final message = e is CoreDownloadException
            ? e.failure.sentence
            : e.toString().replaceFirst('StateError: ', '');
        setState(() {
          _coreErrors[m.id] = message;
        });
      }
    }
    if (!mounted) return;
    setState(() {
      _installing = false;
      _installingCoreId = null;
    });
    if (!anyFailed) {
      _goTo(4);
    }
  }

  Future<void> _continue() async {
    if (_step < 2) {
      _goTo(_step + 1);
      return;
    }
    if (_step == 2) {
      await widget.state.setSetting(libraryViewKey, _look.value);
      if (!mounted) return;
      _goTo(3);
      return;
    }
    if (_step == 3) {
      if (_pendingSelection.isNotEmpty) {
        await _installSelectedCores();
      } else {
        _goTo(4);
      }
    }
  }

  /// "Not now" leaves the empty library on screen and finishes first run.
  Future<void> _notNow() async {
    await widget.state.setSetting(OnboardingScreen.completeKey, true);
  }

  /// "Choose a folder" opens Import. First run counts as answered even if the
  /// person backs out of the importer. Push first: saving the answer rebuilds
  /// the app underneath and unmounts this context.
  void _chooseFolder() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImportScreen(state: widget.state),
      ),
    );
    unawaited(widget.state.setSetting(OnboardingScreen.completeKey, true));
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= Tokens.bpCompact;
    final motion =
        widget.state.settings['motion'] != false &&
        !MediaQuery.disableAnimationsOf(context);

    if (wide) {
      return TvTextFloor(
        child: Scaffold(
          backgroundColor: Tokens.bg,
          body: Stack(
            fit: StackFit.expand,
            children: [
              const RepaintBoundary(
                child: CustomPaint(painter: _FirstRunBackdrop()),
              ),
              LayoutBuilder(
                builder: (context, constraints) => SingleChildScrollView(
                  padding: const EdgeInsets.only(bottom: 104),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: math.max(0, constraints.maxHeight - 104),
                    ),
                    child: Center(child: _centredContent(true, motion)),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 64,
                child: Center(
                  child: _StepDots(index: _step, count: _stepCount),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return TvTextFloor(
      child: Scaffold(
        backgroundColor: Tokens.bg,
        body: Stack(
          fit: StackFit.expand,
          children: [
            const RepaintBoundary(
              child: CustomPaint(painter: _FirstRunBackdrop()),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _content(false, motion)),
                _phoneFooter(),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _content(bool wide, bool motion) {
    if (_step == 2 && !wide) {
      final footer = _footerHeight(context);
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(16, 82, 16, footer + 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Pick a look for your library',
                    style: _titleStyle(false),
                  ),
                  const SizedBox(height: 7),
                  Text(
                    'Switch any time in Settings or from the library header.',
                    style: _bodyStyle(false),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 9),
            OnboardingLookPicker(
              selected: _look,
              onSelected: (look) => setState(() => _look = look),
              phone: true,
            ),
          ],
        ),
      );
    }

    if (_step == 3 && !wide) {
      final footer = _footerHeight(context);
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(16, 64, 16, footer + 24),
        child: _systems(false),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(child: _centredContent(wide, motion)),
        ),
      ),
    );
  }

  Widget _centredContent(bool wide, bool motion) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: wide ? 1160 : 680),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: wide ? 32 : 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            switch (_step) {
              0 => _welcome(wide, motion),
              1 => _controller(wide),
              2 => _looks(wide),
              3 => _systems(wide),
              _ => _folder(wide),
            },
            if (wide) ...[const SizedBox(height: 44), _actions(wide: true)],
          ],
        ),
      ),
    );
  }

  Widget _welcome(bool wide, bool motion) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _SweepingMark(height: wide ? 176 : 120, motion: motion),
        SizedBox(height: wide ? 16 : 14),
        BrandWordmark(height: wide ? 46 : 34, color: Colors.white),
      ],
    );
  }

  Widget _controller(bool wide) {
    // Say only what is true: a pad that is connected gets its own name; with
    // none, list what does work instead of claiming a controller.
    final pad = GamepadService.shared.connectedPad;
    final title = pad == null || pad.isEmpty
        ? 'Ready when you are'
        : '$pad connected';
    final body = pad == null || pad.isEmpty
        ? 'Keys, mouse, touch and a controller all work in ezCORE, '
              'whenever you reach for one.'
        : 'Everything in ezCORE works from here. A mouse, keyboard or touch '
              'screen works too, whenever you reach for one.';
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 132,
          height: 132,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(
              radius: 0.62,
              colors: [
                Tokens.accent.withValues(alpha: 0.25),
                Tokens.accent.withValues(alpha: 0.08),
                Colors.transparent,
              ],
            ),
            border: Border.all(color: Tokens.accent.withValues(alpha: 0.4)),
            boxShadow: [
              BoxShadow(
                color: Tokens.accent.withValues(alpha: 0.16),
                blurRadius: 40,
                spreadRadius: 4,
              ),
            ],
          ),
          child: const Icon(
            Symbols.sportsEsports,
            size: 64,
            fill: 1,
            color: Tokens.text,
          ),
        ),
        SizedBox(height: wide ? 34 : 28),
        Text(title, textAlign: TextAlign.center, style: _titleStyle(wide)),
        SizedBox(height: wide ? 16 : 12),
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: wide ? 620 : 340),
          child: Text(
            body,
            textAlign: TextAlign.center,
            style: _bodyStyle(wide),
          ),
        ),
      ],
    );
  }

  Widget _looks(bool wide) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Pick a look for your library',
          textAlign: TextAlign.center,
          style: _titleStyle(wide),
        ),
        SizedBox(height: wide ? 28 : 8),
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: wide ? 640 : 342),
          child: Text(
            wide
                ? 'Same games, five ways to browse them. Switch any time '
                      'with the View button or in Settings.'
                : 'Switch any time in Settings or from the library header.',
            textAlign: TextAlign.center,
            style: _bodyStyle(wide),
          ),
        ),
        SizedBox(height: wide ? 28 : 20),
        OnboardingLookPicker(
          selected: _look,
          onSelected: (look) => setState(() => _look = look),
        ),
      ],
    );
  }

  Widget _systems(bool wide) {
    final cores = _setupCores;
    return ListenableBuilder(
      listenable: widget.state,
      builder: (context, _) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: wide
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        children: [
          Text(
            'Pick systems to set up',
            textAlign: wide ? TextAlign.center : TextAlign.start,
            style: _titleStyle(wide),
          ),
          SizedBox(height: wide ? 14 : 8),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: wide ? 680 : 360),
            child: Text(
              cores.isEmpty
                  ? 'You can install cores any time from Cores.'
                  : 'Choose the systems you play so their cores are ready '
                        'before you add games. You can change these any time '
                        'in Cores.',
              textAlign: wide ? TextAlign.center : TextAlign.start,
              style: _bodyStyle(wide),
            ),
          ),
          if (cores.isNotEmpty) ...[
            SizedBox(height: wide ? 24 : 16),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: wide ? 860 : 680),
              child: wide
                  ? Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      alignment: WrapAlignment.center,
                      children: [
                        for (final m in cores)
                          SizedBox(width: 274, child: _coreSetupTile(m)),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < cores.length; i++) ...[
                          if (i > 0) const SizedBox(height: 10),
                          _coreSetupTile(cores[i]),
                        ],
                      ],
                    ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _coreSetupTile(CoreManifest m) {
    final installed = widget.state.registry.isInstalled(m.id);
    final selected = _selectedCoreIds.contains(m.id);
    final busy = _installingCoreId == m.id;
    final error = _coreErrors[m.id];
    final downloads = widget.state.needsDownload(m);
    final ver = displayCoreVersion(m.version);
    final coreLine = ver.isEmpty ? m.name : '${m.name} $ver';
    final statusText = busy
        ? (downloads ? 'Downloading…' : 'Installing…')
        : installed
        ? 'Ready'
        : error ?? (downloads ? 'Download' : 'Included');
    final statusColor = busy
        ? Tokens.systemLabelFg
        : installed
        ? Tokens.ok
        : error != null
        ? Tokens.warn
        : downloads
        ? Tokens.systemLabelFg
        : Tokens.muted;
    final lit = selected || busy;

    return Semantics(
      button: !installed,
      selected: selected || installed,
      label: '${coreTitle(m)}, $coreLine. $statusText',
      child: GestureDetector(
        key: Key('onboarding-core-${m.id}'),
        onTap: installed || _installing ? null : () => _toggleCore(m),
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: Tokens.fastDur,
          curve: Tokens.ease,
          constraints: const BoxConstraints(minHeight: 68),
          clipBehavior: Clip.antiAlias,
          decoration:
              (lit ? Tokens.coreCardSelectedDecor : Tokens.coreCardDecor)
                  .copyWith(borderRadius: BorderRadius.circular(14)),
          child: Stack(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 14, 10),
                child: Row(
                  children: [
                    SizedBox.square(
                      dimension: 44,
                      child: CoreConsoleArt(
                        systems: m.systems,
                        radius: 8,
                        showLabel: false,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            coreTitle(m),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Tokens.body(
                              size: 15,
                              weight: FontWeight.w700,
                              color: Colors.white,
                              height: 1.15,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            coreLine,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Tokens.body(
                              size: 12.5,
                              color: Tokens.muted,
                              height: 1.1,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            statusText,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Tokens.body(
                              size: 12.5,
                              weight: FontWeight.w600,
                              color: statusColor,
                              height: 1.2,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    ExcludeSemantics(
                      child: busy
                          ? SizedBox.square(
                              dimension: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Tokens.systemLabelFg,
                              ),
                            )
                          : installed
                          ? const Icon(
                              Icons.check_circle,
                              size: 22,
                              color: Tokens.ok,
                            )
                          : selected
                          ? const Icon(
                              Icons.check_circle,
                              size: 22,
                              color: Tokens.accent,
                            )
                          : Icon(
                              Icons.radio_button_unchecked,
                              size: 22,
                              color: Tokens.muted.withValues(alpha: 0.6),
                            ),
                    ),
                  ],
                ),
              ),
              if (busy)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: LinearProgressIndicator(
                    minHeight: 3,
                    color: Tokens.accent,
                    backgroundColor: Tokens.systemLabelBg,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _folder(bool wide) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Where are your games?',
          textAlign: TextAlign.center,
          style: _titleStyle(wide),
        ),
        SizedBox(height: wide ? 16 : 12),
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: wide ? 640 : 340),
          child: Text(
            'Pick one folder and ezCORE keeps an eye on it. No account, '
            'no internet, nothing leaves this device.',
            textAlign: TextAlign.center,
            style: _bodyStyle(wide),
          ),
        ),
      ],
    );
  }

  /// How tall the phone footer is: the Continue button, its gap and the
  /// dots, measured with the current text size rather than guessed.
  static double _footerHeight(BuildContext context) {
    final text = MediaQuery.textScalerOf(context).scale(14);
    return (56 + text * 1.2) + 20 + 20 + 20;
  }

  Widget _phoneFooter() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _actions(wide: false),
          const SizedBox(height: 20),
          _StepDots(index: _step, count: _stepCount),
        ],
      ),
    );
  }

  Widget _actions({required bool wide}) {
    if (_step == 3) {
      final pending = _pendingSelection.length;
      final primaryLabel = _installing
          ? 'Installing…'
          : pending == 0
          ? 'Continue'
          : pending == 1
          ? 'Install 1 core'
          : 'Install $pending cores';
      if (pending > 0 || _coreErrors.isNotEmpty) {
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (wide)
              _FirstRunButton(
                label: primaryLabel,
                height: 58,
                autofocus: true,
                enabled: !_installing,
                onTap: _continue,
              )
            else
              Expanded(
                flex: 3,
                child: _FirstRunButton(
                  label: primaryLabel,
                  height: 56,
                  autofocus: true,
                  enabled: !_installing,
                  onTap: _continue,
                ),
              ),
            const SizedBox(width: 12),
            if (wide)
              _FirstRunButton(
                label: 'Skip',
                height: 58,
                primary: false,
                enabled: !_installing,
                onTap: () => _goTo(4),
              )
            else
              Expanded(
                flex: 2,
                child: _FirstRunButton(
                  label: 'Skip',
                  height: 56,
                  primary: false,
                  enabled: !_installing,
                  onTap: () => _goTo(4),
                ),
              ),
          ],
        );
      }
      return SizedBox(
        width: wide ? null : double.infinity,
        child: _FirstRunButton(
          label: primaryLabel,
          height: wide ? 58 : 56,
          autofocus: true,
          enabled: !_installing,
          onTap: _continue,
        ),
      );
    }

    final primaryLabel = switch (_step) {
      0 => 'Get started',
      1 || 2 => 'Continue',
      _ => 'Choose a folder',
    };
    if (_step == 4) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (wide)
            _FirstRunButton(
              label: primaryLabel,
              height: 58,
              autofocus: true,
              onTap: _chooseFolder,
            )
          else
            Expanded(
              flex: 3,
              child: _FirstRunButton(
                label: primaryLabel,
                height: 56,
                autofocus: true,
                onTap: _chooseFolder,
              ),
            ),
          const SizedBox(width: 12),
          if (wide)
            _FirstRunButton(
              label: 'Not now',
              height: 58,
              primary: false,
              onTap: _notNow,
            )
          else
            Expanded(
              flex: 2,
              child: _FirstRunButton(
                label: 'Not now',
                height: 56,
                primary: false,
                onTap: _notNow,
              ),
            ),
        ],
      );
    }
    return SizedBox(
      width: wide ? null : double.infinity,
      child: _FirstRunButton(
        label: primaryLabel,
        height: wide ? 58 : 56,
        autofocus: true,
        onTap: _continue,
      ),
    );
  }

  TextStyle _titleStyle(bool wide) {
    final size = wide ? 48.0 : 30.0;
    return Tokens.display(
      size: size,
      weight: FontWeight.w600,
      ls: -0.03 * size,
      height: 1.05,
      color: Colors.white,
    );
  }

  TextStyle _bodyStyle(bool wide) => Tokens.body(
    size: wide ? 18 : 15,
    color: Tokens.muted,
    height: wide ? 1.55 : 1.6,
  );
}

/// The primary and secondary actions at the foot of each first-run step.
class _FirstRunButton extends StatefulWidget {
  const _FirstRunButton({
    required this.label,
    required this.onTap,
    required this.height,
    this.primary = true,
    this.autofocus = false,
    this.enabled = true,
  });

  final String label;
  final VoidCallback onTap;
  final double height;
  final bool primary;
  final bool autofocus;
  final bool enabled;

  @override
  State<_FirstRunButton> createState() => _FirstRunButtonState();
}

class _FirstRunButtonState extends State<_FirstRunButton> {
  bool _hover = false;
  bool _focus = false;
  bool _pressed = false;

  OrbitButtonState get _state {
    if (!widget.enabled) return OrbitButtonState.rest;
    if (_pressed) return OrbitButtonState.pressed;
    if (_hover || _focus) return OrbitButtonState.hover;
    return OrbitButtonState.rest;
  }

  void _activate() {
    if (!widget.enabled) return;
    widget.onTap();
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return Semantics(
      button: true,
      enabled: widget.enabled,
      label: widget.label,
      child: Opacity(
        opacity: widget.enabled ? 1 : 0.45,
        child: FocusableActionDetector(
          enabled: widget.enabled,
          autofocus: widget.autofocus && widget.enabled,
          onShowFocusHighlight: (value) => setState(() => _focus = value),
          onShowHoverHighlight: (value) => setState(() => _hover = value),
          mouseCursor: widget.enabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                _activate();
                return null;
              },
            ),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: widget.enabled
                ? (_) => setState(() => _pressed = true)
                : null,
            onTapUp: widget.enabled
                ? (_) => setState(() => _pressed = false)
                : null,
            onTapCancel: () => setState(() => _pressed = false),
            onTap: _activate,
            child: AnimatedScale(
              scale: _pressed && !reduce ? Tokens.buttonPressScale : 1,
              duration: reduce ? Duration.zero : Tokens.instantDur,
              curve: Tokens.ease,
              child: AnimatedContainer(
                height: widget.height,
                duration: reduce ? Duration.zero : Tokens.fastDur,
                curve: Tokens.ease,
                padding: const EdgeInsets.symmetric(horizontal: 26),
                decoration: widget.primary
                    ? Tokens.primaryButton(state: _state)
                    : Tokens.secondaryButton(state: _state),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Transform.translate(
                        offset: const Offset(0, -2),
                        child: Text(
                          widget.label,
                          maxLines: 1,
                          textAlign: TextAlign.center,
                          overflow: TextOverflow.ellipsis,
                          style: Tokens.body(
                            size: 17,
                            weight: FontWeight.w600,
                            color: widget.primary ? Colors.white : Tokens.text,
                            height: null,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The five step dots. The current step is a 24 px pill; the rest are 6 px.
class _StepDots extends StatelessWidget {
  const _StepDots({required this.index, required this.count});

  final int index;
  final int count;

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return Semantics(
      label: 'Step ${index + 1} of $count',
      child: ExcludeSemantics(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const SizedBox(width: 2),
            for (var i = 0; i < count; i++)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: AnimatedContainer(
                  key: Key('step-dot-$i'),
                  duration: reduce ? Duration.zero : Tokens.ambientDur,
                  curve: Tokens.ease,
                  width: i == index ? 24 : 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: i == index ? Tokens.accent : const Color(0x33DDE6F4),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The brand mark with a light band travelling across it.
class _SweepingMark extends StatefulWidget {
  const _SweepingMark({required this.height, required this.motion});

  final double height;
  final bool motion;

  @override
  State<_SweepingMark> createState() => _SweepingMarkState();
}

class _SweepingMarkState extends State<_SweepingMark>
    with SingleTickerProviderStateMixin {
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2800),
  );

  @override
  void initState() {
    super.initState();
    if (widget.motion) _sweep.repeat();
  }

  @override
  void didUpdateWidget(_SweepingMark old) {
    super.didUpdateWidget(old);
    if (widget.motion == old.motion) return;
    if (widget.motion) {
      _sweep.repeat();
    } else {
      _sweep.stop();
      _sweep.value = 0;
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: widget.height,
      child: AnimatedBuilder(
        animation: _sweep,
        builder: (context, _) {
          final t = _sweep.value;
          return Stack(
            alignment: Alignment.center,
            children: [
              BrandMark(height: widget.height, color: Colors.white),
              if (widget.motion)
                ShaderMask(
                  blendMode: BlendMode.srcIn,
                  shaderCallback: (rect) => LinearGradient(
                    begin: Alignment(-1.8 + 3.6 * t, -0.9),
                    end: Alignment(-0.9 + 3.6 * t, 0.9),
                    colors: const [
                      Color(0x00BFD8FF),
                      Color(0x99BFD8FF),
                      Color(0x00BFD8FF),
                    ],
                    stops: const [0.38, 0.5, 0.62],
                  ).createShader(rect),
                  child: ExcludeSemantics(
                    child: BrandMark(
                      height: widget.height,
                      color: Colors.white,
                      light: false,
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// The first-run backdrop: the planet body and its lit limb, with no stars,
/// so the five steps own the screen.
class _FirstRunBackdrop extends CustomPainter {
  const _FirstRunBackdrop();

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final w = size.width;
    final h = size.height;
    final centre = Offset(w / 2, h * 1.624);
    final radius = h * 0.85;

    Path limb() {
      final path = Path();
      for (var i = 0; i <= 96; i++) {
        final x = w * i / 96;
        final dx = x - centre.dx;
        final dy = math.sqrt(math.max(0, radius * radius - dx * dx));
        final point = Offset(x, centre.dy - dy);
        if (i == 0) {
          path.moveTo(point.dx, point.dy);
        } else {
          path.lineTo(point.dx, point.dy);
        }
      }
      return path;
    }

    final arc = limb();

    // Haze above the limb, then the flat planet surface.
    canvas.drawPath(
      arc,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 44
        ..color = Tokens.planetRim.withValues(alpha: 0.16)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
    );
    canvas.drawPath(
      arc,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 14
        ..color = Tokens.planetRim.withValues(alpha: 0.10)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    final body = discPath(centre, radius);
    canvas.drawPath(body, Paint()..color = Tokens.planetBody);

    // The lit band just under the limb stays inside the body.
    canvas.save();
    canvas.clipPath(body);
    canvas.drawPath(
      arc,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 22
        ..color = Tokens.planetRim.withValues(alpha: 0.85)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    canvas.drawPath(
      arc,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..color = Tokens.planetRim.withValues(alpha: 0.25)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
    );
    canvas.restore();
    canvas.drawPath(
      arc,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = Tokens.planetRim.withValues(alpha: 0.82),
    );
    canvas.drawPath(
      arc,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8
        ..color = Tokens.planetRimHi.withValues(alpha: 0.14),
    );
  }

  @override
  bool shouldRepaint(_FirstRunBackdrop oldDelegate) => false;
}
