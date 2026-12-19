// Reserve (Reserve.dc.html): your upcoming tables and RSVPs, the restaurant list with
// filters, the events tab, the booking form with the concierge, the confirmation, and
// My Reservations (MyReservations.dc.html). Includes the add-to-calendar sheet.
import 'package:api_contracts/api_contracts.dart' show Json, QsrApiException, asJson;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../checkout.dart';
import '../live.dart';
import '../state.dart';
import '../ui.dart';

// ---------- Upcoming items shared by Reserve and My Reservations ----------

class Upcoming {
  Upcoming({required this.kind, required this.name, required this.line, required this.tag, required this.img, this.where, this.rsvp = false, this.id, this.start});
  final String kind, name, line, tag, img;
  final String? where;
  final bool rsvp;

  /// The reservation (OpenTable-synced) this card shows.
  final String? id;
  final DateTime? start;
}

String venueImg(String? storeId) => venues().where((v) => v.storeId == storeId).firstOrNull?.img ?? A.cutBg;

String _tag(String status) => switch (status) {
      'PENDING_PAYMENT' => 'Deposit due',
      'PENDING' => 'Requested',
      'SEATED' => 'Seated',
      _ => 'Confirmed',
    };

List<Upcoming> upcoming(PcdState s, Live l) => [
      for (final r in l.upcomingReservations)
        Upcoming(
          kind: (r['source'] as String?) == 'OPENTABLE' ? 'Table · OpenTable' : 'Table',
          name: '${r['store_name']}',
          line: '${r['local_time']} · ${r['party_size']} ${r['party_size'] == 1 ? 'guest' : 'guests'}${r['table_label'] != null ? ' · ${r['table_label']}' : ''}',
          tag: _tag('${r['status']}'),
          img: venueImg(r['store_id'] as String?),
          where: '${r['store_name']}',
          id: r['id'] as String?,
          start: DateTime.tryParse('${r['start_at']}')?.toLocal(),
        ),
      if (s.rsvp != null)
        Upcoming(
          kind: 'Members Only',
          name: 'The Cut. Socials · Vol. 01',
          where: 'Sexy Steak, 1942 Grand River Ave, Detroit, MI 48226',
          line: 'Fri, Jan 15 · 8:00 PM · ${s.rsvp!['guest'] == true ? 'You + 1 guest' : 'Just you'}',
          tag: 'Going',
          img: '281989a53d0361fe739f4364488481fb.jpg',
          rsvp: true,
        ),
    ];

class BookingCard extends ConsumerStatefulWidget {
  const BookingCard(this.it, {super.key, this.canDine = false});
  final Upcoming it;
  final bool canDine;
  @override
  ConsumerState<BookingCard> createState() => _BookingCardState();
}

class _BookingCardState extends ConsumerState<BookingCard> {
  bool confirming = false, busy = false;

  @override
  Widget build(BuildContext context) {
    final it = widget.it;
    Widget small(String label, VoidCallback onTap, {bool solid = false, Widget? icon}) => Expanded(
          child: Tap(
            onTap: onTap,
            label: label,
            child: Container(
              height: 38,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: solid ? C.ink : Colors.transparent, borderRadius: BorderRadius.circular(999), border: solid ? null : Border.all(color: C.border)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (icon != null) ...[icon, const SizedBox(width: 8)],
                Tx(label, size: 12, w: solid ? w7 : w6, ls: 1, upper: true, c: solid ? C.bg : C.ink),
              ]),
            ),
          ),
        );
    return Panel(
      pad: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Tap(
          onTap: () => it.rsvp ? context.push('/social') : null,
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
        const SizedBox(height: 10),
        AnimatedSize(
          duration: const Duration(milliseconds: 180),
          child: confirming
              ? Container(
                  padding: const EdgeInsets.only(top: 10),
                  decoration: const BoxDecoration(border: Border(top: BorderSide(color: C.border))),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Tx(it.rsvp ? 'Cancel your RSVP to ${it.name}?' : 'Cancel your table at ${it.name}?', size: 13, c: C.soft),
                    const SizedBox(height: 8),
                    Row(children: [
                      small('Keep It', () => setState(() => confirming = false)),
                      const SizedBox(width: 8),
                      small(busy ? 'Cancelling…' : 'Yes, Cancel', () async {
                        if (it.rsvp) {
                          ref.read(pcdProvider.notifier).edit((d) => d.remove('rsvp'));
                        } else if (it.id != null) {
                          setState(() => busy = true);
                          try {
                            await ref.read(liveProvider.notifier).cancelReservation(it.id!);
                            if (context.mounted) toast(context, 'Cancelled. OpenTable has been updated.');
                          } catch (e) {
                            if (context.mounted) toast(context, QsrApiException.from(e).friendly);
                          }
                        }
                        if (mounted) {
                          setState(() {
                            confirming = false;
                            busy = false;
                          });
                        }
                      }, solid: true),
                    ]),
                  ]),
                )
              : Row(children: [
                  small('Add to Calendar', () => calendarSheet(context, it.name, it.line, it.where ?? it.name, start: it.start), icon: const Ic(Ic.calendar, size: 15)),
                  const SizedBox(width: 8),
                  small('Cancel', () => setState(() => confirming = true)),
                ]),
        ),
        if (widget.canDine && !it.rsvp)
          Align(
            alignment: Alignment.centerLeft,
            child: Tap(
              onTap: () => ref.read(pcdProvider.notifier).edit((d) {
                d['dining'] = {'name': it.name, 'img': it.img, 'line': it.line, 'table': 12, 'stage': 0, 'at': DateTime.now().millisecondsSinceEpoch};
              }),
              child: Padding(padding: const EdgeInsets.only(top: 8), child: Tx('Demo: I\'ve arrived', size: 12, c: C.dim, deco: TextDecoration.underline)),
            ),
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

String _p2(int n) => n.toString().padLeft(2, '0');
String _f(DateTime x) => '${x.year}${_p2(x.month)}${_p2(x.day)}T${_p2(x.hour)}${_p2(x.minute)}00';
String _iso(DateTime x) => '${x.year}-${_p2(x.month)}-${_p2(x.day)}T${_p2(x.hour)}:${_p2(x.minute)}:00';

Future<void> calendarSheet(BuildContext context, String name, String line, String where, {DateTime? start}) {
  final w = start == null ? _when(line) : (start: start, end: start.add(const Duration(hours: 2)));
  final e = Uri.encodeComponent;
  final det = '$line · Booked in the Prime Concepts Detroit app';
  final ics = [
    'BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//Prime Concepts Detroit//App//EN', 'BEGIN:VEVENT',
    'UID:${DateTime.now().millisecondsSinceEpoch}@primeconceptsdetroit', 'DTSTART:${_f(w.start)}', 'DTEND:${_f(w.end)}',
    'SUMMARY:$name', 'LOCATION:$where', 'DESCRIPTION:$line', 'END:VEVENT', 'END:VCALENDAR',
  ].join('\r\n');
  final apps = [
    ('Apple Calendar', Uri.dataFromString(ics, mimeType: 'text/calendar').toString()),
    ('Google Calendar', 'https://calendar.google.com/calendar/render?action=TEMPLATE&text=${e(name)}&dates=${_f(w.start)}/${_f(w.end)}&location=${e(where)}&details=${e(det)}'),
    ('Outlook', 'https://outlook.live.com/calendar/0/deeplink/compose?subject=${e(name)}&startdt=${e(_iso(w.start))}&enddt=${e(_iso(w.end))}&location=${e(where)}&body=${e(det)}'),
    ('Outlook for Work', 'https://outlook.office.com/calendar/0/deeplink/compose?subject=${e(name)}&startdt=${e(_iso(w.start))}&enddt=${e(_iso(w.end))}&location=${e(where)}&body=${e(det)}'),
    ('Yahoo Calendar', 'https://calendar.yahoo.com/?v=60&title=${e(name)}&st=${_f(w.start)}&et=${_f(w.end)}&in_loc=${e(where)}&desc=${e(det)}'),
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
                    onTap: () {
                      Navigator.pop(c);
                      launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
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
  final String? start; // 'events' opens the Events tab
  @override
  ConsumerState<ReserveScreen> createState() => _ReserveState();
}

class _ReserveState extends ConsumerState<ReserveScreen> {
  late String rtab = widget.start == 'events' ? 'Events' : 'Tables';
  String cat = 'All', step = 'list';
  int sel = 0;
  bool notify = false, busy = false;
  late DateTime day = DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day);
  int party = 2;
  String seat = 'No preference', occ = 'None';
  String? ai, slot, slotLabel, err;
  bool? tcBook;
  Json? booked;
  Future<Json>? _avail;
  String _availKey = '';
  String bookingKey = const Uuid().v4();
  final notes = TextEditingController();

  List<Venue> get vs => venues().where((v) => v.soon || v.storeId != null).toList();
  Venue get r => vs[sel.clamp(0, vs.length - 1)];

  void _open(Venue v) => setState(() {
        sel = vs.indexOf(v);
        step = 'book';
        ai = null;
        tcBook = null;
        slot = null;
        err = null;
        _avail = null;
      });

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

  Widget _list(BuildContext context, PcdState s, {Key? key}) {
    final mine = upcoming(s, ref.watch(liveProvider));
    final shown = cat == 'All' ? vs : vs.where((r) => r.cat == cat).toList();
    final cats = ['All', ...{for (final v in vs) v.cat}];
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
          for (final it in mine) Padding(padding: const EdgeInsets.only(bottom: 10), child: BookingCard(it, key: ValueKey('${it.name}|${it.line}'), canDine: true)),
          Align(
            alignment: Alignment.centerLeft,
            child: Tap(onTap: () => context.push('/reserve/mine'), child: Tx('All reservations & orders', size: 13, c: C.mute, deco: TextDecoration.underline)),
          ),
          const SizedBox(height: 18),
          const Kicker('Book a Table'),
          const SizedBox(height: 14),
        ],
        Row(children: [
          for (final (i, label) in ['Tonight', '$party ${party == 1 ? 'guest' : 'guests'}', 'Any time'].indexed) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(
              child: Container(
                height: 46,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(14), border: Border.all(color: C.border)),
                child: Tx(label, size: 13, w: w6),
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
          for (final c in cats) Chip2(c, on: c == cat, h: 36, size: 13, pad: 14, onTap: () => setState(() => cat = c)),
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
                  Tx(r.soon ? 'Coming soon' : 'Earn The Cut points on every visit', size: 11, c: C.mute),
                ]),
              ),
              const SizedBox(width: 8),
              Pill(r.soon ? (notify ? 'On the List' : 'Notify Me') : 'Reserve', h: 36, size: 12, w: w7, ls: 1, expand: false, pad: 14, onTap: () {
                if (r.soon) {
                  setState(() => notify = true);
                } else {
                  _open(r);
                }
              }),
            ]),
          ),
      ] else
        ..._events(context, s),
    ]);
  }

  String _q = '';

  List<Widget> _events(BuildContext context, PcdState s) => [
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final c in const ['All', 'Members Only', 'This Week']) Chip2(c, on: c == 'All', h: 36, size: 13, pad: 14),
        ]),
        const SizedBox(height: 16),
        Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(18), border: Border.all(color: C.border)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Pic('f631d68b266e427a8da0fa2cdf31cdf2.jpg', h: 150),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Tx('Every Friday', size: 11, w: w6, ls: 2, c: C.dim, upper: true),
                    Tx('Nara Nights', size: 17, w: w6),
                    Tx('Nara Sushi & Hibachi Steakhouse', size: 12, c: C.dim),
                  ]),
                ),
                Pill('Reserve', h: 40, size: 12, w: w7, ls: 1, expand: false, pad: 16, onTap: () {
                  rtab = 'Tables';
                  final nara = vs.where((v) => v.key == 'nara' || v.name.startsWith('Nara')).firstOrNull;
                  if (nara != null) _open(nara);
                }),
              ]),
            ),
          ]),
        ),
        const SizedBox(height: 16),
        _eventRow('e84f05cbefb5b13bc552fc3428e163da.jpg', 'Thu, Feb 11 · 7:00 PM', 'Prime29 Wine Series Dinner', 'Prime29 Steakhouse'),
        const SizedBox(height: 16),
        Tap(
          onTap: () => context.push('/social'),
          child: _eventRow('281989a53d0361fe739f4364488481fb.jpg', 'Members Only · Fri, Jan 15', 'The Cut. Socials · Vol. 01', 'Sexy Steak, second floor', red: true, tag: s.rsvp != null ? 'Going' : 'RSVP'),
        ),
        const SizedBox(height: 16),
        Tap(
          onTap: () => context.push('/events'),
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            decoration: const BoxDecoration(border: Border(top: BorderSide(color: C.line))),
            child: Row(children: [Expanded(child: Tx('Plan a private event', size: 15, w: w5)), Tx('›', size: 15, c: C.dim)]),
          ),
        ),
      ];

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

  Widget _opts(String label, List<String> items, String value, ValueChanged<String> pick, {bool grid = false}) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Kicker(label),
        const SizedBox(height: 8),
        if (grid)
          GridView.count(
            crossAxisCount: 3,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            childAspectRatio: 2.4,
            children: [
              for (final it in items)
                Tap(
                  onTap: () => pick(it),
                  label: it,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: it == value ? C.ink : Colors.transparent, borderRadius: BorderRadius.circular(12), border: Border.all(color: it == value ? C.ink : C.border)),
                    child: Tx(it, size: 13, w: w6, c: it == value ? C.bg : C.ink),
                  ),
                ),
            ],
          )
        else
          SizedBox(
            height: 42,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              for (final it in items) Padding(padding: const EdgeInsets.only(right: 8), child: Chip2(it, on: it == value, h: 42, size: 13, w: w6, onTap: () => pick(it))),
            ]),
          ),
      ]);

  static const _wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _mo = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  String _dayLabel(DateTime x) {
    final t = DateTime.now();
    final d0 = DateTime(t.year, t.month, t.day);
    final diff = x.difference(d0).inDays;
    if (diff == 0) return 'Tonight';
    if (diff == 1) return 'Tomorrow';
    return '${_wd[x.weekday - 1]}, ${_mo[x.month - 1]} ${x.day}';
  }

  String _ymd(DateTime x) => '${x.year}-${x.month.toString().padLeft(2, '0')}-${x.day.toString().padLeft(2, '0')}';

  Future<Json> _availability() {
    final k = '${r.storeId}|${_ymd(day)}|$party';
    if (k != _availKey || _avail == null) {
      _availKey = k;
      _avail = api.availability(r.storeId!, day, party);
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

  Future<void> _confirm() async {
    if (slot == null) {
      setState(() => err = 'Pick a time first.');
      return;
    }
    if (!await _ensureGuest()) return;
    setState(() {
      busy = true;
      err = null;
    });
    try {
      final card = tcBook ?? ref.read(pcdProvider).tableCard;
      final notesText = [notes.text.trim(), if (card) 'Table card: please set the member table card.'].where((e) => e.isNotEmpty).join(' ');
      var res = await ref.read(liveProvider.notifier).book({
        'store_id': r.storeId,
        'start_at': slot,
        'party_size': party,
        if (occ != 'None') 'occasion': occ,
        if (seat != 'No preference') 'seating_preference': seat,
        if (notesText.isNotEmpty) 'special_request': notesText,
        'idempotency_key': bookingKey,
      });
      if (res['status'] == 'PENDING_PAYMENT' && res['checkout'] is Map && mounted) {
        final paid = await runToastCheckout(context, asJson(res['checkout']), title: 'Deposit · ${r.name} · ${_dayLabel(day)} $slotLabel');
        res = await api.reservation('${res['id']}', guestToken: ref.read(liveProvider).signedIn ? null : ref.read(liveProvider).guestToken);
        if (paid?['status'] != 'PAID') {
          setState(() => err = 'The deposit was not paid, so the table was not booked.');
          return;
        }
      }
      await ref.read(liveProvider.notifier).refresh(quiet: true);
      setState(() {
        booked = res;
        step = 'done';
        bookingKey = const Uuid().v4();
      });
    } catch (e) {
      final m = QsrApiException.from(e).friendly;
      setState(() {
        err = m;
        if (m.contains('just taken')) _avail = null;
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
    final today = DateTime.now();
    final days = [for (var i = 0; i < 14; i++) DateTime(today.year, today.month, today.day + i)];
    return ListView(key: key, padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 24), children: [
      Header(r.name, sub: r.type, back: true, onBack: () => setState(() => step = 'list')),
      gap,
      Pic(r.img, h: 170, w: double.infinity, r: 16),
      gap,
      const Kicker('Date'),
      const SizedBox(height: 8),
      SizedBox(
        height: 42,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final x in days)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Chip2(_dayLabel(x), on: _ymd(x) == _ymd(day), h: 42, size: 13, w: w6, onTap: () => setState(() {
                    day = x;
                    slot = null;
                  })),
            ),
        ]),
      ),
      gap,
      FutureBuilder<Json>(
        future: _availability(),
        builder: (context, snap) {
          final a = snap.data ?? const {};
          final maxP = (a['max_party'] as num?)?.toInt() ?? 10;
          final slots = [for (final x in (a['slots'] as List? ?? const [])) asJson(x)];
          final open = slots.where((x) => x['available'] == true).toList();
          Widget times;
          if (snap.connectionState != ConnectionState.done) {
            times = const Padding(padding: EdgeInsets.symmetric(vertical: 18), child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: C.ink))));
          } else if (snap.hasError) {
            times = Tx(QsrApiException.from(snap.error!).friendly, size: 13, c: C.mute);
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
              childAspectRatio: 2.4,
              children: [
                for (final x in slots)
                  Tap(
                    onTap: x['available'] == true
                        ? () => setState(() {
                              slot = '${x['start_at']}';
                              slotLabel = '${x['label']}';
                              err = null;
                            })
                        : null,
                    label: '${x['label']}${x['available'] == true ? '' : ', taken'}',
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 150),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: slot == '${x['start_at']}' ? C.ink : Colors.transparent,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: slot == '${x['start_at']}' ? C.ink : (x['available'] == true ? C.border : C.line)),
                      ),
                      child: Tx('${x['label']}', size: 13, w: w6, c: slot == '${x['start_at']}' ? C.bg : (x['available'] == true ? C.ink : C.faint), deco: x['available'] == true ? null : TextDecoration.lineThrough),
                    ),
                  ),
              ],
            );
          }
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Kicker('Guests'),
            const SizedBox(height: 8),
            SizedBox(
              height: 42,
              child: ListView(scrollDirection: Axis.horizontal, children: [
                for (var n = 1; n <= maxP; n++)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Chip2('$n', on: n == party, h: 42, size: 13, w: w6, onTap: () => setState(() {
                          party = n;
                          slot = null;
                        })),
                  ),
              ]),
            ),
            if (maxP < 20) Padding(padding: const EdgeInsets.only(top: 6), child: Tx('More than $maxP? Plan it with us under Events → Plan a private event.', size: 12, c: C.dim)),
            gap,
            Row(children: [const Expanded(child: Kicker('Time')), if (a['mode'] == 'SIMULATED') Tx('OpenTable · test mode', size: 11, c: C.faint)]),
            const SizedBox(height: 8),
            times,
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
              Chip2(label, on: ai == k, h: 34, size: 12, pad: 12, w: w4, onTap: () => setState(() => ai = k)),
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
          if (ai == 'pre') ...[const SizedBox(height: 10), Pill('Order Ahead', h: 42, size: 12, w: w7, ls: 1, onTap: () => context.go('/order'))],
          const SizedBox(height: 10),
          Tap(
            onTap: () => context.push('/concierge?q=${Uri.encodeComponent(ai == 'order' ? 'What should I order at ${r.name}?' : 'Tell me about ${r.name}')}'),
            label: 'Ask the concierge anything',
            child: Container(
              height: 42,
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
      gap,
      const Kicker('Special Requests'),
      const SizedBox(height: 8),
      Field(controller: notes, hint: 'Allergies, a surprise, anything we should know', lines: 3),
      gap,
      Panel(
        r: 14,
        pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(children: [
          const Diamond(size: 16),
          const SizedBox(width: 10),
          Expanded(
            child: Tx(
              l.signedIn ? '${l.tierName}: ${l.perks.take(2).join(' · ')}' : 'Join The Cut to earn ${l.earnRate} point for every \$1 on this visit.',
              size: 13,
              c: C.mute,
            ),
          ),
        ]),
      ),
      if (l.signedIn) ...[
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
      if (err != null) Padding(padding: const EdgeInsets.only(top: 14), child: Semantics(liveRegion: true, child: Tx(err!, size: 13, c: C.red, align: TextAlign.center))),
      gap,
      Pill(busy ? 'Booking…' : (slot == null ? 'Pick a Time' : 'Confirm · ${_dayLabel(day)} · $slotLabel'), onTap: busy || slot == null ? null : _confirm),
    ]);
  }

  Widget _done(BuildContext context, {Key? key}) {
    final b = booked ?? const {};
    Widget sq(String label, VoidCallback onTap) => Expanded(
          child: Tap(
            onTap: onTap,
            label: label,
            child: Container(
              height: 44,
              alignment: Alignment.center,
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: C.border)),
              child: Tx(label, size: 12, w: w6),
            ),
          ),
        );
    final start = DateTime.tryParse('${b['start_at']}')?.toLocal();
    final line = '${b['local_time'] ?? '${_dayLabel(day)} · $slotLabel'}';
    return ListView(key: key, padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 24), children: [
      const SizedBox(height: 24),
      Center(child: Container(width: 64, height: 64, alignment: Alignment.center, decoration: const BoxDecoration(shape: BoxShape.circle, color: C.ink), child: const Ic(Ic.check, size: 28, color: C.bg, stroke: 2.4))),
      const SizedBox(height: 10),
      DotTitle(b['status'] == 'PENDING' ? 'Requested' : 'You\'re booked', size: 26, align: TextAlign.center),
      const SizedBox(height: 10),
      Tx('It\'s in OpenTable, so ${r.name} has it. Changes you make there show up here too.', size: 14, c: C.mute, align: TextAlign.center, h: 1.45),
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
              if (b['seating_preference'] != null) KV('Seating', '${b['seating_preference']}', kColor: C.dim, pad: 10),
              if (b['table_label'] != null) KV('Table', '${b['table_label']}', kColor: C.dim, pad: 10),
              KV('Confirmation', '${b['confirmation'] ?? 'Pending'}', kColor: C.dim, pad: 10, last: true),
            ]),
          ),
        ]),
      ),
      const SizedBox(height: 18),
      Row(children: [
        sq('Add to calendar', () => calendarSheet(context, r.name, line, r.name, start: start)),
        const SizedBox(width: 8),
        sq('Book another', () => setState(() {
              step = 'book';
              slot = null;
              _avail = null;
            })),
        const SizedBox(width: 8),
        sq('Directions', () => launchUrl(Uri.parse('https://www.google.com/maps/search/?api=1&query=${Uri.encodeComponent('${r.name} Michigan')}'), mode: LaunchMode.externalApplication)),
      ]),
      const SizedBox(height: 18),
      Pill('View My Reservations', onTap: () => setState(() => step = 'list')),
      const SizedBox(height: 18),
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
    final past = [
      for (final r in l.reservations)
        if (!l.upcomingReservations.contains(r)) r,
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
                  height: 38,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: it == tab ? C.ink : Colors.transparent, borderRadius: BorderRadius.circular(999)),
                  child: Tx(it, size: 13, w: w6, c: it == tab ? C.bg : C.ink),
                ),
              ),
            ),
        ]),
      ),
      if (tab == 'Upcoming') ...[
        for (final it in items) BookingCard(it, key: ValueKey('${it.name}|${it.line}')),
        if (items.isEmpty) empty('Nothing booked yet.', 'Your tables and event RSVPs will live here.'),
      ] else if (past.isEmpty)
        empty('No past visits yet.', 'After you dine with us, your visits show here.')
      else
        for (final v in past)
          Panel(
            pad: const EdgeInsets.all(12),
            child: Row(children: [
              Pic(venueImg(v['store_id'] as String?), w: 60, h: 60, r: 12),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Tx(switch ('${v['status']}') { 'CANCELLED' => 'Cancelled', 'NO_SHOW' => 'Missed', 'FAILED' => 'Not booked', _ => 'Visited' }, size: 11, w: w7, ls: 2, upper: true, c: C.dim),
                  Tx('${v['store_name']}', size: 15, w: w6),
                  Tx('${v['local_time']} · ${v['party_size']} guests', size: 12, c: C.dim),
                ]),
              ),
            ]),
          ),
      Pill('Book a Table', onTap: () => context.go('/reserve')),
    ]);
  }
}
