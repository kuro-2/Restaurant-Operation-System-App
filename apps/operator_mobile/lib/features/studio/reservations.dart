// Reservations board for one location and day: app, OpenTable and phone bookings together.
// Staff mark guests arrived, seated, finished or no-show, set tables and cancel; the sheet only
// offers the moves the server allows, and says whether OpenTable was told. A booking with a cover charge is paid on Toast first: until the
// deposit is paid the board shows it as due and will not let anyone seat the party. Guests who
// say they are on the way or running late show it on their row. Shift leads take phone and
// walk-in bookings here (never with a cover charge) and follow up private-event inquiries.
import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../kitchen.dart';
import '../../pcd.dart';
import '../../roles.dart';
import '../../state.dart';
import '../../widgets.dart';

/// The day picked on the board; null = "Today", which the server decides (the store's business
/// day, 4 AM to 4 AM in its timezone), so a tablet after midnight or a phone in another timezone
/// still opens tonight's book.
final _dayProvider = NotifierProvider.autoDispose<_Day, DateTime?>(_Day.new);

class _Day extends Notifier<DateTime?> {
  @override
  DateTime? build() => null;

  void set(DateTime? d) => state = d;
}

/// The day's book. Follows the live tick, so new OpenTable bookings and guest cancellations
/// show up without anyone pulling to refresh.
final reservationsDayProvider = FutureProvider.autoDispose<Json>((ref) {
  ref.watch(liveTickProvider);
  final ctx = ref.watch(storeContextProvider)!;
  final d = ref.watch(_dayProvider);
  return ref.read(opApiProvider).reservations(ctx.storeId, from: d);
});

/// What staff are told after "Sync with OpenTable" (op_sync_opentable `{ok, skipped, queued,
/// message}`), and whether it failed. The server's own sentence wins when it sends one.
({String text, bool failed}) syncResultMessage(Json r) {
  final failed = r['ok'] == false || (r['skipped'] != true && r['queued'] == false);
  final msg = '${r['message'] ?? ''}'.trim();
  if (msg.isNotEmpty) return (text: msg, failed: failed);
  if (r['skipped'] == true) return (text: 'OpenTable is off for this restaurant, so there was nothing to sync.', failed: false);
  if (failed) return (text: 'OpenTable could not be reached. Nothing was synced; try again in a minute.', failed: true);
  if (r['queued'] == true) return (text: 'Asked OpenTable for the latest bookings. New ones show here in a minute.', failed: false);
  return (text: r['ok'] == true ? 'Synced with OpenTable.' : 'Sync requested.', failed: false);
}

/// What staff are told after changing a booking: OpenTable is only mentioned when the server
/// says it was written to (op_update_reservation `sent_to_opentable`).
String reservationUpdateMessage(Json r, {required bool cancelled}) {
  final sent = r['sent_to_opentable'] == true;
  if (cancelled) return sent ? 'Booking cancelled. OpenTable was told.' : 'Booking cancelled.';
  return sent ? 'Updated and sent to OpenTable.' : 'Updated.';
}

/// Staff words for each status (the server's status_label is written for guests).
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

String statusText(Json x) => reservationStatusLabel['${x['status']}'] ?? '${x['status_label'] ?? x['status'] ?? ''}';

const _finished = closedReservation;

String _guest(Json x) => [x['first_name'], x['last_name']].where((e) => (e ?? '') != '').join(' ').ifEmpty('Guest');

class ReservationsBoard extends ConsumerWidget {
  const ReservationsBoard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctx = ref.watch(storeContextProvider)!;
    final day = ref.watch(_dayProvider);
    final t = context.qsr;
    final book = ref.watch(reservationsDayProvider).value;
    final zone = '${book?['timezone'] ?? ''}'.isEmpty ? ctx.timezone : '${book!['timezone']}';
    // The store's business day: the server's answer for "Today", else the same 4 AM rule here.
    final today = (day == null ? DateTime.tryParse('${book?['date'] ?? ''}') : null) ?? storeBusinessDate(zone, ref.watch(nowProvider)());
    final shown = day ?? today;
    final otOn = '${asJson(book?['connection'])['mode'] ?? 'OFF'}' != 'OFF';
    const wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const mo = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return Scaffold(
      appBar: AppBar(title: PcdTitle('Reservations', sub: '${ctx.store['name']}'), actions: [
        if (ctx.can(Perm.eventInquiries))
          IconButton(
            tooltip: 'Event inquiries',
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const EventInquiriesScreen())),
            icon: const Icon(Icons.celebration_outlined),
          ),
        if (ctx.can(Perm.syncOpenTable))
          IconButton(
            tooltip: 'Sync with OpenTable',
            onPressed: () async {
              final r = await act(context, () => ref.read(opApiProvider).syncOpenTable(ctx.storeId));
              if (r != null && context.mounted) snack(context, syncResultMessage(r).text);
              ref.invalidate(reservationsDayProvider);
            },
            icon: const Icon(Icons.sync),
          ),
      ]),
      floatingActionButton: ctx.can(Perm.createReservation)
          ? FloatingActionButton.extended(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => StaffBookingScreen(day: DateTime(shown.year, shown.month, shown.day), timezone: zone, openTableOn: otOn))),
              icon: const Icon(Icons.add),
              label: const Text('New booking'),
            )
          : null,
      body: Column(children: [
        SizedBox(
          height: 64,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            itemCount: 14,
            separatorBuilder: (_, _) => const SizedBox(width: 6),
            itemBuilder: (_, i) {
              final u = DateTime.utc(today.year, today.month, today.day).add(Duration(days: i - 1));
              final d = DateTime(u.year, u.month, u.day);
              return ChoiceChip(
                label: Text(i == 1 ? 'Today' : (i == 2 ? 'Tomorrow' : (i == 0 ? 'Yesterday' : '${wd[d.weekday - 1]} ${mo[d.month - 1]} ${d.day}'))),
                selected: i == 1 ? day == null : d == day,
                // "Today" always asks the server for its current business day.
                onSelected: (_) => ref.read(_dayProvider.notifier).set(i == 1 ? null : d),
              );
            },
          ),
        ),
        Expanded(
          child: asyncBody(ref.watch(reservationsDayProvider), (r) {
            final list = asJsonList(r['reservations']);
            final conn = asJson(r['connection']);
            final due = r['deposits_due'] != null
                ? asInt(r['deposits_due'])
                : list.where((x) => !_finished.contains(x['status']) && depositState(x) == DepositState.waiting).length;
            final hours = coversByHour(list);
            final mode = '${conn['mode'] ?? 'OFF'}'.toLowerCase();
            final refundsPending = asInt(r['refunds_pending']);
            return RefreshIndicator(
              onRefresh: () async => ref.invalidate(reservationsDayProvider),
              child: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 96), children: [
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
                  '${refundsPending > 0 ? ' · $refundsPending deposit refund${refundsPending == 1 ? '' : 's'} pending' : ''}'
                  '${(conn['last_error'] ?? '') != '' ? ' · ${conn['last_error']}' : ''}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 10),
                if (list.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No reservations this day.'))),
                for (final x in list) _Booking(x: x, timezone: zone, canEdit: ctx.can(Perm.updateReservation), onTap: () => _actions(context, ref, x, zone: zone, openTableOn: otOn)),
              ]),
            );
          }, retry: () => ref.invalidate(reservationsDayProvider)),
        ),
      ]),
    );
  }

  Future<void> _actions(BuildContext context, WidgetRef ref, Json x, {required String zone, required bool openTableOn}) async {
    final status = '${x['status']}';
    final blocked = seatingBlocked(x);
    // Only the moves the server allows from this status (FAILED: cancel only; CANCELLED: none).
    final moves = reservationActions(x);
    final statusMoves = [for (final m in moves) if (m != 'CANCELLED') m];
    final canCancel = moves.contains('CANCELLED');
    final canTable = !_finished.contains(status);
    final done = moves.isEmpty && !canTable;
    final dep = depositBadge(x);
    final depJson = asJson(x['deposit']);
    final refund = asJson(depJson['refund']);
    final eta = etaBadge(x, timezone: zone);
    final etaNote = '${asJson(x['eta'])['note'] ?? ''}'.trim();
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
            if (dep != null || eta != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(spacing: 6, runSpacing: 4, children: [
                    if (dep != null) FittedBox(fit: BoxFit.scaleDown, child: QsrBadge(dep.$1, tone: dep.$2)),
                    if (eta != null) FittedBox(fit: BoxFit.scaleDown, child: QsrBadge(eta.$1, tone: eta.$2 ? QsrTone.chili : QsrTone.gold, icon: Icons.directions_walk)),
                  ]),
                ),
              ),
            if (etaNote.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Align(alignment: Alignment.centerLeft, child: Text('Guest says: “$etaNote”', style: Theme.of(c).textTheme.bodyMedium)),
              ),
            if ((depJson['policy'] ?? '') != '')
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Align(alignment: Alignment.centerLeft, child: Text('${depJson['policy']}', style: Theme.of(c).textTheme.bodySmall)),
              ),
            if (refund.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Refund ${formatCents(asInt(refund['amount_cents']))}: ${refund['status'] == 'SUCCEEDED' || refund['status'] == 'NOT_APPLICABLE' ? 'done' : 'waiting on Toast (see Payment issues)'}',
                    style: Theme.of(c).textTheme.bodySmall,
                  ),
                ),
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
                child: Text('This booking is ${statusText(x).toLowerCase()}. Nothing more to do.', style: Theme.of(c).textTheme.bodySmall),
              )
            else ...[
              for (final s in statusMoves)
                ListTile(
                  leading: const Icon(Icons.check),
                  title: Text(reservationStatusLabel[s]!),
                  enabled: !(blocked && tableStatuses.contains(s)),
                  onTap: () => Navigator.pop(c, s),
                ),
              if (canTable)
                ListTile(leading: const Icon(Icons.table_restaurant_outlined), title: const Text('Set table'), onTap: () => Navigator.pop(c, 'TABLE')),
              if (canCancel)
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
      final answer = await _confirmCancel(context, ref, x, openTableOn: openTableOn);
      if (answer == null) return;
      patch = {'status': 'CANCELLED', 'reason': answer.reason, if (answer.keep) 'keep_deposit': true};
    }
    if (!context.mounted) return;
    final r = await act(context, () => ref.read(opApiProvider).updateReservation(x['id'] as String, patch));
    if (r != null && context.mounted) snack(context, reservationUpdateMessage(r, cancelled: pick == 'CANCELLED'));
    ref.invalidate(reservationsDayProvider);
  }

  /// Asks before cancelling and returns the reason (null = keep the booking). A manager may keep
  /// a paid deposit once free cancellation is over; otherwise it is refunded automatically.
  Future<({String reason, bool keep})?> _confirmCancel(BuildContext context, WidgetRef ref, Json x, {required bool openTableOn}) {
    final reason = TextEditingController(text: 'Cancelled by the restaurant');
    final paid = depositState(x) == DepositState.paid;
    final ctx = ref.read(storeContextProvider)!;
    final mayKeep = ctx.can(Perm.keepDeposit) && canKeepDeposit(x, ref.read(nowProvider)());
    var keep = false;
    return showDialog<({String reason, bool keep})>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text('Cancel ${_guest(x)}\'s booking?'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${x['party_size']} people · ${x['local_time'] ?? ''}.${openTableOn ? ' OpenTable is told right away.' : ''}'),
              if (paid) ...[
                const SizedBox(height: 8),
                Text(
                  keep
                      ? 'They paid a ${formatCents(depositCents(x))} deposit on Toast. It will be kept (late cancellation).'
                      : 'They paid a ${formatCents(depositCents(x))} deposit on Toast. Cancelling refunds it to their card; it shows under Payment issues until Toast confirms.',
                  style: Theme.of(c).textTheme.bodyMedium?.copyWith(color: c.qsr.chili),
                ),
                if (mayKeep)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: keep,
                    onChanged: (v) => set(() => keep = v ?? false),
                    title: const Text('Keep the deposit'),
                    subtitle: const Text('Free cancellation is over for this booking.'),
                  ),
              ],
              const SizedBox(height: 12),
              TextField(controller: reason, maxLength: 200, decoration: const InputDecoration(labelText: 'Reason (the guest may see this)')),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Keep booking')),
            FilledButton(
              onPressed: () => Navigator.pop(c, (reason: reason.text.trim().ifEmpty('Cancelled by the restaurant'), keep: keep)),
              child: const Text('Cancel booking'),
            ),
          ],
        ),
      ),
    );
  }
}

class _Booking extends StatelessWidget {
  const _Booking({required this.x, required this.timezone, required this.canEdit, required this.onTap});
  final Json x;
  final String timezone;
  final bool canEdit;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final status = '${x['status']}';
    final gone = const {'CANCELLED', 'NO_SHOW', 'FAILED'}.contains(status);
    final dep = depositBadge(x);
    final eta = gone || _finished.contains(status) || status == 'SEATED' ? null : etaBadge(x, timezone: timezone);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: SizedBox(width: 58, child: Text('${x['local_clock'] ?? ''}', style: ts(14, w: w7, c: t.ink))),
        title: Text('${_guest(x)} · ${x['party_size']}', style: ts(14, w: w6, c: gone ? t.muted : t.ink)),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            [
              statusText(x),
              if ((x['table_label'] ?? '') != '') 'Table ${x['table_label']}',
              '${x['source'] ?? ''}'.toLowerCase().replaceAll('_', '-'),
              if ((x['occasion'] ?? '') != '') '${x['occasion']}',
              if ((x['special_request'] ?? '') != '') '${x['special_request']}',
            ].join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          if (dep != null || eta != null || (x['dietary'] ?? '') != '') ...[
            const SizedBox(height: 4),
            Wrap(spacing: 6, runSpacing: 4, children: [
              if (eta != null) FittedBox(fit: BoxFit.scaleDown, child: QsrBadge(eta.$1, tone: eta.$2 ? QsrTone.chili : QsrTone.gold, icon: Icons.directions_walk)),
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

// ---------------------------------------------------------------------------------------------
// Phone and walk-in bookings (op_create_reservation). Staff bookings never take a cover charge.

/// Times offered for a phone booking: every 15 minutes of the service day, 4 AM to 3:45 AM
/// (the business day cuts off at 4 AM, so a 1 AM table is "tonight"). These are the store's wall
/// clock times; [staffBookingRequest] turns one into the real instant in the store's timezone.
List<DateTime> bookingTimes(DateTime day) => [
      for (var i = 0; i < 96; i++)
        () {
          final w = DateTime.utc(day.year, day.month, day.day, 4).add(Duration(minutes: 15 * i));
          return DateTime(w.year, w.month, w.day, w.hour, w.minute);
        }(),
    ];

/// Builds the op_create_reservation payload, or says what is missing. Pure for tests.
({Json? payload, String? error}) staffBookingRequest({
  required bool walkIn,
  required String name,
  required String phone,
  required String email,
  required String party,
  required DateTime? at,
  required DateTime now,
  String? timezone,
  String table = '',
  String notes = '',
  String? key,
}) {
  final n = name.trim();
  if (n.isEmpty) return (payload: null, error: 'Enter the guest\'s name.');
  var digits = phone.replaceAll(RegExp(r'\D'), '');
  if (digits.length == 11 && digits.startsWith('1')) digits = digits.substring(1);
  // a walk-in may leave no number; a phone booking needs one OpenTable can call
  if ((digits.isNotEmpty || !walkIn) && digits.length != 10) return (payload: null, error: 'Enter a 10-digit phone number.');
  final e = email.trim();
  if (e.isNotEmpty && !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(e)) return (payload: null, error: 'That email does not look right.');
  final size = int.tryParse(party.trim());
  if (size == null || size < 1 || size > 50) return (payload: null, error: 'Party size is 1 to 50.');
  // [at] is the store's wall clock (7:00 PM at the restaurant), never the phone's.
  final start = walkIn ? now : (at == null ? null : storeWallToUtc(timezone, at));
  if (start == null) return (payload: null, error: 'Pick a time.');
  if (!walkIn && start.isBefore(now.subtract(const Duration(minutes: 15)))) return (payload: null, error: 'That time has passed. Pick a later one.');
  return (
    payload: {
      'name': n,
      if (digits.isNotEmpty) 'phone': digits,
      if (e.isNotEmpty) 'email': e,
      'party_size': size,
      'start_at': start.toUtc().toIso8601String(),
      'source': walkIn ? 'WALK_IN' : 'PHONE',
      if (notes.trim().isNotEmpty) 'notes': notes.trim(),
      if (table.trim().isNotEmpty) 'table_label': table.trim(),
      'idempotency_key': ?key,
    },
    error: null,
  );
}

/// What staff are told after a phone / walk-in booking, from the reservation the server returned.
String staffBookingDone(Json r, {required bool walkIn}) {
  final status = '${r['status'] ?? ''}';
  if (status == 'FAILED') return 'OpenTable could not book it: ${r['failure_reason'] ?? 'no answer'}. Call the guest.';
  final base = walkIn ? 'Walk-in seated.' : (status == 'REQUESTED' ? 'Sent to OpenTable. It shows as booked once OpenTable confirms.' : 'Booked.');
  final waived = r['cover_kind'] == 'WAIVED_BY_STAFF' || asJson(r['deposit'])['kind'] == 'WAIVED_BY_STAFF';
  return waived ? '$base No deposit taken (staff booking).' : base;
}

class StaffBookingScreen extends ConsumerStatefulWidget {
  const StaffBookingScreen({super.key, required this.day, this.timezone, this.openTableOn = true});

  /// The business day being booked (the store's date).
  final DateTime day;

  /// The store's timezone: the picked time is the restaurant's clock.
  final String? timezone;

  /// OpenTable is connected (staff are only told it is sent there when it is).
  final bool openTableOn;
  @override
  ConsumerState<StaffBookingScreen> createState() => _StaffBookingScreenState();
}

class _StaffBookingScreenState extends ConsumerState<StaffBookingScreen> {
  bool walkIn = false;
  final name = TextEditingController(), phone = TextEditingController(), email = TextEditingController();
  final party = TextEditingController(text: '2'), table = TextEditingController(), notes = TextEditingController();
  DateTime? at;
  String? error;
  bool busy = false;

  /// One key per form, so a double tap or a retry after a dropped connection books once.
  final key = 'staff-${const Uuid().v4()}';

  @override
  void initState() {
    super.initState();
    final d = widget.day;
    at = DateTime(d.year, d.month, d.day, 19);
  }

  @override
  void dispose() {
    for (final c in [name, phone, email, party, table, notes]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final ctx = ref.read(storeContextProvider)!;
    final req = staffBookingRequest(
      walkIn: walkIn,
      name: name.text,
      phone: phone.text,
      email: email.text,
      party: party.text,
      at: at,
      now: ref.read(nowProvider)(),
      timezone: widget.timezone ?? ctx.timezone,
      table: table.text,
      notes: notes.text,
      key: key,
    );
    setState(() => error = req.error);
    if (req.payload == null) return;
    setState(() => busy = true);
    final r = await act(context, () => ref.read(opApiProvider).createReservation(ctx.storeId, req.payload!));
    if (!mounted) return;
    setState(() => busy = false);
    if (r == null) return;
    ref.invalidate(reservationsDayProvider);
    snack(context, staffBookingDone(r, walkIn: walkIn));
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final times = bookingTimes(widget.day);
    return Scaffold(
      appBar: AppBar(title: const PcdTitle('New booking', sub: 'Phone or walk-in')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 40), children: [
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('Phone booking'), icon: Icon(Icons.phone_outlined)),
                ButtonSegment(value: true, label: Text('Walk-in'), icon: Icon(Icons.directions_walk)),
              ],
              selected: {walkIn},
              onSelectionChanged: (v) => setState(() => walkIn = v.first),
            ),
            const SizedBox(height: 6),
            Text(
              widget.openTableOn
                  ? (walkIn ? 'Seated now. Sent to OpenTable so the floor plan stays right.' : 'Booked on OpenTable like any other table. Staff bookings never take a deposit.')
                  : (walkIn ? 'Seated now.' : 'Booked in this app. Staff bookings never take a deposit.'),
              style: tt.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(key: const ValueKey('bk-name'), controller: name, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Guest name')),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('bk-phone'),
              controller: phone,
              keyboardType: TextInputType.phone,
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9 ()+\-]'))],
              decoration: InputDecoration(labelText: walkIn ? 'Phone (optional)' : 'Phone'),
            ),
            const SizedBox(height: 12),
            TextField(key: const ValueKey('bk-email'), controller: email, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'Email (optional)')),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('bk-party'),
              controller: party,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(labelText: 'Party size'),
            ),
            if (!walkIn) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<DateTime>(
                key: const ValueKey('bk-time'),
                initialValue: at,
                isExpanded: true,
                decoration: InputDecoration(labelText: 'Time', helperText: 'Restaurant time (${widget.timezone ?? ref.read(storeContextProvider)!.timezone})'),
                items: [
                  for (final d in times)
                    DropdownMenuItem(value: d, child: Text('${clock(d)}${d.day != widget.day.day ? ' (after midnight)' : ''}')),
                ],
                onChanged: (v) => setState(() => at = v),
              ),
            ],
            const SizedBox(height: 12),
            TextField(key: const ValueKey('bk-table'), controller: table, decoration: const InputDecoration(labelText: 'Table (optional)')),
            const SizedBox(height: 12),
            TextField(key: const ValueKey('bk-notes'), controller: notes, maxLines: 3, minLines: 1, decoration: const InputDecoration(labelText: 'Notes (allergies, occasion)')),
            if (error != null) ...[
              const SizedBox(height: 10),
              Text(error!, style: tt.bodyMedium?.copyWith(color: context.qsr.chili)),
            ],
            const SizedBox(height: 16),
            FilledButton(onPressed: busy ? null : _save, child: Text(walkIn ? 'Seat walk-in' : 'Book table')),
          ]),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Private-event inquiries (op_event_inquiries / op_update_event_inquiry).

const inquiryStatusLabel = {'NEW': 'New', 'CONTACTED': 'Contacted', 'BOOKED': 'Booked', 'CLOSED': 'Closed'};

final _inquiryFilterProvider = NotifierProvider.autoDispose<_InquiryFilter, ({String? status, bool thisStore})>(_InquiryFilter.new);

class _InquiryFilter extends Notifier<({String? status, bool thisStore})> {
  @override
  ({String? status, bool thisStore}) build() => (status: 'NEW', thisStore: true);
  void status(String? s) => state = (status: s, thisStore: state.thisStore);
  void thisStore(bool v) => state = (status: state.status, thisStore: v);
}

final eventInquiriesProvider = FutureProvider.autoDispose<List<Json>>((ref) {
  ref.watch(liveTickProvider);
  final ctx = ref.watch(storeContextProvider)!;
  final f = ref.watch(_inquiryFilterProvider);
  return ref.read(opApiProvider).eventInquiries(ctx.brandId, storeId: f.thisStore ? ctx.storeId : null, status: f.status);
});

class EventInquiriesScreen extends ConsumerWidget {
  const EventInquiriesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctx = ref.watch(storeContextProvider)!;
    final f = ref.watch(_inquiryFilterProvider);
    final tt = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        title: PcdTitle('Event inquiries', sub: f.thisStore ? '${ctx.store['name']}' : ctx.brandName),
        actions: [IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(eventInquiriesProvider), icon: const Icon(Icons.refresh))],
      ),
      body: Column(children: [
        SizedBox(
          height: 56,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8), children: [
            for (final s in [null, ...inquiryStatusLabel.keys])
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(s == null ? 'All' : inquiryStatusLabel[s]!),
                  selected: f.status == s,
                  onSelected: (_) => ref.read(_inquiryFilterProvider.notifier).status(s),
                ),
              ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Only this restaurant'),
            subtitle: const Text('Off shows inquiries for every restaurant, including ones with no restaurant picked.'),
            value: f.thisStore,
            onChanged: (v) => ref.read(_inquiryFilterProvider.notifier).thisStore(v),
          ),
        ),
        Expanded(
          child: asyncBody(ref.watch(eventInquiriesProvider), (list) {
            if (list.isEmpty) return Center(child: Text('No inquiries here.', style: tt.bodyMedium));
            return RefreshIndicator(
              onRefresh: () => ref.refresh(eventInquiriesProvider.future),
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
                itemCount: list.length,
                itemBuilder: (_, i) => _Inquiry(q: list[i]),
              ),
            );
          }, retry: () => ref.invalidate(eventInquiriesProvider)),
        ),
      ]),
    );
  }
}

class _Inquiry extends ConsumerWidget {
  const _Inquiry({required this.q});
  final Json q;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    final status = '${q['status'] ?? 'NEW'}';
    String v(String k) => '${q[k] ?? ''}'.trim();
    final when = [
      if (v('date').isNotEmpty) v('date') else 'Date open',
      if (v('time_of_day').isNotEmpty) v('time_of_day'),
      if (v('guests_text').isNotEmpty) v('guests_text') else if (v('guests').isNotEmpty) '${v('guests')} guests',
    ].join(' · ');
    final contact = [
      if (v('phone').isNotEmpty) v('phone'),
      if (v('email').isNotEmpty) v('email'),
      if (v('reach_by').isNotEmpty) 'prefers ${v('reach_by').toLowerCase()}',
    ].join(' · ');
    // staff_notes: [{at, by, from, to, note}] — the latest one with words in it
    final notes = q['staff_notes'] is List ? asJsonList(q['staff_notes']).where((n) => '${n['note'] ?? ''}'.trim().isNotEmpty).toList() : const <Json>[];
    final staffNote = notes.isEmpty ? '' : '${notes.last['note']}${(notes.last['by'] ?? '') != '' ? ' (${notes.last['by']})' : ''}';
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('${v('occasion').isEmpty ? 'Private event' : v('occasion')} · ${v('name').isEmpty ? 'Guest' : v('name')}', style: tt.titleSmall)),
            QsrBadge(inquiryStatusLabel[status] ?? status, tone: status == 'NEW' ? QsrTone.chili : (status == 'BOOKED' ? QsrTone.success : QsrTone.neutral)),
          ]),
          const SizedBox(height: 2),
          Text(
            '${v('reference').isEmpty ? '' : '${v('reference')} · '}$when${v('venue').isEmpty ? '' : ' · ${v('venue')}'}${v('store_name').isEmpty ? '' : ' · ${v('store_name')}'}',
            style: tt.bodySmall,
          ),
          if (contact.isNotEmpty) SelectableText(contact, style: tt.bodyMedium),
          if (v('notes').isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text('“${v('notes')}”')),
          if (staffNote.isNotEmpty) Text('Note: $staffNote', style: tt.bodySmall),
          Text('Sent ${ago(asDate(q['created_at']))}', style: tt.bodySmall),
          Wrap(spacing: 4, children: [
            for (final s in const ['CONTACTED', 'BOOKED', 'CLOSED'])
              if (s != status) TextButton(onPressed: () => _move(context, ref, s), child: Text(switch (s) { 'CONTACTED' => 'Contacted', 'BOOKED' => 'Booked', _ => 'Close' })),
          ]),
        ]),
      ),
    );
  }

  Future<void> _move(BuildContext context, WidgetRef ref, String status) async {
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Mark as ${inquiryStatusLabel[status]!.toLowerCase()}?'),
        content: TextField(key: const ValueKey('inq-note'), controller: note, maxLength: 500, maxLines: 3, minLines: 1, decoration: const InputDecoration(labelText: 'Note for the team (optional)')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
        ],
      ),
    );
    final text = note.text.trim();
    if (ok != true || !context.mounted) return;
    await act(context, () => ref.read(opApiProvider).updateEventInquiry('${q['id']}', status, note: text.isEmpty ? null : text), done: 'Inquiry updated.');
    ref.invalidate(eventInquiriesProvider);
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
