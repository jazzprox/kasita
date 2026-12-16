import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kasita/api.dart';
import 'package:kasita/i18n.dart';
import 'package:kasita/main.dart';
import 'package:kasita/screens/delete_account.dart';
import 'package:kasita/state.dart';

class _FakeApi extends Api {
  Map<String, dynamic> answer = {'households': [], 'last_admin': false};
  final deleted = <(String, bool)>[];
  Object? failWith;

  @override
  Future<Map<String, dynamic>> deletionPlan() async => answer;

  @override
  Future<void> deleteAccount(String password, {bool deleteHouseholds = false}) async {
    final e = failWith;
    if (e != null) throw e;
    deleted.add((password, deleteHouseholds));
  }
}

class _FakeState extends AppState {
  _FakeState(Api api) : super(api: api);
  bool gone = false;
  @override
  Future<void> accountDeleted() async => gone = true;
}

Future<_FakeState> _open(WidgetTester t, _FakeApi api) async {
  t.view.physicalSize = const Size(800, 1600);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final s = _FakeState(api);
  await t.pumpWidget(MaterialApp(home: Kasita(state: s, child: const DeleteAccountScreen())));
  await t.pumpAndSettle();
  return s;
}

Finder get _button => find.widgetWithText(FilledButton, 'Delete account');

Future<void> _confirm(WidgetTester t) async {
  await t.tap(_button);
  await t.pumpAndSettle();
  await t.tap(_button.last); // the one in the "are you sure" dialog
  await t.pumpAndSettle();
}

void main() {
  tearDown(() => installTable({}));

  testWidgets('asks for the password and a last confirmation before deleting', (t) async {
    final api = _FakeApi();
    final s = await _open(t, api);
    await t.tap(_button);
    await t.pumpAndSettle();
    expect(find.text('Enter your password'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'secret password');
    await t.tap(_button);
    await t.pumpAndSettle();
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(api.deleted, isEmpty);
    await _confirm(t);
    expect(api.deleted, [('secret password', false)]);
    expect(s.gone, isTrue);
  });

  testWidgets('a household only you own is deleted only after ticking the box', (t) async {
    final api = _FakeApi()
      ..answer = {
        'households': [
          {'id': 'h1', 'name': 'Our home', 'other_members': 2},
        ],
        'last_admin': false,
      };
    await _open(t, api);
    expect(find.text('Our home'), findsOneWidget);
    expect(find.text('Other members who lose it: 2'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'secret password');
    await t.tap(_button);
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await t.tap(find.text('Delete these households too'));
    await t.pump();
    await _confirm(t);
    expect(api.deleted, [('secret password', true)]);
  });

  testWidgets('a wrong password is shown and nothing changes', (t) async {
    final api = _FakeApi()..failWith = ApiException(400, 'Current password is wrong');
    final s = await _open(t, api);
    await t.enterText(find.byType(TextField), 'nope');
    await _confirm(t);
    expect(find.text('Current password is wrong'), findsOneWidget);
    expect(s.gone, isFalse);
  });

  testWidgets('the only server administrator gets no delete button', (t) async {
    await _open(t, _FakeApi()..answer = {'households': [], 'last_admin': true});
    expect(find.textContaining('only server administrator'), findsOneWidget);
    expect(_button, findsNothing);
  });
}
