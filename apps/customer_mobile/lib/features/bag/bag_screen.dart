import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:payment_port/payment_port.dart';

import '../../state/providers.dart';
import '../../widgets/common.dart';
import '../home/store_picker.dart';

class BagScreen extends ConsumerStatefulWidget {
  const BagScreen({super.key});
  @override
  ConsumerState<BagScreen> createState() => _BagScreenState();
}

class _BagScreenState extends ConsumerState<BagScreen> {
  final _promo = TextEditingController();
  final _vehicle = TextEditingController();
  PaymentMethod _method = MockPaymentAdapter.visa;
  bool _placing = false;
  bool _useGiftCard = false;
  final _gcNumber = TextEditingController(), _gcPin = TextEditingController();

  @override
  void initState() {
    super.initState();
    final cart = ref.read(cartProvider);
    _promo.text = cart.promoCode ?? '';
    _vehicle.text = cart.vehicle ?? '';
  }

  @override
  Widget build(BuildContext context) {
    final boot = ref.watch(bootProvider).value;
    final cart = ref.watch(cartProvider);
    final t = context.qsr;
    if (boot == null) return const Scaffold(body: LoadingPip());
    if (cart.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Your bag')),
        body: QsrEmptyState(
          mascot: const PipMascot(mood: PipMood.sorry, size: 96),
          title: 'Your bag is empty',
          message: 'I\'m a bag with nothing in me. Let\'s fix that!',
          action: 'Browse the menu',
          onAction: () => context.go('/menu'),
        ),
      );
    }
    final session = ref.watch(sessionProvider);
    final store = boot.store(session.storeId ?? boot.storeId)!;
    final mode = store.modes.contains(session.mode) ? session.mode : store.modes.first;
    final quote = ref.watch(quoteProvider);
    final q = quote.value;
    final loyalty = ref.watch(loyaltyProvider);
    final isMember = ref.watch(authUserProvider).value != null;
    final tt = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Your bag'), actions: [
        TextButton(onPressed: () => _confirmClear(context), child: const Text('Clear')),
      ]),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: [
        if (cart.groupOrderId != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: QsrCard(color: t.blush, child: Row(children: [
              Icon(Icons.groups_2, color: t.accent),
              const SizedBox(width: 8),
              const Expanded(child: Text('Group order: everyone\'s items are in this bag. You pay for the group.')),
            ])),
          ),
        // ---------- where & when
        QsrCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            InkWell(
              onTap: () => showStorePicker(context, boot),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(children: [
                  Icon(modeIcon(mode), color: t.accent),
                  const SizedBox(width: 10),
                  Expanded(child: Text('${modeLabel(mode)} at Pip\'s ${store.name}', style: tt.titleSmall)),
                  Text('Change', style: tt.labelMedium?.copyWith(color: t.accent)),
                ]),
              ),
            ),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<String>(
                showSelectedIcon: false,
                segments: [for (final m in store.modes) ButtonSegment(value: m, label: Text(modeLabel(m)))],
                selected: {mode},
                onSelectionChanged: (v) => ref.read(sessionProvider.notifier).setMode(v.first),
              ),
            ),
            const SizedBox(height: 8),
            InkWell(
              onTap: () => _pickTime(context, store),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(children: [
                  Icon(Icons.schedule, color: t.accent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      cart.scheduledFor == null ? 'ASAP · about ${q?['eta_minutes'] ?? store.state.etaMinutes} min' : 'Scheduled · ${cart.scheduledLabel ?? dateLabel(cart.scheduledFor)}',
                      style: tt.bodyLarge,
                    ),
                  ),
                  Text('Change', style: tt.labelMedium?.copyWith(color: t.accent)),
                ]),
              ),
            ),
            if (mode == 'CURBSIDE') ...[
              const SizedBox(height: 8),
              TextField(
                controller: _vehicle,
                decoration: const InputDecoration(labelText: 'Your car (so the runner finds you)', hintText: 'Blue Honda Civic'),
                onChanged: (v) => ref.read(cartProvider.notifier).setVehicle(v.trim()),
              ),
            ],
          ]),
        ),
        const SizedBox(height: 16),
        // ---------- free item meter
        if (q?['threshold'] case final Map<String, dynamic> th) ...[
          _ThresholdMeter(threshold: th),
          const SizedBox(height: 12),
        ],
        // ---------- lines
        QsrSectionTitle('Items (${cart.count})'),
        for (final line in cart.lines) _LineTile(line: line, boot: boot),
        for (final l in asJsonList(q?['lines']).where((l) => l['is_promo_free_item'] == true || l['is_reward'] == true))
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Container(width: 48, height: 48, decoration: BoxDecoration(color: t.blush, borderRadius: BorderRadius.circular(t.radiusMd)), child: MenuImage(url: boot.item(l['catalog_item_id'] as String? ?? '')?.imageUrl, artKey: l['art_key'] as String?, size: 48, artSize: 40, radius: t.radiusMd)),
            title: Text(l['name'] as String),
            subtitle: Text(l['is_reward'] == true ? 'Pip Points reward' : (l['summary'] as String? ?? 'Free')),
            trailing: QsrBadge('FREE', tone: QsrTone.success),
          ),
        // ---------- upsell
        if (q?['upsell'] case final Map<String, dynamic> up)
          if (boot.item(up['item_id'] as String) != null && !cart.lines.any((l) => l.itemId == up['item_id']))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: QsrCard(
                color: t.blush,
                padding: const EdgeInsets.all(12),
                child: Row(children: [
                  MenuImage(url: boot.item(up['item_id'] as String)!.imageUrl, artKey: boot.item(up['item_id'] as String)!.artKey, size: 48, radius: 10),
                  const SizedBox(width: 10),
                  Expanded(child: Text(up['message'] as String? ?? 'Add ${up['item_name']}?', style: tt.bodyMedium)),
                  TextButton(
                    onPressed: () {
                      if (ref.read(cartProvider.notifier).quickAdd(boot, up['item_id'] as String)) showSnack(context, '${up['item_name']} added.');
                    },
                    child: const Text('Add'),
                  ),
                ]),
              ),
            ),
        const SizedBox(height: 16),
        // ---------- promo + rewards
        QsrSectionTitle('Savings'),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _promo,
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(labelText: 'Promo code', hintText: 'PIP10', suffixIcon: cart.promoCode == null ? null : IconButton(tooltip: 'Remove code', icon: const Icon(Icons.close), onPressed: () {
                _promo.clear();
                ref.read(cartProvider.notifier).setPromo(null);
              })),
              onSubmitted: (v) => ref.read(cartProvider.notifier).setPromo(v),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(onPressed: () => ref.read(cartProvider.notifier).setPromo(_promo.text), child: const Text('Apply')),
        ]),
        if (isMember && boot.rewards.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text('Use Pip Points${loyalty == null ? '' : ' · ${loyalty.available} available'}', style: tt.titleSmall),
          const SizedBox(height: 4),
          Wrap(spacing: 8, runSpacing: 4, children: [
            for (final r in boot.rewards)
              QsrChoiceChip(
                label: '${r.name} · ${r.pointsCost}',
                selected: cart.rewardId == r.id,
                enabled: (loyalty?.available ?? 0) >= r.pointsCost || cart.rewardId == r.id,
                onSelected: (v) => ref.read(cartProvider.notifier).setReward(v ? r.id : null),
              ),
          ]),
        ] else if (!isMember)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('Members earn ${boot.earnPerDollar} points per \$1 and can redeem free food here.', style: tt.bodySmall),
          ),
        const SizedBox(height: 16),
        // ---------- tip
        QsrSectionTitle('Tip the crew'),
        Wrap(spacing: 8, children: [
          for (final p in const [0, 10, 15, 20])
            QsrChoiceChip(label: p == 0 ? 'No tip' : '$p%', selected: cart.tipPercent == p, onSelected: (_) => ref.read(cartProvider.notifier).setTip(p)),
        ]),
        Text('100% of tips go to the crew.', style: tt.bodySmall),
        const SizedBox(height: 16),
        // ---------- payment
        QsrSectionTitle('Payment'),
        FutureBuilder(
          future: ref.read(paymentsProvider).availableMethods(),
          builder: (context, snap) => Column(children: [
            RadioGroup<PaymentMethod>(
              groupValue: _method,
              onChanged: (v) => setState(() => _method = v ?? _method),
              child: Column(children: [
                for (final m in snap.data ?? const <PaymentMethod>[])
                  RadioListTile<PaymentMethod>(
                    contentPadding: EdgeInsets.zero,
                    value: m,
                    title: Text(m.label),
                    secondary: Icon(switch (m.kind) {
                      PaymentMethodKind.applePay => Icons.apple,
                      PaymentMethodKind.googlePay => Icons.g_mobiledata,
                      _ => Icons.credit_card,
                    }),
                  ),
              ]),
            ),
          ]),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _useGiftCard,
          onChanged: (v) => setState(() => _useGiftCard = v),
          title: const Text('Use a gift card'),
        ),
        if (_useGiftCard)
          Row(children: [
            Expanded(flex: 3, child: TextField(controller: _gcNumber, decoration: const InputDecoration(labelText: 'Card number'), keyboardType: TextInputType.number)),
            const SizedBox(width: 8),
            Expanded(flex: 2, child: TextField(controller: _gcPin, decoration: const InputDecoration(labelText: 'PIN'), keyboardType: TextInputType.number, obscureText: true)),
          ]),
        QsrCard(
          color: t.blush,
          padding: const EdgeInsets.all(12),
          child: Text('Test mode: no real card is charged. Pick "test decline" to see a declined payment.', style: tt.bodySmall?.copyWith(color: t.ink)),
        ),
        const SizedBox(height: 16),
        // ---------- totals
        if (quote.isLoading && q == null) const LinearProgressIndicator(),
        if (quote.hasError) Text(QsrApiException.from(quote.error!).friendly, style: tt.bodyMedium?.copyWith(color: t.chili)),
        if (q != null) ...[
          for (final w in asStrings(q['warnings'])) _Notice(text: w, tone: QsrTone.gold),
          for (final e in asStrings(q['errors'])) _Notice(text: e, tone: QsrTone.chili),
          MoneyRow('Subtotal', asInt(q['subtotal_cents'])),
          if (asInt(q['discount_cents']) > 0) MoneyRow(q['discount_label'] as String? ?? 'Discount', -asInt(q['discount_cents']), color: t.success),
          MoneyRow('Tax', asInt(q['tax_cents'])),
          MoneyRow('Tip', asInt(q['tip_cents']), hideIfZero: true),
          MoneyRow('Delivery fee', asInt(q['delivery_fee_cents']), hideIfZero: true),
          const Divider(height: 20),
          MoneyRow('Total', asInt(q['total_cents']), bold: true),
          if (isMember)
            Text('You\'ll earn about ${q['earn_points_estimate']} Pip Points.', style: tt.bodySmall?.copyWith(color: t.success))
          else
            Text('Join to earn ${q['earn_points_estimate']} points on this order (we\'ll save them for you).', style: tt.bodySmall),
        ],
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: QsrPrimaryButton(
            label: 'Place order',
            trailing: q == null ? null : formatCents(asInt(q['total_cents'])),
            busy: _placing,
            onPressed: (q == null || q['ok'] != true || (mode == 'CURBSIDE' && _vehicle.text.trim().isEmpty)) ? (mode == 'CURBSIDE' && _vehicle.text.trim().isEmpty ? () => showSnack(context, 'Tell us your car so the runner can find you.') : null) : () => _place(boot, q),
          ),
        ),
      ),
    );
  }

  Future<void> _place(BootData boot, Json q) async {
    final session = ref.read(sessionProvider);
    final isMember = ref.read(authUserProvider).value != null;
    if (!isMember && !session.isGuest) {
      context.push('/guest?next=/bag');
      return;
    }
    setState(() => _placing = true);
    final cartCtl = ref.read(cartProvider.notifier);
    try {
      final total = asInt(q['total_cents']);
      final token = await ref.read(paymentsProvider).tokenize(_method, amountCents: total);
      final payload = {
        ...buildOrderPayload(ref.read(cartProvider), session, boot),
        'idempotency_key': cartCtl.checkoutKey(),
        'expected_total_cents': total,
        'payment': token.toCheckoutJson(),
        if (_useGiftCard && _gcNumber.text.trim().isNotEmpty) 'gift_card': {'number': _gcNumber.text.trim(), 'pin': _gcPin.text.trim()},
      };
      final order = await ref.read(apiProvider).placeOrder(payload);
      cartCtl.clear();
      ref.read(groupProvider.notifier).set(null);
      ref.invalidate(profileProvider);
      ref.invalidate(myOrdersProvider);
      ref.invalidate(bootProvider);
      if (mounted) context.go('/order/${order['id']}');
    } catch (e) {
      final err = QsrApiException.from(e);
      if (!mounted) return;
      if (err.isPriceChanged) {
        ref.invalidate(quoteProvider);
        ref.invalidate(bootProvider);
      }
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          icon: const PipMascot(mood: PipMood.sorry, size: 64, animate: false),
          title: Text(err.isDeclined ? 'Payment declined' : (err.isPriceChanged ? 'Price updated' : 'Could not place order')),
          content: Text(err.friendly),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
        ),
      );
    } finally {
      if (mounted) setState(() => _placing = false);
    }
  }

  Future<void> _pickTime(BuildContext context, StoreInfo store) async {
    await showModalBottomSheet<void>(context: context, useRootNavigator: true, isScrollControlled: true, builder: (_) => _SlotPicker(store: store));
  }

  Future<void> _confirmClear(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Empty your bag?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Empty bag')),
        ],
      ),
    );
    if (ok == true) ref.read(cartProvider.notifier).clear();
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.text, required this.tone});
  final String text;
  final QsrTone tone;
  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        liveRegion: true,
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(tone == QsrTone.chili ? Icons.error_outline : Icons.info_outline, color: tone == QsrTone.chili ? t.chili : t.ink, size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: Theme.of(context).textTheme.bodyMedium)),
        ]),
      ),
    );
  }
}

class _ThresholdMeter extends StatelessWidget {
  const _ThresholdMeter({required this.threshold});
  final Json threshold;

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final target = asInt(threshold['threshold_cents'], 1);
    final remaining = asInt(threshold['remaining_cents']);
    final unlocked = threshold['unlocked'] == true;
    final name = threshold['reward_name'] as String? ?? 'free item';
    return QsrCard(
      color: unlocked ? t.success : t.surface,
      padding: const EdgeInsets.all(12),
      child: Row(children: [
        FoodArt('fries', size: 48),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(unlocked ? 'Free $name unlocked!' : '${formatCents(remaining)} away from free ${name.toLowerCase()}',
                style: tt.titleSmall?.copyWith(color: unlocked ? t.onSuccess : t.ink)),
            const SizedBox(height: 6),
            QsrMeter(value: (target - remaining) / target, label: 'Progress to free $name', color: unlocked ? t.onSuccess : t.gold),
          ]),
        ),
      ]),
    );
  }
}

class _LineTile extends ConsumerWidget {
  const _LineTile({required this.line, required this.boot});
  final CartLine line;
  final BootData boot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final item = boot.item(line.itemId);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(color: t.blush, borderRadius: BorderRadius.circular(t.radiusMd)),
          child: MenuImage(url: item?.imageUrl, artKey: item?.artKey, size: 56, artSize: 46, radius: t.radiusMd),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(item?.name ?? 'Item no longer available', style: tt.titleSmall),
            if (line.summary.isNotEmpty) Text(line.summary, style: tt.bodySmall),
            if (line.note != null) Text('“${line.note}”', style: tt.bodySmall),
            const SizedBox(height: 4),
            Text(formatCents(line.unitCents * line.quantity), style: tt.titleSmall),
          ]),
        ),
        QsrStepper(value: line.quantity, label: item?.name ?? 'item', onChanged: (v) => ref.read(cartProvider.notifier).setQuantity(line.id, v)),
      ]),
    );
  }
}

class _SlotPicker extends ConsumerStatefulWidget {
  const _SlotPicker({required this.store});
  final StoreInfo store;
  @override
  ConsumerState<_SlotPicker> createState() => _SlotPickerState();
}

class _SlotPickerState extends ConsumerState<_SlotPicker> {
  int _day = 0;
  Future<Json>? _slots;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() => _slots = ref.read(apiProvider).pickupSlots(widget.store.id, dayOffset: _day);

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final now = DateTime.now();
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Semantics(header: true, child: Text('When do you want it?', style: tt.titleLarge)),
          const SizedBox(height: 8),
          SizedBox(
            height: 56,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              for (var i = 0; i <= widget.store.maxScheduleDays; i++)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: QsrChoiceChip(
                    label: i == 0 ? 'Today' : (i == 1 ? 'Tomorrow' : days[now.add(Duration(days: i)).weekday - 1]),
                    selected: _day == i,
                    onSelected: (_) => setState(() {
                      _day = i;
                      _load();
                    }),
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 8),
          FutureBuilder<Json>(
            future: _slots,
            builder: (context, snap) {
              if (snap.hasError) return Text(QsrApiException.from(snap.error!).friendly);
              if (!snap.hasData) return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
              final data = snap.data!;
              final slots = asJsonList(data['slots']);
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (data['asap'] != null)
                  QsrPrimaryButton(
                    label: 'ASAP · about ${data['asap']} min',
                    onPressed: () {
                      ref.read(cartProvider.notifier).setSchedule(null, null);
                      Navigator.pop(context);
                    },
                  ),
                const SizedBox(height: 12),
                if (slots.isEmpty) Text('No times left on this day.', style: tt.bodyMedium),
                Wrap(spacing: 8, runSpacing: 4, children: [
                  for (final s in slots)
                    QsrChoiceChip(
                      label: s['full'] == true ? '${s['label']} · Full' : s['label'] as String,
                      selected: false,
                      enabled: s['full'] != true,
                      onSelected: (_) {
                        final at = DateTime.parse(s['starts_at'] as String);
                        ref.read(cartProvider.notifier).setSchedule(at, '${_day == 0 ? 'Today' : (_day == 1 ? 'Tomorrow' : days[at.toLocal().weekday - 1])} ${s['label']} (store time)');
                        Navigator.pop(context);
                      },
                    ),
                ]),
                const SizedBox(height: 8),
                Text('Times are shown in the store\'s local time. You can schedule up to ${widget.store.maxScheduleDays} days ahead. Payment is taken now.', style: tt.bodySmall),
              ]);
            },
          ),
        ]),
      ),
    );
  }
}
