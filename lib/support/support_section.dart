// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter/material.dart';

import '../theme/symbols.dart';
import '../theme/tokens.dart';
import '../widgets/supporter_badge.dart';
import 'support_tokens.dart';
import 'entitlement.dart';
import 'open_url.dart';
import 'purchase_store.dart';
import 'support_ui.dart';
import 'thanks_overlay.dart';

/// Settings › Support. A store build offers the Supporter purchase and tips;
/// any other build only names the sponsorship page.
class SupportSection extends StatelessWidget {
  const SupportSection({
    super.key,
    required this.entitlement,
    this.onSupport,
    this.onRestore,
    this.onTips,
  });

  final Entitlement entitlement;
  final VoidCallback? onSupport;
  final VoidCallback? onRestore;
  final VoidCallback? onTips;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: entitlement,
      builder: (context, _) {
        if (!entitlement.storeAvailable) return const _SponsorsCard();
        final supporter = entitlement.isSupporter;
        final price = entitlement.priceOf(supporterId);
        final tips = entitlement.tipTally.isEmpty
            ? 'A coffee, a pizza, a console. It unlocks nothing; it just says '
                  'thanks.'
            : '${describeTally(entitlement.tipTally)} Thank you.';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Card(
              hero: true,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Image.asset(SupportTokens.gem64, width: 64, height: 64),
                  const SizedBox(width: 18),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 12,
                          runSpacing: 8,
                          children: [
                            Text(
                              'ezCORE Supporter',
                              style: Tokens.display(
                                size: 26,
                                weight: FontWeight.w600,
                                ls: -0.02 * 26,
                                color: Colors.white,
                                height: 1.1,
                              ),
                            ),
                            if (supporter) const SupporterBadge(large: true),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          supporter
                              ? 'Thank you for keeping ezCORE free for '
                                    'everyone.'
                              : 'One purchase, once. It supports ezCORE and '
                                    'unlocks nothing: every feature and every '
                                    'core is free for everyone. You get the '
                                    'Supporter badge.',
                          style: Tokens.body(
                            size: 15,
                            color: Tokens.muted,
                            height: 1.45,
                          ),
                        ),
                        if (!supporter) ...[
                          const SizedBox(height: 18),
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: [
                              SupportButton(
                                label: price.isEmpty
                                    ? 'Support'
                                    : 'Support · $price',
                                icon: Symbols.favorite,
                                width: 220,
                                onTap: onSupport,
                              ),
                              SupportButton(
                                label: 'Restore purchase',
                                style: 'sec',
                                width: 220,
                                onTap: onRestore,
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            _TipCard(description: tips, onTap: onTips),
          ],
        );
      },
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.child, this.hero = false});

  final Widget child;
  final bool hero;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: hero
          ? const EdgeInsets.fromLTRB(26, 26, 26, 24)
          : const EdgeInsets.fromLTRB(22, 20, 22, 20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: hero ? null : SupportTokens.card,
        gradient: hero
            ? const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0x244DA3FF), Color(0xC70F1825)],
                stops: [0.0, 0.55],
              )
            : null,
        border: Border.all(
          color: hero ? const Color(0x47A8CEFF) : Tokens.line,
        ),
      ),
      child: child,
    );
  }
}

class _TipCard extends StatelessWidget {
  const _TipCard({required this.description, this.onTap});

  final String description;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: _Card(
      child: Row(
        children: [
          Icon(Symbols.coffee, size: 26, color: SupportTokens.fg),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Send the developer something',
                  style: Tokens.body(
                    size: 18,
                    weight: FontWeight.w600,
                    color: Colors.white,
                    height: 1.1,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  description,
                  style: Tokens.body(
                    size: 14,
                    color: Tokens.muted,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          const Icon(Symbols.chevronRight, size: 26, color: Tokens.muted),
        ],
      ),
      ),
    );
  }
}

class _SponsorsCard extends StatelessWidget {
  const _SponsorsCard();

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => openSupportUrl(SupportTokens.sponsorsUrl),
      child: _Card(
      child: Row(
        children: [
          const Icon(Symbols.favorite, size: 26, color: SupportTokens.fg),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Support ezCORE on GitHub Sponsors',
                  style: Tokens.body(
                    size: 18,
                    weight: FontWeight.w600,
                    color: Colors.white,
                    height: 1.1,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Entirely optional. Every feature and every core is free '
                  'for everyone.',
                  style: TextStyle(
                    fontFamily: 'Manrope',
                    fontSize: 14,
                    color: Tokens.muted,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          const Icon(Symbols.chevronRight, size: 26, color: Tokens.muted),
        ],
      ),
      ),
    );
  }
}
