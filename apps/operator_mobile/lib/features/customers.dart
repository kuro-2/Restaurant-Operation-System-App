import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../pcd.dart';
import '../state.dart';
import '../widgets.dart';
import 'orders.dart';

class CustomersTab extends ConsumerWidget {
  const CustomersTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctx = ref.watch(storeContextProvider)!;
    if (!ctx.atLeast('SHIFT_LEAD')) {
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
    return asyncBody(ref.watch(ticketsProvider), (d) {
      final refunds = asJsonList(d['refunds']);
      if (refunds.isEmpty) return const Center(child: Text('No refunds yet.'));
      return ListView(padding: const EdgeInsets.all(12), children: [
        Text('Every refund runs twice: on the card (payment provider) and in Toast (void or refund), so the books match.', style: tt.bodySmall),
        for (final r in refunds)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('#${r['order_number']} · ${formatCents(asInt(r['amount_cents']))} · ${refundReasons[r['reason']] ?? r['reason']}'),
            subtitle: Text('${(r['scope'] as String).replaceAll('_', ' ').toLowerCase()} · card ${r['psp']} · POS ${r['toast']} · ${ago(asDate(r['created_at']))}'),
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
                  onTap: () => _adjust(context, c),
                );
              },
            );
          },
        ),
      ),
    ]);
  }

  Future<void> _adjust(BuildContext context, Json c) async {
    final delta = TextEditingController(text: '100');
    final reason = TextEditingController(text: 'Goodwill');
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Adjust points for ${c['name']}'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: delta, keyboardType: const TextInputType.numberWithOptions(signed: true), decoration: const InputDecoration(labelText: 'Points (+ or -)')),
          const SizedBox(height: 8),
          TextField(controller: reason, decoration: const InputDecoration(labelText: 'Reason (saved in the ledger)')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final n = int.tryParse(delta.text.trim());
    if (n == null || n == 0) return snack(context, 'Enter a number of points.');
    await act(context, () => ref.read(opApiProvider).adjustPoints(c['id'] as String, n, reason.text.trim()), done: 'Points adjusted.');
    setState(() => _f = _load());
  }
}
