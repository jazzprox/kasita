import 'package:flutter_test/flutter_test.dart';
import 'package:kasita/api.dart';

void main() {
  const fast = Duration(milliseconds: 1);

  test('polls until the job is done and returns its result', () async {
    var n = 0;
    final r = await pollJob(() async {
      n++;
      return n < 3 ? {'status': 'running'} : {'status': 'done', 'result': {'ideas': [1]}};
    }, every: fast);
    expect(n, 3);
    expect(r['ideas'], [1]);
  });

  test('a failed job throws the status and message the plain request would have', () async {
    await expectLater(
      pollJob(() async => {'status': 'failed', 'code': 502, 'error': 'ChatGPT is not connected'}, every: fast),
      throwsA(isA<ApiException>()
          .having((e) => e.status, 'status', 502)
          .having((e) => e.message, 'message', 'ChatGPT is not connected')),
    );
  });

  test('gives up after the limit', () async {
    await expectLater(
      pollJob(() async => {'status': 'running'}, every: fast, limit: const Duration(milliseconds: 20)),
      throwsA(isA<ApiException>().having((e) => e.status, 'status', 504)),
    );
  });

  test('a lost job (server restarted) surfaces the 404', () async {
    await expectLater(
      pollJob(() async => throw ApiException(404, 'Job not found'), every: fast),
      throwsA(isA<ApiException>().having((e) => e.status, 'status', 404)),
    );
  });
}
