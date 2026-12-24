// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:in_app_purchase/in_app_purchase.dart';

/// The one Supporter purchase. The product IDs here are the ones to create in
/// App Store Connect and the Play Console.
const String supporterId = 'supporter';

const List<String> tipIds = <String>[
  'tip.coffee',
  'tip.pizza',
  'tip.gamepad',
  'tip.console',
  'tip.arcade',
  'tip.devkit',
];

const Set<String> allPurchaseIds = <String>{supporterId, ...tipIds};

bool isTipId(String id) => tipIds.contains(id);

/// How this build reached the player: `store` or `direct`.
const String _build = String.fromEnvironment('EZCORE_BUILD');

/// Whether this build sells through a store. A store build shows no way to pay
/// outside it, so a phone build is one unless the release script says
/// otherwise; iOS always is.
bool isStoreBuild(TargetPlatform platform, {String build = _build}) =>
    switch (platform) {
      TargetPlatform.iOS => true,
      TargetPlatform.android => build != 'direct',
      TargetPlatform.macOS => build == 'store',
      _ => false,
    };

/// A product as the store describes it. The title and price are the store's
/// own words; the app never names a price.
class StoreProduct {
  const StoreProduct({
    required this.id,
    required this.title,
    required this.price,
  });

  final String id;
  final String title;
  final String price;
}

enum PurchaseState { pending, success, restored, failed, cancelled }

/// A purchase event delivered by the store.
class PurchaseUpdate {
  const PurchaseUpdate({
    required this.productId,
    required this.state,
    this.message,
  });

  final String productId;
  final PurchaseState state;
  final String? message;
}

/// The seam every screen uses. Tests inject a fake; production uses
/// [InAppPurchaseStore]. On platforms with no store, [isAvailable] is false and
/// the UI
/// shows the Sponsors card.
abstract class PurchaseStore {
  bool get isAvailable;
  Stream<PurchaseUpdate> get updates;
  Future<void> start();
  Future<List<StoreProduct>> loadProducts();
  Future<void> buy(String productId);

  /// Whether [restore] can run at start without asking the player anything.
  bool get restoresQuietly => false;
  Future<void> restore();
  Future<void> finalize(String productId);
  void dispose();
}

/// Store-backed implementation using the official `in_app_purchase` package.
class InAppPurchaseStore implements PurchaseStore {
  InAppPurchaseStore();

  final InAppPurchase _iap = InAppPurchase.instance;
  final _updates = StreamController<PurchaseUpdate>.broadcast();
  final Map<String, ProductDetails> _details = <String, ProductDetails>{};
  final Map<String, PurchaseDetails> _purchases = <String, PurchaseDetails>{};
  StreamSubscription<List<PurchaseDetails>>? _subscription;
  bool _ready = false;

  @override
  bool get isAvailable => isStoreBuild(defaultTargetPlatform);

  @override
  Stream<PurchaseUpdate> get updates => _updates.stream;

  @override
  Future<void> start() async {
    if (!isAvailable || _subscription != null) return;
    try {
      _ready = await _iap.isAvailable();
    } catch (_) {
      _ready = false;
    }
    if (!_ready) return;
    _subscription = _iap.purchaseStream.listen(_onPurchases, onError: (error) {
      _updates.add(
        PurchaseUpdate(
          productId: '',
          state: PurchaseState.failed,
          message: error.toString(),
        ),
      );
    });
    await loadProducts();
  }

  @override
  Future<List<StoreProduct>> loadProducts() async {
    if (!_ready) return const <StoreProduct>[];
    try {
      final response = await _iap.queryProductDetails(allPurchaseIds);
      _details
        ..clear()
        ..addEntries(response.productDetails.map((d) => MapEntry(d.id, d)));
      return response.productDetails.map(_toStoreProduct).toList();
    } catch (_) {
      return const <StoreProduct>[];
    }
  }

  StoreProduct _toStoreProduct(ProductDetails d) => StoreProduct(
        id: d.id,
        title: d.title,
        price: d.price,
      );

  void _onPurchases(List<PurchaseDetails> purchases) {
    for (final purchase in purchases) {
      _purchases[purchase.productID] = purchase;
      switch (purchase.status) {
        case PurchaseStatus.pending:
          _emit(purchase, PurchaseState.pending);
        case PurchaseStatus.purchased:
          _emit(purchase, PurchaseState.success);
        case PurchaseStatus.restored:
          _emit(purchase, PurchaseState.restored);
        case PurchaseStatus.error:
          _emit(
            purchase,
            PurchaseState.failed,
            message: purchase.error?.message,
          );
        case PurchaseStatus.canceled:
          _emit(purchase, PurchaseState.cancelled);
      }
    }
  }

  void _emit(
    PurchaseDetails purchase,
    PurchaseState state, {
    String? message,
  }) {
    if (!_updates.isClosed) {
      _updates.add(
        PurchaseUpdate(
          productId: purchase.productID,
          state: state,
          message: message,
        ),
      );
    }
  }

  @override
  Future<void> buy(String productId) async {
    final details = _details[productId];
    if (details == null || !_ready) {
      _updates.add(
        PurchaseUpdate(productId: productId, state: PurchaseState.failed),
      );
      return;
    }
    final param = PurchaseParam(productDetails: details);
    if (isTipId(productId)) {
      // The store consumes the tip once the transaction finishes; the tally
      // is recorded locally before finishTransaction is called.
      await _iap.buyConsumable(purchaseParam: param, autoConsume: true);
    } else {
      await _iap.buyNonConsumable(purchaseParam: param);
    }
  }

  /// Google Play answers from its own cache; Apple may ask for a password.
  @override
  bool get restoresQuietly => defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<void> restore() async {
    if (_ready) await _iap.restorePurchases();
  }

  @override
  Future<void> finalize(String productId) async {
    final purchase = _purchases.remove(productId);
    if (purchase != null) await _iap.completePurchase(purchase);
  }


  @override
  void dispose() {
    _subscription?.cancel();
    _updates.close();
  }
}
