import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../state.dart';
import '../widgets.dart';

class MenuTab extends ConsumerWidget {
  const MenuTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final menu = ref.watch(menuProvider);
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Menu & offers'),
          actions: [IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(menuProvider), icon: const Icon(Icons.refresh))],
          bottom: const TabBar(tabs: [Tab(text: 'Items'), Tab(text: 'Offers'), Tab(text: 'Rewards')]),
        ),
        body: asyncBody(
          menu,
          (m) => TabBarView(children: [_Items(menu: m), _Promos(menu: m), _Loyalty(menu: m)]),
          retry: () => ref.invalidate(menuProvider),
        ),
      ),
    );
  }
}

class _Items extends ConsumerStatefulWidget {
  const _Items({required this.menu});
  final Json menu;
  @override
  ConsumerState<_Items> createState() => _ItemsState();
}

class _ItemsState extends ConsumerState<_Items> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final groups = {for (final g in asJsonList(widget.menu['groups'])) g['id']: g['name']};
    final items = asJsonList(widget.menu['items']).where((i) => _q.isEmpty || (i['name'] as String).toLowerCase().contains(_q)).toList();
    return ListView(padding: const EdgeInsets.all(12), children: [
      TextField(decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Find an item', isDense: true), onChanged: (v) => setState(() => _q = v.trim().toLowerCase())),
      const SizedBox(height: 8),
      Text('Tap an item to change stock, price or visibility. Changes reach the customer app instantly.', style: tt.bodySmall),
      const SizedBox(height: 8),
      for (final i in items) _ItemRow(item: i, group: groups[i['group_id']] as String? ?? ''),
    ]);
  }
}

class _ItemRow extends ConsumerWidget {
  const _ItemRow({required this.item, required this.group});
  final Json item;
  final String group;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    final stock = item['stock_status'] as String;
    final (label, tone) = switch (stock) {
      'OUT_OF_STOCK' => ('86\'d', QsrTone.chili),
      'QUANTITY' => ('${item['quantity']} left', QsrTone.gold),
      _ => ('In stock', QsrTone.success),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: QsrCard(
        padding: const EdgeInsets.all(10),
        onTap: () => _edit(context, ref),
        semanticLabel: '${item['name']}, $label, ${formatCents(asInt(item['price_cents']))}',
        child: Row(children: [
          FoodArt(item['art_key'] as String?, size: 44),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(item['name'] as String, style: tt.titleSmall),
              Text('$group · ${item['pos_reference_code'] ?? 'NO POS CODE'}${item['is_visible'] == false ? ' · hidden' : ''}', style: tt.bodySmall),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(formatCents(asInt(item['price_cents'])), style: tt.titleSmall),
            if (item['price_override_cents'] != null) Text('base ${formatCents(asInt(item['base_price_cents']))}', style: tt.labelSmall),
            const SizedBox(height: 4),
            QsrBadge(label, tone: tone),
          ]),
        ]),
      ),
    );
  }

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final ctx = ref.read(storeContextProvider)!;
    final api = ref.read(opApiProvider);
    final price = TextEditingController(text: (asInt(item['price_cents']) / 100).toStringAsFixed(2));
    final qty = TextEditingController(text: '${item['quantity'] ?? 10}');
    final code = TextEditingController(text: item['pos_reference_code'] as String? ?? '');
    var stock = item['stock_status'] as String;
    var visible = item['is_visible'] != false;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(c).bottom),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(item['name'] as String, style: Theme.of(c).textTheme.titleLarge),
              const SizedBox(height: 12),
              Text('Stock', style: Theme.of(c).textTheme.titleSmall),
              const SizedBox(height: 6),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'IN_STOCK', label: Text('In stock')),
                  ButtonSegment(value: 'QUANTITY', label: Text('Count')),
                  ButtonSegment(value: 'OUT_OF_STOCK', label: Text('86 it')),
                ],
                selected: {stock},
                onSelectionChanged: (v) => set(() => stock = v.first),
              ),
              if (stock == 'QUANTITY') ...[
                const SizedBox(height: 8),
                TextField(controller: qty, keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly], decoration: const InputDecoration(labelText: 'How many left?')),
              ],
              const SizedBox(height: 8),
              FilledButton(
                onPressed: () async {
                  await act(c, () => api.setStock(ctx.storeId, item['id'] as String, stock, quantity: stock == 'QUANTITY' ? int.tryParse(qty.text) : null), done: 'Stock updated.');
                  ref.invalidate(menuProvider);
                  ref.invalidate(dashboardProvider);
                },
                child: const Text('Save stock'),
              ),
              if (ctx.atLeast('STORE_MANAGER')) ...[
                const Divider(height: 28),
                Text(ctx.isHq ? 'Brand price (all stores)' : 'Price at this store', style: Theme.of(c).textTheme.titleSmall),
                const SizedBox(height: 6),
                TextField(controller: price, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(prefixText: '\$')),
                const SizedBox(height: 8),
                TextField(controller: code, decoration: const InputDecoration(labelText: 'Toast POS item code', helperText: 'Items without a code fail POS handoff')),
                SwitchListTile(contentPadding: EdgeInsets.zero, value: visible, onChanged: (v) => set(() => visible = v), title: const Text('Show in the customer app')),
                FilledButton.tonal(
                  onPressed: () async {
                    final cents = parseCents(price.text);
                    if (cents == null) return snack(c, 'Enter a valid price.');
                    await act(c, () => api.updateItem(ctx.storeId, item['id'] as String, {
                          'base_price_cents': cents,
                          'pos_reference_code': code.text.trim().isEmpty ? null : code.text.trim(),
                          'is_visible': visible,
                        }), done: 'Item saved.');
                    ref.invalidate(menuProvider);
                    if (c.mounted) Navigator.pop(c);
                  },
                  child: const Text('Save price & details'),
                ),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

class _Promos extends ConsumerWidget {
  const _Promos({required this.menu});
  final Json menu;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    final ctx = ref.watch(storeContextProvider)!;
    final api = ref.read(opApiProvider);
    final promos = asJsonList(menu['promos']);
    return Scaffold(
      floatingActionButton: ctx.atLeast('STORE_MANAGER')
          ? FloatingActionButton.extended(onPressed: () => _create(context, ref), icon: const Icon(Icons.add), label: const Text('New offer'))
          : null,
      body: ListView(padding: const EdgeInsets.fromLTRB(12, 12, 12, 96), children: [
        if (!ctx.isHq) Text('New offers from a store need Brand HQ approval before customers see them.', style: tt.bodySmall),
        for (final p in promos)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: QsrCard(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  FoodArt(p['art_key'] as String?, size: 40),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(p['title'] as String, style: tt.titleSmall),
                      Text([
                        if (p['code'] != null) 'Code ${p['code']}',
                        (p['kind'] as String).replaceAll('_', ' ').toLowerCase(),
                        p['store_id'] == null ? 'all stores' : 'this store',
                        '${p['redemptions']} used',
                      ].join(' · '), style: tt.bodySmall),
                    ]),
                  ),
                  if (p['hq_approved'] != true) const QsrBadge('Needs HQ', tone: QsrTone.gold),
                ]),
                Row(children: [
                  const Spacer(),
                  if (ctx.isHq && p['hq_approved'] != true) ...[
                    TextButton(onPressed: () => act(context, () => api.reviewPromo(p['id'] as String, false), done: 'Rejected.').then((_) => ref.invalidate(menuProvider)), child: const Text('Reject')),
                    FilledButton(onPressed: () => act(context, () => api.reviewPromo(p['id'] as String, true), done: 'Approved. It\'s live.').then((_) => ref.invalidate(menuProvider)), child: const Text('Approve')),
                  ] else if (p['hq_approved'] != true)
                    Text('Waiting for HQ approval', style: tt.labelMedium)
                  else if (p['store_id'] == null && !ctx.isHq)
                    Text(p['is_active'] == true ? 'Live · managed by HQ' : 'Off · managed by HQ', style: tt.labelMedium)
                  else if (ctx.atLeast('STORE_MANAGER'))
                    Row(children: [
                      Text(p['is_active'] == true ? 'Live' : 'Off', style: tt.labelMedium),
                      Switch(value: p['is_active'] == true, onChanged: (v) => act(context, () => api.togglePromo(p['id'] as String, v)).then((_) => ref.invalidate(menuProvider))),
                    ]),
                ]),
              ]),
            ),
          ),
      ]),
    );
  }

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final ctx = ref.read(storeContextProvider)!;
    final title = TextEditingController(), subtitle = TextEditingController(), code = TextEditingController();
    final value = TextEditingController(text: '10'), minSpend = TextEditingController(text: '0');
    var kind = 'PERCENT_OFF';
    var brandWide = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('New offer'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: title, decoration: const InputDecoration(labelText: 'Title', hintText: 'Lunch deal')),
              const SizedBox(height: 8),
              TextField(controller: subtitle, decoration: const InputDecoration(labelText: 'Short description')),
              const SizedBox(height: 8),
              TextField(controller: code, textCapitalization: TextCapitalization.characters, decoration: const InputDecoration(labelText: 'Promo code (blank = automatic)')),
              const SizedBox(height: 8),
              SegmentedButton<String>(
                segments: const [ButtonSegment(value: 'PERCENT_OFF', label: Text('% off')), ButtonSegment(value: 'AMOUNT_OFF', label: Text('\$ off'))],
                selected: {kind},
                onSelectionChanged: (v) => set(() => kind = v.first),
              ),
              const SizedBox(height: 8),
              TextField(controller: value, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: kind == 'PERCENT_OFF' ? 'Percent off' : 'Dollars off')),
              const SizedBox(height: 8),
              TextField(controller: minSpend, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Minimum spend (\$)')),
              if (ctx.isHq) SwitchListTile(contentPadding: EdgeInsets.zero, value: brandWide, onChanged: (v) => set(() => brandWide = v), title: const Text('All stores')),
              Text('Words like "guaranteed", "#1" or "lowest price" are blocked by policy.', style: Theme.of(c).textTheme.bodySmall),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Create')),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    final v = double.tryParse(value.text) ?? 0;
    await act(
      context,
      () => ref.read(opApiProvider).createPromo(ctx.storeId, {
        'title': title.text.trim(),
        'subtitle': subtitle.text.trim(),
        if (code.text.trim().isNotEmpty) 'code': code.text.trim().toUpperCase(),
        'kind': kind,
        if (kind == 'PERCENT_OFF') 'percent_off_bps': (v * 100).round(),
        if (kind == 'AMOUNT_OFF') 'amount_off_cents': (v * 100).round(),
        'min_subtotal_cents': ((double.tryParse(minSpend.text) ?? 0) * 100).round(),
        'brand_wide': brandWide,
      }),
      done: ctx.isHq ? 'Offer is live.' : 'Offer created. Waiting for HQ approval.',
    );
    ref.invalidate(menuProvider);
  }
}

class _Loyalty extends ConsumerWidget {
  const _Loyalty({required this.menu});
  final Json menu;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    final ctx = ref.watch(storeContextProvider)!;
    final l = asJson(menu['loyalty']);
    final program = asJson(l['program']);
    final rewards = asJsonList(l['rewards']);
    return ListView(padding: const EdgeInsets.all(12), children: [
      Row(children: [
        Expanded(child: StatTile(label: 'Members', value: '${l['members'] ?? 0}', icon: Icons.people)),
        const SizedBox(width: 10),
        Expanded(child: StatTile(label: 'Points outstanding', value: '${l['points_outstanding'] ?? 0}', icon: Icons.stars)),
      ]),
      const SizedBox(height: 12),
      QsrCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(program['name'] as String? ?? 'Loyalty', style: tt.titleMedium),
          Text('${program['earn_points_per_dollar']} pts per \$1 · ${program['signup_bonus_points']} sign-up bonus · expiry ${(program['expiry_policy'] as String? ?? '').replaceAll('_', ' ').toLowerCase()}', style: tt.bodySmall),
          if (ctx.isHq) Align(alignment: Alignment.centerRight, child: TextButton(onPressed: () => _editProgram(context, ref, program), child: const Text('Edit earn rate'))),
        ]),
      ),
      const SizedBox(height: 12),
      for (final r in rewards)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(r['name'] as String),
          subtitle: Text('${r['points_cost']} points'),
          trailing: ctx.isHq
              ? Switch(
                  value: r['is_active'] == true,
                  onChanged: (v) => act(context, () => ref.read(opApiProvider).updateLoyalty(ctx.brandId, {'rewards': [{'id': r['id'], 'is_active': v}]})).then((_) => ref.invalidate(menuProvider)),
                )
              : QsrBadge(r['is_active'] == true ? 'Active' : 'Off'),
        ),
      if (!ctx.isHq) Text('Reward and earn changes are made by Brand HQ.', style: tt.bodySmall),
    ]);
  }

  Future<void> _editProgram(BuildContext context, WidgetRef ref, Json program) async {
    final ctx = ref.read(storeContextProvider)!;
    final earn = TextEditingController(text: '${program['earn_points_per_dollar']}');
    final bonus = TextEditingController(text: '${program['signup_bonus_points']}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Earn rules'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: earn, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Points per \$1')),
          const SizedBox(height: 8),
          TextField(controller: bonus, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Sign-up bonus points')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await act(context, () => ref.read(opApiProvider).updateLoyalty(ctx.brandId, {'earn_points_per_dollar': int.tryParse(earn.text), 'signup_bonus_points': int.tryParse(bonus.text)}), done: 'Loyalty updated.');
    ref.invalidate(menuProvider);
  }
}
