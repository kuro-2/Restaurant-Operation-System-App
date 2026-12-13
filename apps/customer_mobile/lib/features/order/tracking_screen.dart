import 'dart:async';

import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/providers.dart';
import '../../widgets/common.dart';

class TrackingScreen extends ConsumerStatefulWidget {
  const TrackingScreen({super.key, required this.orderId});
  final String orderId;
  @override
  ConsumerState<TrackingScreen> createState() => _TrackingScreenState();
}

class _TrackingScreenState extends ConsumerState<TrackingScreen> {
  late final Stream<Json> _stream;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _stream = ref.read(apiProvider).watchOrder(widget.orderId, guestToken: ref.read(sessionProvider).guestToken);
    _tick = Timer.periodic(const Duration(seconds: 30), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Your order'),
        leading: IconButton(tooltip: 'Back to menu', icon: const Icon(Icons.close), onPressed: () => context.canPop() ? context.pop() : context.go('/menu')),
      ),
      body: StreamBuilder<Json>(
        stream: _stream,
        builder: (context, snap) {
          if (snap.hasError && !snap.hasData) return ErrorRetry(error: snap.error!, onRetry: () => setState(() {}));
          if (!snap.hasData) return const LoadingPip(label: 'Finding your order…');
          return _OrderView(order: snap.data!, onChanged: () => setState(() {}));
        },
      ),
    );
  }
}

class _OrderView extends ConsumerWidget {
  const _OrderView({required this.order, required this.onChanged});
  final Json order;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final status = order['status'] as String;
    final mode = order['fulfillment_mode'] as String? ?? 'PICKUP';
    final promised = asDate(order['promised_at']);
    final minsLeft = promised?.difference(DateTime.now()).inMinutes;
    final store = asJson(order['store']);
    final isGuest = ref.watch(authUserProvider).value == null;
    final (mood, line) = switch (status) {
      'RECEIVED' => (PipMood.happy, 'Got it! Sending your order to the kitchen.'),
      'PREPARING' => (PipMood.cooking, 'Sizzling now! The crew is cooking your food.'),
      'READY' => (PipMood.excited, mode == 'CURBSIDE' ? 'Ready! Tap "I\'m here" when you park.' : 'Ready! Come grab your bag at the counter.'),
      'COMPLETED' => (PipMood.happy, 'Enjoy! Thanks for eating with us.'),
      'FAILED_POS_HANDOFF' => (PipMood.sorry, 'The kitchen screen is slow to answer. The crew is on it, so your order is safe.'),
      'CANCELLED' || 'REFUNDED' => (PipMood.sorry, 'This order was ${status.toLowerCase()}. Any refund goes back to how you paid.'),
      _ => (PipMood.happy, 'Working on it!'),
    };
    final stepIndex = switch (status) { 'RECEIVED' || 'FAILED_POS_HANDOFF' => 0, 'PREPARING' => 1, 'READY' => 2, 'COMPLETED' => 3, _ => -1 };

    return ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 32), children: [
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: status == 'READY' ? t.success : t.plum, borderRadius: BorderRadius.circular(t.radiusLg)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Order #${order['order_number']}', style: tt.labelLarge?.copyWith(color: status == 'READY' ? t.onSuccess : t.onPlum)),
          const SizedBox(height: 4),
          Semantics(
            liveRegion: true,
            child: Text(
              status == 'READY'
                  ? 'Ready for pickup'
                  : (stepIndex >= 0 && stepIndex < 2 && minsLeft != null
                      ? (minsLeft > 0 ? 'Ready in about $minsLeft min' : 'Almost ready')
                      : statusLabel(status)),
              style: tt.headlineMedium?.copyWith(color: status == 'READY' ? t.onSuccess : t.onPlum),
            ),
          ),
          Text('${modeLabel(mode)} at Pip\'s ${store['name']} · ${order['is_scheduled'] == true ? 'Scheduled ${dateLabel(promised)}' : 'Promised ${timeLabel(promised)}'}',
              style: tt.bodySmall?.copyWith(color: status == 'READY' ? t.onSuccess : t.onPlum)),
        ]),
      ),
      const SizedBox(height: 16),
      PipSays(text: line, mood: mood, size: 72),
      const SizedBox(height: 8),
      if (stepIndex >= 0) _Steps(index: stepIndex),
      if (mode == 'CURBSIDE' && const {'RECEIVED', 'PREPARING', 'READY'}.contains(status)) ...[
        const SizedBox(height: 16),
        _CurbsideCard(order: order, onChanged: onChanged),
      ],
      const SizedBox(height: 16),
      QsrSectionTitle('What you got'),
      for (final i in asJsonList(order['items']))
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(width: 44, height: 44, decoration: BoxDecoration(color: t.blush, borderRadius: BorderRadius.circular(t.radiusMd)), child: MenuImage(url: ref.watch(bootProvider).value?.item(i['catalog_item_id'] as String? ?? '')?.imageUrl, artKey: i['art_key'] as String?, size: 44, artSize: 36, radius: t.radiusMd)),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${i['quantity']}× ${i['name']}', style: tt.titleSmall),
                if ((i['summary'] as String? ?? '').isNotEmpty) Text(i['summary'] as String, style: tt.bodySmall),
              ]),
            ),
            Text(i['is_reward'] == true || i['is_promo_free_item'] == true ? 'Free' : formatCents(asInt(i['line_total_cents'])), style: tt.bodyMedium),
          ]),
        ),
      const Divider(height: 24),
      MoneyRow('Subtotal', asInt(order['subtotal_cents'])),
      if (asInt(order['discount_cents']) > 0) MoneyRow('Savings', -asInt(order['discount_cents']), color: t.success),
      MoneyRow('Tax', asInt(order['tax_cents'])),
      MoneyRow('Tip', asInt(order['tip_cents']), hideIfZero: true),
      MoneyRow('Gift card', -asInt(order['gift_card_applied_cents']), hideIfZero: true),
      MoneyRow('Total paid', asInt(order['total_cents']), bold: true),
      for (final p in asJsonList(order['payments'])) Text('${p['label']} · ${formatCents(asInt(p['amount_cents']))} · ${p['status']}', style: tt.bodySmall),
      for (final r in asJsonList(order['refunds']))
        Padding(padding: const EdgeInsets.only(top: 4), child: QsrBadge('Refunded ${formatCents(asInt(r['amount_cents']))}', tone: QsrTone.success)),
      if (asInt(order['loyalty_points_earned']) > 0)
        Padding(padding: const EdgeInsets.only(top: 8), child: QsrBadge('+${order['loyalty_points_earned']} Pip Points earned', tone: QsrTone.gold, icon: Icons.star)),
      if (isGuest && asInt(order['shadow_points_earned']) > 0 && status != 'CANCELLED' && status != 'REFUNDED') ...[
        const SizedBox(height: 12),
        QsrCard(
          color: t.blush,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Claim ${order['shadow_points_earned']} points', style: tt.titleMedium),
            const SizedBox(height: 4),
            const Text('Create an account and the points from this order move into your Pip Points (once it\'s picked up).'),
            const SizedBox(height: 8),
            QsrPrimaryButton(label: 'Create account', expand: false, onPressed: () => context.push('/signup')),
          ]),
        ),
      ],
      const SizedBox(height: 16),
      if (order['ticket'] case final Map<String, dynamic> ticket)
        QsrCard(
          color: t.blush,
          child: Text('We got your report (${(ticket['category'] as String).replaceAll('_', ' ').toLowerCase()}). '
              '${ticket['resolution'] == 'AUTO_LOYALTY_CREDIT' ? 'We added ${ticket['credit_cents']} Pip Points to say sorry.' : 'A manager will call you back.'}'),
        )
      // Same rule as the server: once the order is ready, or 10 minutes past due; never on refunded orders.
      else if (status == 'READY' ||
          status == 'COMPLETED' ||
          (status != 'CANCELLED' && status != 'REFUNDED' && promised != null && DateTime.now().isAfter(promised.add(const Duration(minutes: 10)))))
        OutlinedButton.icon(
          onPressed: () => _reportIssue(context, ref),
          icon: const Icon(Icons.support_agent),
          label: const Text('Something wrong?'),
        ),
      const SizedBox(height: 8),
      Text('Questions? Call ${store['phone'] ?? 'the store'}.', style: tt.bodySmall, textAlign: TextAlign.center),
    ]);
  }

  Future<void> _reportIssue(BuildContext context, WidgetRef ref) async {
    const cats = {
      'MISSING_ITEM': 'Something is missing',
      'WRONG_ITEM': 'Wrong item',
      'FOOD_TEMPERATURE': 'Food was cold',
      'LATE_ORDER': 'It was late',
      'BILLING': 'Charged wrong',
      'OTHER': 'Something else',
    };
    String? category;
    final note = TextEditingController();
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(c).bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const PipSays(text: 'Oh no, I\'m sorry! Tell me what happened and I\'ll make it right.', mood: PipMood.sorry, size: 56, compact: true),
            const SizedBox(height: 12),
            RadioGroup<String>(
              groupValue: category,
              onChanged: (v) => set(() => category = v),
              child: Column(children: [for (final e in cats.entries) RadioListTile<String>(contentPadding: EdgeInsets.zero, value: e.key, title: Text(e.value))]),
            ),
            TextField(controller: note, decoration: const InputDecoration(labelText: 'Anything else? (optional)'), maxLines: 2),
            const SizedBox(height: 12),
            QsrPrimaryButton(label: 'Send', onPressed: category == null ? null : () => Navigator.pop(c, true)),
          ]),
        ),
      ),
    );
    if (ok != true || category == null) return;
    try {
      final r = await ref.read(apiProvider).reportIssue(order['id'] as String, category!, description: note.text.trim(), guestToken: ref.read(sessionProvider).guestToken);
      ref.invalidate(profileProvider);
      if (context.mounted) {
        showSnack(context, r['resolution'] == 'AUTO_LOYALTY_CREDIT' ? 'Sorry about that! ${r['credit_cents']} Pip Points are in your account.' : 'Thanks. A manager will call you back soon.');
      }
      onChanged();
    } catch (e) {
      if (context.mounted) showError(context, e);
    }
  }
}

class _Steps extends StatelessWidget {
  const _Steps({required this.index});
  final int index;

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    const labels = ['Got it', 'Cooking', 'Ready', 'Picked up'];
    return Semantics(
      label: 'Order progress: ${labels[index]}, step ${index + 1} of 4',
      child: ExcludeSemantics(
        child: Row(children: [
          for (var i = 0; i < 4; i++) ...[
            Expanded(
              child: Column(children: [
                AnimatedContainer(
                  duration: context.reduceMotion ? Duration.zero : const Duration(milliseconds: 300),
                  height: 8,
                  decoration: BoxDecoration(color: i <= index ? t.magenta : t.line, borderRadius: BorderRadius.circular(4)),
                ),
                const SizedBox(height: 6),
                Text(labels[i], style: tt.labelSmall?.copyWith(color: i <= index ? t.ink : t.muted, fontWeight: i == index ? FontWeight.w900 : null)),
              ]),
            ),
            if (i < 3) const SizedBox(width: 6),
          ],
        ]),
      ),
    );
  }
}

class _CurbsideCard extends ConsumerStatefulWidget {
  const _CurbsideCard({required this.order, required this.onChanged});
  final Json order;
  final VoidCallback onChanged;
  @override
  ConsumerState<_CurbsideCard> createState() => _CurbsideCardState();
}

class _CurbsideCardState extends ConsumerState<_CurbsideCard> {
  final _spot = TextEditingController();
  late final _vehicle = TextEditingController(text: widget.order['vehicle'] as String? ?? '');
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final arrived = widget.order['arrived_at'] != null;
    return QsrCard(
      color: arrived ? t.blush : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.directions_car, color: t.accent),
          const SizedBox(width: 8),
          Text(arrived ? 'We know you\'re here!' : 'Curbside pickup', style: tt.titleMedium),
        ]),
        const SizedBox(height: 8),
        if (arrived)
          Text('A runner is bringing your bag to ${widget.order['vehicle'] ?? 'your car'}${widget.order['parking_spot'] != null ? ' in spot ${widget.order['parking_spot']}' : ''}.')
        else ...[
          TextField(controller: _vehicle, decoration: const InputDecoration(labelText: 'Car', hintText: 'Blue Honda Civic')),
          const SizedBox(height: 8),
          TextField(controller: _spot, decoration: const InputDecoration(labelText: 'Parking spot (optional)'), keyboardType: TextInputType.number),
          const SizedBox(height: 10),
          QsrPrimaryButton(
            label: 'I\'m here',
            icon: Icons.near_me,
            busy: _busy,
            onPressed: () async {
              setState(() => _busy = true);
              try {
                await ref.read(apiProvider).curbsideCheckIn(widget.order['id'] as String,
                    vehicle: _vehicle.text.trim(), spot: _spot.text.trim().isEmpty ? null : _spot.text.trim(), guestToken: ref.read(sessionProvider).guestToken);
                widget.onChanged();
                if (context.mounted) showSnack(context, 'Thanks! The crew has been notified.');
              } catch (e) {
                if (context.mounted) showError(context, e);
              } finally {
                if (mounted) setState(() => _busy = false);
              }
            },
          ),
        ],
      ]),
    );
  }
}
