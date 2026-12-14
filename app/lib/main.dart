import 'package:flutter/material.dart';

import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform;
import 'package:package_info_plus/package_info_plus.dart';

import 'crash_report.dart';
import 'i18n.dart';
import 'screens/home.dart';
import 'screens/login.dart';
import 'state.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initI18n(); // the saved (or device) language, before the first frame
  final state = AppState();
  await _installCrashReports(state);
  runApp(KasitaApp(state: state));
  state.start();
}

Future<void> _installCrashReports(AppState state) async {
  try {
    final info = await PackageInfo.fromPlatform();
    CrashReporter(
      send: state.api.reportError,
      version: '${info.version}+${info.buildNumber}',
      platform: kIsWeb ? 'web' : defaultTargetPlatform.name,
    ).install();
  } catch (_) {
    // no crash reports is better than no app
  }
}

/// Makes [AppState] reachable from any widget via `Kasita.of(context)`.
class Kasita extends InheritedNotifier<AppState> {
  const Kasita({super.key, required AppState state, required super.child}) : super(notifier: state);
  static AppState of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<Kasita>()!.notifier!;
  static AppState read(BuildContext context) => context.getInheritedWidgetOfExactType<Kasita>()!.notifier!;
}

class KasitaApp extends StatelessWidget {
  final AppState state;
  const KasitaApp({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF2E7D5B); // a kitchen-herb green
    return Kasita(
      state: state,
      // switching language rebuilds everything: the key makes the whole app start over in the new language
      child: ValueListenableBuilder<String>(
        valueListenable: appLang,
        builder: (context, lang, _) => MaterialApp(
          key: ValueKey(lang),
          title: 'Kasita',
          debugShowCheckedModeBanner: false,
          theme: ThemeData(colorSchemeSeed: seed, useMaterial3: true),
          darkTheme: ThemeData(colorSchemeSeed: seed, brightness: Brightness.dark, useMaterial3: true),
          home: const _Gate(),
        ),
      ),
    );
  }
}

class _Gate extends StatelessWidget {
  const _Gate();

  /// An invite link looks like `https://kasita.../#/invite/TOKEN`.
  static String? _inviteToken() {
    final f = Uri.base.fragment;
    return f.startsWith('/invite/') ? f.substring('/invite/'.length) : null;
  }

  @override
  Widget build(BuildContext context) {
    final s = Kasita.of(context);
    if (!s.ready) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    final invite = _inviteToken();
    if (!s.api.signedIn || invite != null && s.household == null) return LoginScreen(inviteToken: invite);
    if (s.household == null) return const NoHouseholdScreen();
    return const HomeScreen();
  }
}
