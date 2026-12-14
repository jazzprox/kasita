import 'package:flutter_test/flutter_test.dart';
import 'package:kasita/api.dart';
import 'package:kasita/models.dart';
import 'package:kasita/state.dart';
import 'package:kasita/widgets.dart';

/// An Api that answers the product list from memory and counts the requests.
class _FakeApi extends Api {
  int requests = 0;
  Object? failWith;
  Duration delay = Duration.zero;
  List<String> names = ['Rice', 'Milk'];

  @override
  Future<List<Product>> products(String hid, {String? q}) async {
    requests++;
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    final error = failWith;
    if (error != null) throw error;
    return [for (final n in names) Product.fromJson({'id': '$hid-$n', 'name': n})];
  }
}

AppState _state(_FakeApi api, {String household = 'h1'}) {
  final s = AppState(api: api);
  s.household = Household.fromJson({'id': household, 'name': 'Home', 'currency': 'XCG'});
  return s;
}

void main() {
  group('shared product list', () {
    test('a second screen reuses the list while nothing changed', () async {
      final api = _FakeApi();
      final s = _state(api);
      final a = await s.loadProducts();
      final b = await s.loadProducts();
      expect(api.requests, 1);
      expect(a.map((p) => p.name), ['Rice', 'Milk']);
      expect(identical(a, b), isTrue);
    });

    test('screens that open together share one request', () async {
      final api = _FakeApi()..delay = const Duration(milliseconds: 20);
      final s = _state(api);
      final all = await Future.wait([s.loadProducts(), s.loadProducts(), s.loadProducts()]);
      expect(api.requests, 1);
      expect(all.map((l) => l.length), [2, 2, 2]);
    });

    test('a change on this device (revision) makes the next call ask again', () async {
      final api = _FakeApi();
      final s = _state(api);
      await s.loadProducts();
      api.names = ['Rice', 'Milk', 'Eggs'];
      s.changed();
      expect((await s.loadProducts()).length, 3);
      expect(api.requests, 2);
    });

    test('force always asks', () async {
      final api = _FakeApi();
      final s = _state(api);
      await s.loadProducts();
      await s.loadProducts(force: true);
      expect(api.requests, 2);
    });

    test('a request that started before a change does not become the cache', () async {
      final api = _FakeApi()..delay = const Duration(milliseconds: 30);
      final s = _state(api);
      final slow = s.loadProducts(); // asks with the old revision
      s.changed(); // the stock changed meanwhile
      await slow;
      api.delay = Duration.zero;
      api.names = ['Rice', 'Milk', 'Eggs'];
      expect((await s.loadProducts()).length, 3, reason: 'the stale answer must not be reused');
      expect(api.requests, 2);
    });

    test('switching household never shows the other household\'s list', () async {
      final api = _FakeApi();
      final s = _state(api);
      expect((await s.loadProducts()).first.id, 'h1-Rice');
      s.household = Household.fromJson({'id': 'h2', 'name': 'Other', 'currency': 'XCG'});
      expect((await s.loadProducts()).first.id, 'h2-Rice');
      expect(api.requests, 2);
    });

    test('an error is passed on and is not cached', () async {
      final api = _FakeApi()..failWith = ApiException(500, 'down');
      final s = _state(api);
      await expectLater(s.loadProducts(), throwsA(isA<ApiException>()));
      api.failWith = null;
      expect((await s.loadProducts()).length, 2);
      expect(api.requests, 2);
    });

    test('the shared list is read-only, so a screen cannot reorder it for the others', () async {
      final s = _state(_FakeApi());
      final list = await s.loadProducts();
      expect(() => list.sort((a, b) => a.name.compareTo(b.name)), throwsUnsupportedError);
      expect([...list]..sort((a, b) => a.name.compareTo(b.name)), isNotEmpty); // a copy is fine
    });
  });

  group('small copies of photos', () {
    const kasita = 'https://kasita.jazzproxy.com/api/product-images/6c621fba-cbb7-48ac-9c28-25919fff7a42/0123456789abcdef0123456789abcdef.jpg';
    test('photos taken in Kasita ask for the smallest copy that is still sharp', () {
      expect(ProductThumb.sized(kasita, 44 * 2.0), '$kasita?w=96'); // 88 px
      expect(ProductThumb.sized(kasita, 44 * 3.0), '$kasita?w=160'); // 132 px
      expect(ProductThumb.sized(kasita, 56 * 3.0), '$kasita?w=320'); // 168 px
      expect(ProductThumb.sized(kasita, 72 * 3.5), '$kasita?w=320');
    });
    test('other pictures and urls that already have a query are left alone', () {
      const off = 'https://images.openfoodfacts.org/images/products/123/front_en.4.400.jpg';
      expect(ProductThumb.sized(off, 132), off);
      expect(ProductThumb.sized('$kasita?w=96', 132), '$kasita?w=96');
    });
  });
}
