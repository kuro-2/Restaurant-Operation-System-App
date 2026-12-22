// Private Events (PrivateEvents.dc.html): venues with email / call, the latest concepts,
// the event inquiry form and its confirmation. The Concierge can open the inquiry with a
// note already filled in. An inquiry goes to the events team through the backend; if that
// can't be reached, the guest gets a ready-to-send email (or a call) and is told so plainly.
import 'package:api_contracts/api_contracts.dart' show QsrApiException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../data.dart' show pcdRpc;
import '../live.dart';
import '../state.dart';
import '../ui.dart';

class _Venue {
  const _Venue(this.img, this.alt, this.kick, this.body, this.tags, this.contact, this.email, this.tel);
  final String img, alt, kick, body, contact, email, tel;
  final List<String> tags;
}

const _venues = [
  _Venue('8433c0fb912bf1eaccf157bd0f137d3d.jpg', 'Castle Hall, Downtown Detroit', 'Planning something bigger?',
      'The 3rd & 4th floors of the historic 1900 GAR Building, overlooking Beacon Park, with Sexy Steak’s kitchen directly below.',
      ['Grand Ballroom up to 180 seated, 250 strolling', 'Cass Hall & Adams Lounge up to 120 combined'], 'Castle Hall Events', 'tawney@primeconceptsdetroit.com', '+13134701233'),
  _Venue('e4ce3b2734dbfad314b93c8dd0ba1264.jpg', 'Wabeek Club, Bloomfield Hills', 'The Art of Hosting',
      'One ballroom overlooking Haines Lake and rolling greens, divisible for smaller groups. Corporate events & private celebrations, from vision to execution.', ['Up to 400 guests'],
      'Wabeek Club Events', 'events@wabeekcc.com', '+12485397116'),
  _Venue('b6f65779859acb697991bb1ec1be16c3.jpg', 'Aurora Italiana · The Capri Room, West Bloomfield', 'Coastal Italian', 'The Capri Room, with a dance floor, a private bar and full A/V.',
      ['Intimate dinners to full buyouts of up to 350', '10,000 sq ft'], 'The Capri Room Events', 'natasha@primeconceptsdetroit.com', '+12484102966'),
  _Venue('33e24cd0394e041bd0986a4bccdd9f82.jpg', 'Aurora Italiana, Commerce Township', 'Lakeside Italian',
      'Waterfront Italian on Union Lake, with two combinable upstairs rooms, balcony access and a private bar.', ['Up to 200 guests across two levels'],
      'Aurora Italiana · Commerce Events', 'natasha@primeconceptsdetroit.com', '+12484102966'),
  _Venue('7a1fc8317f5809e17f71adfc5a860c26.jpg', 'Sexy Steak, Downtown Detroit', 'Detroit, you’re so sexy',
      'Downtown’s premier steakhouse inside the castle-like GAR Building, with prime & halal-certified beef, an oyster bar and fresh pasta.', ['Main dining room up to 120', 'Second floor up to 100'],
      'Sexy Steak Events', 'tawney@primeconceptsdetroit.com', '+13134701233'),
  _Venue('c4ab20546a6840001682b1051e70723a.jpg', 'Prime29 Steakhouse, West Bloomfield', 'Classic. Dependable. Refined.',
      'Dry-aged prime cuts and award-winning service, from intimate seated dinners to daytime corporate functions.', ['Three private spaces', 'Up to 70 guests'],
      'Prime29 Steakhouse Events', 'natasha@primeconceptsdetroit.com', '+12484102966'),
  _Venue('f7ecc9dbcb22c77668401a230b945be4.jpg', 'Nara Sushi Lounge, West Bloomfield', 'Fire up the night',
      'Interactive hibachi tables, a sushi lounge with DJ booth & full A/V, and covered & outdoor patios. Energy built into the room.', ['Sushi Lounge up to 100', 'Lounge & Patio combinable'],
      'Nara Sushi Lounge Events', 'natasha@primeconceptsdetroit.com', '+12484102966'),
];

/// The events contact for a venue chip on the inquiry form ('Not sure yet' and Stoli's go to the
/// West Bloomfield team, who route it).
_Venue _venueFor(String? chip) {
  final k = (chip ?? '').toLowerCase();
  for (final v in _venues) {
    final first = k.split(' · ').last.split(' ').first;
    if (k.isNotEmpty && v.alt.toLowerCase().contains(k)) return v;
    if (k.startsWith('aurora') && v.alt.toLowerCase().contains(first)) return v;
  }
  return _venues.firstWhere((v) => v.contact.startsWith('Prime29'));
}

String _prettyTel(String tel) => tel.replaceFirstMapped(RegExp(r'^\+1(\d{3})(\d{3})(\d{4})$'), (m) => '(${m[1]}) ${m[2]}-${m[3]}');

class PrivateEventsScreen extends ConsumerStatefulWidget {
  const PrivateEventsScreen({super.key, this.note});
  final String? note; // from the Concierge
  @override
  ConsumerState<PrivateEventsScreen> createState() => _EventsState();
}

class _EventsState extends ConsumerState<PrivateEventsScreen> {
  String scr = 'list';
  String? type, venue, time, reachBy, err;
  Map<String, String> sent = {};
  bool sending = false;

  /// True when the inquiry reached the events team; false when the guest still has to send the email.
  bool delivered = false;
  String key = const Uuid().v4();
  final name = TextEditingController(), email = TextEditingController(), phone = TextEditingController();
  final date = TextEditingController(), guests = TextEditingController(), notes = TextEditingController();

  @override
  void initState() {
    super.initState();
    name.text = ref.read(liveProvider).fullName;
    email.text = ref.read(liveProvider).profile?['email'] as String? ?? ref.read(liveProvider).email ?? '';
    final nt = widget.note;
    if (nt != null && nt.isNotEmpty) {
      scr = 'inq';
      notes.text = 'From the Concierge: $nt';
      bool has(String p) => RegExp(p, caseSensitive: false).hasMatch(nt);
      type = has('corporate')
          ? 'Corporate'
          : has('birthday')
              ? 'Birthday'
              : has('wedding|engage')
                  ? 'Wedding & Engagement'
                  : has('holiday')
                      ? 'Holiday Party'
                      : has('rehearsal')
                          ? 'Rehearsal Dinner'
                          : has('brunch|social|party|gathering')
                              ? 'Social Gathering'
                              : null;
    }
  }

  @override
  void dispose() {
    for (final c in [name, email, phone, date, guests, notes]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<bool> _canOpen(String url) async {
    try {
      return await canLaunchUrl(Uri.parse(url));
    } catch (_) {
      return false;
    }
  }

  Future<void> _contact(_Venue v, bool mail) async {
    final subj = Uri.encodeComponent('Private event inquiry');
    const blue = Color(0xFF0A84FF);
    TextStyle sys(double s, {FontWeight w = FontWeight.w400, Color c = blue}) => TextStyle(fontSize: s, fontWeight: w, color: c);
    final apps = mail
        ? [
            ('Mail', 'mailto:${v.email}?subject=$subj'),
            // only the mail apps this phone actually has
            for (final (n, u) in [('Gmail', 'googlegmail://co?to=${v.email}&subject=$subj'), ('Outlook', 'ms-outlook://compose?to=${v.email}&subject=$subj')])
              if (await _canOpen(u)) (n, u),
          ]
        : [('Call ${_prettyTel(v.tel)}', 'tel:${v.tel}')];
    if (!mounted) return;
    showModalBottomSheet(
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
                    child: Text(mail ? 'Email ${v.contact}' : v.contact, textAlign: TextAlign.center, style: sys(13, c: const Color(0xFF9A9AA0))),
                  ),
                  for (final (i, (label, url)) in apps.indexed)
                    Tap(
                      onTap: () async {
                        Navigator.pop(c);
                        if (!await _open(url) && mounted) toast(context, mail ? 'No mail app found. Write to ${v.email}.' : 'Call ${_prettyTel(v.tel)}.');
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

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: scr == 'list',
        onPopInvokedWithResult: (did, _) {
          if (!did) setState(() => scr = 'list');
        },
        child: ColoredBox(
          color: C.bg,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            child: switch (scr) {
              'inq' => KeyedSubtree(key: const ValueKey('i'), child: _inquiry(context)),
              'sent' => KeyedSubtree(key: const ValueKey('s'), child: _sent(context)),
              _ => KeyedSubtree(key: const ValueKey('l'), child: _list(context)),
            },
          ),
        ),
      );

  Widget _tag(String t) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
        child: Tx(t, size: 12, c: C.soft),
      );

  Widget _list(BuildContext context) => PcdPage(children: [
        Header('Private Events', sub: 'One hospitality group. Every kind of occasion.', back: true, onBack: () => context.canPop() ? context.pop() : context.go('/reserve?view=events')),
        Tx('Daytime and evening bookings throughout the week, with dedicated support from our event coordinators.', size: 14, c: C.mute, h: 1.5),
        const Kicker('Our Venues'),
        for (final v in _venues)
          Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(18), border: Border.all(color: C.border)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Semantics(label: v.alt, image: true, child: AspectRatio(aspectRatio: 1076 / 651, child: Pic(v.img))),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Tx(v.kick, size: 11, w: w7, ls: 2, c: C.red, upper: true),
                  const SizedBox(height: 8),
                  Tx(v.body, size: 14, c: C.soft, h: 1.5),
                  const SizedBox(height: 8),
                  Wrap(spacing: 6, runSpacing: 6, children: [for (final t in v.tags) _tag(t)]),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(child: Pill('Email', h: 44, size: 12, ls: 1, onTap: () => _contact(v, true))),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Tap(
                        onTap: () => _contact(v, false),
                        label: 'Call',
                        child: Container(
                          height: 44,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
                          child: Tx('Call', size: 12, w: w6, ls: 1, upper: true),
                        ),
                      ),
                    ),
                  ]),
                ]),
              ),
            ]),
          ),
        const Padding(padding: EdgeInsets.only(top: 6), child: Kicker('The Latest Concepts')),
        Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(18), border: Border.all(color: C.border)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Semantics(
              label: 'The Boat House, Walled Lake, coming 2027, and Stoli’s, West Bloomfield, buyouts up to 160',
              image: true,
              child: AspectRatio(aspectRatio: 1200 / 599, child: Pic('73671a2893ff1be8c94f6026c6007078.jpg')),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text.rich(TextSpan(style: ts(14, c: C.soft, h: 1.5), children: [
                  TextSpan(text: 'The Boat House. ', style: ts(14, w: w7, h: 1.5)),
                  const TextSpan(
                      text:
                          'Prime Concepts Detroit has acquired The Beach Tiki Bar & Boil on the shores of Walled Lake. The Beach stays open as it is until renovation begins in spring 2027, then reopens as The Boat House, a kitchen, bar & café.'),
                ])),
                const SizedBox(height: 10),
                Text.rich(TextSpan(style: ts(14, c: C.soft, h: 1.5), children: [
                  TextSpan(text: 'Stoli’s. ', style: ts(14, w: w7, h: 1.5)),
                  const TextSpan(text: 'A neighborhood tavern named for our own Stoli, with pool tables, darts and trivia on Tuesdays. Full buyouts for up to 160 guests.'),
                ])),
                const SizedBox(height: 10),
                Tap(
                  onTap: () => launchUrl(Uri.parse('https://eatatstolis.com/'), mode: LaunchMode.externalApplication),
                  child: Tx('eatatstolis.com', size: 13, w: w6, deco: TextDecoration.underline),
                ),
              ]),
            ),
          ]),
        ),
        Pill('Book an Event', onTap: () => setState(() {
              scr = 'inq';
              err = null;
            })),
      ]);

  Widget _chips(List<String> items, String? value, ValueChanged<String?> pick) => Wrap(spacing: 8, runSpacing: 8, children: [
        for (final it in items)
          Semantics(
            selected: it == value,
            child: Chip2(it, on: it == value, h: 44, size: 13, pad: 14, onTap: () => setState(() {
                  pick(it == value ? null : it);
                  err = null;
                })),
          ),
      ]);

  Widget _lbl(String label, Widget f) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [Tx(label, size: 13, w: w6), const SizedBox(height: 6), f]);

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      firstDate: now,
      lastDate: now.add(const Duration(days: 730)),
      initialDate: now.add(const Duration(days: 30)),
      builder: (c, child) => Theme(
        data: ThemeData.dark().copyWith(colorScheme: const ColorScheme.dark(primary: C.ink, onPrimary: C.bg, surface: C.card, onSurface: C.ink)),
        child: child!,
      ),
    );
    if (d != null) setState(() => date.text = '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}');
  }

  Widget _inquiry(BuildContext context) => PcdPage(gap: 18, children: [
        Header('Event Inquiry', sub: 'Tell us about your occasion and our events team will be in touch.', back: true, onBack: () => setState(() => scr = 'list')),
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Kicker('The Occasion'),
          const SizedBox(height: 10),
          _chips(const ['Corporate', 'Birthday', 'Wedding & Engagement', 'Holiday Party', 'Rehearsal Dinner', 'Social Gathering', 'Other'], type, (v) => type = v),
        ]),
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Kicker('Preferred Venue'),
          const SizedBox(height: 10),
          _chips(const ['Castle Hall', 'Wabeek Club', 'Aurora Italiana · The Capri Room', 'Aurora Italiana · Commerce', 'Sexy Steak', 'Prime29 Steakhouse', 'Nara Sushi Lounge', 'Stoli’s', 'Not sure yet'],
              venue, (v) => venue = v),
        ]),
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Kicker('Date & Guests'),
          const SizedBox(height: 12),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: _lbl(
                'Event date',
                Tap(
                  onTap: _pickDate,
                  label: 'Event date',
                  child: Container(
                    height: 48,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    alignment: Alignment.centerLeft,
                    decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(12), border: Border.all(color: C.border)),
                    child: Row(children: [
                      Expanded(child: Tx(date.text.isEmpty ? 'mm/dd/yyyy' : date.text, size: 14, c: date.text.isEmpty ? C.faint : C.ink)),
                      const Ic(Ic.calendar, size: 16, color: C.dim),
                    ]),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(child: _lbl('Guests', Field(controller: guests, hint: 'e.g. 40', h: 48, keyboard: TextInputType.number))),
          ]),
          const SizedBox(height: 12),
          _lbl('Time of day', _chips(const ['Daytime', 'Evening'], time, (v) => time = v)),
        ]),
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Kicker('Your Details'),
          const SizedBox(height: 12),
          _lbl('Full name', Field(controller: name, hint: 'First and last name', h: 48, autofill: const [AutofillHints.name])),
          const SizedBox(height: 12),
          _lbl('Email', Field(controller: email, hint: 'you@email.com', h: 48, keyboard: TextInputType.emailAddress, autofill: const [AutofillHints.email])),
          const SizedBox(height: 12),
          _lbl('Phone', Field(controller: phone, hint: '(248) 000-0000', h: 48, keyboard: TextInputType.phone, autofill: const [AutofillHints.telephoneNumber])),
          const SizedBox(height: 12),
          _lbl('Best way to reach you', _chips(const ['Email', 'Phone', 'Text'], reachBy, (v) => reachBy = v)),
        ]),
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Kicker('Tell Us More'),
          const SizedBox(height: 6),
          Field(controller: notes, hint: 'Menu ideas, budget, A/V, décor or anything else we should know', lines: 4),
        ]),
        if (err != null) Tx(err!, size: 13, c: C.red),
        Pill(sending ? 'Sending…' : 'Send Inquiry', onTap: sending ? null : _send),
      ]);

  Future<bool> _open(String url) async {
    try {
      return await launchUrl(Uri.parse(url));
    } catch (_) {
      return false;
    }
  }

  /// The inquiry, written out for the events team's inbox.
  String _body(Map<String, String> r) => [
        'Occasion: ${r['type']}',
        'Venue: ${r['venue']}',
        'Date: ${_fmtDate(r['date'] ?? '')}${(r['time'] ?? '').isNotEmpty ? ' · ${r['time']}' : ''}',
        'Guests: ${(r['guests'] ?? '').isEmpty ? 'To be confirmed' : r['guests']}',
        'Name: ${r['name']}',
        'Email: ${r['email']}',
        if ((r['phone'] ?? '').isNotEmpty) 'Phone: ${r['phone']}',
        'Best way to reach me: ${r['reachBy']}',
        if ((r['notes'] ?? '').isNotEmpty) '\n${r['notes']}',
      ].join('\n');

  String _mailto(Map<String, String> r) {
    final v = _venueFor(r['venue']);
    return 'mailto:${v.email}?subject=${Uri.encodeComponent('Private event inquiry · ${r['type']} · ${r['venue']}')}&body=${Uri.encodeComponent(_body(r))}';
  }

  Future<void> _send() async {
    String? e;
    if (type == null) {
      e = 'Choose the occasion.';
    } else if (venue == null) {
      e = 'Choose a venue, or Not sure yet.';
    } else if (name.text.trim().isEmpty) {
      e = 'Add your name.';
    } else if (!RegExp(r'^\S+@\S+\.\S+$').hasMatch(email.text.trim())) {
      e = 'Add a valid email.';
    } else if ((reachBy == 'Phone' || reachBy == 'Text') && phone.text.trim().length < 7) {
      e = 'Add a phone number so we can ${reachBy == 'Text' ? 'text' : 'call'} you.';
    }
    if (e != null) {
      setState(() => err = e);
      return;
    }
    final rec = {
      'name': name.text.trim(),
      'email': email.text.trim(),
      'phone': phone.text.trim(),
      'date': date.text,
      'guests': guests.text.trim(),
      'notes': notes.text.trim(),
      'type': type!,
      'venue': venue!,
      'time': time ?? '',
      'reachBy': reachBy ?? 'Email',
    };
    setState(() {
      sending = true;
      err = null;
    });
    var ok = false;
    String? reference;
    // the restaurant the inquiry is for, when the venue is one of ours ('Not sure yet' has none)
    final chip = rec['venue']!.toLowerCase();
    final storeId = venues().where((v) => v.storeId != null && chip.isNotEmpty && (chip.startsWith(v.name.toLowerCase()) || v.name.toLowerCase().startsWith(chip))).firstOrNull?.storeId;
    try {
      final out = await pcdRpc('submit_event_inquiry', {
        'p': {
          'brand_id': pcdBrandId,
          'store_id': ?storeId,
          'occasion': rec['type'],
          'venue': rec['venue'],
          'date': rec['date'],
          'guests': rec['guests'],
          'time_of_day': rec['time'],
          'name': rec['name'],
          'email': rec['email'],
          'phone': rec['phone'],
          'reach_by': rec['reachBy'],
          'notes': rec['notes'],
          'idempotency_key': key,
        },
      });
      ok = true;
      if (out is Map && out['reference'] != null) reference = '${out['reference']}';
    } catch (x) {
      final q = QsrApiException.from(x);
      // the events team's own answer (a bad email or phone, too many inquiries today): fix it here
      if (q.code == 'P0001') {
        if (mounted) {
          setState(() {
            sending = false;
            err = q.friendly;
          });
        }
        return;
      }
      // not reachable (or not set up yet): the guest sends it by email instead, and we say so
      debugPrint('Event inquiry not sent online: ${q.friendly}');
    }
    if (!mounted) return;
    ref.read(pcdProvider.notifier).edit((d) => d['inquiries'] = [
          {...rec, 'at': DateTime.now().millisecondsSinceEpoch, 'sent': ok},
          ...((d['inquiries'] as List?) ?? []),
        ]);
    setState(() {
      sending = false;
      delivered = ok;
      sent = {...rec, 'reference': ?reference};
      scr = 'sent';
      if (ok) {
        key = const Uuid().v4();
        type = venue = time = reachBy = err = null;
        notes.clear();
        date.clear();
        guests.clear();
      }
    });
  }

  String _fmtDate(String d) {
    if (d.isEmpty) return 'Flexible';
    final t = DateTime.tryParse(d);
    if (t == null) return d;
    const wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${wd[t.weekday - 1]}, ${m[t.month - 1]} ${t.day}, ${t.year}';
  }

  Widget _sent(BuildContext context) {
    final reach = sent['reachBy'] ?? 'Email';
    final rows = [
      ('Occasion', sent['type'] ?? ''),
      ('Venue', sent['venue'] ?? ''),
      ('Date', _fmtDate(sent['date'] ?? '') + ((sent['time'] ?? '').isNotEmpty ? ' · ${sent['time']}' : '')),
      ('Guests', (sent['guests'] ?? '').isEmpty ? 'To be confirmed' : sent['guests']!),
    ];
    return Padding(
      padding: EdgeInsets.fromLTRB(24, topPad(context), 24, 24),
      child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Kicker(delivered ? 'Inquiry Received' : 'Almost There'),
        const SizedBox(height: 8),
        DotTitle(delivered ? 'Thank you, ${(sent['name'] ?? '').split(' ').first}' : 'Your email is ready to send', size: 28, h: 1.2),
        const SizedBox(height: 8),
        Semantics(
          liveRegion: true,
          child: Tx(
            delivered
                ? 'Our events team will reach out by ${reach == 'Email' ? 'email' : reach == 'Text' ? 'text' : 'phone'} to start planning.'
                : 'We couldn\'t send it from the app just now. Tap below to email ${_venueFor(sent['venue']).contact} with your details filled in, or give them a call.',
            size: 14,
            c: C.mute,
            h: 1.5,
          ),
        ),
        const SizedBox(height: 18),
        Panel(
          pad: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Column(children: [for (final (i, (k, v)) in rows.indexed) KV(k, v, kColor: C.dim, pad: 10, last: i == rows.length - 1)]),
        ),
        if (delivered && sent['reference'] != null) ...[
          const SizedBox(height: 10),
          Tx('Reference ${sent['reference']}', size: 12, c: C.dim),
        ],
        const SizedBox(height: 18),
        if (!delivered) ...[
          Pill('Email the Events Team', onTap: () async {
            if (!await _open(_mailto(sent)) && mounted) toast(this.context, 'No mail app found. Write to ${_venueFor(sent['venue']).email}.');
          }),
          const SizedBox(height: 10),
          Pill('Call ${_prettyTel(_venueFor(sent['venue']).tel)}', outline: true, onTap: () => _open('tel:${_venueFor(sent['venue']).tel}')),
          const SizedBox(height: 10),
          Center(
            child: Tap(
              onTap: () => setState(() => scr = 'inq'),
              label: 'Edit inquiry',
              child: SizedBox(height: 44, child: Center(child: Tx('Edit inquiry', size: 13, c: C.mute, deco: TextDecoration.underline))),
            ),
          ),
        ] else
          Pill('Back to Private Events', onTap: () => setState(() => scr = 'list')),
      ]),
    );
  }
}
