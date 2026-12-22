// Reserve (Reserve.dc.html): your upcoming tables and RSVPs, the restaurant list with
// filters, the events tab, the booking form with the concierge, the confirmation, and
// My Reservations (MyReservations.dc.html). Includes the add-to-calendar and manage sheets.
//
// Booking follows PCD's cover rule (see data.dart): a booking with a cover is paid on Toast's
// hosted page first and only then booked on OpenTable; without a cover it goes straight to
// OpenTable. "You're booked" is shown only once OpenTable has confirmed.
import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:typed_data' show Uint8List;

import 'package:api_contracts/api_contracts.dart' show Json, QsrApiException, asJson;
import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../checkout.dart';
import '../data.dart';
import '../live.dart';
import '../state.dart';
import '../ui.dart';

// ---------- Booking a table (shared by Reserve, the Concierge and The Cut. Socials) ----------

/// How long to wait for OpenTable to confirm a request before showing "Request sent".
Duration requestedWait = const Duration(seconds: 20);
Duration requestedPoll = const Duration(seconds: 3);

class TableBooking {
  const TableBooking(this.state, this.reservation, {this.message, this.paid = false, this.replayEnded = false});
  final BookingState state;
  final Json reservation;
  final String? message;

  /// Toast confirmed the cover for this booking.
  final bool paid;

  /// The idempotency key belonged to an attempt that already ended (declined, failed): use a new key.
  final bool replayEnded;

  bool get ok => state == BookingState.booked || state == BookingState.requested;
}

Future<Json> _reread(WidgetRef ref, Json r) async {
  final l = ref.read(liveProvider);
  final fresh = await api.reservation('${r['id']}', guestToken: l.guestTokenFor('${r['id']}'));
  return fresh.isEmpty ? r : fresh;
}

/// Books a table the PCD way. With a cover: Toast hosted checkout first, OpenTable after Toast
/// confirms. Without: straight to OpenTable. Waits a little for OpenTable when it answers later.
Future<TableBooking> bookTable(BuildContext context, WidgetRef ref, Json payload, {required String title}) async {
  final live = ref.read(liveProvider.notifier);
  var res = await live.book(payload);
  var st = bookingState(res);
  if (res['idempotent_replay'] == true && !const {BookingState.booked, BookingState.requested, BookingState.payment}.contains(st)) {
    return TableBooking(st, res, replayEnded: true);
  }
  var paid = false;
  if (st == BookingState.payment) {
    final co = res['checkout'] is Map ? asJson(res['checkout']) : null;
    if (co == null) return TableBooking(BookingState.failed, res, message: 'We couldn\'t open the payment page. Nothing was charged. Please try again.');
    if (!context.mounted) return TableBooking(st, res);
    final pay = await runToastCheckout(context, co, title: title);
    paid = pay?['status'] == 'PAID';
    try {
      res = await _reread(ref, res);
    } catch (_) {}
    st = bookingState(res);
    if (!paid && st == BookingState.payment) {
      // closed before paying: the table stays held until the payment page times out
      final ended = const {'FAILED', 'CANCELLED', 'EXPIRED'}.contains(pay?['status']);
      if (!ended) {
        await live.refresh(quiet: true);
        return TableBooking(st, res);
      }
      return TableBooking(BookingState.notPaid, res);
    }
  }
  final until = DateTime.now().add(requestedWait);
  while ((st == BookingState.requested || (paid && st == BookingState.payment)) && DateTime.now().isBefore(until)) {
    await Future<void>.delayed(requestedPoll);
    try {
      res = await _reread(ref, res);
    } catch (_) {}
    st = bookingState(res);
  }
  if (paid && st == BookingState.payment) st = BookingState.requested; // Toast took it; the booking is on its way
  await live.refresh(quiet: true);
  return TableBooking(st, res, paid: paid, message: (res['failure_reason'] as String?)?.trim().isNotEmpty == true ? res['failure_reason'] as String : null);
}

/// What to tell the guest when a booking didn't go through.
String bookingProblem(TableBooking b) => switch (b.state) {
      BookingState.payment => 'Your table is held for a few minutes. Finish paying the deposit from your booking in Reserve, or it will be released.',
      BookingState.notPaid => 'The deposit wasn\'t paid, so the table wasn\'t booked.',
      BookingState.failed => '${b.message ?? 'OpenTable couldn\'t book that time. Please pick another.'}${b.paid ? ' Your deposit is refunded automatically.' : ''}',
      _ => 'That booking didn\'t go through. Please try again.',
    };

// ---------- Upcoming items shared by Reserve and My Reservations ----------

class Upcoming {
  Upcoming({required this.kind, required this.name, required this.line, required this.tag, required this.img, this.where, this.rsvp = false, this.id, this.start, this.res});
  final String kind, name, line, tag, img;
  final String? where;
  final bool rsvp;

  /// The reservation (OpenTable-synced) this card shows.
  final String? id;
  final DateTime? start;
  final Json? res;
}

String venueImg(String? storeId) => venues().where((v) => v.storeId == storeId).firstOrNull?.img ?? A.cutBg;

List<Upcoming> upcoming(PcdState s, Live l) => [
      for (final r in l.upcomingReservations)
        if (cutSocials.owns(r))
          Upcoming(
            kind: 'Members Only',
            name: cutSocials.title,
            where: cutSocials.where,
            line: '${r['local_time']} · ${asPartySize(r) > 1 ? 'You + ${asPartySize(r) - 1} guest' : 'Just you'}',
            tag: r['status'] == 'PENDING_PAYMENT' ? 'Ticket due' : (r['status'] == 'REQUESTED' ? 'Requested' : 'Going'),
            img: cutSocials.img,
            rsvp: true,
            id: r['id'] as String?,
            start: reservationStart(r),
            res: r,
          )
        else
          Upcoming(
            kind: (r['source'] as String?) == 'OPENTABLE' ? 'Table · OpenTable' : 'Table',
            name: '${r['store_name']}',
            line: '${r['local_time']} · ${r['party_size']} ${r['party_size'] == 1 ? 'guest' : 'guests'}${r['table_label'] != null ? ' · ${r['table_label']}' : ''}',
            tag: reservationStatusLabel(r),
            img: venueImg(r['store_id'] as String?),
            where: '${r['store_name']}',
            id: r['id'] as String?,
            start: reservationStart(r),
            res: r,
          ),
    ];

String _phoneOf(Map<String, Json> dir, String? storeId) => '${dir[storeId]?['phone'] ?? ''}';
String _addressOf(Map<String, Json> dir, String? storeId, String fallback) {
  final a = '${dir[storeId]?['address'] ?? ''}';
  return a.isEmpty ? fallback : '$fallback, $a';
}

Future<void> _openMaps(String q) => launchUrl(Uri.parse('https://www.google.com/maps/search/?api=1&query=${Uri.encodeComponent(q)}'), mode: LaunchMode.externalApplication);

/// The phone's own share sheet (share_plus). Tests swap it.
Future<void> Function(ShareParams p) pcdShare = (p) => SharePlus.instance.share(p);

/// Phones get the system share sheet (and calendar files); the web app uses links.
bool get nativeShare => !kIsWeb;

/// Share a booking: the phone's share sheet, a text, an email or a copy. Nothing is sent without
/// the guest pressing send.
Future<void> shareSheet(BuildContext context, String text, {String subject = 'Dinner plans'}) => pcdSheet<void>(
      context,
      (c) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const DotTitle('Share your table', size: 22, h: 1.25),
        const SizedBox(height: 10),
        Panel(r: 14, pad: const EdgeInsets.all(14), child: Tx(text, size: 13, c: C.soft, h: 1.5)),
        const SizedBox(height: 14),
        if (nativeShare) ...[
          Pill('Share', onTap: () async {
            Navigator.pop(c);
            try {
              await pcdShare(ShareParams(text: text, subject: subject));
            } catch (_) {
              if (context.mounted) toast(context, 'Couldn\'t open sharing. Try Copy Details.');
            }
          }),
          const SizedBox(height: 10),
        ],
        Pill('Text Message', outline: nativeShare, onTap: () {
          Navigator.pop(c);
          final sep = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS ? '&' : '?';
          launchUrl(Uri.parse('sms:${sep}body=${Uri.encodeComponent(text)}'));
        }),
        const SizedBox(height: 10),
        Pill('Email', outline: true, onTap: () {
          Navigator.pop(c);
          launchUrl(Uri.parse('mailto:?subject=${Uri.encodeComponent(subject)}&body=${Uri.encodeComponent(text)}'));
        }),
        const SizedBox(height: 10),
        Pill('Copy Details', outline: true, onTap: () async {
          await Clipboard.setData(ClipboardData(text: text));
          if (c.mounted) Navigator.pop(c);
          if (context.mounted) toast(context, 'Copied. Paste it anywhere.');
        }),
      ]),
    );

class BookingCard extends ConsumerStatefulWidget {
  const BookingCard(this.it, {super.key, this.onChange});
  final Upcoming it;

  /// Opens the booking form to change this reservation (defaults to Reserve's change view).
  final void Function(Json r)? onChange;
  @override
  ConsumerState<BookingCard> createState() => _BookingCardState();
}

class _BookingCardState extends ConsumerState<BookingCard> {
  bool confirming = false, busy = false;

  Json? get res => widget.it.res;

  Future<void> _cancel() async {
    final it = widget.it;
    if (it.id == null) return;
    setState(() => busy = true);
    try {
      final out = await ref.read(liveProvider.notifier).cancelReservation(it.id!);
      final money = '${out['message'] ?? ''}'.trim();
      final base = it.rsvp ? 'Your spot is released. Thank you for letting us know.' : 'Cancelled. OpenTable has been updated.';
      // what happens to a deposit (refunded, on its way, kept under the policy) comes from the server
      if (mounted) toast(context, money.isEmpty ? base : '$base $money');
    } catch (e) {
      if (mounted) toast(context, QsrApiException.from(e).friendly);
    }
    if (mounted) {
      setState(() {
        confirming = false;
        busy = false;
      });
    }
  }

  Future<void> _payDeposit() async {
    final r = res;
    final co = r == null ? null : openCheckout(r);
    if (r == null || co == null) return;
    final cs = await runToastCheckout(context, co, title: '${reservationCover(r).name} · ${r['store_name']} · ${r['local_time']}');
    await ref.read(liveProvider.notifier).refresh(quiet: true);
    if (!mounted) return;
    toast(context, switch (payOutcome(cs)) {
      PayOutcome.paid => 'Deposit paid. We\'re booking your table on OpenTable now.',
      PayOutcome.notPaid => '${cs?['message'] ?? 'The deposit wasn\'t paid, so the table was let go. Nothing was charged.'}',
      PayOutcome.unsure => '${cs?['still_open'] == true && cs?['message'] != null ? cs!['message'] : 'The deposit wasn\'t paid yet. Your table is held for a few more minutes.'}',
    });
  }

  void _calendar() {
    final it = widget.it;
    final dir = ref.read(storeDirectoryProvider).value ?? const {};
    calendarSheet(context, it.name, it.line, _addressOf(dir, res?['store_id'] as String?, it.where ?? it.name), start: it.start, uid: it.id);
  }

  String _share() {
    final r = res ?? const {};
    final dir = ref.read(storeDirectoryProvider).value ?? const {};
    return shareText(
      name: widget.it.rsvp ? '${widget.it.name} at ${r['store_name'] ?? cutSocials.storeName}' : widget.it.name,
      when: '${r['local_time'] ?? widget.it.line}',
      party: asPartySize(r),
      address: _addressOf(dir, r['store_id'] as String?, '${r['store_name'] ?? ''}'),
      confirmation: r['confirmation'] as String?,
    );
  }

  Future<void> _late(String phone) async {
    final r = res;
    if (r == null) return;
    String? note;
    var sending = false;
    await pcdSheet<void>(
      context,
      (c) => StatefulBuilder(
        builder: (c, set) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const DotTitle('Running late', size: 22, h: 1.25),
          const SizedBox(height: 6),
          Tx('Let ${r['store_name']} know so they can hold your table.', size: 13, c: C.dim, h: 1.45),
          const SizedBox(height: 14),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final (label, mins) in const [('On my way', 0), ('10 min', 10), ('15 min', 15), ('30 min', 30)])
              Chip2(label, on: false, h: 44, size: 13, pad: 16, onTap: sending
                  ? null
                  : () async {
                      set(() => sending = true);
                      try {
                        await ref.read(liveProvider.notifier).sendEta('${r['id']}', mins);
                        if (c.mounted) Navigator.pop(c);
                        if (mounted) toast(context, mins == 0 ? 'Thanks. ${r['store_name']} knows you\'re on your way.' : 'Thanks. ${r['store_name']} knows you\'re about $mins minutes away.');
                      } catch (x) {
                        // nothing reached the restaurant: say so, with the reason, and offer the call
                        final why = QsrApiException.from(x).friendly;
                        set(() {
                          sending = false;
                          note = '$why ${phone.isEmpty ? 'Please give the restaurant a quick call.' : 'Give ${r['store_name']} a quick call instead.'}';
                        });
                      }
                    }),
          ]),
          if (note != null) Padding(padding: const EdgeInsets.only(top: 12), child: Semantics(liveRegion: true, child: Tx(note!, size: 13, c: C.soft, h: 1.45))),
          if (phone.isNotEmpty) ...[
            const SizedBox(height: 14),
            Pill('Call ${r['store_name']}', outline: note == null, onTap: () => launchTel(phone)),
          ],
        ]),
      ),
    );
  }

  Future<void> _manage() async {
    final r = res;
    if (r == null) return;
    final dir = ref.read(storeDirectoryProvider).value ?? const {};
    final phone = _phoneOf(dir, r['store_id'] as String?);
    final cover = reservationCover(r);
    Widget row(String label, VoidCallback onTap, {Color c = C.ink, String? sub}) => Tap(
          onTap: onTap,
          label: label,
          child: Container(
            constraints: const BoxConstraints(minHeight: 52),
            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
            child: Row(children: [
              Expanded(
                child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Tx(label, size: 15, w: w5, c: c),
                  if (sub != null) Tx(sub, size: 12, c: C.dim, h: 1.4),
                ]),
              ),
              Tx('›', size: 15, c: c == C.ink ? C.dim : c),
            ]),
          ),
        );
    await pcdSheet<void>(
      context,
      (c) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        DotTitle(widget.it.name, size: 22, h: 1.25),
        const SizedBox(height: 4),
        Tx(widget.it.line, size: 13, c: C.dim),
        if (r['confirmation'] != null) Tx('OpenTable confirmation ${r['confirmation']}', size: 12, c: C.dim),
        if (cover.any) ...[
          const SizedBox(height: 10),
          Panel(r: 14, pad: const EdgeInsets.all(12), child: Tx(depositLine(r, cents), size: 12, c: C.soft, h: 1.45)),
        ],
        const SizedBox(height: 10),
        if (canChangeReservation(r))
          row('Change time or party', () {
            Navigator.pop(c);
            final f = widget.onChange;
            f != null ? f(r) : context.go('/reserve?view=change:${r['id']}');
          }, sub: 'Your table stays booked until the new one is confirmed.')
        else if (canCancelReservation(r) && cover.any && depositStatus(r) == 'PAID' && phone.isNotEmpty)
          row('Change time or party', () => launchTel(phone), sub: 'Call ${r['store_name']} so your deposit carries over.'),
        if (canSendEta(r))
          row('Running late or on your way', sub: etaLine(r).isEmpty ? null : etaLine(r), () {
            Navigator.pop(c);
            _late(phone);
          }),
        row('Share with your party', () {
          Navigator.pop(c);
          shareSheet(context, _share());
        }),
        row('Directions', () => _openMaps(_addressOf(dir, r['store_id'] as String?, '${r['store_name']} Michigan'))),
        if (phone.isNotEmpty) row('Call ${r['store_name']}', () => launchTel(phone)),
        if (canCancelReservation(r))
          row(widget.it.rsvp ? 'Release my spot' : 'Cancel booking', () {
            Navigator.pop(c);
            setState(() => confirming = true);
          }, c: C.red),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final it = widget.it;
    final r = res;
    ref.watch(storeDirectoryProvider); // phone numbers and addresses for Manage, ready before it opens
    final cover = r == null ? Cover.none : reservationCover(r);
    final co = r == null ? null : openCheckout(r);
    Widget small(String label, VoidCallback? onTap, {bool solid = false, Widget? icon}) => Expanded(
          child: Tap(
            onTap: onTap,
            label: label,
            child: Container(
              height: 44,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: solid ? C.ink : Colors.transparent, borderRadius: BorderRadius.circular(999), border: solid ? null : Border.all(color: C.border)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (icon != null) ...[icon, const SizedBox(width: 8)],
                Flexible(child: Tx(label, size: 12, w: solid ? w7 : w6, ls: 1, upper: true, c: solid ? C.bg : C.ink, max: 1)),
              ]),
            ),
          ),
        );
    final cancelable = r != null && canCancelReservation(r);
    String deposit() {
      final exp = DateTime.tryParse('${r?['hold_expires_at'] ?? co?['expires_at'] ?? ''}')?.toLocal();
      final left = exp?.difference(DateTime.now()).inMinutes;
      return '${cover.name} ${cents(cover.totalCents)} due${left != null && left >= 0 ? ' · held ${left < 1 ? 'for under a minute' : 'for $left more min'}' : ''}. Your table is booked on OpenTable once Toast confirms it.';
    }

    final eta = r == null ? '' : etaLine(r);

    return Panel(
      pad: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Tap(
          onTap: it.rsvp ? () => context.push('/social') : null,
          child: Row(children: [
            Pic(it.img, w: 60, h: 60, r: 12),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Tx(it.kind, size: 11, w: w7, ls: 2, upper: true, c: it.rsvp ? C.red : C.dim),
                Tx(it.name, size: 15, w: w6),
                Tx(it.line, size: 12, c: C.dim),
              ]),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(color: C.ink, borderRadius: BorderRadius.circular(999)),
              child: Tx(it.tag, size: 10, w: w7, ls: 1, upper: true, c: C.bg),
            ),
          ]),
        ),
        if (co != null) Padding(padding: const EdgeInsets.only(top: 10), child: Tx(deposit(), size: 12, c: C.soft, h: 1.45))
        else if (cover.any && r != null && depositStatus(r) != 'DUE')
          Padding(padding: const EdgeInsets.only(top: 10), child: Tx(depositLine(r, cents), size: 12, c: C.dim, h: 1.45)),
        if (eta.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Tx(eta, size: 12, c: C.dim, h: 1.45)),
        const SizedBox(height: 10),
        AnimatedSize(
          duration: const Duration(milliseconds: 180),
          child: confirming
              ? Container(
                  padding: const EdgeInsets.only(top: 10),
                  decoration: const BoxDecoration(border: Border(top: BorderSide(color: C.border))),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Tx(it.rsvp ? 'Release your spot at ${it.name}?' : 'Cancel your table at ${it.name}?', size: 13, c: C.soft),
                    if (cover.any && r != null && depositStatus(r) == 'PAID')
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Tx(cover.policy.isNotEmpty ? cover.policy : 'Your ${cover.name.toLowerCase()} is handled under the restaurant\'s cancellation policy.', size: 12, c: C.dim, h: 1.45),
                      ),
                    const SizedBox(height: 8),
                    Row(children: [
                      small('Keep It', () => setState(() => confirming = false)),
                      const SizedBox(width: 8),
                      small(busy ? 'Cancelling…' : 'Yes, Cancel', busy ? null : _cancel, solid: true),
                    ]),
                  ]),
                )
              : Row(children: [
                  if (co != null) ...[
                    small('Pay Deposit', _payDeposit, solid: true),
                    const SizedBox(width: 8),
                    if (cancelable) small('Cancel', () => setState(() => confirming = true)),
                  ] else ...[
                    small('Add to Calendar', _calendar, icon: const Ic(Ic.calendar, size: 15)),
                    const SizedBox(width: 8),
                    if (r != null) small('Manage', _manage) else if (cancelable) small('Cancel', () => setState(() => confirming = true)),
                  ],
                ]),
        ),
      ]),
    );
  }
}

// ---------- Add to calendar ----------

({DateTime start, DateTime end}) _when(String line) {
  const months = {'Jan': 1, 'Feb': 2, 'Mar': 3, 'Apr': 4, 'May': 5, 'Jun': 6, 'Jul': 7, 'Aug': 8, 'Sep': 9, 'Oct': 10, 'Nov': 11, 'Dec': 12};
  final parts = line.split(' · ');
  final dpart = parts.first;
  final tpart = parts.length > 1 ? parts[1] : '8:00 PM';
  final now = DateTime.now();
  var d = DateTime(now.year, now.month, now.day);
  final mm = RegExp(r'([A-Z][a-z]{2}) (\d{1,2})').firstMatch(dpart);
  if (mm != null && months[mm.group(1)] != null) {
    d = DateTime(now.year, months[mm.group(1)]!, int.parse(mm.group(2)!));
    if (d.isBefore(DateTime(now.year, now.month, now.day))) d = DateTime(d.year + 1, d.month, d.day);
  } else if (dpart.contains('Tomorrow')) {
    d = d.add(const Duration(days: 1));
  }
  final tm = RegExp(r'(\d{1,2}):(\d{2})\s*(AM|PM)', caseSensitive: false).firstMatch(tpart);
  var h = tm == null ? 20 : int.parse(tm.group(1)!) % 12;
  if (tm != null && tm.group(3)!.toUpperCase() == 'PM') h += 12;
  final start = DateTime(d.year, d.month, d.day, h, tm == null ? 0 : int.parse(tm.group(2)!));
  return (start: start, end: start.add(const Duration(hours: 2)));
}

String _gcal(DateTime x) => icsUtc(x);

/// The calendar links for one booking. Times are UTC, so they land right in any time zone.
/// The web app hands the .ics file over as a link; phones share it as a file (see [calendarSheet]).
List<(String, String)> calendarLinks(String name, String line, String where, {DateTime? start, String? uid, bool withIcs = kIsWeb}) {
  final w = start == null ? _when(line) : (start: start, end: start.add(const Duration(hours: 2)));
  final e = Uri.encodeComponent;
  final det = '$line · Booked in the Prime Concepts Detroit app';
  final s = _gcal(w.start), f = _gcal(w.end);
  String iso(DateTime x) => x.toUtc().toIso8601String().split('.').first;
  return [
    if (withIcs)
      ('Apple Calendar', Uri.dataFromString(reservationIcs(uid: uid ?? '${w.start.millisecondsSinceEpoch}', title: name, where: where, details: det, start: w.start, length: w.end.difference(w.start)), mimeType: 'text/calendar').toString()),
    ('Google Calendar', 'https://calendar.google.com/calendar/render?action=TEMPLATE&text=${e(name)}&dates=$s/$f&location=${e(where)}&details=${e(det)}'),
    ('Outlook', 'https://outlook.live.com/calendar/0/deeplink/compose?subject=${e(name)}&startdt=${e('${iso(w.start)}Z')}&enddt=${e('${iso(w.end)}Z')}&location=${e(where)}&body=${e(det)}'),
    ('Outlook for Work', 'https://outlook.office.com/calendar/0/deeplink/compose?subject=${e(name)}&startdt=${e('${iso(w.start)}Z')}&enddt=${e('${iso(w.end)}Z')}&location=${e(where)}&body=${e(det)}'),
    ('Yahoo Calendar', 'https://calendar.yahoo.com/?v=60&title=${e(name)}&st=$s&et=$f&in_loc=${e(where)}&desc=${e(det)}'),
  ];
}

/// The booking as a calendar file, ready for the phone's share sheet (Calendar, Outlook, Files…).
ShareParams icsShare(String name, String line, String where, {DateTime? start, String? uid}) {
  final w = start == null ? _when(line) : (start: start, end: start.add(const Duration(hours: 2)));
  final ics = reservationIcs(uid: uid ?? '${w.start.millisecondsSinceEpoch}', title: name, where: where, details: '$line · Booked in the Prime Concepts Detroit app', start: w.start, length: w.end.difference(w.start));
  final file = 'reservation-${(uid ?? '${w.start.millisecondsSinceEpoch}').replaceAll(RegExp(r'[^A-Za-z0-9-]'), '')}.ics';
  return ShareParams(
    files: [XFile.fromData(Uint8List.fromList(utf8.encode(ics)), mimeType: 'text/calendar', name: file)],
    fileNameOverrides: [file],
    subject: name,
    title: 'Add $name to your calendar',
  );
}

Future<void> calendarSheet(BuildContext context, String name, String line, String where, {DateTime? start, String? uid}) {
  final apps = <(String, String?)>[
    // phones: the .ics file through the share sheet (null = share the file)
    if (nativeShare) (defaultTargetPlatform == TargetPlatform.iOS ? 'Apple Calendar' : 'Calendar app (.ics)', null),
    ...calendarLinks(name, line, where, start: start, uid: uid),
  ];
  const blue = Color(0xFF0A84FF);
  TextStyle sys(double s, {FontWeight w = FontWeight.w400, Color c = blue}) => TextStyle(fontSize: s, fontWeight: w, color: c, fontFamilyFallback: const ['SF Pro Text', 'Roboto']);
  return showModalBottomSheet(
    context: context,
    backgroundColor: Colors.transparent,
    barrierColor: const Color(0x73000000),
    builder: (c) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 22),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: ColoredBox(
              color: const Color(0xF52C2C2E),
              child: Column(children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Color(0x26FFFFFF), width: 0.5))),
                  child: Text('Add $name to', textAlign: TextAlign.center, style: sys(13, c: const Color(0xFF9A9AA0))),
                ),
                for (final (i, (label, url)) in apps.indexed)
                  Tap(
                    onTap: () async {
                      Navigator.pop(c);
                      var ok = false;
                      try {
                        if (url == null) {
                          await pcdShare(icsShare(name, line, where, start: start, uid: uid));
                          ok = true;
                        } else {
                          ok = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
                        }
                      } catch (_) {}
                      if (!ok && context.mounted) toast(context, 'Couldn\'t open $label. Try another calendar.');
                    },
                    label: label,
                    child: Container(
                      height: 57,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: i < apps.length - 1 ? const Color(0x26FFFFFF) : Colors.transparent, width: 0.5))),
                      child: Text(label, style: sys(20)),
                    ),
                  ),
              ]),
            ),
          ),
          const SizedBox(height: 8),
          Tap(
            onTap: () => Navigator.pop(c),
            label: 'Cancel',
            child: Container(
              height: 57,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: const Color(0xFF2C2C2E), borderRadius: BorderRadius.circular(14)),
              child: Text('Cancel', style: sys(20, w: FontWeight.w600)),
            ),
          ),
        ]),
      ),
    ),
  );
}

// ---------- Reserve ----------

class ReserveScreen extends ConsumerStatefulWidget {
  const ReserveScreen({super.key, this.start});

  /// 'events' opens the Events tab, `book:STORE_ID` a restaurant's booking form,
  /// `change:RESERVATION_ID` the form to change that reservation.
  final String? start;
  @override
  ConsumerState<ReserveScreen> createState() => _ReserveState();
}

class _ReserveState extends ConsumerState<ReserveScreen> {
  late String rtab = widget.start == 'events' ? 'Events' : 'Tables';
  String cat = 'All', step = 'list', evFilter = 'All';
  int sel = 0;
  bool busy = false;

  /// The time whose cover is being quoted (live OpenTable times).
  String? _quotingAt;
  bool get quoting => _quotingAt != null && _quotingAt == slot;
  late DateTime day = _today();
  int party = 2;
  String seat = 'No preference', occ = 'None';
  String? ai, slot, slotLabel, err;
  Json? slotJson;
  bool? tcBook;
  TableBooking? booked;
  Future<Json>? _avail;
  String _availKey = '';
  String bookingKey = const Uuid().v4();
  String _keySel = '';

  /// The reservation being changed (its table stays booked until the new one is confirmed).
  Json? replacing;

  /// The reservation the booking on the done screen replaces (released once the new one is confirmed).
  Json? replaced;
  final notes = TextEditingController();

  static DateTime _today() {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  List<Venue> get vs => venues().where((v) => v.soon || v.storeId != null).toList();
  Venue get r => vs[sel.clamp(0, vs.length - 1)];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _applyStart(widget.start));
  }

  @override
  void didUpdateWidget(ReserveScreen old) {
    super.didUpdateWidget(old);
    if (old.start != widget.start) _applyStart(widget.start);
  }

  void _applyStart(String? s) {
    if (!mounted || s == null) return;
    if (s == 'events') {
      setState(() => rtab = 'Events');
    } else if (s.startsWith('book:')) {
      final v = vs.where((v) => v.storeId == s.substring(5)).firstOrNull;
      if (v != null) _open(v);
    } else if (s.startsWith('change:')) {
      final res = ref.read(liveProvider).reservations.where((x) => x['id'] == s.substring(7)).firstOrNull;
      if (res != null) _startChange(res);
    }
  }

  void _open(Venue v, {bool keepPicks = false}) => setState(() {
        sel = vs.indexOf(v);
        step = 'book';
        ai = null;
        tcBook = null;
        slot = null;
        slotJson = null;
        err = null;
        _avail = null;
        if (!keepPicks) replacing = null;
      });

  /// Change a reservation: the booking form, filled in from it.
  void _startChange(Json res) {
    final v = vs.where((v) => v.storeId == res['store_id']).firstOrNull;
    if (v == null) return;
    final d = DateTime.tryParse('${res['local_date'] ?? ''}') ?? reservationStart(res) ?? _today();
    replacing = res;
    party = asPartySize(res);
    day = DateTime(d.year, d.month, d.day);
    occ = const ['Birthday', 'Anniversary', 'Date night', 'Business'].contains(res['occasion']) ? res['occasion'] as String : 'None';
    seat = const ['Booth', 'Table', 'Bar', 'Patio'].contains(res['seating_preference']) ? res['seating_preference'] as String : 'No preference';
    notes.text = '${res['special_request'] ?? ''}';
    _open(v, keepPicks: true);
  }

  @override
  void dispose() {
    notes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(pcdProvider);
    return PopScope(
      canPop: step == 'list',
      onPopInvokedWithResult: (did, _) {
        if (!did) setState(() => step = 'list');
      },
      child: ColoredBox(
        color: C.bg,
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          child: switch (step) {
            'book' => _book(context, s, key: const ValueKey('b')),
            'done' => _done(context, key: const ValueKey('d')),
            _ => _list(context, s, key: const ValueKey('l')),
          },
        ),
      ),
    );
  }

  Widget _conciergePill(BuildContext context) => Tap(
        onTap: () => context.push('/concierge'),
        label: 'Concierge',
        child: Container(
          height: 44,
          padding: const EdgeInsets.fromLTRB(5, 0, 16, 0),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Container(decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: const Color(0x59FFFFFF))), child: ClipOval(child: Pic(A.prima, w: 32, h: 32))),
            const SizedBox(width: 8),
            Tx('Concierge', size: 12, w: w6, ls: 1, upper: true),
          ]),
        ),
      );

  Widget _seg(List<String> items, String value, ValueChanged<String> pick, {Color bg = C.card, double h = 40}) => Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
        child: Row(children: [
          for (final it in items)
            Expanded(
              child: Tap(
                onTap: () => pick(it),
                label: it,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  height: h,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: it == value ? C.ink : Colors.transparent, borderRadius: BorderRadius.circular(999)),
                  child: Tx(it, size: 13, w: w6, c: it == value ? C.bg : C.ink),
                ),
              ),
            ),
        ]),
      );

  List<String> get _notified => [for (final x in (ref.read(pcdProvider).demo['notifyVenues'] as List? ?? const [])) '$x'];

  Future<void> _pickDay() => pcdSheet<void>(
        context,
        (c) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const DotTitle('When', size: 22, h: 1.25),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (var i = 0; i < 14; i++)
              Builder(builder: (_) {
                final x = _today().add(Duration(days: i));
                return Chip2(_dayLabel(x), on: _ymd(x) == _ymd(day), h: 44, size: 13, w: w6, onTap: () {
                  setState(() => day = x);
                  Navigator.pop(c);
                });
              }),
          ]),
        ]),
      );

  Future<void> _pickParty() => pcdSheet<void>(
        context,
        (c) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const DotTitle('How many guests', size: 22, h: 1.25),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (var n = 1; n <= 10; n++)
              Chip2('$n', on: n == party, h: 44, size: 13, w: w6, pad: 18, onTap: () {
                setState(() => party = n);
                Navigator.pop(c);
              }),
          ]),
          const SizedBox(height: 10),
          Tx('More than 10? Plan it with us under Events → Plan a private event.', size: 12, c: C.dim),
        ]),
      );

  Widget _list(BuildContext context, PcdState s, {Key? key}) {
    final l = ref.watch(liveProvider);
    final mine = upcoming(s, l);
    final fav = l.profile?['preferred_store_id'] as String?;
    final shown = (cat == 'All' ? vs : vs.where((r) => r.cat == cat).toList()).toList()
      ..sort((a, b) => (b.storeId != null && b.storeId == fav ? 1 : 0).compareTo(a.storeId != null && a.storeId == fav ? 1 : 0));
    final cats = ['All', ...{for (final v in vs) v.cat}];
    final notified = _notified;
    return ListView(key: key, padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 24), children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: Header('Reserve', sub: rtab == 'Events' ? 'What\'s happening across PCD.' : 'Book any PCD table. Live from OpenTable.')),
        _conciergePill(context),
      ]),
      const SizedBox(height: 14),
      _seg(const ['Tables', 'Events'], rtab, (v) => setState(() => rtab = v)),
      const SizedBox(height: 14),
      if (rtab == 'Tables') ...[
        if (mine.isNotEmpty) ...[
          const Kicker('Upcoming'),
          const SizedBox(height: 10),
          for (final it in mine) Padding(padding: const EdgeInsets.only(bottom: 10), child: BookingCard(it, key: ValueKey(it.id ?? '${it.name}|${it.line}'), onChange: _startChange)),
          Align(
            alignment: Alignment.centerLeft,
            child: Tap(onTap: () => context.push('/reserve/mine'), label: 'All reservations and orders', child: SizedBox(height: 44, child: Center(widthFactor: 1, child: Tx('All reservations & orders', size: 13, c: C.mute, deco: TextDecoration.underline)))),
          ),
          const SizedBox(height: 18),
          const Kicker('Book a Table'),
          const SizedBox(height: 14),
        ],
        Row(children: [
          for (final (i, (label, onTap)) in [(_dayLabel(day), _pickDay), ('$party ${party == 1 ? 'guest' : 'guests'}', _pickParty)].indexed) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(
              child: Tap(
                onTap: onTap,
                label: i == 0 ? 'Date: $label' : 'Party size: $label',
                child: Container(
                  height: 46,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(14), border: Border.all(color: C.border)),
                  child: Tx(label, size: 13, w: w6),
                ),
              ),
            ),
          ],
        ]),
        const SizedBox(height: 14),
        Container(
          height: 46,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
          child: Row(children: [
            const Ic(Ic.search, size: 18, color: C.dim),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                onChanged: (q) => setState(() => _q = q),
                cursorColor: C.ink,
                style: ts(14),
                decoration: InputDecoration(border: InputBorder.none, isDense: true, hintText: 'Search restaurants', hintStyle: ts(14, c: C.dim)),
              ),
            ),
          ]),
        ),
        const SizedBox(height: 14),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final c in cats) Chip2(c, on: c == cat, h: 44, size: 13, pad: 14, onTap: () => setState(() => cat = c)),
        ]),
        const SizedBox(height: 4),
        for (final r in shown.where((r) => _q.isEmpty || r.name.toLowerCase().contains(_q.toLowerCase())))
          Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
            child: Row(children: [
              Pic(r.img, w: 64, h: 64, r: 12),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Tx(r.name, size: 15, w: w6),
                  Tx(r.type, size: 12, c: C.dim),
                  Tx(r.soon ? 'Coming soon' : (r.storeId != null && r.storeId == fav ? 'Your usual spot' : 'Earn The Cut points on every visit'), size: 11, c: C.mute),
                ]),
              ),
              const SizedBox(width: 8),
              Builder(builder: (_) {
                final key = r.key ?? r.name;
                final on = notified.contains(key);
                return Pill(r.soon ? (on ? 'On the List' : 'Notify Me') : 'Reserve', h: 44, size: 12, w: w7, ls: 1, expand: false, pad: 14, onTap: () {
                  if (!r.soon) return _open(r);
                  if (on) return;
                  ref.read(pcdProvider.notifier).edit((d) => d['notifyVenues'] = [...notified, key]);
                  toast(context, 'You\'re on the list. We\'ll show ${r.name} here the moment it takes bookings.');
                });
              }),
            ]),
          ),
      ] else
        ..._events(context, s),
    ]);
  }

  String _q = '';

  /// The restaurant a table event is booked at.
  Venue? _eventVenue(ReserveEvent e) =>
      vs.where((v) => (e.storeId != null && v.storeId == e.storeId) || (e.venueKey != null && v.key == e.venueKey)).firstOrNull ??
      vs.where((v) => e.sub.isNotEmpty && v.name.startsWith(e.sub.split(',').first)).firstOrNull;

  /// Books the event's restaurant on the event's own day (the next one for a weekly night).
  void _openEvent(ReserveEvent e) {
    if (e.route != null) {
      context.push(e.route!);
      return;
    }
    final v = _eventVenue(e);
    final d = e.day(DateTime.now());
    if (v == null || v.storeId == null) return;
    rtab = 'Tables';
    if (d != null) day = d;
    _open(v);
  }

  List<Widget> _events(BuildContext context, PcdState s) {
    final mine = ref.watch(liveProvider).upcomingReservations;
    final now = DateTime.now();
    // events whose start has passed are not listed
    final evs = reserveEvents(now: now);
    bool show(ReserveEvent e) => evFilter == 'All' || (evFilter == 'Members Only' && e.membersOnly) || (evFilter == 'This Week' && e.thisWeek(now));
    final out = <Widget>[
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final c in const ['All', 'Members Only', 'This Week']) Chip2(c, on: c == evFilter, h: 44, size: 13, pad: 14, onTap: () => setState(() => evFilter = c)),
      ]),
      const SizedBox(height: 16),
    ];
    final shown = evs.where(show).toList();
    for (final e in shown) {
      final going = e.membersOnly && mine.any((r) => '${r['occasion'] ?? ''}' == e.title);
      if (e.featured) {
        out.addAll([
          Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(18), border: Border.all(color: C.border)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (e.img.isNotEmpty) Pic(e.img, h: 150),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Tx(e.when, size: 11, w: w6, ls: 2, c: C.dim, upper: true),
                      Tx(e.title, size: 17, w: w6),
                      Tx(e.sub, size: 12, c: C.dim),
                    ]),
                  ),
                  Pill(e.route != null ? 'RSVP' : 'Reserve', h: 44, size: 12, w: w7, ls: 1, expand: false, pad: 16, onTap: () => _openEvent(e)),
                ]),
              ),
            ]),
          ),
          const SizedBox(height: 16),
        ]);
      } else {
        out.addAll([
          Tap(
            onTap: () => _openEvent(e),
            label: '${e.title}. ${e.route != null ? 'RSVP' : 'Book a table'}',
            child: _eventRow(e.img, e.when, e.title, e.sub, red: e.membersOnly, tag: e.route != null ? (going ? 'Going' : 'RSVP') : null),
          ),
          const SizedBox(height: 16),
        ]);
      }
    }
    if (shown.isEmpty) {
      out.addAll([
        Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Tx(evFilter == 'All' ? 'No events on the calendar right now.' : 'Nothing here right now.', size: 13, c: C.dim)),
        const SizedBox(height: 8),
      ]);
    }
    out.add(Tap(
      onTap: () => context.push('/events'),
      label: 'Plan a private event',
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: C.line))),
        child: Row(children: [Expanded(child: Tx('Plan a private event', size: 15, w: w5)), Tx('›', size: 15, c: C.dim)]),
      ),
    ));
    return out;
  }

  Widget _eventRow(String img, String kick, String title, String sub, {bool red = false, String? tag}) => Panel(
        pad: const EdgeInsets.all(12),
        child: Row(children: [
          Pic(img, w: 72, h: 72, r: 12),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Tx(kick, size: 11, w: w6, ls: 2, c: red ? C.red : C.dim, upper: true),
              Tx(title, size: 15, w: w6),
              Tx(sub, size: 12, c: C.dim),
            ]),
          ),
          if (tag != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(color: C.ink, borderRadius: BorderRadius.circular(999)),
              child: Tx(tag, size: 10, w: w7, ls: 1, upper: true, c: C.bg),
            ),
        ]),
      );

  Widget _opts(String label, List<String> items, String value, ValueChanged<String> pick) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Kicker(label),
        const SizedBox(height: 8),
        SizedBox(
          height: 44,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final it in items) Padding(padding: const EdgeInsets.only(right: 8), child: Chip2(it, on: it == value, h: 44, size: 13, w: w6, onTap: () => pick(it))),
          ]),
        ),
      ]);

  static const _wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _mo = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  String _dayLabel(DateTime x) {
    final diff = x.difference(_today()).inDays;
    if (diff == 0) return 'Tonight';
    if (diff == 1) return 'Tomorrow';
    return '${_wd[x.weekday - 1]}, ${_mo[x.month - 1]} ${x.day}';
  }

  String _ymd(DateTime x) => '${x.year}-${x.month.toString().padLeft(2, '0')}-${x.day.toString().padLeft(2, '0')}';

  Future<Json> _availability() {
    final k = '${r.storeId}|${_ymd(day)}|$party';
    if (k != _availKey || _avail == null) {
      _availKey = k;
      final f = api.availability(r.storeId!, day, party);
      // a failed lookup isn't kept: the next build (or Try again) asks again
      f.catchError((Object _) {
        if (_availKey == k) _avail = null;
        return <String, dynamic>{};
      });
      _avail = f;
    }
    return _avail!;
  }

  /// Asks for a name and phone when someone books without an account.
  Future<bool> _ensureGuest() async {
    final l = ref.read(liveProvider);
    if (l.canTransact) return true;
    final name = TextEditingController(), phone = TextEditingController(), email = TextEditingController();
    String? e;
    final ok = await pcdSheet<bool>(
      context,
      (c) => StatefulBuilder(
        builder: (c, set) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const DotTitle('Who\'s the table for', size: 22, h: 1.25),
          const SizedBox(height: 6),
          Tx('The restaurant uses this to reach you about the booking. Members can sign in on The Cut instead.', size: 13, c: C.dim, h: 1.45),
          const SizedBox(height: 14),
          Field(controller: name, hint: 'Full name', h: 48, autofill: const [AutofillHints.name]),
          const SizedBox(height: 10),
          Field(controller: phone, hint: 'Mobile number', h: 48, keyboard: TextInputType.phone, autofill: const [AutofillHints.telephoneNumberNational]),
          const SizedBox(height: 10),
          Field(controller: email, hint: 'Email (for your confirmation)', h: 48, keyboard: TextInputType.emailAddress, autofill: const [AutofillHints.email]),
          if (e != null) Padding(padding: const EdgeInsets.only(top: 10), child: Tx(e!, size: 13, c: C.red)),
          const SizedBox(height: 14),
          Pill('Continue', onTap: () async {
            if (name.text.trim().length < 2 || phone.text.replaceAll(RegExp(r'\D'), '').length < 10) {
              set(() => e = 'Enter your name and a 10-digit mobile number.');
              return;
            }
            try {
              await ref.read(liveProvider.notifier).continueAsGuest(name: name.text.trim(), phone: phone.text.trim(), email: email.text.trim().isEmpty ? null : email.text.trim());
              if (c.mounted) Navigator.pop(c, true);
            } catch (x) {
              set(() => e = QsrApiException.from(x).friendly);
            }
          }),
          const SizedBox(height: 10),
          Pill('Sign in instead', outline: true, onTap: () {
            Navigator.pop(c, false);
            context.go('/cut');
          }),
        ]),
      ),
    );
    return ok == true;
  }

  /// Allergies and dietary notes from the member profile, sent to the kitchen with the booking.
  String _dietary(Live l) {
    final p = l.profile ?? const {};
    final a = [for (final x in (p['allergens'] as List? ?? const [])) '$x'].where((x) => x.trim().isNotEmpty).join(', ');
    final n = '${p['dietary_notes'] ?? ''}'.trim();
    return [a, n].where((x) => x.isNotEmpty).join(' · ');
  }

  String _celebration() => switch (occ) {
        'Birthday' => 'Celebrating a birthday.',
        'Anniversary' => 'Celebrating an anniversary.',
        _ => '',
      };

  Cover get _cover => _lastAvail == null ? Cover.none : coverFor(_lastAvail!, slotJson, party);

  /// Picks a time. A live OpenTable time has no cover on it yet, so the backend quotes it before
  /// the guest can book (the button waits), and the guest sees the real amount first.
  Future<void> _pickSlot(Json x) async {
    final at = '${x['start_at']}';
    setState(() {
      slot = at;
      slotLabel = '${x['label']}';
      slotJson = x;
      err = null;
      _quotingAt = slotCoverKnown(x) ? null : at;
    });
    if (slotCoverKnown(x)) return;
    final storeId = r.storeId!, size = party;
    final q = await quoteSlotCover(storeId, size, x);
    if (!mounted) return;
    setState(() {
      if (_quotingAt == at) _quotingAt = null;
      if (slot == at && party == size) slotJson = q;
    });
  }
  Json? _lastAvail;

  Future<void> _confirm() async {
    if (slot == null) {
      setState(() => err = 'Pick a time first.');
      return;
    }
    if (!await _ensureGuest()) return;
    if (!mounted) return;
    final sel = '${r.storeId}|$slot|$party';
    if (sel != _keySel) {
      _keySel = sel;
      bookingKey = const Uuid().v4();
    }
    setState(() {
      busy = true;
      err = null;
    });
    final l = ref.read(liveProvider);
    final cover = _cover;
    try {
      final card = tcBook ?? ref.read(pcdProvider).tableCard;
      final notesText = [
        notes.text.trim(),
        _celebration(),
        if (card && l.isMember) 'Table card: please set the member table card.',
      ].where((e) => e.isNotEmpty).join(' ');
      final diet = _dietary(l);
      Json payload() => {
            'store_id': r.storeId,
            'start_at': slot,
            'party_size': party,
            if (occ != 'None') 'occasion': occ,
            if (seat != 'No preference') 'seating_preference': seat,
            if (notesText.isNotEmpty) 'special_request': notesText,
            if (diet.isNotEmpty) 'dietary': diet,
            ...slotBookingFields(slotJson, cover),
            'idempotency_key': bookingKey,
          };
      final title = '${cover.any ? cover.name : 'Deposit'} · ${r.name} · ${_dayLabel(day)} $slotLabel';
      var out = await bookTable(context, ref, payload(), title: title);
      if (out.replayEnded && mounted) {
        bookingKey = const Uuid().v4();
        out = await bookTable(context, ref, payload(), title: title);
      }
      if (!mounted) return;
      if (out.state != BookingState.payment) {
        // the attempt is over: a fresh key next time, so a retry is a new booking, never a replay
        bookingKey = const Uuid().v4();
        _keySel = '';
      }
      if (out.ok) {
        final old = replacing;
        String? oldNote;
        if (old != null && old['id'] != out.reservation['id']) {
          if (out.state == BookingState.booked) {
            // OpenTable confirmed the new table: now the old one can go
            try {
              await ref.read(liveProvider.notifier).cancelReservation('${old['id']}');
            } catch (_) {
              oldNote = 'Your new table is booked, but we couldn\'t cancel the old one. Please cancel it from Reserve.';
            }
          } else {
            // only requested so far: the old table stays booked until OpenTable confirms the new one
            await ref.read(liveProvider.notifier).replaceWhenConfirmed('${out.reservation['id']}', '${old['id']}');
          }
        }
        if (!mounted) return;
        setState(() {
          booked = out;
          replaced = old != null && old['id'] != out.reservation['id'] ? old : null;
          replacing = null;
          step = 'done';
        });
        if (oldNote != null) toast(context, oldNote);
      } else {
        setState(() {
          err = bookingProblem(out);
          if (out.state == BookingState.failed) {
            _avail = null;
            slot = null;
            slotJson = null;
          }
        });
      }
    } catch (e) {
      final m = QsrApiException.from(e).friendly;
      if (!mounted) return;
      setState(() {
        err = m;
        // the time went, or its deposit changed since it was shown: fresh times, nothing charged
        if (m.contains('just taken') || isCoverChanged(m)) {
          _avail = null;
          slot = null;
          slotJson = null;
        }
      });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _book(BuildContext context, PcdState s, {Key? key}) {
    final l = ref.watch(liveProvider);
    final card = tcBook ?? s.tableCard;
    final who = l.first.isEmpty ? 'there' : l.first;
    final replies = {
      'occ': 'Tell me the occasion and I\'ll let the ${r.name} team know before you arrive.',
      'allergy': 'Add it under Special Requests below and it goes straight to the kitchen with your booking.',
      'order': 'Ask me "what should I order at ${r.name}" and I\'ll give you the team\'s favorites.',
      'pre': 'You can order ahead from the Order tab and pick it up, or ask your server when you sit down.',
      'time': 'Every time shown below is open right now on OpenTable. Earlier tables are usually quieter.',
    };
    final gap = const SizedBox(height: 18);
    final today = _today();
    final days = [for (var i = 0; i < 14; i++) DateTime(today.year, today.month, today.day + i)];
    final fav = l.profile?['preferred_store_id'] as String?;
    final diet = _dietary(l);
    final cover = _cover;
    return ListView(key: key, padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 24), children: [
      Header(r.name, sub: r.type, back: true, onBack: () => setState(() {
            step = 'list';
            replacing = null;
          })),
      if (replacing != null) ...[
        const SizedBox(height: 14),
        Panel(
          r: 14,
          pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Kicker('Changing your table', c: C.red),
            const SizedBox(height: 4),
            Tx('${replacing!['local_time']} · ${replacing!['party_size']} guests. It stays booked until your new time is confirmed.', size: 13, c: C.soft, h: 1.45),
          ]),
        ),
      ],
      gap,
      Pic(r.img, h: 170, w: double.infinity, r: 16),
      if (l.signedIn && r.storeId != null) ...[
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: Tap(
            onTap: fav == r.storeId
                ? null
                : () async {
                    try {
                      await ref.read(liveProvider.notifier).updateProfile({'preferred_store_id': r.storeId});
                      if (context.mounted) toast(context, '${r.name} is your usual spot now.');
                    } catch (e) {
                      if (context.mounted) toast(context, QsrApiException.from(e).friendly);
                    }
                  },
            label: fav == r.storeId ? 'Your usual spot' : 'Make this my usual spot',
            child: SizedBox(
              height: 44,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Diamond(size: 12, color: fav == r.storeId ? C.red : C.dim),
                const SizedBox(width: 8),
                Tx(fav == r.storeId ? 'Your usual spot' : 'Make this my usual spot', size: 13, c: fav == r.storeId ? C.ink : C.mute, deco: fav == r.storeId ? null : TextDecoration.underline),
              ]),
            ),
          ),
        ),
      ],
      gap,
      const Kicker('Date'),
      const SizedBox(height: 8),
      SizedBox(
        height: 44,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final x in days)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Chip2(_dayLabel(x), on: _ymd(x) == _ymd(day), h: 44, size: 13, w: w6, onTap: () => setState(() {
                    day = x;
                    slot = null;
                    slotJson = null;
                  })),
            ),
        ]),
      ),
      gap,
      FutureBuilder<Json>(
        future: _availability(),
        builder: (context, snap) {
          final a = snap.data ?? const {};
          if (snap.hasData) _lastAvail = a;
          final maxP = (a['max_party'] as num?)?.toInt() ?? 10;
          final slots = [for (final x in (a['slots'] as List? ?? const [])) asJson(x)];
          final open = slots.where((x) => x['available'] == true).toList();
          Widget times;
          if (snap.connectionState != ConnectionState.done) {
            times = const Padding(padding: EdgeInsets.symmetric(vertical: 18), child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: C.ink))));
          } else if (snap.hasError) {
            times = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Tx('We couldn\'t reach OpenTable just now. ${QsrApiException.from(snap.error!).friendly}', size: 13, c: C.mute, h: 1.45),
              const SizedBox(height: 10),
              Pill('Try Again', h: 44, size: 12, w: w7, ls: 1, expand: false, pad: 18, outline: true, onTap: () => setState(() => _avail = null)),
            ]);
          } else if (a['mode'] == 'OFF') {
            times = Tx('Online booking isn\'t open at ${r.name} yet.${a['phone'] != null ? ' Call ${a['phone']} to book.' : ''}', size: 13, c: C.mute, h: 1.45);
          } else if (open.isEmpty) {
            times = Tx((a['message'] as String?) ?? 'No tables left for $party on ${_dayLabel(day)}. Try another day or party size.', size: 13, c: C.mute, h: 1.45);
          } else {
            times = GridView.count(
              crossAxisCount: 3,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 2.2,
              children: [
                for (final x in slots)
                  Builder(builder: (_) {
                    final on = slot == '${x['start_at']}';
                    final avail = x['available'] == true;
                    final c = coverFor(a, x, party);
                    return Tap(
                      onTap: avail ? () => _pickSlot(x) : null,
                      label: '${x['label']}${avail ? (c.any ? ', ${c.name.toLowerCase()} ${cents(c.totalCents)}' : '') : ', taken'}',
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: on ? C.ink : Colors.transparent,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: on ? C.ink : (avail ? C.border : C.line)),
                        ),
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Tx('${x['label']}', size: 13, w: w6, c: on ? C.bg : (avail ? C.ink : C.faint), deco: avail ? null : TextDecoration.lineThrough),
                          if (avail && c.any) Tx(cents(c.totalCents), size: 10, c: on ? C.bg : C.dim),
                        ]),
                      ),
                    );
                  }),
              ],
            );
          }
          final slotCover = slotJson == null ? Cover.none : coverFor(a, slotJson, party);
          final policyText = slotCover.policy;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Kicker('Guests'),
            const SizedBox(height: 8),
            SizedBox(
              height: 44,
              child: ListView(scrollDirection: Axis.horizontal, children: [
                for (var n = 1; n <= maxP; n++)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Chip2('$n', on: n == party, h: 44, size: 13, w: w6, onTap: () => setState(() {
                          party = n;
                          slot = null;
                          slotJson = null;
                        })),
                  ),
              ]),
            ),
            if (maxP < 20) Padding(padding: const EdgeInsets.only(top: 6), child: Tx('More than $maxP? Plan it with us under Events → Plan a private event.', size: 12, c: C.dim)),
            gap,
            Row(children: [const Expanded(child: Kicker('Time')), if (a['mode'] == 'SIMULATED') Tx('OpenTable · test mode', size: 11, c: C.faint)]),
            const SizedBox(height: 8),
            times,
            if (slot != null && snap.hasData) ...[
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: slotCover.any
                    ? Panel(
                        r: 14,
                        pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Row(children: [
                            Expanded(child: Kicker(slotCover.name)),
                            Tx(cents(slotCover.totalCents), size: 15, w: w7),
                          ]),
                          const SizedBox(height: 6),
                          Tx(coverLine(slotCover, party, cents), size: 13, c: C.soft, h: 1.45),
                          if (policyText.isNotEmpty) ...[const SizedBox(height: 6), Tx(policyText, size: 12, c: C.mute, h: 1.45)],
                          const SizedBox(height: 6),
                          Tx('If OpenTable can\'t hold the table, your deposit is refunded automatically.', size: 12, c: C.dim, h: 1.45),
                        ]),
                      )
                    : Tx(noCoverLine(quoting: quoting, unknown: slotCoverUnknown(slotJson)), size: 12, c: C.dim, h: 1.45),
              ),
            ],
          ]);
        },
      ),
      gap,
      Panel(
        pad: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(shape: BoxShape.circle, color: C.black, border: Border.all(color: C.border)),
              child: Pic(A.logo, w: 22, fit: BoxFit.contain),
            ),
            const SizedBox(width: 10),
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [const DotTitle('Concierge', size: 14, h: 1.4), Tx('Ask me before you book.', size: 12, c: C.dim)]),
          ]),
          const SizedBox(height: 10),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final (k, label) in const [('occ', 'Celebrating something?'), ('allergy', 'Note an allergy'), ('order', 'What should I order?'), ('time', 'Best time to go?'), ('pre', 'Pre-order for my table')])
              Chip2(label, on: ai == k, h: 44, size: 12, pad: 12, w: w4, onTap: () => setState(() => ai = k)),
          ]),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: C.bg,
                border: Border.all(color: C.border),
                borderRadius: const BorderRadius.only(topLeft: Radius.circular(16), topRight: Radius.circular(16), bottomRight: Radius.circular(16), bottomLeft: Radius.circular(6)),
              ),
              child: Tx(replies[ai] ?? 'Hi $who. Booking ${r.name}? Tap a question or ask me anything.', size: 13, h: 1.45),
            ),
          ),
          if (ai == 'pre') ...[const SizedBox(height: 10), Pill('Order Ahead', h: 44, size: 12, w: w7, ls: 1, onTap: () => context.go('/order'))],
          const SizedBox(height: 10),
          Tap(
            onTap: () => context.push('/concierge?q=${Uri.encodeComponent(ai == 'order' ? 'What should I order at ${r.name}?' : 'Tell me about ${r.name}')}'),
            label: 'Ask the concierge anything',
            child: Container(
              height: 44,
              padding: const EdgeInsets.fromLTRB(14, 0, 6, 0),
              decoration: BoxDecoration(color: C.bg, borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
              child: Row(children: [
                Expanded(child: Tx('Ask the concierge anything…', size: 13, c: C.dim)),
                Container(width: 32, height: 32, alignment: Alignment.center, decoration: const BoxDecoration(shape: BoxShape.circle, color: C.ink), child: const Ic(Ic.arrowUp, size: 15, color: C.bg, stroke: 2.2)),
              ]),
            ),
          ),
        ]),
      ),
      gap,
      _opts('Seating', const ['No preference', 'Booth', 'Table', 'Bar', 'Patio'], seat, (v) => setState(() => seat = v)),
      gap,
      _opts('Occasion', const ['None', 'Birthday', 'Anniversary', 'Date night', 'Business'], occ, (v) => setState(() => occ = v)),
      if (_celebration().isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Tx('We\'ll let the ${r.name} team know so they can make it special.', size: 12, c: C.dim)),
      gap,
      const Kicker('Special Requests'),
      const SizedBox(height: 8),
      Field(controller: notes, hint: 'Allergies, a surprise, anything we should know', lines: 3),
      if (diet.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Tx('From your profile, for the kitchen: $diet', size: 12, c: C.dim, h: 1.45)),
      gap,
      Panel(
        r: 14,
        pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(children: [
          const Diamond(size: 16),
          const SizedBox(width: 10),
          Expanded(
            child: Tx(
              l.isMember ? '${l.tierName}: ${l.perks.take(2).join(' · ')}' : 'Join The Cut to earn ${l.earnRate} point for every \$1 on this visit.',
              size: 13,
              c: C.mute,
            ),
          ),
        ]),
      ),
      if (l.isMember) ...[
        gap,
        Semantics(
          toggled: card,
          child: Tap(
            onTap: () => setState(() => tcBook = !card),
            label: 'Table card for this visit',
            child: Panel(
              r: 14,
              pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Tx('Table card for this visit', size: 14, w: w6),
                    Tx('Reserved for The Cut · ${l.tierName} Member ${l.fullName}', size: 12, c: C.dim),
                  ]),
                ),
                const SizedBox(width: 12),
                Toggle(on: card),
              ]),
            ),
          ),
        ),
      ],
      if (err != null) Padding(padding: const EdgeInsets.only(top: 14), child: Semantics(liveRegion: true, child: Tx(err!, size: 13, c: C.red, align: TextAlign.center, h: 1.45))),
      gap,
      Pill(
        busy ? (cover.any ? 'Opening Toast…' : 'Booking…') : (slot == null ? 'Pick a Time' : quoting ? 'Checking…' : (cover.any ? 'Continue to ${cover.name} · ${cents(cover.totalCents)}' : (replacing != null ? 'Change to ${_dayLabel(day)} · $slotLabel' : 'Confirm · ${_dayLabel(day)} · $slotLabel'))),
        onTap: busy || quoting || slot == null ? null : _confirm,
      ),
    ]);
  }

  Widget _done(BuildContext context, {Key? key}) {
    final l = ref.watch(liveProvider);
    final first = booked?.reservation ?? const <String, dynamic>{};
    // follows the reservation as OpenTable confirms it (Live refreshes every 45 s)
    final b = l.reservations.where((x) => x['id'] != null && x['id'] == first['id']).firstOrNull ?? first;
    final st = bookingState(b);
    final confirmed = st == BookingState.booked;
    // declined, failed or let go: the screen says so (it follows the reservation, not the first answer)
    final notBooked = const {BookingState.failed, BookingState.cancelled, BookingState.notPaid}.contains(st);
    final money = depositLine(b, cents);
    final old = replaced;
    final cover = reservationCover(b);
    final dir = ref.watch(storeDirectoryProvider).value ?? const {};
    Widget sq(String label, VoidCallback onTap) => Expanded(
          child: Tap(
            onTap: onTap,
            label: label,
            child: Container(
              height: 44,
              alignment: Alignment.center,
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: C.border)),
              child: Tx(label, size: 12, w: w6, max: 1),
            ),
          ),
        );
    final start = reservationStart(b);
    final line = '${b['local_time'] ?? '${_dayLabel(day)} · $slotLabel'}';
    final address = _addressOf(dir, r.storeId, r.name);
    return ListView(key: key, padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 24), children: [
      const SizedBox(height: 24),
      Center(
        child: Container(
          width: 64,
          height: 64,
          alignment: Alignment.center,
          decoration: BoxDecoration(shape: BoxShape.circle, color: confirmed ? C.ink : Colors.transparent, border: confirmed ? null : Border.all(color: notBooked ? C.red : C.ink, width: 2)),
          child: Ic(confirmed ? Ic.check : (notBooked ? Ic.close : Ic.clock), size: 28, color: confirmed ? C.bg : (notBooked ? C.red : C.ink), stroke: 2.4),
        ),
      ),
      const SizedBox(height: 10),
      DotTitle(confirmed ? 'You\'re booked' : (notBooked ? 'Not booked' : 'Request sent'), size: 26, align: TextAlign.center),
      const SizedBox(height: 10),
      Semantics(
        liveRegion: true,
        child: Tx(
          confirmed
              ? 'It\'s in OpenTable, so ${r.name} has it. Changes you make there show up here too.'
              : notBooked
                  ? bookingProblem(TableBooking(st, b, message: (b['failure_reason'] as String?)?.trim().isNotEmpty == true ? b['failure_reason'] as String : null))
                  : 'OpenTable is confirming your table with ${r.name}. It shows as Confirmed here as soon as they do, usually within a few minutes.',
          size: 14,
          c: C.mute,
          align: TextAlign.center,
          h: 1.45,
        ),
      ),
      if (cover.any && money.isNotEmpty) ...[
        const SizedBox(height: 8),
        Tx(
          // the deposit as it stands now (paid, refund on its way, refunded, not charged)
          '$money${!confirmed && !notBooked && depositStatus(b) == 'PAID' ? ' If OpenTable can\'t hold the table, it\'s refunded automatically.' : ''}',
          size: 12,
          c: C.dim,
          align: TextAlign.center,
          h: 1.45,
        ),
      ],
      if (old != null) ...[
        const SizedBox(height: 8),
        Tx(
          confirmed
              ? 'Your table for ${old['local_time'] ?? 'the old time'} is released.'
              : notBooked
                  ? 'Your table for ${old['local_time'] ?? 'the old time'} is still booked.'
                  : 'Your table for ${old['local_time'] ?? 'the old time'} stays booked until OpenTable confirms the new one. Then we release it.',
          size: 12,
          c: C.soft,
          align: TextAlign.center,
          h: 1.45,
        ),
      ],
      const SizedBox(height: 24),
      Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(18), border: Border.all(color: C.border)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Pic(r.img, h: 130),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
            child: Column(children: [
              KV('Restaurant', r.name, kColor: C.dim, pad: 10),
              KV('When', line, kColor: C.dim, pad: 10),
              KV('Guests', '${b['party_size'] ?? party}', kColor: C.dim, pad: 10),
              if (b['occasion'] != null) KV('Occasion', '${b['occasion']}', kColor: C.dim, pad: 10),
              if (b['seating_preference'] != null) KV('Seating', '${b['seating_preference']}', kColor: C.dim, pad: 10),
              if (b['table_label'] != null) KV('Table', '${b['table_label']}', kColor: C.dim, pad: 10),
              KV('Confirmation', notBooked ? 'Not booked' : '${b['confirmation'] ?? (confirmed ? 'In OpenTable' : 'On its way')}', kColor: C.dim, pad: 10, last: true),
            ]),
          ),
        ]),
      ),
      if (!notBooked) ...[
      const SizedBox(height: 18),
      Row(children: [
        sq('Add to calendar', () => calendarSheet(context, r.name, line, address, start: start, uid: b['id'] as String?)),
        const SizedBox(width: 8),
        sq('Share', () => shareSheet(context, shareText(name: r.name, when: line, party: asPartySize(b), address: address, confirmation: b['confirmation'] as String?))),
        const SizedBox(width: 8),
        sq('Directions', () => _openMaps(address)),
      ]),
      ],
      const SizedBox(height: 18),
      Pill('View My Reservations', onTap: () => setState(() => step = 'list')),
      const SizedBox(height: 10),
      Tap(
        onTap: () => setState(() {
          step = 'book';
          slot = null;
          slotJson = null;
          _avail = null;
        }),
        label: 'Book another table',
        child: SizedBox(height: 44, child: Center(child: Tx('Book another table', size: 13, c: C.mute, deco: TextDecoration.underline))),
      ),
      const SizedBox(height: 8),
      Tap(
        onTap: () => context.go('/home'),
        label: 'Back to Home',
        child: Container(
          height: 54,
          alignment: Alignment.center,
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
          child: Tx('Back to Home', size: 14, w: w6, ls: 2, upper: true),
        ),
      ),
    ]);
  }
}

// ---------- My Reservations ----------

class MyReservationsScreen extends ConsumerStatefulWidget {
  const MyReservationsScreen({super.key});
  @override
  ConsumerState<MyReservationsScreen> createState() => _MyResState();
}

class _MyResState extends ConsumerState<MyReservationsScreen> {
  String tab = 'Upcoming';

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(pcdProvider);
    final l = ref.watch(liveProvider);
    final items = upcoming(s, l);
    final ahead = {for (final r in l.upcomingReservations) r['id']};
    final past = [
      for (final r in l.reservations)
        if (!ahead.contains(r['id'])) r,
    ];
    Widget empty(String a, String b) => Panel(
          dashed: true,
          color: Colors.transparent,
          pad: const EdgeInsets.symmetric(horizontal: 16, vertical: 22),
          child: SizedBox(
            width: double.infinity,
            child: Column(children: [Tx(a, size: 15, w: w6), const SizedBox(height: 6), Tx(b, size: 13, c: C.dim, align: TextAlign.center)]),
          ),
        );
    return PcdPage(children: [
      Header('My Reservations', sub: 'Your tables and events in one place.', back: true, onBack: () => context.canPop() ? context.pop() : context.go('/reserve')),
      Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: C.nav, borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
        child: Row(children: [
          for (final it in const ['Upcoming', 'Past'])
            Expanded(
              child: Tap(
                onTap: () => setState(() => tab = it),
                label: it,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: it == tab ? C.ink : Colors.transparent, borderRadius: BorderRadius.circular(999)),
                  child: Tx(it, size: 13, w: w6, c: it == tab ? C.bg : C.ink),
                ),
              ),
            ),
        ]),
      ),
      if (tab == 'Upcoming') ...[
        for (final it in items) BookingCard(it, key: ValueKey(it.id ?? '${it.name}|${it.line}')),
        if (items.isEmpty) empty('Nothing booked yet.', 'Your tables and event RSVPs will live here.'),
      ] else if (past.isEmpty)
        empty('No past visits yet.', 'After you dine with us, your visits show here.')
      else
        for (final v in past)
          Panel(
            key: ValueKey('past-${v['id']}'),
            pad: const EdgeInsets.all(12),
            child: Row(children: [
              Pic(venueImg(v['store_id'] as String?), w: 60, h: 60, r: 12),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Tx(pastTag(v), size: 11, w: w7, ls: 2, upper: true, c: C.dim),
                  Tx('${v['store_name']}', size: 15, w: w6),
                  Tx('${v['local_time']} · ${v['party_size']} guests', size: 12, c: C.dim),
                ]),
              ),
              if (v['store_id'] != null && venues().any((x) => x.storeId == v['store_id'])) ...[
                const SizedBox(width: 8),
                Pill('Book Again', h: 44, size: 11, w: w7, ls: 1, expand: false, pad: 12, outline: true, onTap: () => context.go('/reserve?view=book:${v['store_id']}')),
              ],
            ]),
          ),
      Pill('Book a Table', onTap: () => context.go('/reserve')),
    ]);
  }
}
