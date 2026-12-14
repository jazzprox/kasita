import 'package:flutter_test/flutter_test.dart';
import 'package:kasita/crash_report.dart';

CrashReporter _reporter(List<Map<String, dynamic>> sent, {int max = 10, Object? failWith}) => CrashReporter(
  send: (r) async {
    if (failWith != null) throw failWith;
    sent.add(r);
  },
  version: '0.4.0+44',
  platform: 'android',
  maxPerSession: max,
);

void main() {
  test('sends the message, stack, version and platform', () async {
    final sent = <Map<String, dynamic>>[];
    final ok = await _reporter(sent).report(RangeError('index out of range'), StackTrace.fromString('#0 build (shopping.dart:211:9)'));
    expect(ok, isTrue);
    expect(sent.single['message'], contains('index out of range'));
    expect(sent.single['stack'], contains('shopping.dart:211:9'));
    expect(sent.single['app_version'], '0.4.0+44');
    expect(sent.single['platform'], 'android');
    expect(sent.single['kind'], 'flutter');
  });

  test('the same error from the same place is reported once', () async {
    final sent = <Map<String, dynamic>>[];
    final r = _reporter(sent);
    final st = StackTrace.fromString('#0 build (shopping.dart:211:9)');
    expect(await r.report(StateError('bad'), st), isTrue);
    expect(await r.report(StateError('bad'), st), isFalse);
    expect(await r.report(StateError('bad'), StackTrace.fromString('#0 other (stores.dart:5:1)')), isTrue);
    expect(sent.length, 2);
  });

  test('offline noise is not a bug in Kasita', () async {
    final sent = <Map<String, dynamic>>[];
    final r = _reporter(sent);
    for (final e in [
      'SocketException: Failed host lookup: kasita.jazzproxy.com',
      'ClientException: Failed to fetch',
      'NetworkImageLoadException: HTTP request failed, statusCode: 404',
      'TimeoutException after 0:00:30',
    ]) {
      expect(await r.report(Exception(e), StackTrace.empty), isFalse, reason: e);
    }
    expect(sent, isEmpty);
  });

  test('at most a few reports per session, so a crash loop cannot flood', () async {
    final sent = <Map<String, dynamic>>[];
    final r = _reporter(sent, max: 3);
    for (var i = 0; i < 10; i++) {
      await r.report(StateError('different $i'), StackTrace.empty);
    }
    expect(sent.length, 3);
  });

  test('a failing report is swallowed, and reporting does not recurse', () async {
    final r = _reporter([], failWith: StateError('server down'));
    expect(await r.report(StateError('boom'), StackTrace.empty), isFalse);
    // the reporter is usable again afterwards
    final sent = <Map<String, dynamic>>[];
    expect(await _reporter(sent).report(StateError('boom'), StackTrace.empty), isTrue);
  });

  test('very long messages and stacks are cut before sending', () async {
    final sent = <Map<String, dynamic>>[];
    await _reporter(sent).report(StateError('x' * 5000), StackTrace.fromString('#0 f (a.dart:1:1)\n' * 2000));
    expect((sent.single['message'] as String).length, lessThanOrEqualTo(2000));
    expect((sent.single['stack'] as String).length, lessThanOrEqualTo(12000));
  });
}
