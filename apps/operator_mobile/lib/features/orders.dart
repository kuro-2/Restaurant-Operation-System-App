import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../pcd.dart';
import '../state.dart';
import '../widgets.dart';

/// Kitchen board: New → Cooking → Ready, plus the POS rescue queue and history.
class OrdersTab extends ConsumerStatefulWidget {
  const OrdersTab({super.key});
  @override
  ConsumerState<OrdersTab> createState() => _OrdersTabState();
}

class _OrdersTabState extends ConsumerState<OrdersTab> with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 5, vsync: this);

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final orders = ref.watch(activeOrdersProvider);
    final list = orders.value ?? const <Json>[];
    int n(bool Function(Json) f) => list.where(f).length;
    bool isNew(Json o) => o['status'] == 'RECEIVED';
    bool isCooking(Json o) => o['status'] == 'PREPARING';
    bool isReady(Json o) => o['status'] == 'READY';
    bool isFailed(Json o) => o['status'] == 'FAILED_POS_HANDOFF';
    final wide = MediaQuery.sizeOf(context).width >= 1000;

    Widget column(bool Function(Json) f, String empty) => asyncBody(orders, (all) {
      final l = all.where(f).toList();
      if (l.isEmpty) return Center(child: Text(empty, style: Theme.of(context).textTheme.bodyMedium));
      return RefreshIndicator(
        onRefresh: () => ref.refresh(activeOrdersProvider.future),
        child: ListView.separated(
          padding: const EdgeInsets.all(12),
          itemCount: l.length,
          separatorBuilder: (_, _) => const SizedBox(height: 10),
          itemBuilder: (_, i) => OrderTicket(order: l[i]),
        ),
      );
    }, retry: () => ref.invalidate(activeOrdersProvider));

    return Scaffold(
      appBar: AppBar(
        title: const PcdTitle('Orders'),
        actions: [IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(activeOrdersProvider), icon: const Icon(Icons.refresh))],
        bottom: wide
            ? null
            : TabBar(
                controller: _tabs,
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                tabs: [
                  Tab(text: 'New (${n(isNew)})'),
                  Tab(text: 'Cooking (${n(isCooking)})'),
                  Tab(text: 'Ready (${n(isReady)})'),
                  Tab(
                    child: Text(
                      'Rescue (${n(isFailed)})',
                      style: n(isFailed) > 0 ? TextStyle(color: context.qsr.chili, fontWeight: FontWeight.w700) : null,
                    ),
                  ),
                  const Tab(text: 'History'),
                ],
              ),
      ),
      body: wide
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (label, f) in [('New', isNew), ('Cooking', isCooking), ('Ready', isReady), ('Rescue', isFailed)])
                  Expanded(
                    child: Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(8),
                          child: Text('$label (${n(f)})', style: Theme.of(context).textTheme.titleMedium),
                        ),
                        Expanded(child: column(f, 'Nothing here')),
                      ],
                    ),
                  ),
              ],
            )
          : Column(
              children: [
                // Failed POS handoffs must never hide behind a scrolled-off tab on a phone.
                if (n(isFailed) > 0)
                  AnimatedBuilder(
                    animation: _tabs,
                    builder: (context, _) => _tabs.index == 3
                        ? const SizedBox.shrink()
                        : Material(
                            color: context.qsr.chili,
                            child: InkWell(
                              onTap: () => _tabs.animateTo(3),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                                child: Row(
                                  children: [
                                    Icon(Icons.warning_amber_rounded, color: context.qsr.onChili),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        '${n(isFailed)} order${n(isFailed) == 1 ? '' : 's'} did not reach the POS. Tap to rescue.',
                                        style: TextStyle(color: context.qsr.onChili, fontWeight: FontWeight.w600),
                                      ),
                                    ),
                                    Icon(Icons.chevron_right, color: context.qsr.onChili),
                                  ],
                                ),
                              ),
                            ),
                          ),
                  ),
                Expanded(
                  child: TabBarView(
                    controller: _tabs,
                    children: [
                      column(isNew, 'No new orders yet.'),
                      column(isCooking, 'Nothing on the grill.'),
                      column(isReady, 'No bags waiting.'),
                      column(isFailed, 'No POS failures. Nice!'),
                      const _History(),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}

class OrderTicket extends ConsumerWidget {
  const OrderTicket({super.key, required this.order, this.history = false});
  final Json order;
  final bool history;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final ctx = ref.watch(storeContextProvider)!;
    final api = ref.read(opApiProvider);
    final status = order['status'] as String;
    final promised = asDate(order['promised_at']);
    final late = promised != null && promised.isBefore(DateTime.now()) && !history;
    final mode = order['fulfillment_mode'] as String? ?? 'PICKUP';
    final arrived = order['arrived_at'] != null;

    Future<void> advance(String to) async {
      await act(context, () => api.advance(order['id'] as String, to), done: '#${order['order_number']} → ${statusLabel(to)}');
      ref.invalidate(activeOrdersProvider);
      ref.invalidate(dashboardProvider);
    }

    return QsrCard(
      onTap: () => showOrderDetail(context, order['id'] as String),
      semanticLabel: 'Order ${order['order_number']}, ${order['customer_name']}, ${statusLabel(status)}',
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('#${order['order_number']}', style: tt.titleLarge),
              const SizedBox(width: 8),
              Expanded(
                child: Text('${order['customer_name']}', style: tt.titleSmall, overflow: TextOverflow.ellipsis),
              ),
              if (order['tier'] == 'GOLD' || order['tier'] == 'VIP') QsrBadge(order['tier'] as String, tone: QsrTone.gold),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              QsrBadge(modeLabel(mode), tone: mode == 'CURBSIDE' ? QsrTone.plum : QsrTone.neutral),
              if (order['is_scheduled'] == true) QsrBadge('Scheduled ${clock(promised)}', tone: QsrTone.gold),
              if (!history)
                QsrBadge(late ? 'Late · due ${clock(promised)}' : 'Due ${clock(promised)}', tone: late ? QsrTone.chili : QsrTone.neutral),
              if (arrived)
                QsrBadge(
                  'Here: ${order['vehicle'] ?? 'car'}${order['parking_spot'] != null ? ' · spot ${order['parking_spot']}' : ''}',
                  tone: QsrTone.success,
                  icon: Icons.directions_car,
                ),
              if (order['ticket'] != null) const QsrBadge('Issue reported', tone: QsrTone.chili),
              if (asInt(order['refunded_cents']) > 0) QsrBadge('Refunded ${formatCents(asInt(order['refunded_cents']))}'),
              if (history) QsrBadge(statusLabel(status)),
            ],
          ),
          const SizedBox(height: 8),
          for (final i in asJsonList(order['items']))
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: '${i['qty']}× ${i['name']}',
                      style: tt.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    if ((i['summary'] as String? ?? '').isNotEmpty) TextSpan(text: '  ${i['summary']}', style: tt.bodySmall),
                    if (i['is_reward'] == true)
                      TextSpan(
                        text: '  REWARD',
                        style: tt.labelSmall?.copyWith(color: t.accent),
                      ),
                  ],
                ),
              ),
            ),
          if ((order['special_instructions'] as String? ?? '').isNotEmpty)
            Text('Note: ${order['special_instructions']}', style: tt.bodySmall?.copyWith(color: t.accent)),
          if (status == 'FAILED_POS_HANDOFF') ...[
            const SizedBox(height: 6),
            Text(
              'Kitchen POS did not accept: ${order['pos_failure_reason'] ?? 'no response'} (tries: ${order['pos_attempts'] ?? 0})',
              style: tt.bodySmall?.copyWith(color: t.chili),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Text(formatCents(asInt(order['total_cents'])), style: tt.titleSmall),
              Text('  · placed ${ago(asDate(order['placed_at']))}', style: tt.bodySmall),
              const Spacer(),
              if (!history)
                ...switch (status) {
                  'RECEIVED' when ctx.atLeast('KITCHEN_STAFF') => [
                    FilledButton(onPressed: () => advance('PREPARING'), child: const Text('Start cooking')),
                  ],
                  'PREPARING' when ctx.atLeast('KITCHEN_STAFF') => [
                    FilledButton(onPressed: () => advance('READY'), child: const Text('Mark ready')),
                  ],
                  'READY' => [
                    FilledButton(onPressed: () => advance('COMPLETED'), child: Text(mode == 'CURBSIDE' ? 'Delivered to car' : 'Picked up')),
                  ],
                  'FAILED_POS_HANDOFF' => [
                    OutlinedButton(
                      onPressed: () => act(
                        context,
                        () => api.retryPos(order['id'] as String),
                        done: 'Sent to the kitchen again.',
                      ).then((_) => ref.invalidate(activeOrdersProvider)),
                      child: const Text('Retry'),
                    ),
                    const SizedBox(width: 6),
                    PopupMenuButton<String>(
                      tooltip: 'More rescue options',
                      onSelected: (v) async {
                        if (v == 'print') {
                          await act(
                            context,
                            () => api.fallbackPrint(order['id'] as String),
                            done: 'Ticket printed on the backup printer. The order is back under New.',
                          );
                        }
                        if (v == 'refund' && context.mounted) {
                          await act(context, () => api.autoRefundFailed(order['id'] as String), done: 'Order cancelled and refunded.');
                        }
                        ref.invalidate(activeOrdersProvider);
                        ref.invalidate(dashboardProvider);
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(value: 'print', child: Text('Print ticket & cook manually')),
                        if (ctx.atLeast('SHIFT_LEAD')) const PopupMenuItem(value: 'refund', child: Text('Cancel & refund customer')),
                      ],
                    ),
                  ],
                  _ => const <Widget>[],
                },
            ],
          ),
        ],
      ),
    );
  }
}

class _History extends ConsumerWidget {
  const _History();
  @override
  Widget build(BuildContext context, WidgetRef ref) => asyncBody(
    ref.watch(historyOrdersProvider),
    (l) => l.isEmpty
        ? const Center(child: Text('No finished orders yet.'))
        : ListView.separated(
            padding: const EdgeInsets.all(12),
            itemCount: l.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (_, i) => OrderTicket(order: l[i], history: true),
          ),
    retry: () => ref.invalidate(historyOrdersProvider),
  );
}

Future<void> showOrderDetail(BuildContext context, String orderId) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => DraggableScrollableSheet(
    expand: false,
    initialChildSize: .85,
    builder: (_, scroll) => _OrderDetail(orderId: orderId, scroll: scroll),
  ),
);

class _OrderDetail extends ConsumerStatefulWidget {
  const _OrderDetail({required this.orderId, required this.scroll});
  final String orderId;
  final ScrollController scroll;
  @override
  ConsumerState<_OrderDetail> createState() => _OrderDetailState();
}

class _OrderDetailState extends ConsumerState<_OrderDetail> {
  late Future<Json> _f = ref.read(opApiProvider).order(widget.orderId);

  void _reload() => setState(() => _f = ref.read(opApiProvider).order(widget.orderId));

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final t = context.qsr;
    final ctx = ref.watch(storeContextProvider)!;
    return FutureBuilder<Json>(
      future: _f,
      builder: (context, snap) {
        if (snap.hasError) return ErrorView(error: snap.error!, onRetry: _reload);
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final o = snap.data!;
        final refunded = asJsonList(o['refunds']).fold<int>(0, (a, r) => a + asInt(r['amount_cents']));
        final refundable = asInt(o['total_cents']) - refunded;
        return ListView(
          controller: widget.scroll,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          children: [
            Text('Order #${o['order_number']}', style: tt.headlineSmall),
            Text(
              '${statusLabel(o['status'] as String)} · ${modeLabel(o['fulfillment_mode'] as String)} · POS ${o['pos_status'] ?? '-'}',
              style: tt.bodySmall,
            ),
            if (o['external_id'] != null) Text('Toast GUID ${o['external_id']}', style: tt.bodySmall),
            const SizedBox(height: 12),
            for (final i in asJsonList(o['items']))
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: ItemThumb(name: i['name'] as String? ?? '', size: 36),
                title: Text('${i['quantity']}× ${i['name']}'),
                subtitle: (i['summary'] as String? ?? '').isEmpty ? null : Text(i['summary'] as String),
                trailing: Text(formatCents(asInt(i['line_total_cents']))),
              ),
            const Divider(),
            for (final (k, label) in [
              ('subtotal_cents', 'Subtotal'),
              ('discount_cents', 'Discount'),
              ('tax_cents', 'Tax'),
              ('tip_cents', 'Tip'),
              ('total_cents', 'Total'),
            ])
              if (asInt(o[k]) != 0 || k == 'total_cents')
                Row(
                  children: [
                    Expanded(child: Text(label)),
                    Text(formatCents(asInt(o[k]))),
                  ],
                ),
            for (final p in asJsonList(o['payments']))
              Text('Paid: ${p['label']} ${formatCents(asInt(p['amount_cents']))} (${p['status']})', style: tt.bodySmall),
            const SizedBox(height: 12),
            Text('Timeline', style: tt.titleSmall),
            for (final e in asJsonList(o['events']))
              Text(
                '${clock(asDate(e['at']))}  ${statusLabel(e['to'] as String)}${e['note'] != null ? ' · ${e['note']}' : ''}',
                style: tt.bodySmall,
              ),
            if (asJsonList(o['refunds']).isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('Refunds', style: tt.titleSmall),
              for (final r in asJsonList(o['refunds']))
                Text(
                  '${formatCents(asInt(r['amount_cents']))} · ${refundReasons[r['reason']] ?? r['reason']} · card ${r['psp_status'] ?? r['psp'] ?? ''} · POS ${r['toast_status'] ?? r['toast'] ?? ''}',
                  style: tt.bodySmall,
                ),
            ],
            const SizedBox(height: 16),
            if (ctx.atLeast('SHIFT_LEAD') && refundable > 0 && o['status'] != 'CANCELLED')
              OutlinedButton.icon(
                icon: Icon(Icons.undo, color: t.chili),
                label: Text('Refund… (up to ${formatCents(refundable)})'),
                onPressed: () async {
                  final done = await showRefundDialog(context, ref, o, refundable);
                  if (done) _reload();
                },
              ),
            if (o['fulfillment_mode'] == 'DELIVERY' && o['status'] == 'READY')
              OutlinedButton.icon(
                icon: const Icon(Icons.verified_outlined),
                label: const Text('Bag sealed & handed to courier'),
                onPressed: () => act(
                  context,
                  () => ref.read(opApiProvider).courierSeal(o['id'] as String, 'Courier'),
                  done: 'Seal recorded.',
                ).then((_) => _reload()),
              ),
          ],
        );
      },
    );
  }
}

Future<bool> showRefundDialog(BuildContext context, WidgetRef ref, Json order, int maxCents) async {
  final ctx = ref.read(storeContextProvider)!;
  String scope = 'PARTIAL';
  String reason = 'ITEM_MISSING';
  final amount = TextEditingController(text: (maxCents / 100).toStringAsFixed(2));
  final note = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => AlertDialog(
        title: Text('Refund #${order['order_number']}'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'PARTIAL', label: Text('Partial')),
                  ButtonSegment(value: 'FULL', label: Text('Full')),
                  ButtonSegment(value: 'MAKE_GOOD_CREDIT', label: Text('Points')),
                ],
                selected: {scope},
                onSelectionChanged: (v) => set(() => scope = v.first),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: reason,
                decoration: const InputDecoration(labelText: 'Reason'),
                items: [for (final e in refundReasons.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                onChanged: (v) => set(() => reason = v ?? reason),
              ),
              if (scope != 'FULL') ...[
                const SizedBox(height: 12),
                TextField(
                  controller: amount,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: scope == 'MAKE_GOOD_CREDIT' ? 'Credit value (\$)' : 'Amount (\$)',
                    prefixText: '\$',
                  ),
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: note,
                decoration: const InputDecoration(labelText: 'Note (optional)'),
              ),
              const SizedBox(height: 8),
              Text(
                ctx.atLeast('STORE_MANAGER')
                    ? 'Card refund and Toast void/refund run together.'
                    : 'Shift leads can refund up to \$20. Bigger or full refunds need a manager.',
                style: Theme.of(c).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Refund')),
        ],
      ),
    ),
  );
  if (ok != true || !context.mounted) return false;
  final cents = scope == 'FULL' ? maxCents : parseCents(amount.text);
  final r = await act(
    context,
    () => ref
        .read(opApiProvider)
        .refund(
          order['id'] as String,
          scope: scope,
          reason: reason,
          amountCents: cents,
          note: note.text.trim().isEmpty ? null : note.text.trim(),
        ),
    done: 'Refund recorded.',
  );
  ref.invalidate(activeOrdersProvider);
  ref.invalidate(historyOrdersProvider);
  ref.invalidate(ticketsProvider);
  return r != null;
}
