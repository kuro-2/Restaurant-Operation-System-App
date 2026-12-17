// Reserve (Reserve.dc.html): your upcoming tables and RSVPs, the restaurant list with
// filters, the events tab, the booking form with the concierge, the confirmation, and
// My Reservations (MyReservations.dc.html). Includes the add-to-calendar sheet.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data.dart';
import '../state.dart';
import '../ui.dart';

// ---------- Upcoming items shared by Reserve and My Reservations ----------

class Upcoming {
  Upcoming({required this.kind, required this.name, required this.line, required this.tag, required this.img, this.where, this.rsvp = false, this.index});
  final String kind, name, line, tag, img;
  final String? where;
  final bool rsvp;
  final int? index; // booking index, for "I've arrived"
}

List<Upcoming> upcoming(PcdState s) => [
      for (final (i, b) in s.bookings.indexed)
        Upcoming(kind: 'Table', name: b['name'] as String, line: b['line'] as String, tag: 'Confirmed', img: b['img'] as String, index: i),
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
  bool confirming = false;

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
                      small('Yes, Cancel', () {
                        ref.read(pcdProvider.notifier).edit((d) {
                          if (it.rsvp) {
                            d.remove('rsvp');
                          } else {
                            final bs = ((d['bookings'] as List?) ?? []).toList();
                            final j = bs.indexWhere((b) => (b as Map)['name'] == it.name && b['line'] == it.line);
                            if (j >= 0) bs.removeAt(j);
                            d['bookings'] = bs;
                          }
                        });
                        setState(() => confirming = false);
                      }, solid: true),
                    ]),
                  ]),
                )
              : Row(children: [
                  small('Add to Calendar', () => calendarSheet(context, it.name, it.line, it.where ?? it.name), icon: const Ic(Ic.calendar, size: 15)),
                  const SizedBox(width: 8),
                  small('Cancel', () => setState(() => confirming = true)),
                ]),
        ),
        if (widget.canDine && !it.rsvp)
          Align(
            alignment: Alignment.centerLeft,
            child: Tap(
              onTap: () => ref.read(pcdProvider.notifier).edit((d) {
                final bs = ((d['bookings'] as List?) ?? []).toList();
                if (it.index == null || it.index! >= bs.length) return;
                final bk = bs.removeAt(it.index!) as Map;
                d['bookings'] = bs;
                d['dining'] = {'name': bk['name'], 'img': bk['img'], 'line': bk['line'], 'table': 12, 'stage': 0, 'at': DateTime.now().millisecondsSinceEpoch};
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

Future<void> calendarSheet(BuildContext context, String name, String line, String where) {
  final w = _when(line);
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
  bool notify = false;
  String d = 'Sat, Dec 12', p = '4', t = '8:15 PM', seat = 'Booth', occ = 'None';
  String? ai;
  bool? tcBook;

  Resto get r => restaurants[sel];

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
    final mine = upcoming(s);
    final shown = cat == 'All' ? restaurants : restaurants.where((r) => r.cat == cat).toList();
    return ListView(key: key, padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 24), children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: Header('Reserve', sub: rtab == 'Events' ? 'What\'s happening across PCD.' : 'Book any PCD table. Synced with OpenTable and Resy.')),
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
          for (final (i, label) in const ['Tonight', '2 guests', '7:30 PM'].indexed) ...[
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
          for (final c in const ['All', 'Steak', 'Italian', 'Sushi', 'Bar']) Chip2(c, on: c == cat, h: 36, size: 13, pad: 14, onTap: () => setState(() => cat = c)),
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
                  Tx(r.soon ? 'Coming 2027 · Walled Lake' : 'The Cut: 10% off food · earn points', size: 11, c: C.mute),
                ]),
              ),
              const SizedBox(width: 8),
              Pill(r.soon ? (notify ? 'On the List' : 'Notify Me') : 'Reserve', h: 36, size: 12, w: w7, ls: 1, expand: false, pad: 14, onTap: () {
                if (r.soon) {
                  setState(() => notify = true);
                } else {
                  setState(() {
                    sel = restaurants.indexOf(r);
                    step = 'book';
                    ai = null;
                    tcBook = null;
                  });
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
                Pill('Reserve', h: 40, size: 12, w: w7, ls: 1, expand: false, pad: 16, onTap: () => setState(() {
                      rtab = 'Tables';
                      sel = 3;
                      step = 'book';
                    })),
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

  Widget _book(BuildContext context, PcdState s, {Key? key}) {
    final card = tcBook ?? s.tableCard;
    final who = s.guest ? 'Jordan' : 'Rachel';
    final replies = {
      'occ': 'Tell me the occasion and I\'ll let the ${r.name} team know before you arrive.',
      'allergy': 'Tell me what to avoid. I\'ll add it to your booking and send it to the kitchen.',
      'order': 'I\'ll pull a few picks from the ${r.name} menu based on your past visits and send them with your confirmation.',
      'pre': 'Done. I\'ll have your order from ${r.name} started when you check in, so it hits the table soon after you sit. Review it below.',
      'time': 'For $p guests, $t works. Want me to hold a booth with your Diamond priority seating?',
    };
    final gap = const SizedBox(height: 18);
    return ListView(key: key, padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 24), children: [
      Header(r.name, sub: r.type, back: true, onBack: () => setState(() => step = 'list')),
      gap,
      Pic(r.img, h: 170, w: double.infinity, r: 16),
      gap,
      _opts('Date', const ['Tonight', 'Sat, Dec 12', 'Sun, Dec 13', 'Mon, Dec 14'], d, (v) => setState(() => d = v)),
      gap,
      _opts('Guests', const ['1', '2', '3', '4', '5', '6+'], p, (v) => setState(() => p = v)),
      gap,
      _opts('Time', const ['6:30 PM', '7:00 PM', '7:30 PM', '7:45 PM', '8:15 PM', '8:45 PM'], t, (v) => setState(() => t = v), grid: true),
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
          if (ai == 'pre') ...[const SizedBox(height: 10), Pill('Review Order', h: 42, size: 12, w: w7, ls: 1, onTap: () => context.go('/order'))],
          const SizedBox(height: 10),
          Tap(
            onTap: () => context.push('/concierge'),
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
      _opts('Seating', const ['Booth', 'Table', 'Bar'], seat, (v) => setState(() => seat = v)),
      gap,
      _opts('Occasion', const ['None', 'Birthday', 'Anniversary', 'Business'], occ, (v) => setState(() => occ = v)),
      gap,
      const Kicker('Special Requests'),
      const SizedBox(height: 8),
      const Field(hint: 'Allergies, a surprise, anything we should know', lines: 3),
      gap,
      Panel(
        r: 14,
        pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(children: [
          const Diamond(size: 16),
          const SizedBox(width: 10),
          Expanded(child: Tx(s.guest ? 'PCD guest: earn points toward The Cut on this visit.' : 'Diamond: priority seating and 10% off food apply.', size: 13, c: C.mute)),
        ]),
      ),
      if (!s.guest) ...[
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
                    Tx('Reserved for The Cut · Diamond Member Rachel Malvich', size: 12, c: C.dim),
                  ]),
                ),
                const SizedBox(width: 12),
                Toggle(on: card),
              ]),
            ),
          ),
        ),
      ],
      gap,
      Pill('Confirm Reservation', onTap: () {
        ref.read(pcdProvider.notifier).edit((dm) {
          dm['bookings'] = [
            {'name': r.name, 'img': r.img, 'tableCard': card, 'line': '$d · $t · $p guests'},
            ...((dm['bookings'] as List?) ?? []),
          ];
        });
        setState(() => step = 'done');
      }),
    ]);
  }

  Widget _done(BuildContext context, {Key? key}) {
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
    return ListView(key: key, padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 24), children: [
      const SizedBox(height: 24),
      Center(child: Container(width: 64, height: 64, alignment: Alignment.center, decoration: const BoxDecoration(shape: BoxShape.circle, color: C.ink), child: const Ic(Ic.check, size: 28, color: C.bg, stroke: 2.4))),
      const SizedBox(height: 10),
      const DotTitle('You\'re booked', size: 26, align: TextAlign.center),
      const SizedBox(height: 10),
      Tx('We\'ll remind you one week and two days before.', size: 14, c: C.mute, align: TextAlign.center),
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
              KV('Date', d, kColor: C.dim, pad: 10),
              KV('Time', t, kColor: C.dim, pad: 10),
              KV('Guests', p, kColor: C.dim, pad: 10),
              KV('Seating', seat, kColor: C.dim, pad: 10),
              KV('Confirmation', '#[000000]', kColor: C.dim, pad: 10, last: true),
            ]),
          ),
        ]),
      ),
      const SizedBox(height: 18),
      Row(children: [
        sq('Add to calendar', () => calendarSheet(context, r.name, '$d · $t', r.name)),
        const SizedBox(width: 8),
        sq('Modify', () => setState(() => step = 'book')),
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
    final items = upcoming(s);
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
      ] else if (s.dined.isEmpty)
        empty('No past visits yet.', 'After you dine with us, your visits and receipts show here.')
      else
        for (final v in s.dined)
          Panel(
            pad: const EdgeInsets.all(12),
            child: Row(children: [
              Pic(v['img'] as String, w: 60, h: 60, r: 12),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Tx('Visited', size: 11, w: w7, ls: 2, upper: true, c: C.dim),
                  Tx(v['name'] as String, size: 15, w: w6),
                  Tx((v['line'] ?? '') as String, size: 12, c: C.dim),
                ]),
              ),
            ]),
          ),
      Pill('Book a Table', onTap: () => context.go('/reserve')),
    ]);
  }
}
