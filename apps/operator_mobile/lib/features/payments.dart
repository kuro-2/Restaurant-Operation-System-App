// Payment issues: money that needs a person (op_payment_issues). Refunds waiting to be finished
// in Toast ("Done in Toast" records it, with a reference if staff have one), payments that
// arrived after the checkout had closed, and payments for the wrong amount. Both of the last two
// are refunded automatically; this screen says where that refund is.
import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../pcd.dart';
import '../roles.dart';
import '../state.dart';
import '../widgets.dart';

/// The money is going back to the card by itself, with no error and nothing left to do in Toast.
bool refundRunsByItself(Json r) =>
    (r['method'] == 'TOAST_API' || (r['method'] == 'PAY_API' && r['toast'] != 'PENDING')) && r['psp'] == 'PENDING' && (r['note'] ?? '') == '';

/// Paid through the payment service (Stripe): the card side never happens in Toast.
bool _paidOutsideToast(Json r) => r['provider'] == 'PAYMENTS';

/// How many issues need someone to act: refunds to finish by hand, plus late / wrong-amount
/// payments that have no refund queued.
int paymentIssueCount(Json? d) {
  if (d == null) return 0;
  final refunds = asJsonList(d['refunds_to_finish']).where((r) => !refundRunsByItself(r)).length;
  final late = asJsonList(d['late_payments']).where((x) => x['refund_id'] == null).length;
  final wrong = asJsonList(d['amount_mismatches']).where((x) => x['refund_id'] == null).length;
  return refunds + late + wrong;
}

const paymentReasons = {
  ...refundReasons,
  'BOOKING_FAILED': 'OpenTable could not book',
  'RESERVATION_CANCELLED': 'Booking cancelled',
  'LATE_PAYMENT': 'Paid after checkout closed',
  'AMOUNT_MISMATCH': 'Wrong amount paid',
  'ORDER_CANCELLED': 'Order cancelled',
};

class PaymentIssuesScreen extends ConsumerWidget {
  const PaymentIssuesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctx = ref.watch(storeContextProvider)!;
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        title: PcdTitle('Payment issues', sub: '${ctx.store['name']}'),
        actions: [IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(paymentIssuesProvider), icon: const Icon(Icons.refresh))],
      ),
      body: asyncBody(ref.watch(paymentIssuesProvider), (d) {
        final refunds = asJsonList(d['refunds_to_finish']);
        final late = asJsonList(d['late_payments']);
        final wrong = asJsonList(d['amount_mismatches']);
        final waiting = asInt(d['awaiting_payment']);
        final todo = refunds.where((r) => !refundRunsByItself(r)).length;
        return RefreshIndicator(
          onRefresh: () => ref.refresh(paymentIssuesProvider.future),
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 40), children: [
            Row(children: [
              Expanded(child: StatTile(label: 'Finish in Toast', value: '$todo', tone: todo > 0 ? t.chili : null)),
              const SizedBox(width: 8),
              Expanded(child: StatTile(label: 'Late payments', value: '${late.length}')),
              const SizedBox(width: 8),
              Expanded(child: StatTile(label: 'Wrong amount', value: '${wrong.length}')),
            ]),
            if (waiting > 0) ...[
              const SizedBox(height: 8),
              Text('$waiting order${waiting == 1 ? ' is' : 's are'} waiting for the guest to pay. They reach the board once paid.', style: tt.bodySmall),
            ],
            const SectionTitle('Refunds to finish'),
            if (refunds.isEmpty) Text('Nothing to finish. Every refund is done.', style: tt.bodyMedium),
            for (final r in refunds) _RefundRow(r: r, canFinish: ctx.can(Perm.finishToastRefund)),
            const SectionTitle('Paid after the checkout closed'),
            if (late.isEmpty) Text('None in the last 30 days.', style: tt.bodyMedium),
            for (final x in late)
              _MoneyRow(
                title: '${_what(x)} · ${formatCents(asInt(x['amount_cents']))}',
                sub: 'Paid ${ago(asDate(x['paid_at']))} after the checkout was ${'${x['session_status'] ?? 'closed'}'.toLowerCase()}.',
                refunded: x['refund_id'] != null,
              ),
            const SectionTitle('Paid the wrong amount'),
            if (wrong.isEmpty) Text('None in the last 30 days.', style: tt.bodyMedium),
            for (final x in wrong)
              _MoneyRow(
                title: '${_what(x)} · asked ${formatCents(asInt(x['due_cents']))}, paid ${formatCents(asInt(x['paid_cents']))}',
                sub: 'The order was let go ${ago(asDate(x['at']))}.',
                refunded: x['refund_id'] != null,
              ),
          ]),
        );
      }, retry: () => ref.invalidate(paymentIssuesProvider)),
    );
  }

  static String _what(Json x) => x['reservation_id'] != null || x['purpose'] == 'RESERVATION_DEPOSIT' ? 'Booking deposit' : 'Order';
}

class _MoneyRow extends StatelessWidget {
  const _MoneyRow({required this.title, required this.sub, required this.refunded});
  final String title, sub;
  final bool refunded;

  @override
  Widget build(BuildContext context) => Card(
        margin: const EdgeInsets.only(bottom: 8),
        child: ListTile(
          title: Text(title),
          subtitle: Text(sub),
          trailing: QsrBadge(refunded ? 'Refund queued' : 'Needs a refund', tone: refunded ? QsrTone.neutral : QsrTone.chili),
        ),
      );
}

class _RefundRow extends ConsumerWidget {
  const _RefundRow({required this.r, required this.canFinish});
  final Json r;
  final bool canFinish;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    final t = context.qsr;
    final auto = refundRunsByItself(r);
    final who = r['order_number'] != null ? '#${r['order_number']} · ${r['guest'] ?? 'Guest'}' : 'Booking · ${r['guest'] ?? 'Guest'}';
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(who, style: tt.titleSmall)),
            Text(formatCents(asInt(r['amount_cents'])), style: tt.titleSmall),
          ]),
          const SizedBox(height: 2),
          Text('${paymentReasons[r['reason']] ?? r['reason'] ?? ''} · ${ago(asDate(r['created_at']))}', style: tt.bodySmall),
          if ((r['note'] ?? '') != '') Text('${r['note']}', style: tt.bodySmall?.copyWith(color: t.chili)),
          const SizedBox(height: 4),
          Text('${r['action'] ?? ''}', style: tt.bodyMedium),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: auto
                ? const QsrBadge('On its way to the card', tone: QsrTone.gold)
                : canFinish
                    ? FilledButton(onPressed: () => _finish(context, ref), child: Text(_paidOutsideToast(r) && r['method'] != 'PAY_API' ? 'Mark as refunded' : 'Done in Toast'))
                    : const QsrBadge('Ask your shift lead', tone: QsrTone.chili),
          ),
        ]),
      ),
    );
  }

  Future<void> _finish(BuildContext context, WidgetRef ref) async {
    final amount = formatCents(asInt(r['amount_cents']));
    // PAY_API: the card refund runs by itself and only the order in Toast is left.
    // Paid outside Toast but not PAY_API: the card refund failed and the payments team did it by hand.
    final (title, text) = r['method'] == 'PAY_API'
        ? ('Order voided or refunded in Toast?', 'The card refund runs by itself. This is only about the order in Toast.')
        : _paidOutsideToast(r)
            ? ('Refunded $amount to the guest?', 'Only tap Done once the payments team says the card was refunded.')
            : ('Refunded $amount in Toast?', 'Only tap Done once the refund shows in Toast. The guest\'s card gets the money from there.');
    final refCtl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(text),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('toast-ref'),
            controller: refCtl,
            maxLength: 80,
            decoration: const InputDecoration(labelText: 'Reference (optional)', helperText: 'Refund or check number'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Not yet')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Done')),
        ],
      ),
    );
    final reference = refCtl.text.trim();
    if (ok != true || !context.mounted) return;
    await act(context, () => ref.read(opApiProvider).markToastRefundDone('${r['id']}', reference: reference.isEmpty ? null : reference),
        done: 'Marked as done.');
    ref.invalidate(paymentIssuesProvider);
    ref.invalidate(ticketsProvider);
    ref.invalidate(dashboardProvider);
  }
}

/// Icon button with the number of payment issues, for app bars (shift lead and up).
class PaymentIssuesButton extends ConsumerWidget {
  const PaymentIssuesButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctx = ref.watch(storeContextProvider)!;
    if (!ctx.can(Perm.paymentIssues)) return const SizedBox.shrink();
    final n = paymentIssueCount(ref.watch(paymentIssuesProvider).value);
    final icon = Icon(Icons.payments_outlined, color: n > 0 ? context.qsr.chili : null);
    return IconButton(
      tooltip: n > 0 ? 'Payment issues ($n)' : 'Payment issues',
      onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PaymentIssuesScreen())),
      icon: n > 0 ? Badge(label: Text('$n'), child: icon) : icon,
    );
  }
}
