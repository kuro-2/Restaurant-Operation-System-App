// Offers: percent or dollars off, free delivery, buy-one-get-one, free item over a spend,
// bundles, and points boosts. Each can have a code or apply by itself, a schedule, limits and
// where it shows in the customer app. Store managers' offers wait for Brand HQ approval.
import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../pcd.dart';
import '../../state.dart';
import '../../widgets.dart';
import 'kit.dart';

final _offersProvider = FutureProvider.autoDispose<Json>((ref) {
  final ctx = ref.watch(storeContextProvider)!;
  return ref.read(opApiProvider).offers(ctx.brandId);
});

final _menuForOffers = FutureProvider.autoDispose<Json>((ref) {
  final ctx = ref.watch(storeContextProvider)!;
  return ref.read(opApiProvider).loyaltySettings(ctx.brandId);
});

const _kinds = {
  'PERCENT_OFF': 'Percent off',
  'AMOUNT_OFF': 'Dollars off',
  'FREE_DELIVERY': 'Free delivery',
  'BOGO': 'Buy X, get Y free',
  'THRESHOLD_FREE_ITEM': 'Free item over a spend',
  'BUNDLE_OFFER': 'Bundle price',
  'POINTS_MULTIPLIER': 'Extra points (multiplier)',
  'BONUS_POINTS': 'Bonus points',
};

class OffersStudio extends ConsumerWidget {
  const OffersStudio({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.qsr;
    return Scaffold(
      appBar: AppBar(title: const PcdTitle('Offers', sub: 'Deals, codes and points boosts')),
      floatingActionButton: FloatingActionButton.extended(onPressed: () => _edit(context, ref, null), icon: const Icon(Icons.add), label: const Text('NEW OFFER')),
      body: asyncBody(ref.watch(_offersProvider), (o) {
        final list = asJsonList(o['offers']);
        if (list.isEmpty) return const QsrEmptyState(title: 'No offers yet', message: 'Create a deal, a promo code or a points boost.');
        return ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 100), children: [
          for (final x in list)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: (x['image_url'] ?? '') != '' ? AssetThumb('${x['image_url']}', size: 44) : Icon(Icons.local_offer_outlined, color: x['live'] == true ? t.ink : t.muted),
                title: Text('${x['title']}', style: ts(14, w: w6, c: x['live'] == true ? t.ink : t.muted)),
                subtitle: Text([
                  _kinds[x['kind']] ?? '${x['kind']}',
                  if (x['code'] != null) 'Code ${x['code']}' else if (x['auto_apply'] == true) 'Applies by itself',
                  x['store_name'] ?? 'All locations',
                  '${x['redemptions'] ?? 0} used',
                  if (x['source'] == 'TOAST') 'From Toast',
                ].join(' · ')),
                trailing: x['hq_approved'] != true
                    ? (o['can_approve'] == true
                        ? TextButton(onPressed: () => _approve(context, ref, x), child: const Text('Approve'))
                        : const QsrBadge('Waiting for HQ', tone: QsrTone.gold))
                    : Switch(
                        value: x['is_active'] == true,
                        onChanged: (v) async {
                          // On/off only: op_toggle_promo keeps HQ's approval (saving the whole offer
                          // would send an approved offer back to HQ).
                          await act(context, () => ref.read(opApiProvider).togglePromo(x['id'] as String, v), done: v ? 'Offer on.' : 'Offer off.');
                          ref.invalidate(_offersProvider);
                        },
                      ),
                onTap: () => _edit(context, ref, x),
              ),
            ),
        ]);
      }, retry: () => ref.invalidate(_offersProvider)),
    );
  }

  Future<void> _approve(BuildContext context, WidgetRef ref, Json x) async {
    await act(context, () => ref.read(opApiProvider).reviewPromo(x['id'] as String, true), done: 'Approved.');
    ref.invalidate(_offersProvider);
  }

  static Json _payload(Json x) => {
        for (final k in const [
          'id', 'store_id', 'code', 'title', 'subtitle', 'description', 'kind', 'percent_off_bps', 'amount_off_cents', 'max_discount_cents', 'min_subtotal_cents',
          'free_item_id', 'bundle_item_id', 'auto_apply', 'stackable', 'image_url', 'terms', 'badge', 'cta_label', 'cta_route', 'buy_qty', 'get_qty',
          'points_multiplier', 'bonus_points', 'show_in_app', 'is_active', 'starts_at', 'ends_at', 'max_redemptions_per_customer', 'sort_order',
        ])
          if (x.containsKey(k)) k: x[k],
        'conditions': x['conditions_jsonb'] ?? x['conditions'] ?? <String, dynamic>{},
      };

  Future<void> _edit(BuildContext context, WidgetRef ref, Json? x) async {
    final ctx = ref.read(storeContextProvider)!;
    final j = x == null
        ? <String, dynamic>{'title': '', 'kind': 'PERCENT_OFF', 'percent_off_bps': 1000, 'auto_apply': false, 'show_in_app': true, 'is_active': true, 'min_subtotal_cents': 0, 'conditions': <String, dynamic>{}}
        : _payload(x);
    final cond = j['conditions'] = asJson(j['conditions']);
    final stores = asJsonList((ref.read(bootstrapProvider).value ?? const []).firstWhere((m) => m['brand_id'] == ctx.brandId, orElse: () => <String, dynamic>{})['stores']);
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => Consumer(
        builder: (c, ref, _) {
          final menu = asJsonList(ref.watch(_menuForOffers).value?['menu']);
          return StatefulBuilder(builder: (c, set) {
            final kind = '${j['kind']}';
            String money(Object? cents) => cents == null ? '' : (asInt(cents) / 100).toStringAsFixed(2);
            final items = {for (final m in menu) '${m['id']}': '${m['name']}${m['where'] != null ? ' · ${m['where']}' : ''}'};
            return Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, MediaQuery.viewInsetsOf(c).bottom + 16),
              child: SingleChildScrollView(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text(x == null ? 'New offer' : 'Edit offer', style: Theme.of(c).textTheme.titleLarge),
                  const SizedBox(height: 12),
                  Field(label: 'Title (shown to guests)', value: '${j['title'] ?? ''}', onChanged: (v) => j['title'] = v),
                  Field(label: 'Short line under the title', value: '${j['subtitle'] ?? ''}', onChanged: (v) => j['subtitle'] = v),
                  Pick<String>(
                    label: 'Type',
                    value: kind,
                    items: _kinds,
                    onChanged: (v) => set(() {
                      j['kind'] = v;
                      // the percent field means "off the free items" for BOGO, so start it at 100%
                      if (v == 'BOGO') j['percent_off_bps'] = 10000;
                      if (v == 'PERCENT_OFF' && asInt(j['percent_off_bps']) >= 10000) j['percent_off_bps'] = 1000;
                    }),
                  ),
                  if (kind == 'PERCENT_OFF')
                    Field(label: 'Percent off', value: j['percent_off_bps'] == null ? '' : (asInt(j['percent_off_bps']) / 100).toString(), number: true, onChanged: (v) => j['percent_off_bps'] = ((double.tryParse(v) ?? 0) * 100).round()),
                  if (kind == 'AMOUNT_OFF') Field(label: 'Dollars off', value: money(j['amount_off_cents']), number: true, onChanged: (v) => j['amount_off_cents'] = parseCents(v)),
                  if (kind == 'PERCENT_OFF') Field(label: 'Most it can take off (\$, optional)', value: money(j['max_discount_cents']), number: true, onChanged: (v) => j['max_discount_cents'] = v.trim().isEmpty ? null : parseCents(v)),
                  if (kind == 'THRESHOLD_FREE_ITEM') Pick<String>(label: 'Free item', value: '${j['free_item_id'] ?? ''}', items: items, onChanged: (v) => j['free_item_id'] = v),
                  if (kind == 'BUNDLE_OFFER') ...[
                    Pick<String>(label: 'Bundle item', value: '${j['bundle_item_id'] ?? ''}', items: items, onChanged: (v) => j['bundle_item_id'] = v),
                    Text('Guests add this menu item at its menu price. Set the bundle price on the item in Menu setup.', style: Theme.of(c).textTheme.bodySmall),
                    const SizedBox(height: 8),
                  ],
                  if (kind == 'BOGO')
                    Row(children: [
                      Expanded(child: Field(label: 'Buy', value: '${j['buy_qty'] ?? 1}', number: true, onChanged: (v) => j['buy_qty'] = int.tryParse(v) ?? 1)),
                      const SizedBox(width: 10),
                      Expanded(child: Field(label: 'Get free', value: '${j['get_qty'] ?? 1}', number: true, onChanged: (v) => j['get_qty'] = int.tryParse(v) ?? 1)),
                    ]),
                  if (kind == 'BOGO')
                    Field(
                      label: 'Discount on the free items (%; 100 = free, 50 = half price)',
                      value: '${asInt(j['percent_off_bps'], 10000) ~/ 100}',
                      number: true,
                      onChanged: (v) => j['percent_off_bps'] = ((int.tryParse(v) ?? 100).clamp(1, 100)) * 100,
                    ),
                  if (const {'PERCENT_OFF', 'AMOUNT_OFF', 'BOGO', 'POINTS_MULTIPLIER', 'BONUS_POINTS'}.contains(kind))
                    _TargetPicker(cond: cond, menu: menu, groups: asJsonList(ref.watch(_menuForOffers).value?['groups']), onChanged: () => set(() {})),
                  if (kind == 'POINTS_MULTIPLIER') Field(label: 'Points multiplier (2 = double)', value: '${j['points_multiplier'] ?? 2}', number: true, onChanged: (v) => j['points_multiplier'] = num.tryParse(v)),
                  if (kind == 'BONUS_POINTS') Field(label: 'Bonus points', value: '${j['bonus_points'] ?? 100}', number: true, onChanged: (v) => j['bonus_points'] = int.tryParse(v)),
                  Field(label: 'Minimum order (\$)', value: money(j['min_subtotal_cents'] ?? 0), number: true, onChanged: (v) => j['min_subtotal_cents'] = parseCents(v) ?? 0),
                  const SizedBox(height: 4),
                  const Kicker('How guests get it'),
                  Toggle(label: 'Applies by itself (no code)', value: j['auto_apply'] == true, onChanged: (v) => set(() => j['auto_apply'] = v)),
                  if (j['auto_apply'] != true) Field(label: 'Promo code', value: '${j['code'] ?? ''}', onChanged: (v) => j['code'] = v.trim().toUpperCase()),
                  Toggle(label: 'Works with other offers', value: j['stackable'] == true, onChanged: (v) => set(() => j['stackable'] = v)),
                  Toggle(label: 'Members only', value: cond['members_only'] == true, onChanged: (v) => set(() => cond['members_only'] = v)),
                  Toggle(label: 'First order only', value: cond['first_order_only'] == true, onChanged: (v) => set(() => cond['first_order_only'] = v)),
                  Field(label: 'Uses per guest (0 = no limit)', value: '${j['max_redemptions_per_customer'] ?? 0}', number: true, onChanged: (v) => j['max_redemptions_per_customer'] = int.tryParse(v) ?? 0),
                  Pick<String>(label: 'Where', value: '${j['store_id'] ?? ''}', items: {'': 'All locations', for (final s in stores) '${s['id']}': '${s['name']}'}, onChanged: (v) => j['store_id'] = v.isEmpty ? null : v),
                  const Kicker('When'),
                  const SizedBox(height: 8),
                  Wrap(spacing: 6, children: [
                    for (final (i, d) in const ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'].indexed)
                      FilterChip(
                        label: Text(d),
                        selected: (cond['days'] as List? ?? const []).contains(i),
                        onSelected: (on) => set(() {
                          final l = [...(cond['days'] as List? ?? const [])];
                          on ? l.add(i) : l.remove(i);
                          cond['days'] = l;
                        }),
                      ),
                  ]),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(child: Field(label: 'From time (HH:MM)', value: '${cond['start_time'] ?? ''}', onChanged: (v) => cond['start_time'] = v.trim())),
                    const SizedBox(width: 10),
                    Expanded(child: Field(label: 'Until time', value: '${cond['end_time'] ?? ''}', onChanged: (v) => cond['end_time'] = v.trim())),
                  ]),
                  Row(children: [
                    Expanded(child: Field(label: 'Starts (YYYY-MM-DD)', value: '${j['starts_at'] ?? ''}'.split('T').first, onChanged: (v) => j['starts_at'] = v.trim().isEmpty ? null : v.trim())),
                    const SizedBox(width: 10),
                    Expanded(child: Field(label: 'Ends (optional)', value: '${j['ends_at'] ?? ''}'.split('T').first, onChanged: (v) => j['ends_at'] = v.trim().isEmpty ? null : v.trim())),
                  ]),
                  const Kicker('In the app'),
                  Toggle(label: 'Show on the Order screen', value: j['show_in_app'] != false, onChanged: (v) => set(() => j['show_in_app'] = v)),
                  Field(label: 'Badge (e.g. NEW)', value: '${j['badge'] ?? ''}', onChanged: (v) => j['badge'] = v),
                  AssetField(label: 'Picture', value: '${j['image_url'] ?? ''}', onChanged: (v) => j['image_url'] = v),
                  Field(label: 'Details', value: '${j['description'] ?? ''}', lines: 3, onChanged: (v) => j['description'] = v),
                  Field(label: 'Terms', value: '${j['terms'] ?? ''}', lines: 3, onChanged: (v) => j['terms'] = v),
                  Toggle(label: 'On', value: j['is_active'] != false, onChanged: (v) => set(() => j['is_active'] = v)),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: () async {
                      final r = await act(c, () => ref.read(opApiProvider).saveOffer(ctx.brandId, j), done: 'Offer saved.');
                      if (r != null && c.mounted) Navigator.pop(c, true);
                    },
                    child: const Text('Save offer'),
                  ),
                ]),
              ),
            );
          });
        },
      ),
    );
    if (saved == true) ref.invalidate(_offersProvider);
  }
}

/// Limits an offer to some menu items or categories (empty = the whole order).
class _TargetPicker extends StatelessWidget {
  const _TargetPicker({required this.cond, required this.menu, required this.groups, required this.onChanged});
  final Json cond;
  final List<Json> menu, groups;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final items = asStrings(cond['item_ids']), cats = asStrings(cond['group_ids']);
    final names = [
      for (final g in groups) if (cats.contains('${g['id']}')) '${g['name']}${g['where'] != null ? ' (${g['where']})' : ''}',
      for (final m in menu) if (items.contains('${m['id']}')) '${m['name']}',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Counts on'),
        subtitle: Text(names.isEmpty ? 'The whole order' : names.join(', '), maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: TextButton(onPressed: () => _pick(context), child: const Text('Choose')),
      ),
    );
  }

  Future<void> _pick(BuildContext context) async {
    final items = asStrings(cond['item_ids']).toSet(), cats = asStrings(cond['group_ids']).toSet();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('Only these'),
          content: SizedBox(
            width: 420,
            height: 460,
            child: ListView(children: [
              Text('Pick categories or single items. Leave everything off for the whole order.', style: Theme.of(c).textTheme.bodySmall),
              for (final g in groups) ...[
                CheckboxListTile(
                  dense: true,
                  title: Text('${g['name']}${g['where'] != null ? ' · ${g['where']}' : ''} (whole category)', style: const TextStyle(fontWeight: FontWeight.w600)),
                  value: cats.contains('${g['id']}'),
                  onChanged: (v) => set(() => v == true ? cats.add('${g['id']}') : cats.remove('${g['id']}')),
                ),
                for (final m in menu.where((m) => m['group_id'] == g['id']))
                  CheckboxListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.only(left: 32, right: 16),
                    title: Text('${m['name']}'),
                    value: items.contains('${m['id']}') || cats.contains('${g['id']}'),
                    onChanged: cats.contains('${g['id']}') ? null : (v) => set(() => v == true ? items.add('${m['id']}') : items.remove('${m['id']}')),
                  ),
              ],
            ]),
          ),
          actions: [
            TextButton(onPressed: () => set(() {
              items.clear();
              cats.clear();
            }), child: const Text('Clear')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Done')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    cond['item_ids'] = items.toList();
    cond['group_ids'] = cats.toList();
    onChanged();
  }
}
