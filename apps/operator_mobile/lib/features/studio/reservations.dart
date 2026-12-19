// Reservations board for one location and day: app, OpenTable and phone bookings together.
// Staff mark guests arrived, seated, finished or no-show, set tables and cancel; every change is
// written back to OpenTable.
import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../pcd.dart';
import '../../state.dart';
import '../../widgets.dart';

final _dayProvider = NotifierProvider.autoDispose<_Day, DateTime>(_Day.new);

class _Day extends Notifier<DateTime> {
  @override
  DateTime build() {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  void set(DateTime d) => state = d;
}

final _resProvider = FutureProvider.autoDispose<Json>((ref) {
  final ctx = ref.watch(storeContextProvider)!;
  final d = ref.watch(_dayProvider);
  return ref.read(opApiProvider).reservations(ctx.storeId, from: d);
});

const _statusLabel = {
  'PENDING_PAYMENT': 'Deposit due',
  'CONFIRMED': 'Booked',
  'ARRIVED': 'Arrived',
  'LATE': 'Running late',
  'SEATED': 'Seated',
  'COMPLETED': 'Finished',
  'CANCELLED': 'Cancelled',
  'NO_SHOW': 'No-show',
};

class ReservationsBoard extends ConsumerWidget {
  const ReservationsBoard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctx = ref.watch(storeContextProvider)!;
    final day = ref.watch(_dayProvider);
    final t = context.qsr;
    const wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const mo = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return Scaffold(
      appBar: AppBar(title: PcdTitle('Reservations', sub: '${ctx.store['name']}'), actions: [
        IconButton(
          tooltip: 'Sync with OpenTable',
          onPressed: () async {
            await act(context, () => ref.read(opApiProvider).syncOpenTable(ctx.storeId), done: 'Synced with OpenTable.');
            ref.invalidate(_resProvider);
          },
          icon: const Icon(Icons.sync),
        ),
      ]),
      body: Column(children: [
        SizedBox(
          height: 64,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            itemCount: 14,
            separatorBuilder: (_, _) => const SizedBox(width: 6),
            itemBuilder: (_, i) {
              final n = DateTime.now();
              final d = DateTime(n.year, n.month, n.day).add(Duration(days: i - 1));
              return ChoiceChip(
                label: Text(i == 1 ? 'Today' : (i == 2 ? 'Tomorrow' : (i == 0 ? 'Yesterday' : '${wd[d.weekday - 1]} ${mo[d.month - 1]} ${d.day}'))),
                selected: d == day,
                onSelected: (_) => ref.read(_dayProvider.notifier).set(d),
              );
            },
          ),
        ),
        Expanded(
          child: asyncBody(ref.watch(_resProvider), (r) {
            final list = asJsonList(r['reservations']);
            final conn = asJson(r['connection']);
            return RefreshIndicator(
              onRefresh: () async => ref.invalidate(_resProvider),
              child: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 40), children: [
                Row(children: [
                  Expanded(child: StatTile(label: 'Bookings', value: '${list.where((x) => !const {'CANCELLED', 'NO_SHOW'}.contains(x['status'])).length}')),
                  const SizedBox(width: 8),
                  Expanded(child: StatTile(label: 'Covers', value: '${r['covers'] ?? 0}')),
                  const SizedBox(width: 8),
                  Expanded(child: StatTile(label: 'OpenTable', value: '${conn['mode'] ?? 'OFF'}'.toLowerCase())),
                ]),
                const SizedBox(height: 4),
                Text('Last OpenTable sync ${r['last_sync_at'] == null ? 'not yet' : ago(DateTime.tryParse('${r['last_sync_at']}'))}${(conn['last_error'] ?? '') != '' ? ' · ${conn['last_error']}' : ''}',
                    style: Theme.of(context).textTheme.bodySmall),
                const SizedBox(height: 10),
                if (list.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No reservations this day.'))),
                for (final x in list)
                  Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      leading: SizedBox(width: 58, child: Text('${x['local_clock'] ?? ''}', style: ts(14, w: w7, c: t.ink))),
                      title: Text('${[x['first_name'], x['last_name']].where((e) => (e ?? '') != '').join(' ').ifEmpty('Guest')} · ${x['party_size']}', style: ts(14, w: w6, c: const {'CANCELLED', 'NO_SHOW'}.contains(x['status']) ? t.muted : t.ink)),
                      subtitle: Text([
                        _statusLabel[x['status']] ?? '${x['status']}',
                        if ((x['table_label'] ?? '') != '') 'Table ${x['table_label']}',
                        '${x['source'] ?? ''}'.toLowerCase(),
                        if ((x['occasion'] ?? '') != '') '${x['occasion']}',
                        if ((x['special_request'] ?? '') != '') '${x['special_request']}',
                      ].join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
                      trailing: ctx.atLeast('SHIFT_LEAD') ? const Icon(Icons.more_vert) : null,
                      onTap: ctx.atLeast('SHIFT_LEAD') ? () => _actions(context, ref, x) : null,
                    ),
                  ),
              ]),
            );
          }, retry: () => ref.invalidate(_resProvider)),
        ),
      ]),
    );
  }

  Future<void> _actions(BuildContext context, WidgetRef ref, Json x) async {
    final pick = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text('${[x['first_name'], x['last_name']].where((e) => (e ?? '') != '').join(' ').ifEmpty('Guest')} · ${x['party_size']} · ${x['local_time'] ?? ''}'), subtitle: Text('${x['phone'] ?? ''} ${x['confirmation'] != null ? '· #${x['confirmation']}' : ''}')),
          for (final s in const ['ARRIVED', 'SEATED', 'COMPLETED', 'LATE', 'NO_SHOW'])
            if (x['status'] != s) ListTile(leading: const Icon(Icons.check), title: Text(_statusLabel[s]!), onTap: () => Navigator.pop(c, s)),
          ListTile(leading: const Icon(Icons.table_restaurant_outlined), title: const Text('Set table'), onTap: () => Navigator.pop(c, 'TABLE')),
          if (x['status'] != 'CANCELLED') ListTile(leading: const Icon(Icons.close), title: const Text('Cancel booking'), onTap: () => Navigator.pop(c, 'CANCELLED')),
        ]),
      ),
    );
    if (pick == null || !context.mounted) return;
    Json patch = {'status': pick};
    if (pick == 'TABLE') {
      final ctl = TextEditingController(text: '${x['table_label'] ?? ''}');
      final v = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Table'),
          content: TextField(controller: ctl, autofocus: true),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('Save'))],
        ),
      );
      if (v == null || v.isEmpty) return;
      patch = {'table_label': v};
    }
    if (!context.mounted) return;
    await act(context, () => ref.read(opApiProvider).updateReservation(x['id'] as String, patch), done: 'Updated (and sent to OpenTable).');
    ref.invalidate(_resProvider);
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
