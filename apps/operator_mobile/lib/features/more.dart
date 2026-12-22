import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../pcd.dart';
import '../roles.dart';
import '../state.dart';
import '../widgets.dart';
import 'menu_setup.dart';
import 'orders.dart';
import 'reports.dart';
import 'studio/reservations.dart';
import 'studio/studio.dart';
import 'team.dart';

class MoreTab extends ConsumerWidget {
  const MoreTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctx = ref.watch(storeContextProvider)!;
    final count = (ref.watch(bootstrapProvider).value ?? const []).fold<int>(0, (a, m) => a + asJsonList(m['stores']).length);
    void open(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    return Scaffold(
      appBar: AppBar(title: const PcdTitle('More')),
      body: ListView(children: [
        ListTile(
          leading: const Icon(Icons.badge_outlined),
          title: Text(ctx.name.isEmpty ? 'Signed in' : ctx.name),
          subtitle: Text('${roleLabel(ctx.role)} · ${ctx.brandName} · ${ctx.store['name']}'),
        ),
        const Divider(),
        if (ctx.can(Perm.posStatus))
          ListTile(leading: const Icon(Icons.point_of_sale), title: const Text('POS connection'), subtitle: const Text('Connection, item mapping, failures'), onTap: () => open(const PosScreen())),
        if (ctx.atLeast('SHIFT_LEAD'))
          ListTile(leading: const Icon(Icons.storefront_outlined), title: const Text('Store settings & team'), onTap: () => open(const StoreSettingsScreen())),
        ListTile(leading: const Icon(Icons.event_seat_outlined), title: const Text('Reservations'), subtitle: const Text('Bookings from the app, OpenTable and phone'), onTap: () => open(const ReservationsBoard())),
        if (ctx.atLeast('SHIFT_LEAD'))
          ListTile(leading: const Icon(Icons.auto_awesome_outlined), title: const Text('App studio'), subtitle: const Text('Branding, holiday themes, content, rewards, offers, Toast & OpenTable'), onTap: () => open(const StudioScreen())),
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
        content: TextField(controller: amount, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Amount', prefixText: '\$')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Issue')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final cents = parseCents(amount.text);
    if (cents == null || cents <= 0) return snack(context, 'Enter an amount, like 25 or 12.50.');
    final r = await act(context, () => ref.read(opApiProvider).issueGiftCard(ctx.storeId, cents));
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
      appBar: AppBar(title: const PcdTitle('POS connection'), actions: [IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(posProvider), icon: const Icon(Icons.refresh))]),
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
            SectionTitle('Settings'),
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Send online orders to the POS'), value: pi['auto_send_orders'] == true, onChanged: (v) => setting('auto_send_orders', v)),
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Auto-accept in the kitchen'), value: pi['auto_accept_orders'] == true, onChanged: (v) => setting('auto_accept_orders', v)),
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Hide items the POS marks sold out'), value: pi['hide_sold_out'] == true, onChanged: (v) => setting('hide_sold_out', v)),
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Alert me when a handoff fails'), value: pi['alert_on_failure'] == true, onChanged: (v) => setting('alert_on_failure', v)),
            // Practice only: in a live store this would send every real order to Rescue.
            if (ctx.training)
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
          SectionTitle('Rescue queue'),
          if (asJsonList(p['failed_orders']).isEmpty) Text('Nothing stuck.', style: tt.bodyMedium),
          for (final o in asJsonList(p['failed_orders']))
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('#${o['order_number']}${ctx.seesMoney && o['total_cents'] != null ? ' · ${formatCents(asInt(o['total_cents']))}' : ''}'),
              subtitle: Text('${o['reason'] ?? 'No response'} · ${o['attempts']} tries'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showOrderDetail(context, o['id'] as String),
            ),
          const SizedBox(height: 16),
          SectionTitle('Items missing a POS code (${asJsonList(p['unmapped']).length})'),
          Text('These fail POS handoff until they have a POS item code. Read the menu from Toast again (App studio → Connections → Toast), or fix the code in your POS.', style: tt.bodySmall),
          for (final i in asJsonList(p['unmapped'])) ListTile(contentPadding: EdgeInsets.zero, dense: true, leading: ItemThumb(name: i['name'] as String? ?? '', size: 32), title: Text(i['name'] as String), trailing: const QsrBadge('Unmapped', tone: QsrTone.chili)),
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
      appBar: AppBar(title: const PcdTitle('Store settings')),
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
          SectionTitle('Opening hours',
              action: ref.read(storeContextProvider)!.atLeast('STORE_MANAGER') ? 'Edit' : null,
              onAction: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => HoursEditor(hours: asJsonList(a['hours']))))),
          if (asJsonList(a['hours']).isEmpty) Text('No hours set: the store shows as closed.', style: tt.bodyMedium),
          for (var d = 0; d < 7; d++)
            Text('${days[d]}  ${asJsonList(a['hours']).where((h) => asInt(h['day']) == d).map((h) => '${(h['opens'] as String).substring(0, 5)} – ${(h['closes'] as String).substring(0, 5)}').firstOrNull ?? 'closed'}',
                style: tt.bodyMedium),
          const SizedBox(height: 16),
          SectionTitle('Capacity'),
          Text(cap.isEmpty ? 'No limit set' : '${cap['max_orders_per_slot']} orders / ${cap['max_complexity_points_per_slot']} kitchen points per 15-min slot', style: tt.bodyMedium),
          const SizedBox(height: 16),
          SectionTitle('Feature flags'),
          for (final e in asJson(a['flags']).entries) Text('${e.key}: ${e.value == true ? 'on' : 'off'}', style: tt.bodyMedium),
          const SizedBox(height: 16),
          const TeamSection(),
        ]);
      }, retry: () => ref.invalidate(adminProvider)),
    );
  }
}
