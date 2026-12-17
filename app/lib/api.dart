import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import 'models.dart';

class ApiException implements Exception {
  final int status;
  final String message;
  ApiException(this.status, this.message);
  @override
  String toString() => message;
}

/// Waits for a server-side AI job: polls `fetch` (the job's status JSON) until it is done or failed.
/// A failed job throws the same [ApiException] the plain request would have. The job lives in the
/// server's memory, so a 404 means the server restarted: the caller shows it and the user retries.
Future<Map<String, dynamic>> pollJob(Future<Map<String, dynamic>> Function() fetch,
    {Duration every = const Duration(seconds: 2), Duration limit = const Duration(minutes: 6)}) async {
  final end = DateTime.now().add(limit);
  while (true) {
    await Future<void>.delayed(every);
    final j = await fetch();
    switch (j['status']) {
      case 'done':
        return Map<String, dynamic>.from(j['result'] as Map? ?? {});
      case 'failed':
        throw ApiException((j['code'] as int?) ?? 500, (j['error'] ?? 'The request failed').toString());
    }
    if (DateTime.now().isAfter(end)) throw ApiException(504, 'This took too long, please try again');
  }
}

/// Talks to a Kasita server. Keeps the refresh token in secure storage and
/// quietly swaps it for a new access token when a request comes back 401.
class Api {
  static const _storage = FlutterSecureStorage();
  static const defaultServer = 'https://kasita.jazzproxy.com';

  String server = defaultServer;
  String? _access;
  String? _refresh;
  void Function()? onSignedOut;

  bool get signedIn => _refresh != null;

  Future<void> load({String? sameOriginServer}) async {
    server = await _storage.read(key: 'server') ?? sameOriginServer ?? defaultServer;
    _refresh = await _storage.read(key: 'refresh');
  }

  Uri _u(String path, [Map<String, String>? q]) =>
      Uri.parse('${server.replaceAll(RegExp(r'/+$'), '')}$path').replace(queryParameters: q);

  Future<void> _saveTokens(Map<String, dynamic> t) async {
    _access = t['access_token'];
    _refresh = t['refresh_token'];
    await _storage.write(key: 'refresh', value: _refresh);
    await _storage.write(key: 'server', value: server);
  }

  Future<void> login(String email, String password) async {
    final r = await http.post(
      _u('/api/auth/login'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'email': email, 'password': password, 'device': 'kasita-app'}),
    );
    await _saveTokens(_decode(r));
  }

  Future<void> acceptInvite({
    required String token,
    required String email,
    String? name,
    required String password,
  }) async {
    final r = await http.post(
      _u('/api/auth/accept-invite'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'token': token, 'email': email, 'name': name, 'password': password}),
    );
    await _saveTokens(_decode(r));
  }

  /// Signs out every other device; this one continues with the fresh session returned.
  Future<void> changePassword(String current, String next) async {
    final t = await post('/api/auth/change-password', {
      'current_password': current,
      'new_password': next,
      'device': 'kasita-app',
    });
    await _saveTokens(Map<String, dynamic>.from(t));
  }

  Future<void> logout() async {
    final refresh = _refresh;
    _access = null;
    _refresh = null;
    await _storage.delete(key: 'refresh');
    if (refresh != null) {
      try {
        await http.post(
          _u('/api/auth/logout'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'refresh_token': refresh}),
        );
      } catch (_) {}
    }
  }

  Future<bool> _renew() async {
    if (_refresh == null) return false;
    final r = await http.post(
      _u('/api/auth/refresh'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'refresh_token': _refresh}),
    );
    if (r.statusCode != 200) {
      await logout();
      onSignedOut?.call();
      return false;
    }
    await _saveTokens(jsonDecode(r.body));
    return true;
  }

  dynamic _decode(http.Response r) {
    if (r.statusCode == 204) return null;
    final body = r.body.isEmpty ? null : jsonDecode(utf8.decode(r.bodyBytes));
    if (r.statusCode >= 400) {
      final detail = body is Map ? body['detail'] : null;
      final msg = detail is String
          ? detail
          : (detail is List && detail.isNotEmpty ? detail.first['msg'] : 'Error ${r.statusCode}');
      throw ApiException(r.statusCode, msg.toString());
    }
    return body;
  }

  final _http = http.Client();

  Future<dynamic> _send(String method, String path, {Object? body, Map<String, String>? query}) async {
    Future<http.Response> go() async {
      final req = http.Request(method, _u(path, query));
      req.headers['Content-Type'] = 'application/json';
      if (_access != null) req.headers['Authorization'] = 'Bearer $_access';
      if (body != null) req.body = jsonEncode(body);
      return http.Response.fromStream(await _http.send(req));
    }

    if (_access == null && !await _renew()) throw ApiException(401, 'Signed out');
    var r = await go();
    if (r.statusCode == 401 && await _renew()) r = await go();
    return _decode(r);
  }

  /// Multipart upload of one file under the form field `file`.
  /// Multipart upload: every file goes under the form field `file` (several = parts, in order).
  Future<dynamic> upload(String path, List<(Uint8List, String)> files, {String method = 'POST'}) async {
    Future<http.Response> go() async {
      final req = http.MultipartRequest(method, _u(path));
      if (_access != null) req.headers['Authorization'] = 'Bearer $_access';
      for (final (bytes, name) in files) {
        req.files.add(http.MultipartFile.fromBytes('file', bytes, filename: name));
      }
      return http.Response.fromStream(await _http.send(req));
    }

    if (_access == null && !await _renew()) throw ApiException(401, 'Signed out');
    var r = await go();
    if (r.statusCode == 401 && await _renew()) r = await go();
    return _decode(r);
  }

  /// Raw bytes of an authenticated resource (receipt photos).
  Future<Uint8List> bytes(String path) async {
    Future<http.Response> go() =>
        _http.get(_u(path), headers: {if (_access != null) 'Authorization': 'Bearer $_access'});
    if (_access == null && !await _renew()) throw ApiException(401, 'Signed out');
    var r = await go();
    if (r.statusCode == 401 && await _renew()) r = await go();
    if (r.statusCode >= 400) _decode(r);
    return r.bodyBytes;
  }

  /// Starts a slow AI request as a background job (`?background=true` → 202 + job id) and waits for it,
  /// so it survives proxy timeouts and a phone that sleeps mid-request. Older servers answer the plain
  /// request directly; that answer is returned as it is.
  Future<Map<String, dynamic>> _job(String hid, Future<dynamic> started) async {
    final r = await started;
    if (r is Map && r['job_id'] is String && r['status'] == 'running') {
      return pollJob(() async => Map<String, dynamic>.from(await get('${_h(hid)}/jobs/${r['job_id']}')));
    }
    return Map<String, dynamic>.from(r as Map);
  }

  /// A crash the app caught, for the server to forward to the error tracker. Only when signed in; never throws.
  Future<void> reportError(Map<String, dynamic> report) async {
    if (!signedIn) return;
    try {
      await post('/api/client-errors', report);
    } catch (_) {}
  }

  Future<dynamic> get(String p, [Map<String, String>? q]) => _send('GET', p, query: q);
  Future<dynamic> post(String p, [Object? b]) => _send('POST', p, body: b ?? {});
  Future<dynamic> patch(String p, Object b) => _send('PATCH', p, body: b);
  Future<dynamic> delete(String p) => _send('DELETE', p);

  // --- typed helpers ------------------------------------------------------
  /// What deleting your account would take with it.
  Future<Map<String, dynamic>> deletionPlan() async =>
      Map<String, dynamic>.from(await get('/api/auth/me/deletion') as Map);
  Future<void> deleteAccount(String password, {bool deleteHouseholds = false}) => _send(
    'DELETE',
    '/api/auth/me',
    body: {'password': password, 'delete_households': deleteHouseholds},
  );

  Future<List<Household>> households() async =>
      (await get('/api/households') as List).map((e) => Household.fromJson(e)).toList();
  Future<Household> createHousehold(String name) async =>
      Household.fromJson(await post('/api/households', {'name': name}));

  String _h(String hid) => '/api/households/$hid';

  Future<List<Location>> locations(String hid) async =>
      (await get('${_h(hid)}/locations') as List).map((e) => Location.fromJson(e)).toList();
  Future<List<Store>> stores(String hid) async =>
      (await get('${_h(hid)}/stores') as List).map((e) => Store.fromJson(e)).toList();
  Future<Store> addStore(String hid, String name) async =>
      Store.fromJson(await post('${_h(hid)}/stores', {'name': name}));
  Future<Store> store(String hid, String id) async => Store.fromJson(await get('${_h(hid)}/stores/$id'));
  Future<Store> updateStore(String hid, String id, Map<String, dynamic> body) async =>
      Store.fromJson(await patch('${_h(hid)}/stores/$id', body));

  /// Every store with its pin (lat/lon or null) and visits / spending there.
  Future<List<Map<String, dynamic>>> storeMap(String hid) async => [
    for (final x in await get('${_h(hid)}/stores/map') as List) Map<String, dynamic>.from(x),
  ];
  Future<Map<String, dynamic>> storeSummary(String hid, String id) async =>
      Map<String, dynamic>.from(await get('${_h(hid)}/stores/$id/summary'));

  /// Home on the map (for the travel stat): (lat, lon) or null.
  Future<(double, double)?> home(String hid) async {
    final j = await get('${_h(hid)}/home') as Map;
    return j['lat'] == null ? null : ((j['lat'] as num).toDouble(), (j['lon'] as num).toDouble());
  }

  Future<void> setHome(String hid, double? lat, double? lon) =>
      _send('PUT', '${_h(hid)}/home', body: {'lat': lat, 'lon': lon});

  /// Fun stats: home turf, trips, favourite days and times, travel, minimarkets vs supermarkets.
  Future<Map<String, dynamic>> funStats(String hid, {int days = 365}) async =>
      Map<String, dynamic>.from(await get('${_h(hid)}/stats', {'days': '$days'}));

  /// Look the store up on OpenStreetMap now (address, then name).
  Future<Store> geocodeStore(String hid, String id) async =>
      Store.fromJson(await post('${_h(hid)}/stores/$id/geocode'));

  Future<List<StockProduct>> stock(String hid) async =>
      (await get('${_h(hid)}/stock') as List).map((e) => StockProduct.fromJson(e)).toList();
  Future<List<Product>> products(String hid, {String? q}) async =>
      (await get('${_h(hid)}/products', q == null || q.isEmpty ? null : {'q': q}) as List)
          .map((e) => Product.fromJson(e))
          .toList();
  Future<Product> product(String hid, String pid) async => Product.fromJson(await get('${_h(hid)}/products/$pid'));
  Future<Product> createProduct(String hid, Map<String, dynamic> body) async =>
      Product.fromJson(await post('${_h(hid)}/products', body));
  Future<Product> updateProduct(String hid, String pid, Map<String, dynamic> body) async =>
      Product.fromJson(await patch('${_h(hid)}/products/$pid', body));
  Future<List<PricePoint>> prices(String hid, String pid) async =>
      (await get('${_h(hid)}/products/$pid/prices') as List).map((e) => PricePoint.fromJson(e)).toList();
  Future<List<String>> categories(String hid) async => List<String>.from(await get('${_h(hid)}/categories'));
  Future<Product> addBarcode(String hid, String pid, String code) async =>
      Product.fromJson(await post('${_h(hid)}/products/$pid/barcodes?barcode=${Uri.encodeQueryComponent(code)}'));

  /// Photo of a pack -> suggested name/brand/size/category and the photo's URL (ChatGPT reads it).
  Future<Map<String, dynamic>> identifyProduct(String hid, Uint8List photo) =>
      _job(hid, upload('${_h(hid)}/products/identify?background=true', [(photo, 'product.jpg')]));
  Future<BarcodeResult> barcode(String hid, String code) async =>
      BarcodeResult.fromJson(await get('${_h(hid)}/barcodes/${Uri.encodeComponent(code)}'));

  /// Returns the purchase's stock event id (for undo).
  Future<String?> purchase(String hid, Map<String, dynamic> body) async =>
      (await post('${_h(hid)}/stock/purchase', body) as Map)['event_id'] as String?;
  Future<Map<String, dynamic>> spending(String hid, int days) async =>
      Map<String, dynamic>.from(await get('${_h(hid)}/stock/spending', {'days': '$days'}));
  Future<Map<String, dynamic>> cook(String hid, String? note) =>
      _job(hid, post('${_h(hid)}/cook?background=true', {'note': note}));
  Future<Map<String, dynamic>> contribute(String hid, String pid) async =>
      Map<String, dynamic>.from(await post('${_h(hid)}/products/$pid/contribute'));

  /// A purchase, returning the new batch (id, event_id...).
  Future<Map<String, dynamic>> purchaseEntry(String hid, Map<String, dynamic> body) async =>
      Map<String, dynamic>.from(await post('${_h(hid)}/stock/purchase', body));
  Future<void> patchEntry(String hid, String entryId, Map<String, dynamic> body) =>
      patch('${_h(hid)}/stock/entries/$entryId', body);

  /// Photo of a printed date -> {"date": "YYYY-MM-DD" | null, "printed": text}.
  Future<Map<String, dynamic>> readDate(String hid, Uint8List photo) =>
      _job(hid, upload('${_h(hid)}/stock/read-date?background=true', [(photo, 'date.jpg')]));

  /// What shops that publish prices online (Mangusa) charge for this product, matched by barcode.
  Future<List<Map<String, dynamic>>> marketPrices(String hid, String pid) async => [
    for (final x in await get('${_h(hid)}/products/$pid/market') as List) Map<String, dynamic>.from(x),
  ];

  /// Open shopping items that an online shop lists: item id -> offer.
  Future<Map<String, Map<String, dynamic>>> shoppingMarket(String hid) async => {
    for (final e in (await get('${_h(hid)}/shopping/market') as Map).entries) e.key as String: Map<String, dynamic>.from(e.value),
  };

  /// A deli / scale label photo -> {name, weight_kg, price_per_kg, total, best_before, packed_on}.
  Future<Map<String, dynamic>> readLabel(String hid, Uint8List photo) =>
      _job(hid, upload('${_h(hid)}/stock/read-label?background=true', [(photo, 'label.jpg')]));

  /// Spending per Nutri-Score grade / NOVA group over the last [days].
  Future<Map<String, dynamic>> nutrition(String hid, int days) async =>
      Map<String, dynamic>.from(await get('${_h(hid)}/stock/nutrition', {'days': '$days'}));

  /// Similar products (same category, a shared name word) by their latest price per kg / l / piece.
  Future<List<Map<String, dynamic>>> compareSizes(String hid, String pid) async => [
    for (final x in await get('${_h(hid)}/products/$pid/compare') as List) Map<String, dynamic>.from(x),
  ];
  Future<List<Map<String, dynamic>>> shoppingByStore(String hid) async => [
    for (final g in await get('${_h(hid)}/shopping/by-store') as List) Map<String, dynamic>.from(g),
  ];

  /// Per open item: latest price per store, cheapest and usual store, and a "cheaper at..." hint.
  Future<List<Map<String, dynamic>>> shoppingPrices(String hid) async => [
    for (final x in await get('${_h(hid)}/shopping/prices') as List) Map<String, dynamic>.from(x),
  ];
  Future<Map<String, dynamic>> month(String hid) async =>
      Map<String, dynamic>.from(await get('${_h(hid)}/stock/month'));
  Future<List<Map<String, dynamic>>> priceChanges(String hid, int days) async => [
    for (final x in await get('${_h(hid)}/stock/price-changes', {'days': '$days'}) as List)
      Map<String, dynamic>.from(x),
  ];
  /// Online shop prices against what the receipts say was paid there; `days` null = all time.
  Future<Map<String, dynamic>> priceCheck(String hid, int? days) async => Map<String, dynamic>.from(
    await get('${_h(hid)}/shopping/market/receipt-check', {if (days != null) 'days': '$days'}),
  );
  Future<List<Map<String, dynamic>>> activity(String hid) async => [
    for (final x in await get('${_h(hid)}/stock/activity') as List) Map<String, dynamic>.from(x),
  ];
  Future<Household> updateHousehold(String hid, Map<String, dynamic> body) async =>
      Household.fromJson(await patch('/api/households/$hid', body));
  // --- recipes & week plan --------------------------------------------------
  Future<List<Map<String, dynamic>>> recipes(String hid) async => [
    for (final r in await get('${_h(hid)}/recipes') as List) Map<String, dynamic>.from(r),
  ];
  Future<Map<String, dynamic>> recipe(String hid, String id) async =>
      Map<String, dynamic>.from(await get('${_h(hid)}/recipes/$id'));
  Future<Map<String, dynamic>> saveRecipe(String hid, Map<String, dynamic> body) async =>
      Map<String, dynamic>.from(await post('${_h(hid)}/recipes', body));
  Future<void> deleteRecipe(String hid, String id) => delete('${_h(hid)}/recipes/$id');
  /// A proposed week of dinners from the pantry and the cheapest known prices (saves nothing).
  Future<Map<String, dynamic>> planSuggest(String hid, {int days = 7, String? note}) =>
      _job(hid, post('${_h(hid)}/plan/suggest?background=true', {'days': days, if (note != null && note.isNotEmpty) 'note': note}));

  /// Accept a proposal: recipes, the week plan and the shopping list are made. Returns the names put on the list.
  Future<List<String>> planApply(String hid, List<dynamic> days) async =>
      List<String>.from((await post('${_h(hid)}/plan/apply', {'days': days}))['added_to_list'] as List);

  /// A recipe from a web page (its schema.org data, else ChatGPT reads it).
  /// [ai] false: only the page's own recipe data, never ChatGPT.
  Future<Map<String, dynamic>> importRecipe(String hid, String url, {bool ai = true}) async =>
      Map<String, dynamic>.from(await post('${_h(hid)}/recipes/import', {'url': url, 'ai': ai}));
  Future<List<String>> missingToList(String hid, String id) async =>
      List<String>.from((await post('${_h(hid)}/recipes/$id/missing-to-list'))['added'] as List);
  Future<Map<String, dynamic>> cooked(String hid, String id, List<Map<String, dynamic>> items) async =>
      Map<String, dynamic>.from(await post('${_h(hid)}/recipes/$id/cooked', {'items': items}));
  Future<List<Map<String, dynamic>>> plan(String hid) async => [
    for (final d in await get('${_h(hid)}/plan') as List) Map<String, dynamic>.from(d),
  ];
  Future<void> setPlan(String hid, String day, {String? recipeId, String? note}) =>
      _send('PUT', '${_h(hid)}/plan/$day', body: {'recipe_id': recipeId, 'note': note});
  Future<List<String>> planToShopping(String hid) async =>
      List<String>.from((await post('${_h(hid)}/plan/shopping') as Map)['added']);
  Future<Product> setProductPhoto(String hid, String pid, Uint8List photo) async =>
      Product.fromJson(await upload('${_h(hid)}/products/$pid/photo', [(photo, 'product.jpg')]));
  Future<Product> removeProductPhoto(String hid, String pid) async =>
      Product.fromJson(await delete('${_h(hid)}/products/$pid/photo'));
  Future<Product> restoreProductPhoto(String hid, String pid) async =>
      Product.fromJson(await post('${_h(hid)}/products/$pid/photo/restore'));
  Future<Map<String, dynamic>> createApiKey(String hid, String name, {bool readOnly = false}) async =>
      Map<String, dynamic>.from(await post('${_h(hid)}/api-keys', {'name': name, 'read_only': readOnly}));
  // --- server admin (users with is_admin) ------------------------------------------
  Future<Map<String, dynamic>> me() async => Map<String, dynamic>.from(await get('/api/auth/me'));
  Future<Map<String, dynamic>> adminOverview() async => Map<String, dynamic>.from(await get('/api/admin/overview'));
  Future<List<Map<String, dynamic>>> adminUsers() async => [
    for (final u in await get('/api/admin/users') as List) Map<String, dynamic>.from(u),
  ];
  Future<List<Map<String, dynamic>>> adminHouseholds() async => [
    for (final h in await get('/api/admin/households') as List) Map<String, dynamic>.from(h),
  ];
  Future<String> adminResetPassword(String userId) async =>
      (await post('/api/admin/users/$userId/reset-password'))['temporary_password'] as String;
  Future<int> adminSignOut(String userId) async =>
      (await post('/api/admin/users/$userId/sign-out'))['signed_out_sessions'] as int;
  Future<void> adminSetAdmin(String userId, bool isAdmin) =>
      patch('/api/admin/users/$userId', {'is_admin': isAdmin});

  Future<List<Map<String, dynamic>>> apiKeys(String hid) async => [
    for (final k in await get('${_h(hid)}/api-keys') as List) Map<String, dynamic>.from(k),
  ];
  Future<void> deleteApiKey(String hid, String id) => delete('${_h(hid)}/api-keys/$id');
  Future<void> undoStock(String hid, List<String> eventIds) => post('${_h(hid)}/stock/undo', {'event_ids': eventIds});
  Future<Map<String, dynamic>> consume(String hid, String pid, double qty, {bool spoiled = false}) async =>
      Map<String, dynamic>.from(
        await post('${_h(hid)}/stock/consume', {'product_id': pid, 'quantity': qty, 'spoiled': spoiled}),
      );
  Future<void> openPack(String hid, String pid) => post('${_h(hid)}/stock/open', {'product_id': pid});

  Future<List<ShoppingItem>> shopping(String hid, {bool includeDone = false}) async =>
      (await get('${_h(hid)}/shopping', includeDone ? {'include_done': 'true'} : null) as List)
          .map((e) => ShoppingItem.fromJson(e))
          .toList();
  Future<void> addShopping(String hid, {String? name, String? productId, double quantity = 1}) =>
      post('${_h(hid)}/shopping', {'name': name, 'product_id': productId, 'quantity': quantity});
  /// Tick or untick. A tick carries when it happened (an offline tick is sent later with its own time),
  /// the phone's calendar day and, when known, the store you're in: Kasita learns each store's walk from it.
  Future<void> setShoppingDone(String hid, String id, bool done, {DateTime? at, String? storeId}) {
    final when = at ?? DateTime.now();
    return patch('${_h(hid)}/shopping/$id', {
      'done': done,
      if (done) 'ticked_at': when.toUtc().toIso8601String(),
      if (done) 'local_day': when.toLocal().toIso8601String().substring(0, 10),
      if (done && storeId != null) 'store_id': storeId,
    });
  }

  /// The open list's place in your walk through a store: {store_id, store, trips, rank: {item id: 0..1 | null}, stores}.
  Future<Map<String, dynamic>> shoppingRoute(String hid, {String? storeId}) async => Map<String, dynamic>.from(
    await get('${_h(hid)}/shopping/route', storeId == null ? null : {'store_id': storeId}),
  );

  /// A month of groceries in Securo next to Kasita's receipts ("2026-09"; null = this month).
  Future<Map<String, dynamic>> securoGroceries(String hid, {String? month}) async => Map<String, dynamic>.from(
    await get('${_h(hid)}/integrations/securo/groceries', month == null ? null : {'month': month}),
  );
  Future<void> deleteShopping(String hid, String id) => delete('${_h(hid)}/shopping/$id');
  Future<void> clearDone(String hid) => post('${_h(hid)}/shopping/clear-done');
  Future<void> refill(String hid) => post('${_h(hid)}/shopping/refill');

  Future<List<Member>> members(String hid) async =>
      (await get('${_h(hid)}/members') as List).map((e) => Member.fromJson(e)).toList();
  Future<Map<String, dynamic>> createInvite(String hid, {bool ownHousehold = false}) async =>
      Map<String, dynamic>.from(await post('${_h(hid)}/invites', {'own_household': ownHousehold}));

  // --- receipts -----------------------------------------------------------
  Future<List<Receipt>> receipts(String hid) async =>
      (await get('${_h(hid)}/receipts') as List).map((e) => Receipt.fromJson(e)).toList();
  Future<Receipt> receipt(String hid, String id) async => Receipt.fromJson(await get('${_h(hid)}/receipts/$id'));

  /// One photo, or the parts of a long receipt from top to bottom.
  Future<Receipt> uploadReceipt(String hid, List<(Uint8List, String)> parts) async =>
      Receipt.fromJson(await upload('${_h(hid)}/receipts', parts));
  Future<Uint8List> receiptImage(String hid, String id) => bytes('${_h(hid)}/receipts/$id/image');
  Future<Receipt> reparseReceipt(String hid, String id) async =>
      Receipt.fromJson(await post('${_h(hid)}/receipts/$id/parse'));
  Future<Receipt> updateReceipt(String hid, String id, Map<String, dynamic> body) async =>
      Receipt.fromJson(await patch('${_h(hid)}/receipts/$id', body));
  Future<void> updateReceiptLine(String hid, String id, String lineId, Map<String, dynamic> body) =>
      patch('${_h(hid)}/receipts/$id/lines/$lineId', body);

  /// The pack just scanned is this line ([lineId]), or (scan them all) whichever open line fits best.
  /// Send [barcode], or [productId] after an unknown barcode was named in the app.
  Future<ReceiptScanResult> scanForReceipt(
    String hid,
    String id, {
    String? lineId,
    String? barcode,
    String? productId,
  }) async => ReceiptScanResult.fromJson(
    await post('${_h(hid)}/receipts/$id/${lineId == null ? '' : 'lines/$lineId/'}scan', {
      'barcode': barcode,
      'product_id': productId,
    }),
  );
  Future<Receipt> moveReceiptLink(String hid, String id, String lineId, String toLineId) async =>
      Receipt.fromJson(await post('${_h(hid)}/receipts/$id/lines/$lineId/move', {'to_line_id': toLineId}));
  Future<void> addReceiptLine(String hid, String id, Map<String, dynamic> body) =>
      post('${_h(hid)}/receipts/$id/lines', body);
  Future<void> deleteReceiptLine(String hid, String id, String lineId) =>
      delete('${_h(hid)}/receipts/$id/lines/$lineId');
  Future<Map<String, dynamic>> confirmReceipt(String hid, String id, {String? locationId}) async =>
      Map<String, dynamic>.from(await post('${_h(hid)}/receipts/$id/confirm', {'location_id': locationId}));
  Future<void> deleteReceipt(String hid, String id) => delete('${_h(hid)}/receipts/$id');

  // --- bills (utilities, booked in Securo) -----------------------------------
  Future<List<Bill>> bills(String hid) async =>
      (await get('${_h(hid)}/bills') as List).map((e) => Bill.fromJson(e)).toList();
  Future<Bill> bill(String hid, String id) async => Bill.fromJson(await get('${_h(hid)}/bills/$id'));

  /// One bill: a photo, or its pages in order.
  Future<Bill> uploadBill(String hid, List<(Uint8List, String)> pages) async =>
      Bill.fromJson(await upload('${_h(hid)}/bills', pages));

  /// Start over: new photos replace the old ones and the bill is read again.
  Future<Bill> replaceBillPhotos(String hid, String id, List<(Uint8List, String)> pages) async =>
      Bill.fromJson(await upload('${_h(hid)}/bills/$id/photos', pages, method: 'PUT'));

  /// A bill without a photo, typed in.
  Future<Bill> addBillByHand(String hid, Map<String, dynamic> body) async =>
      Bill.fromJson(await post('${_h(hid)}/bills/manual', body));
  Future<Uint8List> billImage(String hid, String id) => bytes('${_h(hid)}/bills/$id/image');
  Future<Bill> updateBill(String hid, String id, Map<String, dynamic> body) async =>
      Bill.fromJson(await patch('${_h(hid)}/bills/$id', body));
  Future<Bill> reparseBill(String hid, String id) async => Bill.fromJson(await post('${_h(hid)}/bills/$id/parse'));
  Future<void> deleteBill(String hid, String id) => delete('${_h(hid)}/bills/$id');
  Future<Bill> unlinkBill(String hid, String id) async =>
      Bill.fromJson(await delete('${_h(hid)}/bills/$id/securo-link'));
  Future<List<SecuroPayment>> billPayments(String hid, List<String> ids) async =>
      (await post('${_h(hid)}/bills/payment-candidates', {'bill_ids': ids}) as List)
          .map((e) => SecuroPayment.fromJson(e))
          .toList();
  Future<List<SecuroAccount>> securoAccounts(String hid) async =>
      (await get('${_h(hid)}/bills/securo-accounts') as List).map((e) => SecuroAccount.fromJson(e)).toList();

  /// Book the bills on an existing payment. Returns the note written and anything skipped.
  Future<Map<String, dynamic>> linkBills(
    String hid,
    List<String> ids,
    String txId, {
    bool photos = true,
    bool category = true,
    bool note = true,
  }) async => Map<String, dynamic>.from(
    await post('${_h(hid)}/bills/link', {
      'bill_ids': ids,
      'transaction_id': txId,
      'attach_photos': photos,
      'set_category': category,
      'add_note': note,
    }),
  );

  /// No payment in Securo yet (cash, or it never came in): create it there.
  Future<Map<String, dynamic>> recordBills(
    String hid,
    List<String> ids,
    String accountId,
    DateTime date, {
    String? description,
  }) async => Map<String, dynamic>.from(
    await post('${_h(hid)}/bills/record', {
      'bill_ids': ids,
      'account_id': accountId,
      'date': date.toIso8601String().substring(0, 10),
      if (description != null && description.isNotEmpty) 'description': description,
    }),
  );

  // --- ChatGPT (reads receipts) --------------------------------------------
  String _gpt(String hid) => '${_h(hid)}/integrations/chatgpt';
  Future<ChatGPTStatus> chatgpt(String hid) async => ChatGPTStatus.fromJson(await get(_gpt(hid)));
  Future<ChatGPTStatus> chatgptConnect(String hid) async => ChatGPTStatus.fromJson(await post('${_gpt(hid)}/connect'));
  Future<ChatGPTStatus> chatgptPoll(String hid) async => ChatGPTStatus.fromJson(await post('${_gpt(hid)}/poll'));
  Future<List<String>> chatgptModels(String hid) async => List<String>.from(await get('${_gpt(hid)}/models'));
  Future<ChatGPTStatus> chatgptSetModel(String hid, String model) async =>
      ChatGPTStatus.fromJson(await patch(_gpt(hid), {'model': model}));
  Future<void> chatgptDisconnect(String hid) => delete(_gpt(hid));

  // --- Securo (finance app) ------------------------------------------------
  String _sec(String hid) => '${_h(hid)}/integrations/securo';
  Future<Map<String, dynamic>> securo(String hid) async => Map<String, dynamic>.from(await get(_sec(hid)));
  Future<Map<String, dynamic>> securoConnect(String hid, String url, String email, String password) async =>
      Map<String, dynamic>.from(await post(_sec(hid), {'url': url, 'email': email, 'password': password}));
  Future<void> securoDisconnect(String hid) => delete(_sec(hid));
  Future<List<SecuroPayment>> securoCandidates(String hid, String receiptId) async =>
      (await get('${_h(hid)}/receipts/$receiptId/securo-candidates') as List)
          .map((e) => SecuroPayment.fromJson(e))
          .toList();
  Future<Receipt> securoLink(String hid, String receiptId, String txId, {bool photo = true, bool note = true}) async =>
      Receipt.fromJson(
        await post('${_h(hid)}/receipts/$receiptId/securo-link', {
          'transaction_id': txId,
          'attach_photo': photo,
          'add_note': note,
        }),
      );
  Future<Receipt> securoUnlink(String hid, String receiptId) async =>
      Receipt.fromJson(await delete('${_h(hid)}/receipts/$receiptId/securo-link'));
}
