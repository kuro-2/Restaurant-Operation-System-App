import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../kitchen.dart';
import '../pcd.dart';
import '../roles.dart';
import '../state.dart';
import '../widgets.dart';
import 'payments.dart';

/// Kitchen board: New → Cooking → Ready, plus the POS rescue queue and history.
class OrdersTab extends ConsumerStatefulWidget {
  const OrdersTab({super.key});
  @override
  ConsumerState<OrdersTab> createState() => _OrdersTabState();
}

class _OrdersTabState extends ConsumerState<OrdersTab> with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 5, vsync: this);
  late final KeepAwake _awake = ref.read(keepAwakeServiceProvider);
  bool _awakeOn = false;

  /// Keeps the screen on while the board is the page on screen (an IndexedStack turns tickers
  /// off for hidden pages) and the device setting allows it.
  void _keepAwake(bool on) {
    if (on == _awakeOn) return;
    _awakeOn = on;
    _awake.set(on);
  }

  @override
  void dispose() {
    if (_awakeOn) _awake.set(false);
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final orders = ref.watch(activeOrdersProvider);
    final muted = ref.watch(chimeMutedProvider);
    final awake = ref.watch(keepBoardAwakeProvider);
    _keepAwake(awake && TickerMode.valuesOf(context).enabled);
    final list = orders.value ?? const <Json>[];
    final more = list is OrderPage && list.hasMore;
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
          itemBuilder: (_, i) => OrderTicket(order: l[i], large: wide),
        ),
      );
    }, retry: () => ref.invalidate(activeOrdersProvider));

    return Scaffold(
      appBar: AppBar(
        title: const PcdTitle('Orders'),
        actions: [
          IconButton(
            tooltip: muted ? 'Turn the new-order chime on' : 'Mute the new-order chime',
            onPressed: () {
              ref.read(chimeMutedProvider.notifier).toggle();
              snack(context, ref.read(chimeMutedProvider) ? 'Chime off on this device.' : 'Chime on. New orders ring here.');
            },
            icon: Icon(muted ? Icons.volume_off_outlined : Icons.volume_up_outlined),
          ),
          IconButton(
            tooltip: awake ? 'Let the screen sleep' : 'Keep the screen on while the board is open',
            onPressed: () {
              ref.read(keepBoardAwakeProvider.notifier).toggle();
              snack(context, ref.read(keepBoardAwakeProvider) ? 'Screen stays on while the board is open.' : 'Screen sleeps as usual on this device.');
            },
            icon: Icon(awake ? Icons.light_mode : Icons.light_mode_outlined),
          ),
          const PaymentIssuesButton(),
          // On a landscape tablet the board shows four columns and no tabs, so History lives here.
          if (wide)
            IconButton(
              tooltip: 'Order history',
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const OrderHistoryScreen())),
              icon: const Icon(Icons.history),
            ),
          IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(activeOrdersProvider), icon: const Icon(Icons.refresh)),
        ],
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
          ? Column(children: [
            if (more) const _MoreNotShown(),
            Expanded(child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (label, f) in [('New', isNew), ('Cooking', isCooking), ('Ready', isReady), ('Rescue', isFailed)])
                  Expanded(
                    child: Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(8),
                          child: Text(
                            '$label (${n(f)})',
                            style: Theme.of(context).textTheme.titleMedium?.copyWith(color: label == 'Rescue' && n(f) > 0 ? context.qsr.chili : null),
                          ),
                        ),
                        Expanded(child: column(f, 'Nothing here')),
                      ],
                    ),
                  ),
              ],
            )),
          ])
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
                if (more) const _MoreNotShown(),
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
  const OrderTicket({super.key, required this.order, this.history = false, this.large = false});
  final Json order;
  final bool history;

  /// Tablet board: bigger buttons that are easy to hit with a wet hand or a bump bar.
  final bool large;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final ctx = ref.watch(storeContextProvider)!;
    final api = ref.read(opApiProvider);
    if (!history) ref.watch(ageTickProvider); // moves the timers along
    final now = ref.watch(nowProvider)();
    final status = order['status'] as String;
    final promised = asDate(order['promised_at']);
    final placed = asDate(order['placed_at']);
    final tone = history ? QsrTone.neutral : dueTone(promised, now);
    final late = tone == QsrTone.chili;
    final mode = order['fulfillment_mode'] as String? ?? 'PICKUP';
    final arrived = order['arrived_at'] != null;
    final allergies = allergyFlags(order);
    final note = (order['special_instructions'] as String? ?? '').trim();

    Future<void> advance(String to) async {
      await act(context, () => api.advance(order['id'] as String, to), done: '#${order['order_number']} → ${statusLabel(to)}');
      ref.invalidate(activeOrdersProvider);
      ref.invalidate(dashboardProvider);
    }

    final big = large
        ? FilledButton.styleFrom(minimumSize: const Size(150, 64), textStyle: ts(17, w: w7), padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18))
        : null;
    final bigOutline = large ? OutlinedButton.styleFrom(minimumSize: const Size(120, 64), textStyle: ts(16, w: w6)) : null;

    final actions = history
        ? const <Widget>[]
        : switch (status) {
            // Runners rank with kitchen staff, but op_advance_order only lets them hand orders over.
            'RECEIVED' when !ctx.isRunner => [
                FilledButton(style: big, onPressed: () => advance('PREPARING'), child: const Text('Start cooking')),
              ],
            'PREPARING' when !ctx.isRunner => [
                FilledButton(style: big, onPressed: () => advance('READY'), child: const Text('Mark ready')),
              ],
            'READY' => [
                FilledButton(style: big, onPressed: () => advance('COMPLETED'), child: Text(mode == 'CURBSIDE' ? 'Delivered to car' : 'Picked up')),
              ],
            'FAILED_POS_HANDOFF' when ctx.can(Perm.rescue) => [
                OutlinedButton(
                  style: bigOutline,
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
                      final r = await act(context, () => api.autoRefundFailed(order['id'] as String));
                      if (r != null && context.mounted) snack(context, 'Order cancelled. ${refundDoneMessage(r)}');
                    }
                    ref.invalidate(activeOrdersProvider);
                    ref.invalidate(dashboardProvider);
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'print', child: Text('Print ticket & cook manually')),
                    PopupMenuItem(value: 'refund', child: Text('Cancel & refund customer')),
                  ],
                ),
              ],
            'FAILED_POS_HANDOFF' => [
                Flexible(child: Text('Ask your shift lead to rescue this order.', style: tt.bodySmall?.copyWith(color: t.chili), textAlign: TextAlign.end)),
              ],
            _ => const <Widget>[],
          };

    // Money only reaches managers (op_orders sends null totals below store manager).
    final money = ctx.seesMoney && order['total_cents'] != null;
    final totals = Text.rich(
      TextSpan(children: [
        if (money) TextSpan(text: formatCents(asInt(order['total_cents'])), style: tt.titleSmall),
        TextSpan(text: '${money ? '  · ' : ''}placed ${ago(placed)}', style: tt.bodySmall),
      ]),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );

    return QsrCard(
      onTap: () => showOrderDetail(context, order['id'] as String),
      semanticLabel: 'Order ${order['order_number']}, ${order['customer_name']}, ${statusLabel(status)}'
          '${allergies.isEmpty ? '' : ', allergy: ${allergies.join(', ')}'}${late ? ', late' : ''}',
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('#${order['order_number']}', style: large ? tt.headlineSmall : tt.titleLarge),
              const SizedBox(width: 8),
              Expanded(
                child: Text('${order['customer_name']}', style: tt.titleSmall, overflow: TextOverflow.ellipsis),
              ),
              if (order['tier'] == 'GOLD' || order['tier'] == 'VIP') QsrBadge(order['tier'] as String, tone: QsrTone.gold),
            ],
          ),
          if (allergies.isNotEmpty) ...[
            const SizedBox(height: 6),
            _AllergyBar(flags: allergies),
          ],
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              QsrBadge(modeLabel(mode), tone: mode == 'CURBSIDE' ? QsrTone.plum : QsrTone.neutral),
              if (order['is_scheduled'] == true) QsrBadge('Scheduled ${clock(promised)}', tone: QsrTone.gold),
              if (!history && promised != null) QsrBadge(late ? 'Late · due ${clock(promised)}' : 'Due ${clock(promised)}', tone: tone),
              if (!history && placed != null) QsrBadge(ageLabel(placed, now), icon: Icons.timer_outlined, tone: tone == QsrTone.chili ? QsrTone.chili : QsrTone.neutral),
              if (arrived)
                QsrBadge(
                  'Here: ${order['vehicle'] ?? 'car'}${order['parking_spot'] != null ? ' · spot ${order['parking_spot']}' : ''}',
                  tone: QsrTone.success,
                  icon: Icons.directions_car,
                ),
              if (order['ticket'] != null) const QsrBadge('Issue reported', tone: QsrTone.chili),
              // op_orders sums every refund row, finished or not: say "refund", not "refunded".
              if (ctx.seesMoney && asInt(order['refunded_cents']) > 0) QsrBadge('Refund ${formatCents(asInt(order['refunded_cents']))}'),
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
                      style: (large ? tt.titleMedium : tt.bodyMedium)?.copyWith(fontWeight: FontWeight.w700),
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
          if (note.isNotEmpty)
            Text(
              'Note: $note',
              style: allergies.isEmpty ? tt.bodySmall?.copyWith(color: t.accent) : tt.bodyMedium?.copyWith(color: t.chili, fontWeight: FontWeight.w700),
            ),
          if (status == 'FAILED_POS_HANDOFF') ...[
            const SizedBox(height: 6),
            Text(
              'Kitchen POS did not accept: ${order['pos_failure_reason'] ?? 'no response'} (tries: ${order['pos_attempts'] ?? 0})',
              style: tt.bodySmall?.copyWith(color: t.chili),
            ),
          ],
          const SizedBox(height: 8),
          if (large && actions.isNotEmpty) ...[
            totals,
            const SizedBox(height: 8),
            Row(children: [for (final a in actions) a is SizedBox || a is Flexible ? a : Expanded(child: a)]),
          ] else
            Row(
              children: [
                Expanded(child: totals),
                ...actions,
              ],
            ),
        ],
      ),
    );
  }
}

/// Shown when the server held active orders back (more than it sends at once): the board lists
/// the most urgent ones, so nobody thinks the list is complete.
class _MoreNotShown extends StatelessWidget {
  const _MoreNotShown();
  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    return Material(
      color: t.gold,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(children: [
          Icon(Icons.info_outline, color: t.onGold),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'More orders are open than the board can show. These are the ${OperatorApi.activeOrdersLimit} most urgent; the rest appear as these are finished.',
              style: TextStyle(color: t.onGold, fontWeight: FontWeight.w600),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Red strip at the top of a ticket: impossible to miss on a busy line.
class _AllergyBar extends StatelessWidget {
  const _AllergyBar({required this.flags});
  final List<String> flags;
  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(color: t.chili, borderRadius: BorderRadius.circular(t.radiusMd)),
      child: Row(children: [
        Icon(Icons.warning_amber_rounded, size: 18, color: t.onChili),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            flags.length == 1 && flags.first == 'allergy' ? 'ALLERGY · READ THE NOTE' : 'ALLERGY · ${flags.join(', ').toUpperCase()}',
            style: ts(12.5, w: w7, ls: 1, c: t.onChili),
          ),
        ),
      ]),
    );
  }
}

/// Finished orders, on its own page (reached from the board's History button on tablets).
class OrderHistoryScreen extends StatelessWidget {
  const OrderHistoryScreen({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const PcdTitle('Order history')),
        body: const _History(),
      );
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
        final refunds = asJsonList(o['refunds']);
        // Same rule as op_create_refund: points credits are not money and do not use up the order.
        final refundable = asInt(o['total_cents']) - refundedCents(refunds);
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
                trailing: ctx.seesMoney ? Text(formatCents(asInt(i['line_total_cents']))) : null,
              ),
            const Divider(),
            if (ctx.seesMoney)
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
            if (ctx.seesMoney)
            for (final p in asJsonList(o['payments']))
              Text('Paid: ${p['label']} ${formatCents(asInt(p['amount_cents']))} (${p['status']})', style: tt.bodySmall),
            const SizedBox(height: 12),
            Text('Timeline', style: tt.titleSmall),
            for (final e in asJsonList(o['events']))
              Text(
                '${clock(asDate(e['at']))}  ${statusLabel(e['to'] as String)}${e['note'] != null ? ' · ${e['note']}' : ''}',
                style: tt.bodySmall,
              ),
            if (refunds.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('Refunds', style: tt.titleSmall),
              for (final r in refunds)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(children: [
                    Expanded(child: Text(refundLine(r, formatCents, refundReasons), style: tt.bodySmall)),
                    const SizedBox(width: 6),
                    QsrBadge(refundStageLabel(refundStage(r)).split(' · ').first, tone: refundStageTone(refundStage(r))),
                  ]),
                ),
            ],
            const SizedBox(height: 16),
            if (ctx.can(Perm.refund) && refundable > 0 && o['status'] != 'CANCELLED')
              OutlinedButton.icon(
                icon: Icon(Icons.undo, color: t.chili),
                label: Text(ctx.can(Perm.bigRefund)
                    ? 'Refund… (up to ${formatCents(refundable)})'
                    : 'Refund… (up to ${formatCents(leadRefundLeft(refundable, refundedCents(refunds)))})'),
                onPressed: () async {
                  final done = await showRefundDialog(context, ref, o, refundable, alreadyRefundedCents: refundedCents(refunds));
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

/// What the refund dialog will send, or why it cannot yet. Kept pure for tests.
/// What a shift lead may still refund on an order: $20 per order in total, counting the money
/// refunds already on it (op_create_refund's rule), and never more than is left.
int leadRefundLeft(int maxCents, int alreadyRefundedCents) {
  final left = Perm.refundLeadCapCents - alreadyRefundedCents;
  return left <= 0 ? 0 : (left < maxCents ? left : maxCents);
}

/// What the refund dialog will send, or why it cannot yet. Kept pure for tests.
/// [alreadyRefundedCents] is the money already refunded on the order (points credits excluded).
({int? amount, String? error}) refundRequest({
  required String scope,
  required String amountText,
  required String pointsText,
  required int maxCents,
  required bool manager,
  int alreadyRefundedCents = 0,
}) {
  if (scope == 'MAKE_GOOD_CREDIT') {
    // op_create_refund posts p_amount_cents as POINTS for a make-good credit, never dollars.
    final pts = int.tryParse(pointsText.trim());
    if (pts == null || pts <= 0) return (amount: null, error: 'Enter a whole number of points.');
    if (pts > 10000) return (amount: null, error: 'That is a lot of points. 10,000 at most.');
    if (!manager && pts > Perm.makeGoodLeadCapPoints) {
      return (amount: null, error: 'Shift leads can add up to ${_points(Perm.makeGoodLeadCapPoints)} points. Ask a manager for more.');
    }
    return (amount: pts, error: null);
  }
  final cents = scope == 'FULL' ? maxCents : parseCents(amountText);
  if (cents == null || cents <= 0) return (amount: null, error: 'Enter an amount, like 4.50.');
  if (cents > maxCents) return (amount: null, error: 'Only ${formatCents(maxCents)} is left to refund.');
  if (!manager && (scope == 'FULL' || cents + alreadyRefundedCents > Perm.refundLeadCapCents)) {
    final left = leadRefundLeft(maxCents, alreadyRefundedCents);
    return (
      amount: null,
      error: alreadyRefundedCents > 0
          ? 'Shift leads can refund up to ${formatCents(Perm.refundLeadCapCents)} per order, and ${formatCents(alreadyRefundedCents)} is already refunded '
              '(${formatCents(left)} left). Ask a manager for more.'
          : 'Shift leads can refund up to ${formatCents(Perm.refundLeadCapCents)}. Ask a manager for more.',
    );
  }
  return (amount: cents, error: null);
}

String _points(int n) => n >= 1000 ? '${n ~/ 1000},${(n % 1000).toString().padLeft(3, '0')}' : '$n';

Future<bool> showRefundDialog(BuildContext context, WidgetRef ref, Json order, int maxCents, {int alreadyRefundedCents = 0}) async {
  final ctx = ref.read(storeContextProvider)!;
  final manager = ctx.can(Perm.bigRefund);
  String scope = 'PARTIAL';
  String reason = 'ITEM_MISSING';
  final start = manager ? maxCents : leadRefundLeft(maxCents, alreadyRefundedCents);
  final amount = TextEditingController(text: (start / 100).toStringAsFixed(2));
  final points = TextEditingController(text: '300');
  final note = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) {
        final req = refundRequest(scope: scope, amountText: amount.text, pointsText: points.text, maxCents: maxCents, manager: manager, alreadyRefundedCents: alreadyRefundedCents);
        return AlertDialog(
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
                  isExpanded: true, // long reasons fit a phone-width dialog
                  decoration: const InputDecoration(labelText: 'Reason'),
                  items: [for (final e in refundReasons.entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
                  onChanged: (v) => set(() => reason = v ?? reason),
                ),
                if (scope == 'PARTIAL') ...[
                  const SizedBox(height: 12),
                  TextField(
                    key: const ValueKey('refund-amount'),
                    controller: amount,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) => set(() {}),
                    decoration: const InputDecoration(labelText: 'Amount', prefixText: '\$'),
                  ),
                ],
                if (scope == 'MAKE_GOOD_CREDIT') ...[
                  const SizedBox(height: 12),
                  TextField(
                    key: const ValueKey('refund-points'),
                    controller: points,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    onChanged: (_) => set(() {}),
                    decoration: const InputDecoration(labelText: 'Points to add', helperText: 'Whole points, not dollars. Members only.'),
                  ),
                ],
                const SizedBox(height: 12),
                TextField(
                  controller: note,
                  decoration: const InputDecoration(labelText: 'Note (optional)'),
                ),
                const SizedBox(height: 8),
                if (req.error != null)
                  Text(req.error!, style: Theme.of(c).textTheme.bodySmall?.copyWith(color: c.qsr.chili))
                else
                  Text(
                    scope == 'MAKE_GOOD_CREDIT'
                        ? 'Points land in the guest\'s account right away. No money moves.'
                        : 'The refund goes back to the card. It shows as refunded once that is confirmed.',
                    style: Theme.of(c).textTheme.bodySmall,
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: req.error == null ? () => Navigator.pop(c, true) : null,
              child: Text(scope == 'MAKE_GOOD_CREDIT' ? 'Add points' : 'Request refund'),
            ),
          ],
        );
      },
    ),
  );
  if (ok != true || !context.mounted) return false;
  final req = refundRequest(scope: scope, amountText: amount.text, pointsText: points.text, maxCents: maxCents, manager: manager, alreadyRefundedCents: alreadyRefundedCents);
  if (req.amount == null) return false;
  final r = await act(
    context,
    () => ref
        .read(opApiProvider)
        .refund(
          order['id'] as String,
          scope: scope,
          reason: reason,
          amountCents: req.amount,
          note: note.text.trim().isEmpty ? null : note.text.trim(),
        ),
  );
  if (r != null && context.mounted) snack(context, refundDoneMessage(r));
  ref.invalidate(activeOrdersProvider);
  ref.invalidate(historyOrdersProvider);
  ref.invalidate(ticketsProvider);
  return r != null;
}
