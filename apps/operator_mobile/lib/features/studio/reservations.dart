// Reservations board for one location and day: app, OpenTable and phone bookings together.
// Staff mark guests arrived, seated, finished or no-show, set tables and cancel; every change is
// written back to OpenTable. A booking with a cover charge is paid on Toast first: until the
// deposit is paid the board shows it as due and will not let anyone seat the party.
import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../kitchen.dart';
import '../../pcd.dart';
import '../../roles.dart';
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

/// The day's book. Follows the live tick, so new OpenTable bookings and guest cancellations
/// show up without anyone pulling to refresh.
final reservationsDayProvider = FutureProvider.autoDispose<Json>((ref) {
  ref.watch(liveTickProvider);
  final ctx = ref.watch(storeContextProvider)!;
  final d = ref.watch(_dayProvider);
  return ref.read(opApiProvider).reservations(ctx.storeId, from: d);
});

const reservationStatusLabel = {
  'PENDING_PAYMENT': 'Waiting for deposit',
  'REQUESTED': 'Waiting for OpenTable',
  'CONFIRMED': 'Booked',
  'ARRIVED': 'Arrived',
  'LATE': 'Running late',
  'SEATED': 'Seated',
  'COMPLETED': 'Finished',
  'CANCELLED': 'Cancelled',
  'NO_SHOW': 'No-show',
  'FAILED': 'Booking failed · call the guest',
};

const _finished = {'COMPLETED', 'CANCELLED', 'NO_SHOW'};

String _guest(Json x) => [x['first_name'], x['last_name']].where((e) => (e ?? '') != '').join(' ').ifEmpty('Guest');

/// "Deposit $100 paid", "Deposit $100 due", or null when the booking has no cover charge.
(String, QsrTone)? depositBadge(Json x) => switch (depositState(x)) {
      DepositState.none => null,
      DepositState.paid => ('Deposit ${formatCents(depositCents(x))} paid', QsrTone.success),
      DepositState.waiting => ('Deposit ${formatCents(depositCents(x))} due', QsrTone.gold),
      DepositState.failed => ('Deposit not paid', QsrTone.chili),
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
            ref.invalidate(reservationsDayProvider);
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
          child: asyncBody(ref.watch(reservationsDayProvider), (r) {
            final list = asJsonList(r['reservations']);
            final conn = asJson(r['connection']);
            final due = list.where((x) => !_finished.contains(x['status']) && depositState(x) == DepositState.waiting).length;
            final hours = coversByHour(list);
            final mode = '${conn['mode'] ?? 'OFF'}'.toLowerCase();
            return RefreshIndicator(
              onRefresh: () async => ref.invalidate(reservationsDayProvider),
              child: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 40), children: [
                Row(children: [
                  Expanded(child: StatTile(label: 'Bookings', value: '${list.where((x) => !const {'CANCELLED', 'NO_SHOW', 'FAILED'}.contains(x['status'])).length}')),
                  const SizedBox(width: 8),
                  Expanded(child: StatTile(label: 'Covers', value: '${r['covers'] ?? 0}')),
                  const SizedBox(width: 8),
                  Expanded(child: StatTile(label: 'Deposits due', value: '$due', tone: due > 0 ? t.chili : null)),
                ]),
                if (hours.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Semantics(
                    label: 'Covers by hour: ${hours.map((h) => '${h.$1} ${h.$2}').join(', ')}',
                    excludeSemantics: true,
                    child: Wrap(spacing: 6, runSpacing: 6, children: [
                      for (final (h, n) in hours) QsrBadge('$h · $n', icon: Icons.people_outline),
                    ]),
                  ),
                ],
                const SizedBox(height: 6),
                Text(
                  'OpenTable $mode · last sync ${r['last_sync_at'] == null ? 'not yet' : ago(DateTime.tryParse('${r['last_sync_at']}'))}'
                  '${(conn['last_error'] ?? '') != '' ? ' · ${conn['last_error']}' : ''}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 10),
                if (list.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No reservations this day.'))),
                for (final x in list) _Booking(x: x, canEdit: ctx.can(Perm.updateReservation), onTap: () => _actions(context, ref, x)),
              ]),
            );
          }, retry: () => ref.invalidate(reservationsDayProvider)),
        ),
      ]),
    );
  }

  Future<void> _actions(BuildContext context, WidgetRef ref, Json x) async {
    final status = '${x['status']}';
    final blocked = seatingBlocked(x);
    final done = _finished.contains(status);
    final dep = depositBadge(x);
    final pick = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              title: Text('${_guest(x)} · ${x['party_size']} · ${x['local_time'] ?? ''}'),
              subtitle: Text('${x['phone'] ?? ''} ${x['confirmation'] != null ? '· #${x['confirmation']}' : ''}'),
            ),
            if (dep != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Align(alignment: Alignment.centerLeft, child: QsrBadge(dep.$1, tone: dep.$2)),
              ),
            if (blocked)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  'Deposit not paid yet. The table is held while the guest pays on the Toast link; you can seat them once it\'s paid.',
                  style: Theme.of(c).textTheme.bodyMedium?.copyWith(color: c.qsr.chili),
                ),
              ),
            if (status == 'FAILED' && (x['failure_reason'] ?? '') != '')
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('${x['failure_reason']}', style: Theme.of(c).textTheme.bodyMedium),
              ),
            if (done)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Text('This booking is ${reservationStatusLabel[status]?.toLowerCase() ?? status}. Nothing more to do.', style: Theme.of(c).textTheme.bodySmall),
              )
            else ...[
              for (final s in const ['ARRIVED', 'SEATED', 'COMPLETED', 'LATE', 'NO_SHOW'])
                if (status != s)
                  ListTile(
                    leading: const Icon(Icons.check),
                    title: Text(reservationStatusLabel[s]!),
                    enabled: !(blocked && (s == 'ARRIVED' || s == 'SEATED' || s == 'COMPLETED')),
                    onTap: () => Navigator.pop(c, s),
                  ),
              ListTile(leading: const Icon(Icons.table_restaurant_outlined), title: const Text('Set table'), onTap: () => Navigator.pop(c, 'TABLE')),
              ListTile(leading: const Icon(Icons.close), title: const Text('Cancel booking'), onTap: () => Navigator.pop(c, 'CANCELLED')),
            ],
          ]),
        ),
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
    if (pick == 'CANCELLED') {
      if (!context.mounted) return;
      final reason = await _confirmCancel(context, x);
      if (reason == null) return;
      patch = {'status': 'CANCELLED', 'reason': reason};
    }
    if (!context.mounted) return;
    await act(context, () => ref.read(opApiProvider).updateReservation(x['id'] as String, patch), done: pick == 'CANCELLED' ? 'Booking cancelled (and sent to OpenTable).' : 'Updated (and sent to OpenTable).');
    ref.invalidate(reservationsDayProvider);
  }

  /// Asks before cancelling and returns the reason (null = keep the booking).
  Future<String?> _confirmCancel(BuildContext context, Json x) {
    final reason = TextEditingController(text: 'Cancelled by the restaurant');
    final paid = depositState(x) == DepositState.paid;
    return showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Cancel ${_guest(x)}\'s booking?'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${x['party_size']} people · ${x['local_time'] ?? ''}. OpenTable is told right away.'),
          if (paid) ...[
            const SizedBox(height: 8),
            Text(
              'They paid a ${formatCents(depositCents(x))} deposit on Toast. Check it gets refunded if they should have it back.',
              style: Theme.of(c).textTheme.bodyMedium?.copyWith(color: c.qsr.chili),
            ),
          ],
          const SizedBox(height: 12),
          TextField(controller: reason, maxLength: 200, decoration: const InputDecoration(labelText: 'Reason (the guest may see this)')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Keep booking')),
          FilledButton(onPressed: () => Navigator.pop(c, reason.text.trim().ifEmpty('Cancelled by the restaurant')), child: const Text('Cancel booking')),
        ],
      ),
    );
  }
}

class _Booking extends StatelessWidget {
  const _Booking({required this.x, required this.canEdit, required this.onTap});
  final Json x;
  final bool canEdit;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final status = '${x['status']}';
    final gone = const {'CANCELLED', 'NO_SHOW', 'FAILED'}.contains(status);
    final dep = depositBadge(x);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: SizedBox(width: 58, child: Text('${x['local_clock'] ?? ''}', style: ts(14, w: w7, c: t.ink))),
        title: Text('${_guest(x)} · ${x['party_size']}', style: ts(14, w: w6, c: gone ? t.muted : t.ink)),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            [
              reservationStatusLabel[status] ?? status,
              if ((x['table_label'] ?? '') != '') 'Table ${x['table_label']}',
              '${x['source'] ?? ''}'.toLowerCase().replaceAll('_', '-'),
              if ((x['occasion'] ?? '') != '') '${x['occasion']}',
              if ((x['special_request'] ?? '') != '') '${x['special_request']}',
            ].join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          if (dep != null || (x['dietary'] ?? '') != '') ...[
            const SizedBox(height: 4),
            Wrap(spacing: 6, runSpacing: 4, children: [
              if (dep != null && !gone) FittedBox(fit: BoxFit.scaleDown, child: QsrBadge(dep.$1, tone: dep.$2)),
              if ((x['dietary'] ?? '') != '') FittedBox(fit: BoxFit.scaleDown, child: QsrBadge('${x['dietary']}', tone: QsrTone.chili, icon: Icons.warning_amber_rounded)),
            ]),
          ],
        ]),
        trailing: canEdit ? const Icon(Icons.more_vert) : null,
        onTap: canEdit ? onTap : null,
      ),
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
