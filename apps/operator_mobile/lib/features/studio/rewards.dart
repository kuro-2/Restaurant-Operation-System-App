// Rewards: how points are earned and spent, member levels, bonus rules and the rewards
// guests can redeem. 1 point per $1 spent is the starting rule; everything is adjustable.
import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../pcd.dart';
import '../../state.dart';
import '../../widgets.dart';
import 'kit.dart';

final _loyaltyProvider = FutureProvider.autoDispose<Json>((ref) {
  final ctx = ref.watch(storeContextProvider)!;
  return ref.read(opApiProvider).loyaltySettings(ctx.brandId);
});

class RewardsStudio extends ConsumerStatefulWidget {
  const RewardsStudio({super.key});
  @override
  ConsumerState<RewardsStudio> createState() => _RewardsStudioState();
}

class _RewardsStudioState extends ConsumerState<RewardsStudio> {
  Json? edit; // program settings being edited
  bool dirty = false, saving = false;

  static const _programKeys = [
    'name', 'points_label', 'earn_points_per_dollar', 'earn_basis', 'signup_bonus_points', 'referral_bonus_points', 'birthday_bonus_points',
    'redeem_points_per_dollar', 'min_redeem_points', 'max_redeem_percent', 'max_points_per_order', 'expiry_policy', 'expiry_days',
    'tier_window_days', 'earn_on_guest_orders', 'hold_ttl_seconds', //
  ];

  void _start(Json p) {
    edit = {for (final k in _programKeys) k: p[k]};
    edit!['tiers'] = deepCopy({'t': p['tiers_jsonb'] ?? []})['t'];
    edit!['bonus_rules'] = deepCopy({'b': p['bonus_rules_jsonb'] ?? []})['b'];
    dirty = false;
  }

  void _touch() => setState(() => dirty = true);

  Future<void> _save() async {
    final ctx = ref.read(storeContextProvider)!;
    setState(() => saving = true);
    final r = await act(context, () => ref.read(opApiProvider).saveLoyalty(ctx.brandId, edit!), done: 'Saved. Members were re-placed in their levels.');
    if (!mounted) return;
    setState(() {
      saving = false;
      if (r != null) {
        _start(r);
        ref.invalidate(_loyaltyProvider);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final v = ref.watch(_loyaltyProvider);
    return Scaffold(
      appBar: AppBar(title: const PcdTitle('Rewards', sub: 'Points, levels and rewards'), actions: [
        IconButton(tooltip: 'Redeem a voucher', onPressed: () => redeemVoucher(context, ref), icon: const Icon(Icons.qr_code_2)),
      ]),
      body: asyncBody(v, (p) {
        if (p.isEmpty) return const QsrEmptyState(title: 'No rewards program', message: 'This brand has no active rewards program yet.');
        if (edit == null) _start(p);
        final e = edit!;
        final can = p['can_edit'] == true;
        final stats = asJson(p['stats']);
        final tiers = e['tiers'] as List;
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 120), children: [
              Row(children: [
                Expanded(child: StatTile(label: 'Members', value: '${stats['members'] ?? 0}')),
                const SizedBox(width: 8),
                Expanded(child: StatTile(label: 'Points out there', value: '${stats['points_outstanding'] ?? 0}')),
                const SizedBox(width: 8),
                Expanded(child: StatTile(label: 'Worth', value: formatCents(asInt(stats['liability_cents'])))),
              ]),
              const SizedBox(height: 6),
              Text('By level: ${asJson(stats['by_tier']).entries.map((x) => '${x.key} ${x.value}').join(' · ')}', style: Theme.of(context).textTheme.bodySmall),
              AbsorbPointer(
                absorbing: !can,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  const SectionTitle('Program'),
                  Field(label: 'Program name', value: '${e['name'] ?? ''}', onChanged: (x) => _set('name', x)),
                  Field(label: 'What points are called', value: '${e['points_label'] ?? ''}', onChanged: (x) => _set('points_label', x)),
                  const SectionTitle('Earning'),
                  Row(children: [
                    Expanded(child: Field(label: 'Points per \$1 spent', value: '${e['earn_points_per_dollar'] ?? 1}', number: true, onChanged: (x) => _num('earn_points_per_dollar', x))),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Pick<String>(
                        label: 'Counted on',
                        value: '${e['earn_basis'] ?? 'SUBTOTAL'}',
                        items: const {'SUBTOTAL': 'Food & drink (before tax/tip)', 'NET_SUBTOTAL': 'Food & drink after discounts', 'TOTAL': 'Whole bill (before tip)'},
                        onChanged: (x) => _set('earn_basis', x),
                      ),
                    ),
                  ]),
                  Row(children: [
                    Expanded(child: Field(label: 'Joining bonus', value: '${e['signup_bonus_points'] ?? 0}', number: true, onChanged: (x) => _int('signup_bonus_points', x))),
                    const SizedBox(width: 10),
                    Expanded(child: Field(label: 'Birthday bonus', value: '${e['birthday_bonus_points'] ?? 0}', number: true, onChanged: (x) => _int('birthday_bonus_points', x))),
                    const SizedBox(width: 10),
                    Expanded(child: Field(label: 'Referral bonus', value: '${e['referral_bonus_points'] ?? 0}', number: true, onChanged: (x) => _int('referral_bonus_points', x))),
                  ]),
                  Toggle(label: 'Guests without an account earn too', sub: 'Points wait for them and are added when they join with the same phone or email.', value: e['earn_on_guest_orders'] == true, onChanged: (x) => _set('earn_on_guest_orders', x)),
                  const SectionTitle('Spending points'),
                  Row(children: [
                    Expanded(child: Field(label: 'Points for \$1 off', value: '${e['redeem_points_per_dollar'] ?? 10}', number: true, onChanged: (x) => _int('redeem_points_per_dollar', x))),
                    const SizedBox(width: 10),
                    Expanded(child: Field(label: 'Fewest points to use', value: '${e['min_redeem_points'] ?? 0}', number: true, onChanged: (x) => _int('min_redeem_points', x))),
                  ]),
                  Row(children: [
                    Expanded(child: Field(label: 'Most of a bill paid with points (%)', value: '${e['max_redeem_percent'] ?? 100}', number: true, onChanged: (x) => _int('max_redeem_percent', x))),
                    const SizedBox(width: 10),
                    Expanded(child: Field(label: 'Most points per order (0 = no limit)', value: '${e['max_points_per_order'] ?? 0}', number: true, onChanged: (x) => _int('max_points_per_order', x))),
                  ]),
                  Text(_explain(e), style: Theme.of(context).textTheme.bodySmall),
                  const SectionTitle('Expiry & levels'),
                  Row(children: [
                    Expanded(
                      child: Pick<String>(
                        label: 'Points expire',
                        value: '${e['expiry_policy'] ?? 'NEVER'}',
                        items: const {'NEVER': 'Never', 'INACTIVITY': 'After this many days without a visit', 'ROLLING_365_INACTIVITY': 'After a year without a visit'},
                        onChanged: (x) => _set('expiry_policy', x),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: Field(label: 'Days', value: '${e['expiry_days'] ?? 0}', number: true, onChanged: (x) => _int('expiry_days', x))),
                  ]),
                  Field(
                    label: 'Levels count points from the last N days (0 = all time)',
                    value: '${e['tier_window_days'] ?? 0}',
                    number: true,
                    onChanged: (x) => _int('tier_window_days', x),
                  ),
                  ListEditor(
                    title: 'Member levels',
                    help: 'One level starts at 0. Multiplier boosts points earned (1.25 = 25% more). Codes are capital letters, e.g. GOLD.',
                    items: tiers,
                    touch: _touch,
                    canHide: false,
                    template: () => {'key': 'NEW', 'name': 'New level', 'threshold': 1000, 'multiplier': 1.0, 'color': '#E8B007', 'perks': <String>[]},
                    titleOf: (j) => '${j['name']} · from ${j['threshold']} pts',
                    subOf: (j) => '${j['multiplier'] ?? 1}x points',
                    order: const ['key', 'name', 'threshold', 'multiplier', 'color', 'perks'],
                    labels: const {'key': 'Code', 'threshold': 'Starts at (points)', 'multiplier': 'Points multiplier', 'perks': 'Perks shown to members'},
                  ),
                  ListEditor(
                    title: 'Bonus rules',
                    help: 'Extra points on certain days or items, e.g. double points on Tuesdays.',
                    items: e['bonus_rules'] as List,
                    touch: _touch,
                    canHide: false,
                    template: () => {'name': 'Double points Tuesday', 'multiplier': 2.0, 'bonus_points': 0, 'days': [2], 'start_time': '', 'end_time': '', 'starts_on': '', 'ends_on': '', 'store_ids': <String>[], 'item_ids': <String>[], 'group_ids': <String>[], 'modes': <String>[], 'members_only': false, 'active': true},
                    titleOf: (j) => '${j['name']}',
                    subOf: (j) => '${j['multiplier'] ?? 1}x${(j['bonus_points'] ?? 0) != 0 ? ' +${j['bonus_points']} pts' : ''}${(j['days'] as List?)?.isNotEmpty == true ? ' · ${(j['days'] as List).map((d) => const ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'][(d as num).toInt() % 7]).join(', ')}' : ''}',
                    labels: const {
                      'days': 'Days (0 = Sun, 1 = Mon … 6 = Sat; empty = every day)',
                      'start_time': 'From time (HH:MM, optional)',
                      'end_time': 'Until time (HH:MM)',
                      'starts_on': 'First day (YYYY-MM-DD, optional)',
                      'ends_on': 'Last day (YYYY-MM-DD)',
                      'store_ids': 'Only at these location IDs',
                      'item_ids': 'Only for these item IDs',
                      'group_ids': 'Only for these menu category IDs',
                      'modes': 'Only for (PICKUP, DELIVERY, DINE_IN)',
                      'members_only': 'Members only',
                      'bonus_points': 'Extra points per order',
                    },
                  ),
                ]),
              ),
              SectionTitle('Rewards', action: can ? 'Add' : null, onAction: () => _editReward(context, p, null)),
              for (final r in asJsonList(p['rewards']))
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: (r['image_url'] ?? '') != '' ? AssetThumb('${r['image_url']}', size: 44) : const Icon(Icons.card_giftcard),
                    title: Text('${r['name']}', style: ts(14, w: w6, c: r['is_active'] == true ? t.ink : t.muted)),
                    subtitle: Text('${r['points_cost']} pts · ${_rewardKind(r)} · ${r['required_tier'] ?? 'Any level'}${r['is_active'] == true ? '' : ' · off'}'),
                    trailing: can ? const Icon(Icons.edit_outlined) : null,
                    onTap: can ? () => _editReward(context, p, r) : null,
                  ),
                ),
            ]),
          ),
        );
      }, retry: () => ref.invalidate(_loyaltyProvider)),
      bottomNavigationBar: !dirty
          ? null
          : SafeArea(
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                decoration: BoxDecoration(color: t.surface, border: Border(top: BorderSide(color: t.line))),
                child: Row(children: [
                  const Expanded(child: Text('Unsaved changes')),
                  TextButton(onPressed: () => setState(() {
                    edit = null;
                    dirty = false;
                  }), child: const Text('Discard')),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: saving ? null : _save, child: Text(saving ? 'Saving…' : 'Save')),
                ]),
              ),
            ),
    );
  }

  void _set(String k, Object v) {
    edit![k] = v;
    _touch();
  }

  void _num(String k, String v) {
    final n = num.tryParse(v);
    if (n != null) _set(k, n);
  }

  void _int(String k, String v) {
    final n = int.tryParse(v);
    if (n != null) _set(k, n);
  }

  String _explain(Json e) {
    final earn = (e['earn_points_per_dollar'] as num?) ?? 1;
    final per = (e['redeem_points_per_dollar'] as num?) ?? 10;
    final back = per <= 0 ? 0 : earn / per * 100;
    return 'A \$50 dinner earns ${(50 * earn).round()} points. $per points take \$1 off, so guests get back about ${back.toStringAsFixed(back < 10 ? 1 : 0)}% of what they spend.';
  }

  static String _rewardKind(Json r) => switch (r['reward_type']) {
        'DOLLARS_OFF' => '${formatCents(asInt(r['amount_off_cents']))} off',
        'PERCENT_OFF' => '${r['percent_off']}% off',
        'EXPERIENCE' => 'In-person voucher',
        _ => 'Free ${r['item_name'] ?? 'item'}',
      };

  Future<void> _editReward(BuildContext context, Json p, Json? r) async {
    final ctx = ref.read(storeContextProvider)!;
    final j = r == null
        ? <String, dynamic>{'name': '', 'reward_type': 'FREE_ITEM', 'points_cost': 500, 'required_tier': '', 'description': '', 'image_url': '', 'is_active': true}
        : deepCopy(r);
    j['item_id'] = j['reward_item_id'] ?? j['item_id'];
    final menu = asJsonList(p['menu']);
    final tiers = asJsonList(p['tiers_jsonb']);
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, MediaQuery.viewInsetsOf(c).bottom + 16),
          child: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(r == null ? 'New reward' : 'Edit reward', style: Theme.of(c).textTheme.titleLarge),
              const SizedBox(height: 12),
              Field(label: 'Name', value: '${j['name']}', onChanged: (v) => j['name'] = v),
              Pick<String>(
                label: 'Guest gets',
                value: '${j['reward_type']}',
                items: const {'FREE_ITEM': 'A free item', 'DOLLARS_OFF': 'Dollars off', 'PERCENT_OFF': 'Percent off', 'EXPERIENCE': 'An experience (voucher shown to staff)'},
                onChanged: (v) => set(() => j['reward_type'] = v),
              ),
              if (j['reward_type'] == 'FREE_ITEM')
                Pick<String>(label: 'Item', value: '${j['item_id'] ?? ''}', items: {for (final m in menu) '${m['id']}': '${m['name']} (${formatCents(asInt(m['price_cents']))})${m['where'] != null ? ' · ${m['where']}' : ''}'}, onChanged: (v) => j['item_id'] = v),
              if (j['reward_type'] == 'DOLLARS_OFF')
                Field(label: 'Dollars off', value: j['amount_off_cents'] == null ? '' : (asInt(j['amount_off_cents']) / 100).toStringAsFixed(2), number: true, onChanged: (v) => j['amount_off_cents'] = parseCents(v)),
              if (j['reward_type'] == 'PERCENT_OFF') Field(label: 'Percent off', value: '${j['percent_off'] ?? ''}', number: true, onChanged: (v) => j['percent_off'] = int.tryParse(v)),
              Field(label: 'Points needed', value: '${j['points_cost']}', number: true, onChanged: (v) => j['points_cost'] = int.tryParse(v) ?? 0),
              Pick<String>(label: 'Members from level', value: '${j['required_tier'] ?? ''}', items: {'': 'Any level', for (final t in tiers) '${t['key']}': '${t['name']}'}, onChanged: (v) => j['required_tier'] = v),
              Field(label: 'Description', value: '${j['description'] ?? ''}', lines: 3, onChanged: (v) => j['description'] = v),
              AssetField(label: 'Picture', value: '${j['image_url'] ?? ''}', onChanged: (v) => j['image_url'] = v),
              Toggle(label: 'Available', value: j['is_active'] != false, onChanged: (v) => set(() => j['is_active'] = v)),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: () async {
                  final ok = await act(c, () => ref.read(opApiProvider).saveReward(ctx.brandId, j), done: 'Reward saved.');
                  if (ok != null && c.mounted) Navigator.pop(c, true);
                },
                child: const Text('Save reward'),
              ),
            ]),
          ),
        ),
      ),
    );
    if (saved == true) ref.invalidate(_loyaltyProvider);
  }
}

/// Staff type or scan a guest's voucher code to mark it used.
Future<void> redeemVoucher(BuildContext context, WidgetRef ref) async {
  final ctx = ref.read(storeContextProvider)!;
  final code = TextEditingController();
  final go = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Redeem a voucher'),
      content: TextField(controller: code, autofocus: true, textCapitalization: TextCapitalization.characters, decoration: const InputDecoration(labelText: 'Code on the guest\'s phone')),
      actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Redeem'))],
    ),
  );
  if (go != true || !context.mounted) return;
  final r = await act(context, () => ref.read(opApiProvider).useVoucher(ctx.brandId, code.text));
  if (r == null || !context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Voucher used'),
      content: Text('${r['reward']}\nfor ${(r['guest'] ?? '').toString().trim().isEmpty ? 'a member' : r['guest']}\nCode ${r['code']}'),
      actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Done'))],
    ),
  );
}
