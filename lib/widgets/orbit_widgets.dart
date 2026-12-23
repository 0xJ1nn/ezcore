// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/material.dart';

import '../services/cover_art.dart';
import '../services/game_art.dart';
import '../services/system_labels.dart';
import '../theme/symbols.dart';
import '../theme/tokens.dart';
import 'orbit_cover.dart';
import 'space_backdrop.dart';

/// Shared Orbit console chrome — final-01.
/// Topbar, nav rail/dock, ambient, docks, buttons, strips, toggles, toasts.

void orbitToast(BuildContext context, String text) {
  ScaffoldMessenger.of(context).clearSnackBars();
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(text, style: Tokens.body(size: 12, color: Colors.white)),
      duration: const Duration(seconds: 3),
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.only(bottom: 80, left: 24, right: 24),
    ),
  );
}

/// Background for the shell. See `SpaceBackdrop` for the scene itself.
///
/// Kept as a thin wrapper so screens and tests can keep referring to
/// `Ambient` while the implementation lives in its own file.
class Ambient extends StatelessWidget {
  const Ambient({super.key, this.motion = true});
  final bool motion;

  @override
  Widget build(BuildContext context) =>
      Positioned.fill(child: SpaceBackdrop(motion: motion));
}

// ---- Buttons ----

/// A page's way back: an arrow that is a full 48 px touch target with a
/// spoken label, drawn small enough to sit in a header row. Pages pushed on
/// top of another (cheats, core options, memory search, sections of Settings,
/// first run) put it first, so touch, mouse, keys and pad all find the same
/// exit.
class OrbitBackButton extends StatelessWidget {
  const OrbitBackButton({
    super.key,
    required this.onPressed,
    this.label = 'Back',
    this.tone = Tokens.text,
  });

  final VoidCallback? onPressed;
  final String label;
  final Color tone;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: Tooltip(
        message: label,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(Tokens.radiusPill),
            onTap: onPressed,
            child: Container(
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: Tokens.text.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(Tokens.radiusPill),
                border: Tokens.ringBorder,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Symbols.arrowBack, size: 20, color: tone),
                  const SizedBox(width: 6),
                  Text(
                    label,
                    style: Tokens.body(
                      size: 14,
                      weight: FontWeight.w600,
                      color: tone,
                      height: null,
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

class OrbitPrimary extends StatelessWidget {
  const OrbitPrimary({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon = Icons.play_arrow,
    this.expanded = false,
    this.minHeight = 56,
  });
  final String label;
  final VoidCallback? onPressed;
  final IconData icon;
  final bool expanded;
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    final btn = Container(
      constraints: BoxConstraints(minHeight: minHeight),
      padding: const EdgeInsets.fromLTRB(18, 0, 24, 0),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Tokens.radiusPrimary),
        gradient: onPressed == null
            ? const LinearGradient(
                colors: [Color(0xFF2A3542), Color(0xFF1B222C)],
              )
            : const LinearGradient(
                colors: [Tokens.accentHi, Tokens.accentDeep],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
        boxShadow: onPressed == null
            ? null
            : const [
                BoxShadow(
                  color: Color(0x45FFFFFF),
                  offset: Offset(0, 1),
                  blurRadius: 0,
                ),
                BoxShadow(
                  color: Color(0x22007BFF),
                  offset: Offset(0, 5),
                  blurRadius: 18,
                ),
              ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 22, color: Colors.white),
          const SizedBox(width: 10),
          Text(label, style: Tokens.bodyAction.copyWith(color: Colors.white)),
        ],
      ),
    );
    final child = expanded
        ? SizedBox(
            width: double.infinity,
            child: Center(child: btn),
          )
        : btn;
    return Opacity(
      opacity: onPressed == null ? 0.4 : 1,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(Tokens.radiusPrimary),
          onTap: onPressed,
          child: expanded
              ? Container(
                  constraints: BoxConstraints(minHeight: minHeight),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(Tokens.radiusPrimary),
                    gradient: onPressed == null
                        ? const LinearGradient(
                            colors: [Color(0xFF2A3542), Color(0xFF1B222C)],
                          )
                        : const LinearGradient(
                            colors: [Tokens.accentHi, Tokens.accentDeep],
                          ),
                  ),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.fromLTRB(18, 0, 24, 0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icon, size: 22, color: Colors.white),
                      const SizedBox(width: 10),
                      Text(
                        label,
                        style: Tokens.bodyAction.copyWith(color: Colors.white),
                      ),
                    ],
                  ),
                )
              : child,
        ),
      ),
    );
  }
}

class OrbitSecondary extends StatelessWidget {
  const OrbitSecondary({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: icon != null
          ? Icon(icon, size: Tokens.ctaIconSize)
          : const SizedBox.shrink(),
      label: Text(label, style: Tokens.bodyActionDock),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, Tokens.ctaHeight),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        backgroundColor: const Color(0x0ADDE6F4),
        side: const BorderSide(color: Color(0x26DDE6F4)),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Tokens.radiusPrimary),
        ),
        foregroundColor: Tokens.text,
      ),
    );
  }
}

class OrbitSearch extends StatelessWidget {
  const OrbitSearch({
    super.key,
    required this.controller,
    required this.onChanged,
    this.hint = 'Find a game',
    this.shortcutLabel,
  });
  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final String hint;

  /// Optional key hint shown at the trailing edge ("Ctrl K", "/").
  final String? shortcutLabel;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 46,
      constraints: const BoxConstraints(maxWidth: 320),
      decoration: BoxDecoration(
        color: Tokens.searchIdle,
        borderRadius: BorderRadius.circular(23),
        border: Border.all(color: Tokens.line),
      ),
      padding: const EdgeInsets.fromLTRB(
        Tokens.searchPadLeft,
        0,
        Tokens.searchPadRight,
        0,
      ),
      child: Row(
        children: [
          const Icon(
            Icons.search,
            size: Tokens.searchIconSize,
            color: Tokens.muted,
          ),
          const SizedBox(width: Tokens.searchIconGap),
          Expanded(
            child: TextField(
              controller: controller,
              onChanged: onChanged,
              style: Tokens.body(size: 14),
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: Tokens.body(size: 14, color: Tokens.muted),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                isDense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
          ),
          if (shortcutLabel != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Tokens.line),
              ),
              child: Text(
                shortcutLabel!,
                style: Tokens.glyphChip.copyWith(color: Tokens.muted),
              ),
            ),
        ],
      ),
    );
  }
}

class OrbitToggle extends StatelessWidget {
  const OrbitToggle({
    super.key,
    required this.value,
    required this.onChanged,
    this.label = '',
  });
  final bool value;
  final ValueChanged<bool> onChanged;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: label,
      toggled: value,
      child: GestureDetector(
        onTap: () => onChanged(!value),
        // The switch is drawn 56x32; the row it sits in gives it 48 px of
        // height to be hit in.
        child: Container(
          width: Tokens.toggleWidth,
          height: 48,
          alignment: Alignment.center,
          color: Colors.transparent,
          child: AnimatedContainer(
            duration: Tokens.fastDur,
            curve: Tokens.ease,
            width: Tokens.toggleWidth,
            height: Tokens.toggleHeight,
            padding: const EdgeInsets.all(Tokens.togglePad),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(Tokens.toggleRadius),
              color: value ? Tokens.accent : Tokens.toggleOff,
            ),
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: Tokens.toggleKnob,
              height: Tokens.toggleKnob,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: value ? Colors.white : Tokens.toggleKnobOff,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class OrbitSelect<T> extends StatelessWidget {
  const OrbitSelect({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.labels,
  });
  final T value;
  final List<T> options;
  final ValueChanged<T?> onChanged;
  final Map<T, String>? labels;

  @override
  Widget build(BuildContext context) {
    final safeValue = options.contains(value)
        ? value
        : options.isNotEmpty
        ? options.first
        : value;
    return Container(
      constraints: const BoxConstraints(maxWidth: 180),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: const Color(0xFF141922),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: const Color(0x20FFFFFF)),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: safeValue,
          isExpanded: true,
          dropdownColor: const Color(0xFF141922),
          style: Tokens.body(size: 11),
          items: [
            for (final o in options)
              DropdownMenuItem(value: o, child: Text(labels?[o] ?? '$o')),
          ],
          onChanged: onChanged,
        ),
      ),
    );
  }
}

/// Collection chip — pill style, blue fill when active (studio plate).
class OrbitChip extends StatelessWidget {
  const OrbitChip({
    super.key,
    required this.label,
    this.sub,
    required this.active,
    required this.onTap,
    this.icon,
    this.height = 36,
  });
  final String label;
  final String? sub;
  final bool active;
  final VoidCallback onTap;
  final IconData? icon;
  final double height;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: active,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(Tokens.pillRadius),
          child: Container(
            height: height,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: Tokens.chipPill(active: active),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(
                    icon,
                    size: 15,
                    color: active ? Colors.white : Tokens.muted,
                  ),
                  const SizedBox(width: 7),
                ],
                Text(
                  label,
                  style: Tokens.chipLabel.copyWith(
                    color: active ? Colors.white : Tokens.muted,
                  ),
                ),
                if (sub != null) ...[
                  const SizedBox(width: 6),
                  Text(
                    sub!,
                    style: Tokens.body(
                      size: 14,
                      weight: FontWeight.w500,
                      color: Tokens.muted,
                      height: null,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Game cover: the pinned screenshot capture when one exists, otherwise the
/// generated mark-cut art ([OrbitCover] in the game's system hue.
class GameCover extends StatelessWidget {
  const GameCover({
    super.key,
    required this.gameId,
    required this.title,
    required this.systemId,
    this.sysShort,
    this.year,
    this.favorite = false,
    this.isNew = false,
    this.badgeText,
    this.badgeColor,
    this.width,
    this.height,
    this.radius = Tokens.radiusCover,
    this.dimmed = false,
    this.contentPresent = true,
  });

  final String gameId;
  final String title;

  /// False for an entry whose file is gone and whose folder is still here;
  /// its generated cover stays in place instead of its stored art.
  final bool contentPresent;

  /// System id ('nds', 'psx', …) — the cover's hue and default names derive
  /// from it.
  final String systemId;

  /// Compact code for the top row ('NDS', 'PS1', …); defaults to the design's
  /// code for [systemId].
  final String? sysShort;
  final int? year;
  final bool favorite;
  final bool isNew;

  /// A state-driven badge pill ('Needs core', 'Needs BIOS'). The screen owns
  /// the decision; the cover only paints it.
  final String? badgeText;
  final Color? badgeColor;

  final double? width;
  final double? height;
  final double radius;
  final bool dimmed;

  @override
  Widget build(BuildContext context) {
    final art = ValueListenableBuilder<int>(
      valueListenable: coverRevision,
      builder: (context, revision, _) {
        Widget procedural() => OrbitCover(
          title: title,
          systemId: systemId,
          sysShort: sysShort ?? systemCode(systemId),
          year: year,
          favorite: favorite,
          isNew: isNew,
          badgeText: badgeText,
          badgeColor: badgeColor,
          radius: radius,
        );
        final file = GameArtResolver.shared.resolve(
          GameArtRequest(
            id: gameId,
            title: title,
            system: systemId,
            contentPresent: contentPresent,
          ),
        );
        if (file != null) {
          return Image.file(
            file,
            // FileImage keys by path, so a revision key is needed to make
            // same-path screenshot replacements reload.
            key: ValueKey<String>('game-cover:$gameId:$revision'),
            fit: BoxFit.cover,
            // A file that fails to decode must never leave a broken box.
            errorBuilder: (_, _, _) => procedural(),
          );
        }
        return procedural();
      },
    );
    return SizedBox(
      width: width,
      height: height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: dimmed
            ? Stack(
                fit: StackFit.expand,
                children: [
                  art,
                  const Positioned.fill(
                    child: ColoredBox(color: Color(0x59000000)),
                  ),
                ],
              )
            : art,
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Studio-plate composite pieces
//
// The selected-game dock, the stat panel, section tiles, the phone command
// bar, and the "Select system" sheet. Every value shown here is read from
// the library entry — nothing is estimated or filled in.
// ---------------------------------------------------------------------------

/// Compact square icon control for top bars.
class OrbitIconButton extends StatelessWidget {
  const OrbitIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        enabled: onPressed != null,
        child: Material(
          color: const Color(0x0ADDE6F4),
          borderRadius: BorderRadius.circular(Tokens.radiusSm),
          child: InkWell(
            borderRadius: BorderRadius.circular(Tokens.radiusSm),
            onTap: onPressed,
            child: Container(
              width: 38,
              height: 38,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Tokens.radiusSm),
                border: Border.all(
                  color: active ? Tokens.accent : const Color(0x26DDE6F4),
                ),
              ),
              child: Icon(
                icon,
                size: 18,
                color: active ? Tokens.accent : Tokens.text,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
