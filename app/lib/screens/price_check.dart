import 'package:flutter/material.dart' hide Text;

import '../api.dart';
import '../i18n.dart';
import '../main.dart';
import '../widgets.dart';

/// Do the prices a shop publishes online match what your receipts say you paid there?
/// Only shops that publish prices (Mangusa) can be compared; the server does the matching by barcode.
class PriceCheckScreen extends StatefulWidget {
  const PriceCheckScreen({super.key});
  @override
  State<PriceCheckScreen> createState() => _PriceCheckScreenState();
}

class _PriceCheckScreenState extends State<PriceCheckScreen> {
  int? _days = 90;
  Map<String, dynamic>? _data;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final s = Kasita.read(context);
    setState(() => _data = null);
    try {
      final d = await s.api.priceCheck(s.hid, _days);
      if (mounted) setState(() => _data = d);
    } on ApiException catch (e) {
      if (mounted) {
        toast(context, e.message, error: true);
        setState(() => _data = {'rows': [], 'summary': {}});
      }
    }
  }

  double _n(dynamic v) => double.tryParse('$v') ?? 0;

  Widget _row(Map<String, dynamic> r) {
    final status = r['status'] as String;
    final diff = _n(r['difference']);
    final cur = Kasita.read(context).household?.currency ?? '';
    final icon = switch (status) {
      'same' => Icon(Icons.check_circle_outline, color: Colors.green.shade700),
      'paid_more' => Icon(Icons.arrow_upward, color: Colors.orange.shade800),
      _ => Icon(Icons.arrow_downward, color: Colors.teal.shade700),
    };
    final today = r['basis'] != 'that day';
    return ListTile(
      leading: icon,
      title: Text('${r['product']}'),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${r['store']} · ${r['date']}'),
          Text('Paid $cur ${_n(r['paid']).toStringAsFixed(2)} · online $cur ${_n(r['online']).toStringAsFixed(2)}'),
          if (today) Text('Online price is from today, not that day', style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
      isThreeLine: true,
      trailing: status == 'same'
          ? null
          : Text(
              '${diff > 0 ? '+' : ''}${diff.toStringAsFixed(2)}\n${_n(r['percent']).toStringAsFixed(1)}%',
              textAlign: TextAlign.end,
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final d = _data;
    final rows = d == null ? <dynamic>[] : d['rows'] as List;
    final sm = d == null ? <String, dynamic>{} : Map<String, dynamic>.from(d['summary'] as Map);
    return Scaffold(
      appBar: AppBar(title: const Text('Shop prices vs receipts')),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: SegmentedButton<int?>(
              segments: const [
                ButtonSegment(value: 30, label: Text('30 days')),
                ButtonSegment(value: 90, label: Text('90 days')),
                ButtonSegment(value: null, label: Text('All time')),
              ],
              selected: {_days},
              onSelectionChanged: (v) {
                _days = v.first;
                _load();
              },
            ),
          ),
          if (d == null)
            const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
          else if (rows.isEmpty)
            const EmptyState(
              icon: Icons.price_check,
              title: 'Nothing to compare yet',
              message:
                  'Scan a receipt from a shop that publishes its prices online (Mangusa). Its products are checked here against the web shop.',
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text(
                '${sm['compared']} compared: ${sm['same']} match, ${sm['differ']} differ',
                style: t.textTheme.titleMedium,
              ),
            ),
            if ((sm['proven_compared'] ?? 0) == 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  'These receipts are older than the price history, so they are compared with today’s web price. That cannot prove a difference.',
                  style: t.textTheme.bodySmall,
                ),
              ),
            for (final r in rows) _row(Map<String, dynamic>.from(r as Map)),
            const SizedBox(height: 24),
          ],
        ],
      ),
    );
  }
}
