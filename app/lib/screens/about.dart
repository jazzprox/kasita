import 'package:flutter/material.dart' hide Text;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../i18n.dart';
import '../store.dart';
import '../widgets.dart';
import 'delete_account.dart';

Future<void> openLink(BuildContext context, String url) async {
  var ok = false;
  try {
    ok = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  } catch (_) {}
  if (!ok && context.mounted) toast(context, 'Could not open the link', error: true);
}

/// The Settings rows about Kasita itself: the public pages, support, deleting the account
/// and the version.
class AboutTiles extends StatefulWidget {
  const AboutTiles({super.key});
  @override
  State<AboutTiles> createState() => _AboutTilesState();
}

class _AboutTilesState extends State<AboutTiles> {
  String _version = '';

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform()
        .then((p) {
          if (mounted) setState(() => _version = p.buildNumber.isEmpty ? p.version : '${p.version} (${p.buildNumber})');
        })
        .catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        ListTile(
          leading: const Icon(Icons.privacy_tip_outlined),
          title: const Text('Privacy policy'),
          onTap: () => openLink(context, privacyUrl),
        ),
        ListTile(
          leading: const Icon(Icons.description_outlined),
          title: const Text('Terms'),
          onTap: () => openLink(context, termsUrl),
        ),
        ListTile(
          leading: const Icon(Icons.support_agent),
          title: const Text('Support'),
          subtitle: const Text(supportEmail),
          onTap: () => openLink(context, 'mailto:$supportEmail'),
        ),
        ListTile(
          leading: Icon(Icons.person_remove_outlined, color: Theme.of(context).colorScheme.error),
          title: const Text('Delete account'),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DeleteAccountScreen())),
        ),
        ListTile(leading: const Icon(Icons.info_outline), title: const Text('Version'), subtitle: Text(_version)),
      ],
    );
  }
}
