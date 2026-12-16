import 'package:flutter/material.dart' hide Text;

import '../api.dart';
import '../i18n.dart';
import '../main.dart';
import '../store.dart';
import 'about.dart';

/// Delete your own account: what goes, what stays, your password, and one last "are you sure".
class DeleteAccountScreen extends StatefulWidget {
  const DeleteAccountScreen({super.key});
  @override
  State<DeleteAccountScreen> createState() => _DeleteAccountScreenState();
}

class _DeleteAccountScreenState extends State<DeleteAccountScreen> {
  final _password = TextEditingController();
  Map<String, dynamic>? _plan; // what deleting would take with it
  bool _households = false; // "yes, delete those households too"
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final plan = await Kasita.read(context).api.deletionPlan();
      if (mounted) setState(() => _plan = plan);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not reach the server');
    }
  }

  List<Map<String, dynamic>> get _doomed => [
    for (final h in (_plan?['households'] as List? ?? const [])) Map<String, dynamic>.from(h as Map),
  ];

  Future<void> _delete() async {
    if (_password.text.isEmpty) return setState(() => _error = 'Enter your password');
    if (_doomed.isNotEmpty && !_households) {
      return setState(() => _error = 'Tick the box to confirm that the household is deleted too');
    }
    final sure = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete your account?'),
        content: const Text('This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete account')),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final state = Kasita.read(context);
    final navigator = Navigator.of(context);
    try {
      await state.api.deleteAccount(_password.text, deleteHouseholds: _households);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e is ApiException ? e.message : 'Could not reach the server';
        });
      }
      return;
    }
    navigator.popUntil((r) => r.isFirst);
    await state.accountDeleted(); // the sign-in screen takes over
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final plan = _plan;
    final lastAdmin = plan?['last_admin'] == true;
    return Scaffold(
      appBar: AppBar(title: const Text('Delete account')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('Your account, your sign-ins and your API keys are removed for good.'),
          const SizedBox(height: 8),
          const Text(
            'Households you share stay for the other members. Your name is taken off what you added there.',
          ),
          TextButton(
            style: TextButton.styleFrom(alignment: Alignment.centerLeft, padding: EdgeInsets.zero),
            onPressed: () => openLink(context, deleteAccountUrl),
            child: const Text('How deletion works'),
          ),
          if (plan == null && _error == null) const Center(child: CircularProgressIndicator()),
          if (plan == null && _error != null) OutlinedButton(onPressed: _load, child: const Text('Try again')),
          if (lastAdmin)
            Text(
              'You are the only server administrator. Make someone else an administrator first.',
              style: TextStyle(color: theme.colorScheme.error),
            ),
          if (plan != null && !lastAdmin) ...[
            if (_doomed.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'You are the only owner of these households. They are deleted with everything in them: '
                'pantry, shopping list, receipts and photos, and connected services.',
                style: TextStyle(color: theme.colorScheme.error),
              ),
              for (final h in _doomed)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.home_outlined),
                  title: Text('${h['name']}'),
                  subtitle: (h['other_members'] as int? ?? 0) > 0
                      ? Text('Other members who lose it: ${h['other_members']}')
                      : null,
                ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Delete these households too'),
                value: _households,
                onChanged: _busy ? null : (v) => setState(() => _households = v ?? false),
              ),
            ],
            const SizedBox(height: 8),
            TextField(
              controller: _password,
              obscureText: true,
              autofillHints: const [AutofillHints.password],
              decoration: InputDecoration(labelText: tr('Current password'), border: const OutlineInputBorder()),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ),
            const SizedBox(height: 16),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: theme.colorScheme.error),
              onPressed: _busy ? null : _delete,
              child: const Text('Delete account'),
            ),
          ],
        ],
      ),
    );
  }
}
