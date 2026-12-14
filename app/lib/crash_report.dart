import 'dart:async';

import 'package:flutter/foundation.dart';

/// Tells the Kasita server about crashes so they land in the household's own GlitchTip.
///
/// The app never holds the error tracker's address: it posts to its own server (signed in), which scrubs the text and
/// forwards it. Reporting is best-effort and quiet: one report per distinct error, a small cap per session, nothing
/// for plain offline noise, and a failure to report is swallowed (it must never cause another error).
class CrashReporter {
  final Future<void> Function(Map<String, dynamic> report) send;
  final String version;
  final String platform;
  final int maxPerSession;
  CrashReporter({required this.send, required this.version, required this.platform, this.maxPerSession = 10});

  final _seen = <String>{};
  int _sent = 0;
  bool _busy = false;

  /// Errors that only mean "no signal" or "a picture would not load": not bugs in Kasita.
  static bool isNoise(String text) {
    const quiet = [
      'SocketException',
      'ClientException',
      'Failed host lookup',
      'XMLHttpRequest',
      'Connection closed',
      'Connection refused',
      'Connection reset',
      'NetworkImageLoadException',
      'HandshakeException',
      'TimeoutException',
    ];
    return quiet.any(text.contains);
  }

  static String _firstLine(String s) => s.trim().split('\n').first;
  static String _topFrame(String stack) =>
      stack.split('\n').firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');

  /// Returns true when a report was sent.
  Future<bool> report(Object error, StackTrace? stack, {String kind = 'flutter'}) async {
    if (_busy) return false; // an error while reporting an error: stop here
    final message = error.toString();
    final trace = (stack ?? StackTrace.empty).toString();
    if (isNoise(message) || _sent >= maxPerSession) return false;
    if (!_seen.add('${_firstLine(message)}|${_topFrame(trace)}')) return false;
    _busy = true;
    try {
      _sent++;
      await send({
        'message': message.length > 2000 ? message.substring(0, 2000) : message,
        'stack': trace.length > 12000 ? trace.substring(0, 12000) : trace,
        'kind': kind,
        'app_version': version,
        'platform': platform,
      });
      return true;
    } catch (_) {
      return false;
    } finally {
      _busy = false;
    }
  }

  /// Hook into Flutter's error channels (widget build errors and uncaught async errors). Red-screen / console
  /// behaviour stays as it was.
  void install() {
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      if (previous != null) {
        previous(details);
      } else {
        FlutterError.presentError(details);
      }
      unawaited(report(details.exception, details.stack));
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      debugPrint('Uncaught: $error\n$stack');
      unawaited(report(error, stack, kind: 'platform'));
      return true;
    };
  }
}
