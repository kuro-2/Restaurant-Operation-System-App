import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../state.dart';
import '../widgets.dart';
import 'menu_setup.dart';
import 'orders.dart';
import 'reports.dart';
import 'team.dart';

class MoreTab extends ConsumerWidget {
  const MoreTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctx = ref.watch(storeContextProvider)!;
    final count = (ref.watch(bootstrapProvider).value ?? const []).fold<int>(0, (a, m) => a + asJsonList(m['stores']).length);
    void open(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    return Scaffold(
      appBar: AppBar(title: const Text('More')),
      body: ListView(children: [
        ListTile(
          leading: const Icon(Icons.badge_outlined),
          title: Text(ctx.name.isEmpty ? 'Signed in' : ctx.name),
          subtitle: Text('${roleLabel(ctx.role)} · ${ctx.brandName} · ${ctx.store['name']}'),
        ),
        const Divider(),
        if (ctx.atLeast('KITCHEN_STAFF'))
          ListTile(leading: const Icon(Icons.point_of_sale), title: const Text('POS connection'), subtitle: const Text('Connection, item mapping, failures'), onTap: () => open(const PosScreen())),
        if (ctx.atLeast('SHIFT_LEAD'))
          ListTile(leading: const Icon(Icons.storefront_outlined), title: const Text('Store settings & team'), onTap: () => open(const StoreSettingsScreen())),
        if (ctx.isHq)
          ListTile(leading: const Icon(Icons.palette_outlined), title: const Text('Brand theme studio'), subtitle: const Text('Colors, corners, mascot · WCAG check before publish'), onTap: () => open(const ThemeStudio())),
        if (ctx.atLeast('STORE_MANAGER'))
          ListTile(leading: const Icon(Icons.bar_chart), title: const Text('Sales & settlement'), subtitle: const Text('Totals, best sellers, payments, close out a period'), onTap: () => open(const ReportsScreen())),
        if (ctx.atLeast('STORE_MANAGER'))
          ListTile(leading: const Icon(Icons.card_giftcard), title: const Text('Sell a gift card'), onTap: () => _giftCard(context, ref)),
        if (count > 1)
          ListTile(leading: const Icon(Icons.swap_horiz), title: const Text('Switch store'), onTap: () => ref.read(selectedStoreIdProvider.notifier).clear()),
        const Divider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Appearance', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            SegmentedButton<ThemeMode>(
              segments: const [
                ButtonSegment(value: ThemeMode.system, label: Text('Auto'), icon: Icon(Icons.brightness_auto)),
                ButtonSegment(value: ThemeMode.light, label: Text('Light'), icon: Icon(Icons.light_mode)),
                ButtonSegment(value: ThemeMode.dark, label: Text('Dark'), icon: Icon(Icons.dark_mode)),
              ],
              selected: {ref.watch(themeModeProvider)},
              onSelectionChanged: (v) => ref.read(themeModeProvider.notifier).set(v.first),
            ),
            const SizedBox(height: 4),
            Text('Auto follows this device\'s setting. Saved on this device only.', style: Theme.of(context).textTheme.bodySmall),
          ]),
        ),
        const Divider(),
        ListTile(
          leading: const Icon(Icons.logout),
          title: const Text('Sign out'),
          onTap: () async {
            ref.read(selectedStoreIdProvider.notifier).clear();
            await ref.read(opApiProvider).signOut();
          },
        ),
      ]),
    );
  }

  Future<void> _giftCard(BuildContext context, WidgetRef ref) async {
    final ctx = ref.read(storeContextProvider)!;
    final amount = TextEditingController(text: '25');
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('New gift card'),
        content: TextField(controller: amount, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Amount', prefixText: '\$')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Issue')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final r = await act(context, () => ref.read(opApiProvider).issueGiftCard(ctx.storeId, parseCents(amount.text) ?? 0));
    if (r == null || !context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Gift card issued'),
        content: SelectableText('Number: ${r['number']}\nPIN: ${r['pin']}\nBalance: ${formatCents(asInt(r['balance_cents']))}\n\nWrite these down for the guest. The PIN is not shown again.'),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Done'))],
      ),
    );
  }
}

class PosScreen extends ConsumerWidget {
  const PosScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctx = ref.watch(storeContextProvider)!;
    final api = ref.read(opApiProvider);
    final tt = Theme.of(context).textTheme;
    final t = context.qsr;
    return Scaffold(
      appBar: AppBar(title: const Text('POS connection'), actions: [IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(posProvider), icon: const Icon(Icons.refresh))]),
      body: ref.watch(menuProvider).value?['menu_source'] == 'MANUAL'
          ? ListView(padding: const EdgeInsets.all(16), children: [
              QsrEmptyState(
                title: 'No POS in use',
                message: 'This restaurant uses the manual menu, so online orders go straight to the kitchen board in this app. '
                    'If you have a POS, switch to the API method in Menu setup.',
                action: ctx.atLeast('SHIFT_LEAD') ? 'Menu setup' : null,
                onAction: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const MenuSetupScreen())),
              ),
            ])
          : asyncBody(ref.watch(posProvider), (p) {
        final pi = asJson(p['integration']);
        final ok = p['heartbeat_ok'] == true;
        final manager = ctx.atLeast('STORE_MANAGER');
        Future<void> setting(String key, Object value) async {
          await act(context, () => api.posSettings(ctx.storeId, {key: value}), done: 'Saved.');
          ref.invalidate(posProvider);
        }

        return ListView(padding: const EdgeInsets.all(16), children: [
          QsrCard(
            color: ok ? t.success : t.chili,
            child: Row(children: [
              Icon(ok ? Icons.link : Icons.link_off, color: ok ? t.onSuccess : t.onChili),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  ok ? 'Connected to ${pi['provider'] ?? 'Toast'} (${pi['connection_status']})' : 'POS offline: ${pi['connection_status'] ?? 'not set up'}. New orders will land in the rescue queue.',
                  style: tt.titleSmall?.copyWith(color: ok ? t.onSuccess : t.onChili),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: StatTile(label: 'Sent today', value: '${p['sent'] ?? 0}')),
            const SizedBox(width: 8),
            Expanded(child: StatTile(label: 'Need rescue', value: '${p['failed'] ?? 0}', tone: asInt(p['failed']) > 0 ? t.chili : null)),
            const SizedBox(width: 8),
            Expanded(child: StatTile(label: 'Webhook backlog', value: '${p['webhook_backlog'] ?? 0}')),
          ]),
          const SizedBox(height: 16),
          if (manager) ...[
            QsrSectionTitle('Settings'),
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Send online orders to the POS'), value: pi['auto_send_orders'] == true, onChanged: (v) => setting('auto_send_orders', v)),
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Auto-accept in the kitchen'), value: pi['auto_accept_orders'] == true, onChanged: (v) => setting('auto_accept_orders', v)),
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Hide items the POS marks sold out'), value: pi['hide_sold_out'] == true, onChanged: (v) => setting('hide_sold_out', v)),
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Alert me when a handoff fails'), value: pi['alert_on_failure'] == true, onChanged: (v) => setting('alert_on_failure', v)),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Simulate POS outage (testing)'),
              subtitle: const Text('Turn on, place an order in the customer app, and watch it land in Orders → Rescue.'),
              value: pi['connection_status'] == 'OFFLINE',
              onChanged: (v) => setting('connection_status', v ? 'OFFLINE' : 'CONNECTED'),
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              icon: const Icon(Icons.sync),
              label: const Text('Check item mapping now'),
              onPressed: () => act(context, () => api.runMenuSync(ctx.storeId), done: 'Check finished.').then((_) => ref.invalidate(posProvider)),
            ),
          ],
          if (p['last_sync'] case final Map<String, dynamic> s)
            Padding(padding: const EdgeInsets.only(top: 8), child: Text('Last sync: ${s['status']} · ${ago(asDate(s['started_at']))} · ${s['items_synced'] ?? 0} items, ${s['unmapped_items'] ?? 0} unmapped', style: tt.bodySmall)),
          const SizedBox(height: 16),
          QsrSectionTitle('Rescue queue'),
          if (asJsonList(p['failed_orders']).isEmpty) Text('Nothing stuck.', style: tt.bodyMedium),
          for (final o in asJsonList(p['failed_orders']))
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('#${o['order_number']} · ${formatCents(asInt(o['total_cents']))}'),
              subtitle: Text('${o['reason'] ?? 'No response'} · ${o['attempts']} tries'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showOrderDetail(context, o['id'] as String),
            ),
          const SizedBox(height: 16),
          QsrSectionTitle('Items missing a POS code (${asJsonList(p['unmapped']).length})'),
          Text('These fail POS handoff until your POS sends them with an item code. Re-send the menu from your POS (Menu setup → API).', style: tt.bodySmall),
          for (final i in asJsonList(p['unmapped'])) ListTile(contentPadding: EdgeInsets.zero, dense: true, leading: FoodArt(i['art_key'] as String?, size: 32), title: Text(i['name'] as String), trailing: const QsrBadge('Unmapped', tone: QsrTone.chili)),
          const SizedBox(height: 8),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text('Mapped items (${asJsonList(p['mapped']).length})'),
            children: [for (final i in asJsonList(p['mapped'])) ListTile(dense: true, title: Text(i['name'] as String), trailing: Text(i['code'] as String? ?? ''))],
          ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Integration log'),
            children: [for (final e in asJsonList(p['log'])) ListTile(dense: true, title: Text(e['type'] as String), subtitle: Text(ago(asDate(e['at']))))],
          ),
        ]);
      }, retry: () => ref.invalidate(posProvider)),
    );
  }
}

class StoreSettingsScreen extends ConsumerWidget {
  const StoreSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    const days = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
    return Scaffold(
      appBar: AppBar(title: const Text('Store settings')),
      body: asyncBody(ref.watch(adminProvider), (a) {
        final s = asJson(a['store']);
        final cap = asJson(a['capacity']);
        return ListView(padding: const EdgeInsets.all(16), children: [
          Text(s['name'] as String? ?? '', style: tt.titleLarge),
          Text('${s['address_line'] ?? ''} · ${s['timezone']}', style: tt.bodySmall),
          const SizedBox(height: 12),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final m in asStrings(s['fulfillment_modes'])) QsrBadge(modeLabel(m)),
            QsrBadge('Tax ${(asInt(s['tax_rate_bps']) / 100).toStringAsFixed(2)}%'),
            QsrBadge('Prep ${s['base_prep_minutes']} min'),
            if (s['is_training_mode'] == true) const QsrBadge('Training mode', tone: QsrTone.gold),
          ]),
          const SizedBox(height: 16),
          QsrSectionTitle('Opening hours',
              action: ref.read(storeContextProvider)!.atLeast('STORE_MANAGER') ? 'Edit' : null,
              onAction: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => HoursEditor(hours: asJsonList(a['hours']))))),
          if (asJsonList(a['hours']).isEmpty) Text('No hours set: the store shows as closed.', style: tt.bodyMedium),
          for (var d = 0; d < 7; d++)
            Text('${days[d]}  ${asJsonList(a['hours']).where((h) => asInt(h['day']) == d).map((h) => '${(h['opens'] as String).substring(0, 5)} – ${(h['closes'] as String).substring(0, 5)}').firstOrNull ?? 'closed'}',
                style: tt.bodyMedium),
          const SizedBox(height: 16),
          QsrSectionTitle('Capacity'),
          Text(cap.isEmpty ? 'No limit set' : '${cap['max_orders_per_slot']} orders / ${cap['max_complexity_points_per_slot']} kitchen points per 15-min slot', style: tt.bodyMedium),
          const SizedBox(height: 16),
          QsrSectionTitle('Feature flags'),
          for (final e in asJson(a['flags']).entries) Text('${e.key}: ${e.value == true ? 'on' : 'off'}', style: tt.bodyMedium),
          const SizedBox(height: 16),
          const TeamSection(),
        ]);
      }, retry: () => ref.invalidate(adminProvider)),
    );
  }
}

/// Brand theme studio: edit brand colors, preview, run the WCAG 2.2 AA audit in a background isolate, publish.
class ThemeStudio extends ConsumerStatefulWidget {
  const ThemeStudio({super.key});
  @override
  ConsumerState<ThemeStudio> createState() => _ThemeStudioState();
}

class _ThemeStudioState extends ConsumerState<ThemeStudio> {
  static const _presets = {
    'Pip magenta': ('#C8197A', '#3A1530', '#FFB81C'),
    'Ocean': ('#0B6E99', '#0E2A3B', '#F2B705'),
    'Forest': ('#2E7D32', '#1B2E1C', '#F9A825'),
    'Ember': ('#C2410C', '#2B1408', '#FACC15'),
    'Too light (fails)': ('#FF9ECF', '#F7D6E8', '#FFF3B0'),
  };
  String _magenta = '#C8197A', _plum = '#3A1530', _gold = '#FFB81C';
  String _corners = 'SOFT';
  bool _mascot = true;
  ContrastReport? _report;
  bool _busy = false;

  QsrTokens _tokens(QsrTokens base) => base.withDtcg(_dtcg(), cornerStyle: _corners, showMascot: _mascot);

  Map<String, dynamic> _dtcg() => {
        'color': {
          'magenta': {r'$type': 'color', r'$value': _magenta},
          'plum': {r'$type': 'color', r'$value': _plum},
          'gold': {r'$type': 'color', r'$value': _gold},
        },
      };

  Future<void> _audit() async {
    setState(() => _busy = true);
    final light = await ContrastAuditor.auditInBackground(_tokens(QsrTokens.light));
    final dark = await ContrastAuditor.auditInBackground(_tokens(QsrTokens.dark));
    setState(() {
      _report = ContrastReport([...light.checks, ...dark.checks]);
      _busy = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final ctx = ref.watch(storeContextProvider)!;
    final tt = Theme.of(context).textTheme;
    final preview = _tokens(QsrTokens.light);
    final r = _report;
    return Scaffold(
      appBar: AppBar(title: const Text('Brand theme studio')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text('Presets', style: tt.titleSmall),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final e in _presets.entries)
            QsrChoiceChip(
              label: e.key,
              selected: _magenta == e.value.$1 && _plum == e.value.$2,
              onSelected: (_) => setState(() {
                _magenta = e.value.$1;
                _plum = e.value.$2;
                _gold = e.value.$3;
                _report = null;
              }),
            ),
        ]),
        const SizedBox(height: 12),
        for (final (label, get, setter) in [
          ('Primary (buttons)', () => _magenta, (String v) => _magenta = v),
          ('Deep (bars, cards)', () => _plum, (String v) => _plum = v),
          ('Highlight (badges)', () => _gold, (String v) => _gold = v),
        ])
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: TextFormField(
              key: ValueKey('$label${get()}'),
              initialValue: get(),
              decoration: InputDecoration(
                labelText: '$label hex',
                prefixIcon: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Container(width: 20, height: 20, decoration: BoxDecoration(color: QsrTokens.parseHex(get()), shape: BoxShape.circle)),
                ),
              ),
              onFieldSubmitted: (v) => setState(() {
                if (QsrTokens.parseHex(v) != null) setter(v.startsWith('#') ? v : '#$v');
                _report = null;
              }),
            ),
          ),
        SegmentedButton<String>(
          segments: const [ButtonSegment(value: 'SHARP', label: Text('Sharp')), ButtonSegment(value: 'SOFT', label: Text('Soft')), ButtonSegment(value: 'ROUND', label: Text('Round'))],
          selected: {_corners},
          onSelectionChanged: (v) => setState(() => _corners = v.first),
        ),
        SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Show Pip the mascot'), value: _mascot, onChanged: (v) => setState(() => _mascot = v)),
        const SizedBox(height: 8),
        Text('Preview', style: tt.titleSmall),
        const SizedBox(height: 6),
        Theme(
          data: QsrThemeBuilder.build(preview),
          child: Builder(
            builder: (c) => Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: preview.ground, borderRadius: BorderRadius.circular(preview.radiusLg), border: Border.all(color: preview.line)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: preview.plum, borderRadius: BorderRadius.circular(preview.radiusLg)),
                  child: Row(children: [
                    Expanded(child: Text('Smash Combo  \$9.99', style: Theme.of(c).textTheme.titleMedium?.copyWith(color: preview.onPlum))),
                    if (_mascot) const PipMascot(size: 44, animate: false),
                  ]),
                ),
                const SizedBox(height: 8),
                Row(children: [const QsrBadge('Your usual', tone: QsrTone.gold), const Spacer(), FilledButton(onPressed: () {}, child: const Text('Add to bag'))]),
              ]),
            ),
          ),
        ),
        const SizedBox(height: 16),
        OutlinedButton.icon(onPressed: _busy ? null : _audit, icon: const Icon(Icons.contrast), label: const Text('Check contrast (WCAG 2.2 AA)')),
        if (r != null) ...[
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            child: Text(r.passes ? 'All ${r.checks.length} color pairs pass.' : '${r.failures.length} of ${r.checks.length} pairs fail. Publishing is blocked.',
                style: tt.titleSmall?.copyWith(color: r.passes ? context.qsr.success : context.qsr.chili)),
          ),
          for (final f in r.failures) Text('${f.foreground} on ${f.background}: ${f.ratio.toStringAsFixed(2)}:1 (needs ${f.minimum}:1) · ${f.usage}', style: tt.bodySmall),
        ],
        const SizedBox(height: 12),
        QsrPrimaryButton(
          label: 'Publish to customer app',
          busy: _busy,
          onPressed: r == null || !r.passes
              ? null
              : () async {
                  final res = await act(context, () => ref.read(opApiProvider).publishTheme(ctx.brandId, {
                        'tokens': _dtcg(),
                        'display_name': '${ctx.brandName} theme',
                        'corner_style': _corners,
                        'show_mascot': _mascot,
                        'contrast_audit': r.toJson(),
                      }));
                  if (res != null && context.mounted) snack(context, 'Theme v${res['version']} published. Customer apps pick it up on next open.');
                },
        ),
        const SizedBox(height: 6),
        Text('Publishing requires the contrast check to pass. Customers get the new colors on their next app launch (cached by version tag).', style: tt.bodySmall),
      ]),
    );
  }
}
