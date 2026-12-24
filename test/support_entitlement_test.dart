// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:ezcore/support/entitlement.dart';
import 'package:ezcore/support/purchase_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support_fake_store.dart';

void main() {
  group('Entitlement', () {
    test('buying Supporter once makes a supporter for good', () async {
      final store = FakePurchaseStore();
      final storage = InMemorySupportStorage();
      final entitlement = Entitlement(store: store, storage: storage);
      addTearDown(entitlement.dispose);
      await entitlement.start();
      expect(entitlement.isSupporter, isFalse);

      await entitlement.buy(supporterId);
      expect(store.bought, [supporterId]);
      await entitlement.applyUpdate(
        const PurchaseUpdate(
          productId: supporterId,
          state: PurchaseState.success,
        ),
      );
      expect(entitlement.isSupporter, isTrue);
      expect(store.consumed, [supporterId]);
      expect(storage.values['supporter'], isTrue);
    });

    test('an old member stays a supporter', () async {
      final entitlement = Entitlement(
        store: FakePurchaseStore(),
        storage: InMemorySupportStorage({'diamond.member': true}),
      );
      addTearDown(entitlement.dispose);
      await entitlement.start();
      expect(entitlement.isSupporter, isTrue);
    });

    test('a restored purchase is quiet, a restored tip is not counted', () async {
      final entitlement = Entitlement(
        store: FakePurchaseStore(),
        storage: InMemorySupportStorage(),
      );
      addTearDown(entitlement.dispose);
      final kinds = <SupportEventKind>[];
      entitlement.events.listen((e) => kinds.add(e.kind));
      for (final id in [supporterId, 'tip.coffee']) {
        await entitlement.applyUpdate(
          PurchaseUpdate(productId: id, state: PurchaseState.restored),
        );
      }
      await Future<void>.delayed(Duration.zero);
      expect(entitlement.isSupporter, isTrue);
      expect(entitlement.tipTally, isEmpty);
      expect(kinds, isEmpty);

      await entitlement.restore();
      await entitlement.applyUpdate(
        const PurchaseUpdate(
          productId: supporterId,
          state: PurchaseState.restored,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(kinds, [SupportEventKind.restored]);
    });

    test('the start asks the store only where it asks nobody', () async {
      for (final quiet in [true, false]) {
        final store = FakePurchaseStore(restoresQuietly: quiet);
        final entitlement = Entitlement(
          store: store,
          storage: InMemorySupportStorage(),
        );
        addTearDown(entitlement.dispose);
        await entitlement.start();
        expect(store.restores, quiet ? 1 : 0);
      }
    });

    test('a tip bought twice tallies two and is consumed twice', () async {
      final store = FakePurchaseStore();
      final storage = InMemorySupportStorage();
      final entitlement = Entitlement(store: store, storage: storage);
      addTearDown(entitlement.dispose);
      await entitlement.start();

      for (var i = 0; i < 2; i++) {
        await entitlement.applyUpdate(
          const PurchaseUpdate(
            productId: 'tip.coffee',
            state: PurchaseState.success,
          ),
        );
      }
      expect(entitlement.tipTally, {'tip.coffee': 2});
      expect(store.consumed, ['tip.coffee', 'tip.coffee']);
      expect((storage.values['tip.tally'] as Map)['tip.coffee'], 2);
    });

    test('the tally survives a restart from storage', () async {
      final storage = InMemorySupportStorage();
      final first = Entitlement(store: FakePurchaseStore(), storage: storage);
      await first.start();
      await first.applyUpdate(
        const PurchaseUpdate(
          productId: 'tip.pizza',
          state: PurchaseState.success,
        ),
      );
      first.dispose();

      final second = Entitlement(store: FakePurchaseStore(), storage: storage);
      addTearDown(second.dispose);
      await second.start();
      expect(second.tipTally, {'tip.pizza': 1});
    });

    test('pending and failed updates emit their notice events', () async {
      final entitlement = Entitlement(
        store: FakePurchaseStore(),
        storage: InMemorySupportStorage(),
      );
      addTearDown(entitlement.dispose);
      final kinds = <SupportEventKind>[];
      entitlement.events.listen((e) => kinds.add(e.kind));

      await entitlement.applyUpdate(
        const PurchaseUpdate(
          productId: supporterId,
          state: PurchaseState.pending,
        ),
      );
      await entitlement.applyUpdate(
        const PurchaseUpdate(
          productId: supporterId,
          state: PurchaseState.failed,
        ),
      );
      expect(
        kinds,
        containsAll([
          SupportEventKind.pending,
          SupportEventKind.failed,
        ]),
      );
    });

    test('a tip success emits a thank-you event with the new count', () async {
      final entitlement = Entitlement(
        store: FakePurchaseStore(),
        storage: InMemorySupportStorage(),
      );
      addTearDown(entitlement.dispose);
      SupportEvent? seen;
      entitlement.events.listen((e) => seen = e);

      await entitlement.applyUpdate(
        const PurchaseUpdate(
          productId: 'tip.coffee',
          state: PurchaseState.success,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(seen?.kind, SupportEventKind.tip);
      expect(seen?.productId, 'tip.coffee');
      expect(seen?.count, 1);
    });

    test('restoring with nothing reports no purchases', () async {
      final entitlement = Entitlement(
        store: FakePurchaseStore(),
        storage: InMemorySupportStorage(),
      );
      addTearDown(entitlement.dispose);
      await entitlement.start();
      final kinds = <SupportEventKind>[];
      entitlement.events.listen((e) => kinds.add(e.kind));

      await entitlement.restore();
      await Future<void>.delayed(const Duration(milliseconds: 6100));
      expect(kinds, contains(SupportEventKind.nothingToRestore));
    });
  });

  test('phones sell through their store unless the release says otherwise', () {
    const ios = TargetPlatform.iOS;
    const android = TargetPlatform.android;
    const mac = TargetPlatform.macOS;
    expect(isStoreBuild(ios, build: 'direct'), isTrue);
    expect(isStoreBuild(android, build: ''), isTrue);
    expect(isStoreBuild(android, build: 'direct'), isFalse);
    expect(isStoreBuild(mac, build: ''), isFalse);
    expect(isStoreBuild(mac, build: 'store'), isTrue);
    expect(isStoreBuild(TargetPlatform.linux, build: 'store'), isFalse);
    expect(isStoreBuild(TargetPlatform.windows, build: 'store'), isFalse);
  });

  test('nothing is sold that renews', () {
    expect(allPurchaseIds, {supporterId, ...tipIds});
    final sources = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'));
    for (final file in sources) {
      final text = file.readAsStringSync();
      expect(text, isNot(contains('ezCORE Diamond')), reason: file.path);
      expect(text, isNot(contains('/account/subscriptions')), reason: file.path);
    }
  });
}
