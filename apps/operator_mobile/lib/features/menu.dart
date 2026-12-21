import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../pcd.dart';
import '../roles.dart';
import '../state.dart';
import '../widgets.dart';
import 'menu_setup.dart';

class MenuTab extends ConsumerWidget {
  const MenuTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final menu = ref.watch(menuProvider);
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const PcdTitle('Menu & offers'),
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
    final ctx = ref.watch(storeContextProvider)!;
    final manual = widget.menu['menu_source'] == 'MANUAL';
    final canBuild = manual && ctx.isHq;
    final groups = asJsonList(widget.menu['groups']);
    final names = {for (final g in groups) g['id']: g['name'] as String};
    final all = asJsonList(widget.menu['items']);
    final matches = all.where((i) => _q.isEmpty || (i['name'] as String).toLowerCase().contains(_q)).toList();
    // flat list of category headers + items, built lazily
    final rows = <Object>[];
    for (final g in groups) {
      final inGroup = matches.where((i) => i['group_id'] == g['id']).toList();
      if (inGroup.isEmpty) continue;
      rows
        ..add(g['name'] as String)
        ..addAll(inGroup);
    }
    final out = all.where((i) => i['stock_status'] == 'OUT_OF_STOCK').toList();
    final head = <Widget>[
      _MethodBanner(manual: manual),
      const SizedBox(height: 10),
      if (out.isNotEmpty && ctx.can(Perm.setStock)) ...[
        QsrCard(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          child: Row(children: [
            const QsrBadge('86', tone: QsrTone.chili),
            const SizedBox(width: 10),
            Expanded(child: Text('${out.length} item${out.length == 1 ? ' is' : 's are'} 86\'d right now.', style: tt.titleSmall)),
            TextButton(onPressed: () => putAllBackInStock(context, ref, all), child: const Text('All back in stock')),
          ]),
        ),
        const SizedBox(height: 10),
      ],
      TextField(
        decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Find an item', isDense: true),
        onChanged: (v) => setState(() => _q = v.trim().toLowerCase()),
      ),
      const SizedBox(height: 8),
      Text(
        canBuild
            ? 'Tap an item to edit it or change its stock. Changes reach the customer app instantly.'
            : ctx.can(Perm.setStock)
                ? 'Tap an item to change stock${ctx.atLeast('STORE_MANAGER') ? ', this store\'s price or visibility' : ''}. Changes reach the customer app instantly.'
                : 'Tap an item to see it. Your shift lead can 86 an item or put it back.',
        style: tt.bodySmall,
      ),
      if (all.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 24),
          child: QsrEmptyState(
            title: 'No menu items yet',
            message: manual
                ? (canBuild ? 'Add your first item with the + button.' : 'Brand HQ adds items in Menu setup.')
                : 'Items appear here once the menu comes in from your POS.',
          ),
        )
      else if (rows.isEmpty)
        Padding(padding: const EdgeInsets.only(top: 24), child: Center(child: Text('No item matches "$_q".', style: tt.bodyMedium))),
    ];
    return Scaffold(
      floatingActionButton: canBuild
          ? FloatingActionButton.extended(
              onPressed: () => openItemEditor(context, ref),
              icon: const Icon(Icons.add),
              label: const Text('New item'),
            )
          : null,
      body: ListView.builder(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
        itemCount: head.length + rows.length,
        itemBuilder: (context, i) {
          if (i < head.length) return head[i];
          final r = rows[i - head.length];
          if (r is String) {
            return Padding(padding: const EdgeInsets.fromLTRB(4, 14, 4, 6), child: Text(r, style: tt.titleMedium));
          }
          final item = r as Json;
          return _ItemRow(key: ValueKey(item['id']), item: item, group: names[item['group_id']] ?? '', manual: manual);
        },
      ),
    );
  }
}

/// Opens the item editor with fresh categories / option groups.
Future<void> openItemEditor(BuildContext context, WidgetRef ref, {Json? item}) async {
  final setup = await act(context, () => ref.read(menuSetupProvider.future));
  if (setup == null || !context.mounted) return;
  if (asJsonList(setup['categories']).isEmpty) {
    final id = await editCategory(context, ref);
    if (id == null || !context.mounted) return;
    final fresh = await act(context, () => ref.refresh(menuSetupProvider.future));
    if (fresh == null || !context.mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ItemEditorScreen(setup: fresh, item: item, categoryId: id)));
    return;
  }
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ItemEditorScreen(setup: setup, item: item)));
}

class _MethodBanner extends ConsumerWidget {
  const _MethodBanner({required this.manual});
  final bool manual;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    final t = context.qsr;
    final ctx = ref.watch(storeContextProvider)!;
    return QsrCard(
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
      child: Row(children: [
        Icon(manual ? Icons.edit_note : Icons.point_of_sale, color: t.ink),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(manual ? 'Manual menu' : 'Menu from your POS (API)', style: tt.titleSmall),
            Text(
              manual
                  ? (ctx.isHq ? 'You add and edit items here.' : 'Brand HQ adds and edits items.')
                  : 'Names, prices and photos are changed in your POS.',
              style: tt.bodySmall,
            ),
          ]),
        ),
        if (ctx.atLeast('SHIFT_LEAD'))
          TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const MenuSetupScreen())),
            child: const Text('Menu setup'),
          ),
      ]),
    );
  }
}

class _ItemRow extends ConsumerWidget {
  const _ItemRow({super.key, required this.item, required this.group, required this.manual});
  final Json item;
  final String group;
  final bool manual;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    final stock = item['stock_status'] as String;
    final (label, tone) = switch (stock) {
      'OUT_OF_STOCK' => ('86\'d', QsrTone.chili),
      'QUANTITY' => ('${item['quantity']} left', QsrTone.gold),
      _ => ('In stock', QsrTone.success),
    };
    final details = [
      if (!manual) item['pos_reference_code'] ?? 'no POS code',
      if (item['is_visible'] == false) 'hidden here',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: QsrCard(
        padding: const EdgeInsets.all(10),
        onTap: () => _sheet(context, ref),
        semanticLabel: '${item['name']}, $label, ${formatCents(asInt(item['price_cents']))}',
        child: Row(children: [
          ItemThumb(url: item['image_url'] as String?, name: item['name'] as String? ?? '', size: 48, radius: 10),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(item['name'] as String, style: tt.titleSmall),
              Text(
                (item['description'] as String? ?? '').isEmpty ? group : item['description'] as String,
                style: tt.bodySmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (details.isNotEmpty) Text(details, style: tt.labelSmall),
            ]),
          ),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(formatCents(asInt(item['price_cents'])), style: tt.titleSmall),
            if (item['price_override_cents'] != null) Text('menu ${formatCents(asInt(item['base_price_cents']))}', style: tt.labelSmall),
            const SizedBox(height: 4),
            QsrBadge(label, tone: tone),
          ]),
        ]),
      ),
    );
  }

  Future<void> _sheet(BuildContext context, WidgetRef ref) async {
    final ctx = ref.read(storeContextProvider)!;
    final api = ref.read(opApiProvider);
    final hasOverride = item['price_override_cents'] != null;
    final price = TextEditingController(text: (asInt(item['price_cents']) / 100).toStringAsFixed(2));
    final qty = TextEditingController(text: '${item['quantity'] ?? 10}');
    var stock = item['stock_status'] as String;
    var visible = item['is_visible'] != false;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) {
          final tt = Theme.of(c).textTheme;
          return Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(c).bottom),
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  ItemThumb(url: item['image_url'] as String?, name: item['name'] as String? ?? '', size: 56, radius: 12),
                  const SizedBox(width: 12),
                  Expanded(child: Text(item['name'] as String, style: tt.titleLarge)),
                ]),
                if (manual && ctx.isHq) ...[
                  const SizedBox(height: 12),
                  FilledButton.tonalIcon(
                    onPressed: () {
                      Navigator.pop(c);
                      openItemEditor(context, ref, item: item);
                    },
                    icon: const Icon(Icons.edit_outlined),
                    label: const Text('Edit item: photo, description, price, allergens, options'),
                  ),
                ] else if (!manual) ...[
                  const SizedBox(height: 8),
                  Text('Name, description, photo and menu price come from your POS. Change them there.', style: tt.bodySmall),
                ],
                const SizedBox(height: 16),
                if (!ctx.can(Perm.setStock))
                  Text('Need to 86 this or put it back? Ask your shift lead.', style: tt.bodyMedium)
                else ...[
                Text('Stock', style: tt.titleSmall),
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
                ],
                if (ctx.atLeast('STORE_MANAGER')) ...[
                  const Divider(height: 28),
                  Text('At ${ctx.store['name']}', style: tt.titleSmall),
                  const SizedBox(height: 6),
                  TextField(
                    controller: price,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: 'Price at this store',
                      prefixText: '\$',
                      helperText: 'Menu price ${formatCents(asInt(item['base_price_cents']))}${hasOverride ? ' · this store charges its own price' : ''}',
                    ),
                  ),
                  SwitchListTile(contentPadding: EdgeInsets.zero, value: visible, onChanged: (v) => set(() => visible = v), title: const Text('Show in the customer app at this store')),
                  Row(children: [
                    if (hasOverride)
                      TextButton(
                        onPressed: () async {
                          await act(c, () => api.updateItem(ctx.storeId, item['id'] as String, {'store_price_cents': null}), done: 'Back to the menu price.');
                          ref.invalidate(menuProvider);
                          if (c.mounted) Navigator.pop(c);
                        },
                        child: const Text('Use menu price'),
                      ),
                    const Spacer(),
                    FilledButton.tonal(
                      onPressed: () async {
                        final cents = parseCents(price.text);
                        if (cents == null) return snack(c, 'Enter a valid price.');
                        await act(c, () => api.updateItem(ctx.storeId, item['id'] as String, {'store_price_cents': cents, 'is_visible': visible}), done: 'Saved for this store.');
                        ref.invalidate(menuProvider);
                        if (c.mounted) Navigator.pop(c);
                      },
                      child: const Text('Save'),
                    ),
                  ]),
                ],
              ]),
            ),
          );
        },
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
                  ItemThumb(name: p['title'] as String? ?? '', size: 40),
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
              TextField(controller: value, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: kind == 'PERCENT_OFF' ? 'Percent off' : 'Dollars off')),
              const SizedBox(height: 8),
              TextField(controller: minSpend, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Minimum spend (\$)')),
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
    if (title.text.trim().isEmpty) return snack(context, 'Give the offer a title.');
    final v = double.tryParse(value.text.trim()) ?? 0;
    if (v <= 0) return snack(context, 'Enter how much the offer takes off.');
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
      if (rewards.isEmpty) Text('No rewards yet.', style: tt.bodyMedium),
      if (ctx.isHq)
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.tonalIcon(onPressed: () => _addReward(context, ref), icon: const Icon(Icons.add), label: const Text('Add a reward')),
        )
      else
        Text('Reward and earn changes are made by Brand HQ.', style: tt.bodySmall),
    ]);
  }

  Future<void> _addReward(BuildContext context, WidgetRef ref) async {
    final ctx = ref.read(storeContextProvider)!;
    final items = asJsonList(menu['items']);
    if (items.isEmpty) return snack(context, 'Add menu items first. A reward is a free item.');
    final name = TextEditingController(), points = TextEditingController(text: '500');
    final formKey = GlobalKey<FormState>();
    String? itemId;
    var tier = 'MEMBER';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('New reward'),
          content: Form(
            key: formKey,
            autovalidateMode: AutovalidateMode.onUserInteraction,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                DropdownButtonFormField<String>(
                  initialValue: itemId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Free item'),
                  items: [for (final i in items) DropdownMenuItem(value: i['id'] as String, child: Text(i['name'] as String, overflow: TextOverflow.ellipsis))],
                  onChanged: (v) => set(() {
                    itemId = v;
                    if (name.text.trim().isEmpty) name.text = 'Free ${items.firstWhere((i) => i['id'] == v)['name']}';
                  }),
                  validator: (v) => v == null ? 'Pick the item the guest gets' : null,
                ),
                const SizedBox(height: 8),
                TextFormField(
                  controller: name,
                  maxLength: 40,
                  decoration: const InputDecoration(labelText: 'Reward name'),
                  validator: (v) => (v ?? '').trim().length < 2 ? 'At least 2 characters' : null,
                ),
                TextFormField(
                  controller: points,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(labelText: 'Points it costs'),
                  validator: (v) {
                    final n = int.tryParse(v ?? '');
                    return n == null || n < 10 || n > 100000 ? '10 to 100000' : null;
                  },
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  initialValue: tier,
                  decoration: const InputDecoration(labelText: 'Who can redeem it'),
                  items: const [
                    DropdownMenuItem(value: 'MEMBER', child: Text('Every member')),
                    DropdownMenuItem(value: 'SILVER', child: Text('Silver and up')),
                    DropdownMenuItem(value: 'GOLD', child: Text('Gold and up')),
                    DropdownMenuItem(value: 'VIP', child: Text('VIP only')),
                  ],
                  onChanged: (v) => tier = v ?? 'MEMBER',
                ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                if (formKey.currentState!.validate()) Navigator.pop(c, true);
              },
              child: const Text('Add'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    await act(
      context,
      () => ref.read(opApiProvider).addReward(ctx.brandId, {
        'name': name.text.trim(),
        'item_id': itemId,
        'points_cost': int.parse(points.text),
        'required_tier': tier,
      }),
      done: 'Reward added. Members see it in the app now.',
    );
    ref.invalidate(menuProvider);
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

/// One tap at open: every 86'd item goes back on sale (counted items are left alone).
Future<void> putAllBackInStock(BuildContext context, WidgetRef ref, List<Json> items) async {
  final ctx = ref.read(storeContextProvider)!;
  final out = items.where((i) => i['stock_status'] == 'OUT_OF_STOCK').toList();
  if (out.isEmpty) return snack(context, 'Everything is in stock.');
  final names = out.map((i) => '${i['name']}').toList();
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text('Put ${out.length} item${out.length == 1 ? '' : 's'} back in stock?'),
      content: Text('${names.take(8).join(', ')}${names.length > 8 ? ' and ${names.length - 8} more' : ''}.\n\nGuests can order them again right away.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Not now')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Back in stock')),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  final api = ref.read(opApiProvider);
  var failed = 0;
  for (final i in out) {
    try {
      await api.setStock(ctx.storeId, i['id'] as String, 'IN_STOCK');
    } catch (_) {
      failed++;
    }
  }
  ref.invalidate(menuProvider);
  ref.invalidate(dashboardProvider);
  if (!context.mounted) return;
  snack(context, failed == 0 ? 'All back in stock. Guests can order them now.' : '${out.length - failed} back in stock, $failed did not save. Try those again.');
}
