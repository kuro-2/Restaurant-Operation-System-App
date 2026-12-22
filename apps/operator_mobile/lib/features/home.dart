import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../pcd.dart';
import '../roles.dart';
import '../state.dart';
import '../widgets.dart';
import 'menu.dart';
import 'payments.dart';

class HomeTab extends ConsumerWidget {
  const HomeTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctx = ref.watch(storeContextProvider)!;
    final dash = ref.watch(dashboardProvider);
    return Scaffold(
      appBar: AppBar(
        title: PcdTitle(ctx.store['name'] as String, sub: '${ctx.name} · ${roleLabel(ctx.role)}'),
        actions: [IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(dashboardProvider), icon: const Icon(Icons.refresh))],
      ),
      body: RefreshIndicator(
        onRefresh: () => ref.refresh(dashboardProvider.future),
        child: asyncBody(dash, (d) => _Dashboard(d: d, ctx: ctx), retry: () => ref.invalidate(dashboardProvider)),
      ),
    );
  }
}

class _Dashboard extends ConsumerWidget {
  const _Dashboard({required this.d, required this.ctx});
  final Json d;
  final StoreContext ctx;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final state = asJson(d['state']);
    // Saved controls (op_store_controls) win over the dashboard's copy of the store row.
    final saved = ctx.can(Perm.readControls) ? ref.watch(storeControlsProvider).value : null;
    final store = {...asJson(d['store']), ...?saved};
    final today = asJson(d['today']);
    final counts = asJson(d['counts']);
    final accepting = state['accepting'] == true;
    final api = ref.read(opApiProvider);
    final canControl = ctx.can(Perm.storeControls);
    final live = t.brightness == Brightness.dark ? const Color(0xFF2BD07A) : t.success;
    final snoozed = asDate(store['snooze_until'])?.isAfter(DateTime.now()) ?? false;

    Future<void> controls({bool? isOpen, int? snooze, int? busy}) async {
      await act(context, () => api.storeControls(ctx.storeId, isOpen: isOpen, snoozeMinutes: snooze, busyExtra: busy), done: 'Updated. Customers see it right away.');
      ref.invalidate(dashboardProvider);
      ref.invalidate(storeControlsProvider);
    }

    // Money only reaches managers: the server sends null sales to everyone else.
    final showSales = today['sales_cents'] != null;
    final showAvg = today['avg_ticket_cents'] != null;
    final depositsDue = asInt(d['deposits_due']);

    return ListView(padding: const EdgeInsets.all(16), children: [
      QsrCard(
        child: Row(children: [
          Container(
            width: 44,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(shape: BoxShape.circle, color: (accepting ? t.success : t.chili).withValues(alpha: 0.18)),
            child: Dot(color: accepting ? live : C.red, size: 12),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Kicker(accepting ? 'Live' : 'Paused', color: accepting ? live : C.red, size: 10),
              const SizedBox(height: 2),
              Text(accepting ? 'Taking online orders' : 'Not taking orders', style: tt.titleMedium),
              Text(accepting ? 'Quoted ready time ~${state['eta_minutes']} min · ${state['active_orders'] ?? 0} active' : (state['reason'] as String? ?? ''), style: tt.bodySmall),
            ]),
          ),
          if (canControl)
            Switch(
              value: store['is_open'] == true,
              onChanged: (v) => controls(isOpen: v),
            ),
        ]),
      ),
      const SizedBox(height: 16),
      LayoutBuilder(builder: (context, c) {
        final cols = c.maxWidth > 700 ? 4 : 2;
        final tiles = [
          StatTile(label: 'Orders today', value: '${today['orders'] ?? 0}', icon: Icons.receipt_long),
          if (showSales) StatTile(label: 'Sales today', value: formatCents(asInt(today['sales_cents'])), icon: Icons.payments_outlined),
          if (showAvg) StatTile(label: 'Avg ticket', value: formatCents(asInt(today['avg_ticket_cents'])), icon: Icons.analytics_outlined),
          StatTile(label: 'Open issues', value: '${d['open_tickets'] ?? 0}', icon: Icons.support_agent, tone: asInt(d['open_tickets']) > 0 ? t.chili : null),
        ];
        return GridView.count(
          crossAxisCount: cols,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          crossAxisSpacing: 10,
          mainAxisSpacing: 10,
          childAspectRatio: 1.9,
          children: tiles,
        );
      }),
      const SizedBox(height: 16),
      Wrap(spacing: 8, runSpacing: 8, children: [
        QsrBadge('${counts['new'] ?? 0} new', tone: QsrTone.brand),
        QsrBadge('${counts['cooking'] ?? 0} cooking', tone: QsrTone.gold),
        QsrBadge('${counts['ready'] ?? 0} ready', tone: QsrTone.success),
        if (asInt(counts['curbside_waiting']) > 0) QsrBadge('${counts['curbside_waiting']} at curbside', tone: QsrTone.plum, icon: Icons.directions_car),
        if (asInt(counts['failed_pos']) > 0) QsrBadge('${counts['failed_pos']} need rescue', tone: QsrTone.chili, icon: Icons.warning_amber),
        if (depositsDue > 0) QsrBadge('$depositsDue deposit${depositsDue == 1 ? '' : 's'} due', tone: QsrTone.gold, icon: Icons.event_seat_outlined),
      ]),
      if (ctx.can(Perm.paymentIssues)) ...[
        const SizedBox(height: 12),
        _PaymentIssuesCard(fromDashboard: d['payment_issues_count']),
      ],
      if (canControl) ...[
        const SizedBox(height: 20),
        SectionTitle('Rush controls'),
        Text('Pause online orders', style: tt.titleSmall),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton(onPressed: () => controls(snooze: 20), child: const Text('20 min')),
          OutlinedButton(onPressed: () => controls(snooze: 40), child: const Text('40 min')),
          OutlinedButton(onPressed: () => controls(snooze: 999), child: const Text('Rest of day')),
          if (snoozed) FilledButton(onPressed: () => controls(snooze: 0), child: Text('Resume now (paused till ${clock(asDate(store['snooze_until']))})')),
        ]),
        const SizedBox(height: 14),
        Text('Kitchen is busy: add time to quotes', style: tt.titleSmall),
        const SizedBox(height: 6),
        SegmentedButton<int>(
          showSelectedIcon: false, // keeps "Normal" on one line on phones
          segments: const [
            ButtonSegment(value: 0, label: Text('Normal')),
            ButtonSegment(value: 15, label: Text('+15')),
            ButtonSegment(value: 30, label: Text('+30')),
            ButtonSegment(value: 60, label: Text('+60')),
          ],
          selected: {asInt(store['busy_extra_minutes'])},
          onSelectionChanged: (v) => controls(busy: v.first),
        ),
        const SizedBox(height: 14),
        if (ctx.can(Perm.capacity)) _CapacityCard(storeId: ctx.storeId),
      ],
      const SizedBox(height: 20),
      SectionTitle(
        'Sold out right now',
        action: ctx.can(Perm.setStock) && asStrings(d['sold_out']).isNotEmpty ? 'All back in stock' : null,
        onAction: () async {
          final m = await act(context, () => ref.read(menuProvider.future));
          if (m != null && context.mounted) await putAllBackInStock(context, ref, asJsonList(m['items']));
        },
      ),
      if (asStrings(d['sold_out']).isEmpty) Text('Everything is in stock.', style: tt.bodyMedium) else Wrap(spacing: 6, runSpacing: 6, children: [for (final s in asStrings(d['sold_out'])) QsrBadge(s)]),
      const SizedBox(height: 20),
      SectionTitle('Top items (7 days)'),
      for (final i in asJsonList(d['top_items']))
        ListTile(contentPadding: EdgeInsets.zero, dense: true, title: Text(i['name'] as String), trailing: Text('${i['qty']} sold')),
      if (asJsonList(d['top_items']).isEmpty) Text('No sales yet this week.', style: tt.bodyMedium),
    ]);
  }
}

class _CapacityCard extends ConsumerStatefulWidget {
  const _CapacityCard({required this.storeId});
  final String storeId;
  @override
  ConsumerState<_CapacityCard> createState() => _CapacityCardState();
}

class _CapacityCardState extends ConsumerState<_CapacityCard> {
  double? _orders, _points;
  bool? _curbsideOnly;

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    // Pre-filled from what is saved (op_store_controls); a store with no limit yet starts from
    // the suggested 8 orders / 40 points so the first save is one tap.
    final saved = ref.watch(storeControlsProvider);
    if (!saved.hasValue && !saved.hasError) return const SizedBox.shrink();
    final cap = saved.value ?? const <String, dynamic>{};
    final unset = cap['max_orders_per_slot'] == null;
    _orders ??= asInt(cap['max_orders_per_slot'], 8).clamp(1, 30).toDouble();
    _curbsideOnly ??= cap['curbside_only'] == true;
    _points ??= asInt(cap['max_points_per_slot'], 40).clamp(5, 120).toDouble();
    return QsrCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Slot capacity (per 15 min)', style: tt.titleSmall),
        if (unset) Text('No limit saved yet. These are suggested limits.', style: tt.bodySmall),
        Text('Orders: ${_orders!.round()}', style: tt.bodySmall),
        Slider(value: _orders!, min: 1, max: 30, divisions: 29, label: '${_orders!.round()}', onChanged: (v) => setState(() => _orders = v)),
        Text('Kitchen load points: ${_points!.round()}', style: tt.bodySmall),
        Slider(value: _points!, min: 5, max: 120, divisions: 23, label: '${_points!.round()}', onChanged: (v) => setState(() => _points = v)),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _curbsideOnly!, onChanged: (v) => setState(() => _curbsideOnly = v), title: const Text('Apply to curbside only')),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            onPressed: () => act(context, () => ref.read(opApiProvider).setCapacity(widget.storeId, _orders!.round(), _points!.round(), curbsideOnly: _curbsideOnly!), done: 'Capacity saved.')
                .then((_) {
              ref.invalidate(storeControlsProvider);
              ref.invalidate(adminProvider);
            }),
            child: const Text('Save capacity'),
          ),
        ),
      ]),
    );
  }
}

/// Home's way into Payment issues: the dashboard's count when the server sends one, else the
/// count from op_payment_issues.
class _PaymentIssuesCard extends ConsumerWidget {
  const _PaymentIssuesCard({required this.fromDashboard});
  final Object? fromDashboard;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final n = fromDashboard != null ? asInt(fromDashboard) : paymentIssueCount(ref.watch(paymentIssuesProvider).value);
    return QsrCard(
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PaymentIssuesScreen())),
      semanticLabel: 'Payment issues: ${n == 0 ? 'nothing to fix' : '$n to check'}',
      child: Row(children: [
        Icon(Icons.payments_outlined, color: n > 0 ? t.chili : t.muted),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Payment issues', style: tt.titleSmall),
            Text(n == 0 ? 'Nothing to fix. Refunds and payments are all settled.' : '$n to check: refunds to finish in Toast, late or wrong payments.', style: tt.bodySmall),
          ]),
        ),
        if (n > 0) QsrBadge('$n', tone: QsrTone.chili),
        Icon(Icons.chevron_right, color: t.muted),
      ]),
    );
  }
}
