// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:ezcore/screens/settings_screen.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/support/entitlement.dart';
import 'package:ezcore/support/purchase_store.dart';
import 'package:ezcore/theme/symbols.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support_fake_store.dart';

/// Bounded pumping: these screens have short animations but no reason to wait
/// on a full settle (which can chase a store-restore timer).
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
  await tester.pump();
}

void main() {
  Future<Entitlement> pumpSupport(
    WidgetTester tester, {
    FakePurchaseStore? store,
    Map<String, dynamic>? saved,
  }) async {
    final s = store ?? FakePurchaseStore();
    final entitlement = Entitlement(
      store: s,
      storage: InMemorySupportStorage(saved),
    );
    addTearDown(entitlement.dispose);
    await entitlement.start();
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: SettingsScreen(
            state: AppState.ephemeral(),
            entitlement: entitlement,
            initialTab: 'Support',
          ),
        ),
      ),
    );
    await settle(tester);
    return entitlement;
  }

  testWidgets('pending and failed purchases show their toasts', (tester) async {
    final store = FakePurchaseStore();
    await pumpSupport(tester, store: store);

    store.emit(supporterId, PurchaseState.pending);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      find.text('Waiting for approval. You can keep playing.'),
      findsOneWidget,
    );

    store.emit(supporterId, PurchaseState.failed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      find.text("The purchase didn't go through. You weren't charged."),
      findsOneWidget,
    );
  });

  testWidgets('restoring with nothing shows the information toast', (
    tester,
  ) async {
    final entitlement = await pumpSupport(tester);
    entitlement.restore();
    await tester.pump(const Duration(seconds: 7));
    expect(
      find.text('No purchases to restore for this account.'),
      findsOneWidget,
    );
  });

  testWidgets('a store build sells one purchase and shows no outside link', (
    tester,
  ) async {
    final store = FakePurchaseStore();
    await pumpSupport(tester, store: store);
    expect(find.text('ezCORE Supporter'), findsOneWidget);
    expect(find.text('Restore purchase'), findsOneWidget);
    expect(find.text('Send the developer something'), findsOneWidget);
    expect(find.textContaining('Sponsors'), findsNothing);
    expect(find.textContaining('http'), findsNothing);

    await tester.tap(find.text(r'Support · $9.99'));
    await settle(tester);
    expect(store.bought, [supporterId]);
  });

  testWidgets('any other build links out and sells nothing', (tester) async {
    await pumpSupport(tester, store: FakePurchaseStore(available: false));
    expect(find.text('Support ezCORE on GitHub Sponsors'), findsOneWidget);
    expect(find.text('ezCORE Supporter'), findsNothing);
    expect(find.text('Restore purchase'), findsNothing);
    expect(find.text('Send the developer something'), findsNothing);
  });

  testWidgets('tip sheet lists all six tips and a tip thanks the player', (
    tester,
  ) async {
    final store = FakePurchaseStore();
    final entitlement = await pumpSupport(tester, store: store);
    await tester.tap(find.text('Send the developer something'));
    await settle(tester);

    for (final name in [
      'Coffee',
      'Pizza',
      'Gamepad',
      'Console',
      'Arcade cabinet',
      'Dev kit',
    ]) {
      expect(find.text(name), findsOneWidget, reason: name);
    }

    await tester.tap(find.text('Coffee'));
    await settle(tester);
    expect(store.bought, ['tip.coffee']);

    await entitlement.applyUpdate(
      const PurchaseUpdate(
        productId: 'tip.coffee',
        state: PurchaseState.success,
      ),
    );
    await settle(tester);
    expect(find.text('Thanks for the coffee.'), findsOneWidget);
    expect(find.text('You have sent 1 coffee.'), findsOneWidget);
    expect(
      tester.widget<Icon>(find.byWidgetPredicate((w) => w is Icon && w.size == 84)).icon,
      Symbols.coffee,
    );
  });

  testWidgets('a supporter sees the badge and nothing left to buy', (
    tester,
  ) async {
    await pumpSupport(tester, saved: {'supporter': true});
    expect(find.text('SUPPORTER'), findsOneWidget);
    expect(find.textContaining(r'$9.99'), findsNothing);
    expect(find.text('Restore purchase'), findsNothing);
  });

  testWidgets('Privacy opens as text inside the app', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: SettingsScreen(
            state: AppState.ephemeral(),
            initialTab: 'About',
          ),
        ),
      ),
    );
    await settle(tester);
    await tester.ensureVisible(find.text('Privacy'));
    await tester.tap(find.text('Privacy'));
    await settle(tester);
    await settle(tester);
    expect(find.text('What is stored on your device'), findsOneWidget);
    expect(find.textContaining('**'), findsNothing);
  });
}
