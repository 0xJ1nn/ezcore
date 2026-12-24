// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../state/app_state.dart';
import 'purchase_store.dart';

// Persisted keys. Stored through the app's existing local settings service.
const String _supporterKey = 'supporter';
const String _tallyKey = 'tip.tally';

/// The membership this purchase replaced. A member stays a supporter.
const String _oldMemberKey = 'diamond.member';

/// The local persistence seam used by [Entitlement]. Production backs it with
/// [AppState] settings; tests use [InMemorySupportStorage].
abstract class SupportStorage {
  Map<String, dynamic> get values;
  Future<void> write(String key, Object? value);
}

class InMemorySupportStorage implements SupportStorage {
  InMemorySupportStorage([Map<String, dynamic>? initial]) {
    if (initial != null) _values.addAll(initial);
  }

  final Map<String, dynamic> _values = <String, dynamic>{};

  @override
  Map<String, dynamic> get values => Map.unmodifiable(_values);

  @override
  Future<void> write(String key, Object? value) async {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }
}

class AppStateSupportStorage implements SupportStorage {
  AppStateSupportStorage(this._state);

  final AppState _state;

  @override
  Map<String, dynamic> get values => _state.settings;

  @override
  Future<void> write(String key, Object? value) => _state.setSetting(key, value);
}

enum SupportEventKind {
  pending,
  failed,
  restored,
  nothingToRestore,
  tip,
  supporter,
}

/// A one-off message for the UI to turn into a toast or thank-you overlay.
class SupportEvent {
  const SupportEvent(this.kind, {this.productId, this.count});

  final SupportEventKind kind;
  final String? productId;
  final int? count;
}

/// The Supporter purchase and the tips. Everything is checked on the device: there
/// is no account, server or analytics.
class Entitlement extends ChangeNotifier {
  Entitlement({required this.store, required this.storage}) {
    _subscription = store.updates.listen(_onUpdate);
  }

  /// An inert instance for contexts (such as widget tests) that do not wire a
  /// real store. It never reports a store, so the Sponsors card is shown.
  factory Entitlement.inert() => Entitlement(
        store: _NoStore(),
        storage: InMemorySupportStorage(),
      );

  final PurchaseStore store;
  final SupportStorage storage;
  StreamSubscription<PurchaseUpdate>? _subscription;
  final StreamController<SupportEvent> _events =
      StreamController<SupportEvent>.broadcast();

  Stream<SupportEvent> get events => _events.stream;

  bool _isSupporter = false;
  final Map<String, int> _tipTally = <String, int>{};
  bool _started = false;
  bool _restorePending = false;
  Timer? _restoreTimer;
  List<StoreProduct> _products = const [];

  bool get isSupporter => _isSupporter;
  Map<String, int> get tipTally => Map.unmodifiable(_tipTally);
  bool get storeAvailable => store.isAvailable;
  List<StoreProduct> get products => List.unmodifiable(_products);

  /// The store's price for [productId]; empty when the store has not answered.
  String priceOf(String productId) =>
      _products.where((p) => p.id == productId).firstOrNull?.price ?? '';

  /// Reads what this device knows, subscribes to store updates and completes any transaction left pending by an earlier session.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    _loadLocal();
    await store.start();
    _products = await store.loadProducts();
    notifyListeners();
    if (store.isAvailable && store.restoresQuietly) await store.restore();
  }

  void _loadLocal() {
    final values = storage.values;
    _isSupporter =
        values[_supporterKey] == true || values[_oldMemberKey] == true;
    final tally = values[_tallyKey];
    if (tally is Map) {
      tally.forEach((key, value) {
        if (key is String && value is num) {
          _tipTally[key] = value.toInt();
        }
      });
    }
  }

  Future<void> _save() async {
    await storage.write(_supporterKey, _isSupporter);
    await storage.write(_tallyKey, _tipTally);
  }

  Future<void> _onUpdate(PurchaseUpdate update) async {
    switch (update.state) {
      case PurchaseState.pending:
        _events.add(const SupportEvent(SupportEventKind.pending));
      case PurchaseState.failed:
        _events.add(const SupportEvent(SupportEventKind.failed));
      case PurchaseState.cancelled:
        break;
      case PurchaseState.success:
        await _succeed(update.productId);
      case PurchaseState.restored:
        await _restored(update.productId);
    }
  }

  /// Applies a store update directly. Used by tests to drive the state machine
  /// without relying on stream timing.
  @visibleForTesting
  Future<void> applyUpdate(PurchaseUpdate update) => _onUpdate(update);

  Future<void> _succeed(String productId) async {
    if (isTipId(productId)) {
      final next = (_tipTally[productId] ?? 0) + 1;
      _tipTally[productId] = next;
      await _save();
      await store.finalize(productId);
      if (!_events.isClosed) {
        _events.add(
          SupportEvent(
            SupportEventKind.tip,
            productId: productId,
            count: next,
          ),
        );
      }
      notifyListeners();
      return;
    }

    if (productId == supporterId) {
      _isSupporter = true;
      await _save();
      await store.finalize(productId);
      if (!_events.isClosed) {
        _events.add(const SupportEvent(SupportEventKind.supporter));
      }
      notifyListeners();
    }
  }

  /// A purchase the store already knew. Only the Supporter purchase comes back:
  /// a tip is counted once, when it is made.
  Future<void> _restored(String productId) async {
    await store.finalize(productId);
    if (productId != supporterId) return;
    if (!_isSupporter) {
      _isSupporter = true;
      await _save();
      notifyListeners();
    }
    if (_restorePending) _finishRestore(true);
  }

  Future<void> buy(String productId) => store.buy(productId);

  /// Requests a restore and reports whether anything came back. A quiet store
  /// produces the "No purchases to restore" information toast.
  Future<void> restore() async {
    if (!store.isAvailable) {
      _events.add(const SupportEvent(SupportEventKind.nothingToRestore));
      return;
    }
    _restorePending = true;
    _restoreTimer?.cancel();
    _restoreTimer = Timer(const Duration(seconds: 6), () {
      if (_restorePending) _finishRestore(false);
    });
    await store.restore();
  }

  void _finishRestore(bool found) {
    _restorePending = false;
    _restoreTimer?.cancel();
    _events.add(
      SupportEvent(
        found ? SupportEventKind.restored : SupportEventKind.nothingToRestore,
      ),
    );
  }

  @override
  void dispose() {
    _restoreTimer?.cancel();
    _subscription?.cancel();
    _events.close();
    super.dispose();
  }
}

class _NoStore implements PurchaseStore {
  @override
  bool get isAvailable => false;

  @override
  Stream<PurchaseUpdate> get updates => const Stream.empty();

  @override
  Future<void> start() async {}

  @override
  Future<List<StoreProduct>> loadProducts() async => const [];

  @override
  Future<void> buy(String productId) async {}

  @override
  bool get restoresQuietly => false;

  @override
  Future<void> restore() async {}

  @override
  Future<void> finalize(String productId) async {}

  @override
  void dispose() {}
}
