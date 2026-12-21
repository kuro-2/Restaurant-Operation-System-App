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
import 'orders.dart';

class CustomersTab extends ConsumerWidget {
  const CustomersTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctx = ref.watch(storeContextProvider)!;
    if (!ctx.can(Perm.guests)) {
      return Scaffold(
        appBar: AppBar(title: const PcdTitle('Guests')),
        body: const QsrEmptyState(title: 'Shift leads and managers only', message: 'Guest issues and loyalty are handled by your shift lead.'),
      );
    }
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(title: const PcdTitle('Guests'), bottom: const TabBar(tabs: [Tab(text: 'Issues'), Tab(text: 'Refunds'), Tab(text: 'Members')])),
        body: const TabBarView(children: [_Tickets(), _Refunds(), _Members()]),
      ),
    );
  }
}

class _Tickets extends ConsumerWidget {
  const _Tickets();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    return asyncBody(ref.watch(ticketsProvider), (d) {
      final tickets = asJsonList(d['tickets']);
      if (tickets.isEmpty) return const QsrEmptyState(mascot: Icon(Icons.sentiment_satisfied_outlined, size: 44), title: 'No issues reported', message: 'Happy guests!');
      return ListView.separated(
        padding: const EdgeInsets.all(12),
        itemCount: tickets.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, i) {
          final tk = tickets[i];
          final open = tk['status'] == 'OPEN' || tk['status'] == 'ESCALATED';
          return QsrCard(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text('${(tk['category'] as String).replaceAll('_', ' ')} · #${tk['order_number'] ?? '-'}', style: tt.titleSmall)),
                QsrBadge(tk['status'] as String, tone: open ? QsrTone.chili : QsrTone.neutral),
              ]),
              Text('${tk['customer']}${tk['phone'] != null ? ' · ${tk['phone']}' : ''} · ${ago(asDate(tk['created_at']))}', style: tt.bodySmall),
              if ((tk['description'] as String? ?? '').isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text('“${tk['description']}”')),
              if (tk['resolution'] != null)
                Text('Resolution: ${(tk['resolution'] as String).replaceAll('_', ' ').toLowerCase()}${asInt(tk['credit_cents']) > 0 ? ' (${tk['credit_cents']} pts)' : ''}', style: tt.bodySmall),
              if (open)
                Wrap(spacing: 8, children: [
                  if (tk['order_id'] != null) TextButton(onPressed: () => showOrderDetail(context, tk['order_id'] as String), child: const Text('Open order')),
                  if (tk['is_member'] == true)
                    TextButton(onPressed: () => _resolve(context, ref, tk, 'AUTO_LOYALTY_CREDIT', 300), child: const Text('Give 300 pts')),
                  TextButton(onPressed: () => _resolve(context, ref, tk, 'MANAGER_CALLBACK', 0), child: const Text('Called back')),
                  TextButton(onPressed: () => _resolve(context, ref, tk, 'DECLINED', 0), child: const Text('Decline')),
                ]),
            ]),
          );
        },
      );
    }, retry: () => ref.invalidate(ticketsProvider));
  }

  Future<void> _resolve(BuildContext context, WidgetRef ref, Json tk, String resolution, int points) async {
    await act(context, () => ref.read(opApiProvider).resolveTicket(tk['id'] as String, resolution, creditPoints: points), done: 'Issue closed.');
    ref.invalidate(ticketsProvider);
    ref.invalidate(dashboardProvider);
  }
}

class _Refunds extends ConsumerWidget {
  const _Refunds();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    final ctx = ref.watch(storeContextProvider)!;
    return asyncBody(ref.watch(ticketsProvider), (d) {
      final refunds = asJsonList(d['refunds']);
      if (refunds.isEmpty) return const Center(child: Text('No refunds yet.'));
      final open = refunds.where((r) => refundStage(r) == RefundStage.finishInToast).length;
      return ListView(padding: const EdgeInsets.all(12), children: [
        Text(
          open == 0
              ? 'A refund shows as refunded only once Toast confirms it.'
              : '$open refund${open == 1 ? '' : 's'} still need finishing in Toast. Do it there, then tap "Done in Toast".',
          style: tt.bodySmall,
        ),
        for (final r in refunds)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('#${r['order_number']} · ${refundLine(r, formatCents, refundReasons)}'),
            subtitle: Text('${'${r['scope'] ?? ''}'.replaceAll('_', ' ').toLowerCase()} · ${ago(asDate(r['created_at']))}'),
            trailing: refundStage(r) == RefundStage.finishInToast && ctx.can(Perm.finishToastRefund) && r['id'] != null
                ? TextButton(
                    onPressed: () async {
                      await act(context, () => ref.read(opApiProvider).markToastRefundDone(r['id'] as String), done: 'Marked as done in Toast.');
                      ref.invalidate(ticketsProvider);
                    },
                    child: const Text('Done in Toast'),
                  )
                : QsrBadge(refundStageLabel(refundStage(r)).split(' · ').first, tone: refundStageTone(refundStage(r))),
          ),
      ]);
    }, retry: () => ref.invalidate(ticketsProvider));
  }
}

class _Members extends ConsumerStatefulWidget {
  const _Members();
  @override
  ConsumerState<_Members> createState() => _MembersState();
}

class _MembersState extends ConsumerState<_Members> {
  String _q = '';
  late Future<List<Json>> _f = _load();

  Future<List<Json>> _load() => ref.read(opApiProvider).customers(ref.read(storeContextProvider)!.brandId, query: _q);

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final canAdjust = ref.watch(storeContextProvider)!.can(Perm.adjustPoints);
    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(12),
        child: TextField(
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Name, email or phone', isDense: true),
          onSubmitted: (v) => setState(() {
            _q = v.trim();
            _f = _load();
          }),
        ),
      ),
      Expanded(
        child: FutureBuilder<List<Json>>(
          future: _f,
          builder: (context, snap) {
            if (snap.hasError) return ErrorView(error: snap.error!, onRetry: () => setState(() => _f = _load()));
            if (!snap.hasData) return const Center(child: CircularProgressIndicator());
            final list = snap.data!;
            if (list.isEmpty) return const Center(child: Text('No members found.'));
            return ListView.builder(
              itemCount: list.length,
              itemBuilder: (context, i) {
                final c = list[i];
                return ListTile(
                  title: Text('${c['name']}${c['tier'] != null ? ' · ${c['tier']}' : ''}'),
                  subtitle: Text('${c['phone'] ?? c['email'] ?? ''} · ${c['visits']} visits · ${formatCents(asInt(c['spent_cents']))}${c['days_since_last'] != null ? ' · last ${c['days_since_last']}d ago' : ''}'),
                  trailing: Text('${c['points'] ?? 0} pts', style: tt.titleSmall),
                  onTap: canAdjust ? () => _adjust(context, c) : null,
                );
              },
            );
          },
        ),
      ),
    ]);
  }

  Future<void> _adjust(BuildContext context, Json c) async {
    final amount = TextEditingController(text: '100');
    final reason = TextEditingController(text: 'Goodwill');
    var add = true; // Add / Remove instead of a minus sign (the iPhone number pad has none)
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, set) => AlertDialog(
          title: Text('Adjust points for ${c['name']}'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            SegmentedButton<bool>(
              segments: const [ButtonSegment(value: true, label: Text('Add')), ButtonSegment(value: false, label: Text('Remove'))],
              selected: {add},
              onSelectionChanged: (v) => set(() => add = v.first),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: amount,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(labelText: 'Points'),
            ),
            const SizedBox(height: 8),
            TextField(controller: reason, decoration: const InputDecoration(labelText: 'Reason (saved in the ledger)')),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(add ? 'Add points' : 'Remove points')),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    final n = int.tryParse(amount.text.trim());
    if (n == null || n == 0) return snack(context, 'Enter a number of points.');
    await act(context, () => ref.read(opApiProvider).adjustPoints(c['id'] as String, add ? n : -n, reason.text.trim()), done: add ? 'Points added.' : 'Points removed.');
    setState(() => _f = _load());
  }
}
