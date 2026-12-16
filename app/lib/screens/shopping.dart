import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:share_plus/share_plus.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../main.dart';
import '../offline_shopping.dart';
import '../prefs.dart';
import '../home_widget_sync.dart';
import '../spoken_list.dart';
import '../models.dart';
import '../nearby/nearby.dart';
import '../widgets.dart';
import '../i18n.dart';

class ShoppingScreen extends StatefulWidget {
  const ShoppingScreen({super.key});
  @override
  State<ShoppingScreen> createState() => _ShoppingScreenState();
}

class _ShoppingScreenState extends State<ShoppingScreen> {
  final _add = TextEditingController();
  List<ShoppingItem>? _items;
  int _seen = -1;
  bool _offline = false; // showing the list saved on the phone
  bool _byStore = false; // group by the store where each item was cheapest last time
  String _sort = 'aisle'; // aisle | walk | store | name | newest | oldest
  String? _walkStore; // the store whose walking order the list follows (and where ticks happen)
  Map<String, dynamic>? _walk; // GET /shopping/route

  static const _sorts = [
    ('aisle', 'By aisle'),
    ('walk', 'My walk in a store'),
    ('store', 'By cheapest store'),
    ('name', 'Name A–Z'),
    ('newest', 'Newest first'),
    ('oldest', 'Oldest first'),
  ];

  void _setSort(String v) {
    setState(() {
      _sort = v;
      _byStore = v == 'store';
    });
    savePref('shopping.sort', v);
    if (_byStore) _loadStores();
    if (v == 'walk') _loadWalk();
  }

  /// The learned walking order for the chosen store (the last one walked when none is chosen yet).
  Future<void> _loadWalk() async {
    final s = Kasita.read(context);
    try {
      final w = await s.api.shoppingRoute(s.hid, storeId: _walkStore);
      if (!mounted) return;
      setState(() {
        _walk = w;
        _walkStore ??= w['store_id'] as String?;
      });
    } catch (_) {
      // offline: keep the order last loaded
    }
  }

  Future<void> _pickWalkStore() async {
    final s = Kasita.read(context);
    final walked = {for (final x in (_walk?['stores'] as List? ?? const [])) x['id'] as String: x['trips'] as int};
    final stores = [...s.stores]..sort((a, b) {
      final t = (walked[b.id] ?? 0).compareTo(walked[a.id] ?? 0);
      return t != 0 ? t : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(
              title: Text('Which store are you in?'),
              subtitle: Text('Tick things as you pick them up: the list learns the order you walk this store.'),
            ),
            for (final st in stores)
              ListTile(
                leading: Icon(st.id == _walkStore ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                title: Text(st.name),
                subtitle: Text(
                  walked[st.id] == null ? 'Not walked yet' : 'Learned from ${walked[st.id]} trip${walked[st.id] == 1 ? '' : 's'}',
                ),
                onTap: () => Navigator.pop(ctx, st.id),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _walkStore = picked);
    savePref('shopping.walkStore', picked);
    _loadWalk();
  }

  /// Open items in the learned walk order; what was never ticked in this store follows, by aisle.
  List<ShoppingItem> _walkOrder(List<ShoppingItem> open) {
    final rank = Map<String, dynamic>.from(_walk?['rank'] as Map? ?? const {});
    int aisle(ShoppingItem i) {
      final n = _order.indexOf(i.category ?? '');
      return n < 0 ? _order.length : n;
    }

    final l = [...open];
    l.sort((a, b) {
      final ra = (rank[a.id] as num?)?.toDouble(), rb = (rank[b.id] as num?)?.toDouble();
      if (ra != null && rb != null && ra != rb) return ra.compareTo(rb);
      if ((ra == null) != (rb == null)) return ra == null ? 1 : -1;
      final c = aisle(a).compareTo(aisle(b));
      return c != 0 ? c : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return l;
  }

  Widget _walkHeader() {
    final t = Theme.of(context);
    final s = Kasita.read(context);
    final name = s.stores.where((x) => x.id == _walkStore).firstOrNull?.name;
    final trips = _walk != null && _walk!['store_id'] == _walkStore ? (_walk!['trips'] as num? ?? 0).toInt() : 0;
    return ListTile(
      leading: const Icon(Icons.route_outlined),
      title: Text(name == null ? 'Pick the store you are in' : 'Walking order at $name'),
      subtitle: Text(
        name == null
            ? 'Kasita learns the order you walk each store from the order you tick things.'
            : trips == 0
            ? 'Not learned yet: tick things as you pick them up.'
            : 'Learned from $trips trip${trips == 1 ? '' : 's'}. New things go at the end.',
        style: t.textTheme.bodySmall,
      ),
      trailing: const Icon(Icons.expand_more),
      onTap: _pickWalkStore,
    );
  }

  List<ShoppingItem> _flat(List<ShoppingItem> open) {
    final l = [...open];
    final t0 = DateTime(2000);
    switch (_sort) {
      case 'newest':
        l.sort((a, b) => (b.createdAt ?? t0).compareTo(a.createdAt ?? t0));
      case 'oldest':
        l.sort((a, b) => (a.createdAt ?? t0).compareTo(b.createdAt ?? t0));
      default:
        l.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    }
    return l;
  }

  final _speech = SpeechToText();
  bool _listening = false;

  /// Before Android asks for the microphone, say what it is for. Only until it is allowed.
  Future<bool> _explainMicrophone() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return true;
    if (await Permission.microphone.isGranted) return true;
    if (!mounted) return false;
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.mic_none),
        title: const Text('Add items by voice'),
        content: const Text(
          'Kasita needs the microphone to hear the items you say. It listens only after you tap the mic '
          "button. Your phone's speech recognition turns it into text. Kasita does not store or upload the audio.",
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Continue')),
        ],
      ),
    );
    return go == true && mounted;
  }

  /// Hold forth: "milk, two breads and dish soap" becomes three items.
  Future<void> _voice() async {
    if (_listening) {
      await _speech.stop();
      return;
    }
    if (!await _explainMicrophone()) return;
    final ok = await _speech.initialize(
      onStatus: (st) {
        if (mounted && (st == 'done' || st == 'notListening')) setState(() => _listening = false);
      },
    );
    if (!ok) {
      if (mounted) toast(context, 'Speech recognition is not available (microphone permission?)', error: true);
      return;
    }
    setState(() => _listening = true);
    await _speech.listen(
      listenOptions: SpeechListenOptions(listenFor: const Duration(seconds: 20), pauseFor: const Duration(seconds: 3)),
      onResult: (r) async {
        if (!r.finalResult) return;
        final items = parseSpokenList(r.recognizedWords);
        if (items.isEmpty || !mounted) return;
        _add.text = items.map((x) => x.$1 == 1 ? x.$2 : '${fmtQty(x.$1)}x ${x.$2}').join(', ');
        await _addText();
        if (mounted) {
          toast(context, 'Added ${items.length} item${items.length == 1 ? '' : 's'}: "${r.recognizedWords}"');
        }
      },
    );
  }

  List<Map<String, dynamic>>? _stores;
  Map<String, String> _hints = {}; // item id -> "1.20 cheaper at Mangusa (last 5.95 vs 7.15)"
  Map<String, String> _online = {}; // item id -> "Mangusa online 10.80 (on sale)"
  int _pending = 0; // changes waiting to be sent
  Timer? _retry;

  OfflineShopping _store() {
    final s = Kasita.read(context);
    return OfflineShopping(s.api, s.hid);
  }

  @override
  void initState() {
    super.initState();
    loadPref('shopping.walkStore', '').then((v) {
      if (mounted && v.isNotEmpty) _walkStore = v;
      loadPref('shopping.sort', 'aisle').then((v) {
        if (mounted && v != _sort) _setSort(v);
      });
    });
    // while offline, try again every 20 s so queued changes go out as soon as there is signal
    _retry = Timer.periodic(const Duration(seconds: 20), (_) {
      if (_offline && mounted) _load();
    });
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final off = _store();
    final s = Kasita.read(context);
    try {
      await off.flush();
      final items = await s.api.shopping(s.hid, includeDone: true);
      await off.save(items);
      syncShoppingWidget(items);
      final pending = await off.pendingCount();
      if (mounted) {
        setState(() {
          _items = items;
          _offline = false;
          _pending = pending;
        });
      }
      _loadHints();
      if (_byStore) _loadStores();
      if (_sort == 'walk') _loadWalk();
    } catch (e) {
      if (!OfflineShopping.isOffline(e)) {
        if (mounted) toast(context, '$e', error: true);
        return;
      }
      final cached = await off.cached();
      final pending = await off.pendingCount();
      if (mounted) {
        setState(() {
          _items = _items ?? cached ?? [];
          _offline = true;
          _pending = pending;
        });
      }
    }
  }

  /// "Cheaper elsewhere" hints; quietly nothing when they can't be loaded.
  Future<void> _loadHints() async {
    final s = Kasita.read(context);
    try {
      final prices = await s.api.shoppingPrices(s.hid);
      if (!mounted) return;
      setState(() {
        _hints = {
          for (final p in prices)
            if (p['hint'] != null) p['id'] as String: p['hint'] as String,
        };
      });
      refreshNearby(s.api, s.hid, s.stores, prices: prices); // what the store reminders use
    } catch (_) {}
    try {
      final market = await s.api.shoppingMarket(s.hid);
      if (!mounted) return;
      final cur = s.household!.currency;
      setState(() {
        _online = {
          for (final e in market.entries)
            if (e.value['stale'] != true && e.value['in_stock'] == true)
              e.key:
                  '${(e.value['store'] as String).split(' ').first} online $cur ${double.parse('${e.value['price']}').toStringAsFixed(2)}'
                  '${e.value['on_sale'] == true ? ' (on sale)' : ''}',
        };
      });
    } catch (_) {}
  }

  Future<void> _loadStores() async {
    final s = Kasita.read(context);
    try {
      final g = await s.api.shoppingByStore(s.hid);
      if (mounted) setState(() => _stores = g);
    } catch (e) {
      if (mounted) {
        setState(() => _byStore = false);
        toast(context, 'Store view needs a connection', error: true);
      }
    }
  }

  /// Open items grouped by cheapest store (headers carry the expected total).
  List<Widget> _storeSections(List<ShoppingItem> open) {
    final t = Theme.of(context);
    final cur = Kasita.read(context).household!.currency;
    final byId = {for (final i in open) i.id: i};
    final shown = <String>{};
    final out = <Widget>[];
    for (final g in _stores ?? const <Map<String, dynamic>>[]) {
      final items = [for (final x in g['items'] as List) byId[x['id']]].whereType<ShoppingItem>().toList();
      if (items.isEmpty) continue;
      shown.addAll(items.map((i) => i.id));
      final total = double.tryParse('${g['total']}') ?? 0;
      out.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 2),
          child: Text(
            '${g['store']}${(g['priced'] ?? 0) > 0 ? ' · about $cur ${total.toStringAsFixed(2)}' : ''}',
            style: t.textTheme.labelLarge?.copyWith(color: t.colorScheme.primary),
          ),
        ),
      );
      out.addAll(items.map(_tile));
    }
    final rest = open.where((i) => !shown.contains(i.id)).toList();
    if (rest.isNotEmpty) {
      out.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 2),
          child: Text('Just added', style: t.textTheme.labelLarge?.copyWith(color: t.colorScheme.primary)),
        ),
      );
      out.addAll(rest.map(_tile));
    }
    return out;
  }

  /// Apply a change on screen and in the phone's copy, and queue it for the server.
  Future<void> _queue(Map<String, dynamic> op, List<ShoppingItem> next) async {
    final off = _store();
    await off.enqueue(op);
    await off.save(next);
    final pending = await off.pendingCount();
    if (mounted) {
      setState(() {
        _items = next;
        _offline = true;
        _pending = pending;
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final rev = Kasita.of(context).revision;
    if (rev != _seen) {
      _seen = rev;
      _load();
    }
  }

  /// "2x milk, bread, 3 eggs" adds three items.
  Future<void> _addText() async {
    final s = Kasita.read(context);
    final parts = _add.text.split(',').map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
    _add.clear();
    var wentOffline = false;
    for (final part in parts) {
      final m = RegExp(r'^(\d+(?:[.,]\d+)?)\s*x?\s+(.+)$', caseSensitive: false).firstMatch(part);
      final qty = m == null ? 1.0 : double.parse(m.group(1)!.replaceAll(',', '.'));
      final name = m == null ? part : m.group(2)!;
      try {
        if (_offline) throw const _Offline();
        await s.api.addShopping(s.hid, name: name, quantity: qty);
      } catch (e) {
        if (!OfflineShopping.isOffline(e)) {
          if (mounted) toast(context, '$e', error: true);
          continue;
        }
        wentOffline = true;
        final id = 'local-${DateTime.now().microsecondsSinceEpoch}';
        final item = ShoppingItem.fromJson({'id': id, 'name': name, 'quantity': qty, 'auto': false, 'done': false});
        await _queue({'op': 'add', 'id': id, 'name': name, 'quantity': qty}, [...?_items, item]);
      }
    }
    if (!wentOffline) await _load();
  }

  Future<void> _toggle(ShoppingItem i) async {
    final s = Kasita.read(context);
    final next = [for (final x in _items!) x.id == i.id ? _flip(x) : x];
    final at = DateTime.now(); // the moment it was picked up, even when it is sent later
    final store = _sort == 'walk' ? _walkStore : null;
    setState(() => _items = next);
    try {
      if (_offline || i.id.startsWith('local-')) throw const _Offline();
      await s.api.setShoppingDone(s.hid, i.id, !i.done, at: at, storeId: store);
      await _store().save(next);
    } catch (e) {
      if (OfflineShopping.isOffline(e)) {
        await _queue({
          'op': 'done',
          'id': i.id,
          'done': !i.done,
          'at': at.toUtc().toIso8601String(),
          'store_id': ?store,
        }, next);
      } else if (mounted) {
        toast(context, '$e', error: true);
      }
    }
  }

  Future<void> _delete(ShoppingItem i) async {
    final s = Kasita.read(context);
    final next = [
      for (final x in _items!)
        if (x.id != i.id) x,
    ];
    setState(() => _items = next);
    try {
      if (_offline || i.id.startsWith('local-')) throw const _Offline();
      await s.api.deleteShopping(s.hid, i.id);
      await _store().save(next);
    } catch (e) {
      if (OfflineShopping.isOffline(e)) {
        await _queue({'op': 'delete', 'id': i.id}, next);
      } else if (mounted) {
        toast(context, '$e', error: true);
      }
    }
  }

  ShoppingItem _flip(ShoppingItem i) => i.copyWith(done: !i.done);

  /// Store-walk order; anything else (or no category) comes last as "Other".
  static const _order = [
    'Produce',
    'Bakery',
    'Meat & fish',
    'Dairy & eggs',
    'Pantry',
    'Snacks & sweets',
    'Drinks',
    'Alcohol',
    'Frozen',
    'Personal care',
    'Household & cleaning',
    'Baby',
    'Pet',
    'Health',
  ];

  /// Open items grouped by category, groups in store-walk order.
  List<(String, List<ShoppingItem>)> _groups(List<ShoppingItem> open) {
    final by = <String, List<ShoppingItem>>{};
    for (final i in open) {
      final c = _order.contains(i.category) ? i.category! : 'Other';
      by.putIfAbsent(c, () => []).add(i);
    }
    return [
      for (final c in [..._order, 'Other'])
        if (by[c] != null) (c, by[c]!),
    ];
  }

  String _asText(List<ShoppingItem> open) {
    final lines = <String>['Shopping list'];
    for (final (cat, items) in _groups(open)) {
      lines
        ..add('')
        ..add(cat);
      for (final i in items) {
        lines.add(
          '• ${i.quantity == 1 ? '' : '${fmtQty(i.quantity)}× '}${i.name}${i.note == null ? '' : ' (${i.note})'}',
        );
      }
    }
    return lines.join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final s = Kasita.of(context);
    final open = _items?.where((i) => !i.done).toList() ?? [];
    final done = _items?.where((i) => i.done).toList() ?? [];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Shopping list'),
        actions: [
          PopupMenuButton<String>(
            tooltip: tr('Sort'),
            icon: const Icon(Icons.sort),
            onSelected: _setSort,
            itemBuilder: (_) => [
              for (final (v, label) in _sorts) CheckedPopupMenuItem(value: v, checked: v == _sort, child: Text(label)),
            ],
          ),
          if (open.isNotEmpty)
            IconButton(
              tooltip: tr('Share the list (WhatsApp, messages...)'),
              icon: const Icon(Icons.share_outlined),
              onPressed: () => SharePlus.instance.share(ShareParams(text: _asText(open))),
            ),
          IconButton(
            tooltip: tr('Add everything that is running low'),
            icon: const Icon(Icons.playlist_add),
            onPressed: () async {
              if (_offline) return toast(context, 'Needs a connection');
              await s.api.refill(s.hid);
              await _load();
              if (context.mounted) toast(context, 'Added what is running low');
            },
          ),
          if (done.isNotEmpty)
            IconButton(
              tooltip: tr('Remove ticked items'),
              icon: const Icon(Icons.cleaning_services_outlined),
              onPressed: () async {
                if (_offline) return toast(context, 'Needs a connection');
                await s.api.clearDone(s.hid);
                await _load();
              },
            ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              controller: _add,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _addText(),
              decoration: InputDecoration(
                hintText: tr('Add items: 2x milk, bread'),
                border: const OutlineInputBorder(),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: tr('Say it: "milk, two breads and dish soap"'),
                      icon: Icon(_listening ? Icons.mic : Icons.mic_none, color: _listening ? Colors.red : null),
                      onPressed: _voice,
                    ),
                    IconButton(icon: const Icon(Icons.add), onPressed: _addText),
                  ],
                ),
              ),
            ),
          ),
          if (_offline)
            MaterialBanner(
              leading: const Icon(Icons.cloud_off),
              content: Text(
                _pending == 0
                    ? 'Offline: showing the list saved on this phone.'
                    : 'Offline: $_pending change${_pending == 1 ? '' : 's'} saved on this phone, sent when you have signal.',
              ),
              actions: [TextButton(onPressed: _load, child: const Text('Retry'))],
            ),
          Expanded(
            child: _items == null
                ? const Center(child: CircularProgressIndicator())
                : _items!.isEmpty
                ? const EmptyState(
                    icon: Icons.shopping_cart_outlined,
                    title: 'Nothing to buy',
                    message: 'Items that run low in the pantry show up here automatically.',
                  )
                : RefreshIndicator(
                    onRefresh: _load,
                    child: ListView(
                      children: [
                        if (_sort == 'walk') ...[
                          _walkHeader(),
                          for (final i in _walkOrder(open)) _tile(i),
                        ] else if (_byStore && !_offline)
                          ..._storeSections(open)
                        else if (_sort != 'aisle' && _sort != 'store')
                          for (final i in _flat(open)) _tile(i)
                        else
                          for (final (cat, items) in _groups(open)) ...[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 14, 16, 2),
                              child: Text(
                                cat,
                                style: Theme.of(context).textTheme.labelLarge
                                    ?.copyWith(color: Theme.of(context).colorScheme.primary),
                              ),
                            ),
                            for (final i in items) _tile(i),
                          ],
                        if (done.isNotEmpty) const Divider(),
                        for (final i in done) _tile(i),
                        const SizedBox(height: 80),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget? _subtitle(ShoppingItem i) {
    final first = i.auto ? 'running low' : i.note;
    final hint = i.done ? null : [_hints[i.id], _online[i.id]].whereType<String>().join('\n');
    if (hint == null || hint.isEmpty) return first == null ? null : Text(first);
    final hintText = Text(hint, style: TextStyle(color: Theme.of(context).colorScheme.tertiary, fontSize: 12));
    if (first == null) return hintText;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(first), hintText]);
  }

  Widget _tile(ShoppingItem i) {
    final cs = Theme.of(context).colorScheme;
    return Dismissible(
      key: ValueKey(i.id),
      direction: DismissDirection.endToStart,
      background: Container(
        color: cs.errorContainer,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        child: Icon(Icons.delete_outline, color: cs.onErrorContainer),
      ),
      onDismissed: (_) => _delete(i),
      child: CheckboxListTile(
        value: i.done,
        onChanged: (_) => _toggle(i),
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(
          i.quantity == 1 ? i.name : '${fmtQty(i.quantity)} × ${i.name}',
          style: i.done ? TextStyle(decoration: TextDecoration.lineThrough, color: cs.outline) : null,
        ),
        subtitle: _subtitle(i),
      ),
    );
  }
}

/// Thrown to take the offline path without trying the server (already offline, or a local-only item).
class _Offline implements Exception {
  const _Offline();
}
