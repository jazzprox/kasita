import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kasita/i18n.dart';

Map<String, String> _load(String lang) =>
    (jsonDecode(File('assets/i18n/$lang.json').readAsStringSync()) as Map<String, dynamic>)
        .map((k, v) => MapEntry(k, '$v'));

void main() {
  tearDown(() => installTable({}));

  test('what the server says is shown in the chosen language', () {
    installTable(_load('nl'));
    expect(tr('Wrong email or password'), 'Onjuist e-mailadres of wachtwoord');
    expect(tr('Too many failed attempts, try again later'), 'Te veel mislukte pogingen, probeer het later opnieuw');
    installTable(_load('pap'));
    expect(tr('Wrong email or password'), 'Email òf palabra di pas robes');
    expect(tr('Receipt not found'), 'Bòn no a haña');
  });

  test('messages with a variable part are matched as templates, and the variable is kept', () {
    installTable(_load('nl'));
    expect(tr('Not a valid barcode: 12345'), 'Geen geldige barcode: 12345');
    expect(tr('At most 4 photos per receipt'), "Maximaal 4 foto's per bonnetje");
    expect(tr('Securo answered 502: bad gateway'), 'Securo antwoordde 502: bad gateway');
    installTable(_load('pap'));
    expect(tr('Barcode 5449000000996 already belongs to another product'),
        'Kódigo di barra 5449000000996 ta di un otro produkto kaba');
  });

  test('a message nobody translated yet stays readable in English', () {
    installTable(_load('nl'));
    expect(tr('Something new the server says'), 'Something new the server says');
  });
}
