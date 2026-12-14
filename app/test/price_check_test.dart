import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kasita/api.dart';
import 'package:kasita/i18n.dart';
import 'package:kasita/main.dart';
import 'package:kasita/models.dart';
import 'package:kasita/screens/price_check.dart';
import 'package:kasita/state.dart';

class _FakeApi extends Api {
  final calls = <int?>[];
  Object? failWith;
  Map<String, dynamic> answer = {'rows': [], 'summary': {}};

  @override
  Future<Map<String, dynamic>> priceCheck(String hid, int? days) async {
    calls.add(days);
    final e = failWith;
    if (e != null) throw e;
    return answer;
  }
}

Map<String, dynamic> _row(String product, String status, String paid, String online,
        {String basis = 'that day', String diff = '0.00', String pct = '0.0'}) =>
    {
      'product': product, 'store': 'Mangusa Hypermarket B.V.', 'date': '2026-12-01', 'paid': paid,
      'online': online, 'difference': diff, 'percent': pct, 'status': status, 'basis': basis,
    };

Future<void> _open(WidgetTester t, _FakeApi api) async {
  final s = AppState(api: api);
  s.household = Household.fromJson({'id': 'h1', 'name': 'Home', 'currency': 'XCG'});
  await t.pumpWidget(MaterialApp(home: Kasita(state: s, child: const PriceCheckScreen())));
  await t.pump();
  await t.pump();
}

void main() {
  tearDown(() => installTable({}));

  testWidgets('shows the summary and one row per purchase with the difference', (t) async {
    final api = _FakeApi()
      ..answer = {
        'rows': [
          _row('Colgate', 'paid_more', '11.00', '10.00', diff: '1.00', pct: '10.0'),
          _row('Great Dogs', 'same', '16.95', '16.95'),
        ],
        'summary': {'compared': 2, 'same': 1, 'differ': 1, 'proven_compared': 2, 'proven_differ': 1},
      };
    await _open(t, api);
    expect(find.text('2 compared: 1 match, 1 differ'), findsOneWidget);
    expect(find.text('Colgate'), findsOneWidget);
    expect(find.text('Paid XCG 11.00 · online XCG 10.00'), findsOneWidget);
    expect(find.text('+1.00\n10.0%'), findsOneWidget);
    expect(find.text('Paid XCG 16.95 · online XCG 16.95'), findsOneWidget);
    expect(find.byIcon(Icons.arrow_upward), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);
    // proven rows: no "cannot prove" note, no "from today" line
    expect(find.textContaining('cannot prove'), findsNothing);
    expect(find.text('Online price is from today, not that day'), findsNothing);
  });

  testWidgets("rows compared with today's price say so, and the screen warns they prove nothing", (t) async {
    final api = _FakeApi()
      ..answer = {
        'rows': [_row('Great Dogs', 'same', '16.95', '16.95', basis: 'current')],
        'summary': {'compared': 1, 'same': 1, 'differ': 0, 'proven_compared': 0, 'proven_differ': 0},
      };
    await _open(t, api);
    expect(find.text('Online price is from today, not that day'), findsOneWidget);
    expect(find.textContaining('cannot prove a difference'), findsOneWidget);
  });

  testWidgets('nothing to compare shows the explanation', (t) async {
    await _open(t, _FakeApi());
    expect(find.text('Nothing to compare yet'), findsOneWidget);
    expect(find.textContaining('Mangusa'), findsOneWidget);
  });

  testWidgets('switching the period asks the server again with that many days', (t) async {
    final api = _FakeApi();
    await _open(t, api);
    expect(api.calls, [90]); // opens on 90 days
    await t.tap(find.text('30 days'));
    await t.pump();
    await t.tap(find.text('All time'));
    await t.pump();
    expect(api.calls, [90, 30, null]);
  });

  testWidgets('a failed request shows the message and an empty list, not a spinner', (t) async {
    final api = _FakeApi()..failWith = ApiException(502, 'Server unreachable');
    await _open(t, api);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Nothing to compare yet'), findsOneWidget);
    expect(find.text('Server unreachable'), findsOneWidget);
  });

  testWidgets('texts follow the chosen language', (t) async {
    installTable({
      'Nothing to compare yet': 'Nog niets om te vergelijken',
      'Shop prices vs receipts': 'Winkelprijzen vs bonnetjes',
      '{} compared: {} match, {} differ': '{} vergeleken: {} kloppen, {} verschillen',
      'Paid {} {} · online {} {}': 'Betaald {} {} · online {} {}',
    });
    await _open(t, _FakeApi());
    expect(find.text('Winkelprijzen vs bonnetjes'), findsOneWidget);
    expect(find.text('Nog niets om te vergelijken'), findsOneWidget);
    final api = _FakeApi()
      ..answer = {
        'rows': [_row('Great Dogs', 'same', '16.95', '16.95')],
        'summary': {'compared': 1, 'same': 1, 'differ': 0, 'proven_compared': 1, 'proven_differ': 0},
      };
    await t.pumpWidget(const SizedBox()); // a fresh screen, not the same one refreshed
    await _open(t, api);
    expect(find.text('1 vergeleken: 1 kloppen, 0 verschillen'), findsOneWidget);
    expect(find.text('Betaald XCG 16.95 · online XCG 16.95'), findsOneWidget);
  });
}
