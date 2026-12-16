import 'package:shared_preferences/shared_preferences.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'home_widget_sync.dart';
import 'models.dart';
import 'nearby/nearby.dart';

/// App-wide state: who's signed in, which household is active, and the
/// household's reference data (locations, stores) that most screens need.
class AppState extends ChangeNotifier {
  AppState({Api? api}) : api = api ?? Api(); // the parameter is for tests
  final Api api;
  bool ready = false;
  List<Household> households = [];
  Household? household;
  List<Location> locations = [];
  List<Store> stores = [];

  /// Bumped whenever stock or the shopping list changes, so open screens reload.
  int revision = 0;

  // The household's product list, shared by the screens that need all of it (products, picker, barcode run).
  List<Product>? _products;
  String? _productsHousehold;
  int _productsRevision = -1;
  DateTime? _productsAt;
  Future<List<Product>>? _productsLoading;
  String _productsLoadingKey = '';
  static const _productsFreshFor = Duration(seconds: 15);

  /// All of the household's products. Reused while nothing changed on this device ([revision]) and for at most
  /// 15 s (another phone or an agent may have changed stock meanwhile), and only one request runs at a time, so
  /// screens that open together share it. The list is read-only: copy it before sorting. [force] always asks.
  Future<List<Product>> loadProducts({bool force = false}) async {
    final hid = household?.id;
    final rev = revision;
    final key = '$hid#$rev';
    final cached = _products;
    if (!force &&
        cached != null &&
        _productsHousehold == hid &&
        _productsRevision == rev &&
        _productsAt != null &&
        DateTime.now().difference(_productsAt!) < _productsFreshFor) {
      return cached;
    }
    final running = _productsLoading;
    if (!force && running != null && _productsLoadingKey == key) return running;
    final load = api.products(this.hid).then((list) {
      final shared = List<Product>.unmodifiable(list);
      if (revision == rev && household?.id == hid) {
        _products = shared;
        _productsHousehold = hid;
        _productsRevision = rev;
        _productsAt = DateTime.now();
      }
      return shared;
    });
    _productsLoading = load;
    _productsLoadingKey = key;
    try {
      return await load;
    } finally {
      if (identical(_productsLoading, load)) _productsLoading = null;
    }
  }

  String get hid => household!.id;

  Future<void> start() async {
    // The web app is served by the Kasita server itself, so its own origin is the server.
    await api.load(sameOriginServer: kIsWeb ? Uri.base.origin : null);
    api.onSignedOut = () {
      household = null;
      notifyListeners();
    };
    if (api.signedIn) {
      try {
        await loadHouseholds();
      } catch (_) {
        // offline or signed out: the sign-in screen shows
      }
    }
    ready = true;
    notifyListeners();
  }

  Future<void> loadHouseholds() async {
    households = await api.households();
    if (households.isNotEmpty) {
      final keep = households.where((h) => h.id == household?.id);
      await selectHousehold(keep.isNotEmpty ? keep.first : households.first);
    } else {
      household = null;
      notifyListeners();
    }
  }

  Future<void> selectHousehold(Household h) async {
    household = h;
    ensureWidgetKey(api, h.id);
    final (loadedLocations, loadedStores) = await (api.locations(h.id), api.stores(h.id)).wait; // side by side
    locations = loadedLocations;
    stores = loadedStores;
    revision++;
    notifyListeners();
    refreshNearby(api, h.id, stores); // store reminders: fresh list and fences (when switched on)
  }

  Future<void> reloadStores() async {
    stores = await api.stores(hid);
    notifyListeners();
  }

  void changed() {
    revision++;
    notifyListeners();
  }

  /// The server no longer knows this account: sign out and drop the offline copies.
  Future<void> accountDeleted() async {
    final prefs = await SharedPreferences.getInstance();
    for (final k in prefs.getKeys().where((k) => k.startsWith('shopping.')).toList()) {
      await prefs.remove(k);
    }
    await signOut();
  }

  Future<void> signOut() async {
    await clearWidget();
    await disableNearby();
    await api.logout();
    households = [];
    household = null;
    _products = null;
    notifyListeners();
  }

  String locationName(String? id) => locations.where((l) => l.id == id).map((l) => l.name).firstOrNull ?? '';
  String storeName(String? id) => stores.where((s) => s.id == id).map((s) => s.name).firstOrNull ?? '';
}
