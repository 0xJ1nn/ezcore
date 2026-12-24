// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/material.dart';

import '../support/support_tokens.dart';

/// The badge a supporter gets.
class SupporterBadge extends StatelessWidget {
  const SupporterBadge({
    super.key,
    this.label = 'Supporter',
    this.large = false,
    this.subtitle,
  });

  final String label;
  final bool large;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final h = large
        ? SupportTokens.badgeHeightLarge
        : SupportTokens.badgeHeight;
    final gap = large ? SupportTokens.badgeGapLarge : SupportTokens.badgeGap;
    final gem = large ? SupportTokens.gem20 : SupportTokens.gem16;
    final fontSize = large ? 13.0 : 11.0;
    return Container(
      height: h,
      padding: EdgeInsets.only(
        left: large ? 8 : 6,
        right: large ? 14 : 10,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(SupportTokens.badgeHeight),
        gradient: SupportTokens.background,
        border: Border.all(color: SupportTokens.bd),
        boxShadow: SupportTokens.glow,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Image.asset(gem, width: large ? 20 : 16, height: large ? 20 : 16),
          SizedBox(width: gap),
          Text(
            label.toUpperCase(),
            style: TextStyle(
              fontFamily: 'Manrope',
              fontSize: fontSize,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.12 * fontSize,
              color: SupportTokens.fg,
              height: 1,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(width: SupportTokens.badgeGap),
            Container(width: 3, height: 3, decoration: const BoxDecoration(color: SupportTokens.muted, shape: BoxShape.circle)),
            const SizedBox(width: SupportTokens.badgeGap),
            Text(
              subtitle!,
              style: const TextStyle(
                fontFamily: 'Manrope',
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: SupportTokens.muted,
                height: 1,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
