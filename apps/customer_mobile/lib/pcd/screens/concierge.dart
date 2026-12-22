// The PCD Concierge. A search-based assistant that runs on the phone: it understands what the
// guest is asking (booking, ordering, hours, menus, dietary needs, events, points…), pulls the
// answer from the restaurant's knowledge base (PCD Kitchen → Concierge; built-in PCD guide as the
// base) and remembers the conversation. Its cards act for real: book through OpenTable, open a
// restaurant's menu, cancel a booking, show points and offers. No language model, no network for
// replies. Past chats live in chat history.
import 'dart:async';

import 'package:api_contracts/api_contracts.dart' show QsrApiException, asJson;
import 'package:concierge_engine/concierge_engine.dart' as ce;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../data.dart';
import '../live.dart';
import '../state.dart';
import '../ui.dart';
import 'reserve.dart' show bookTable, bookingProblem;

typedef Msg = Map<String, dynamic>; // {who: 'me'|'ai', text, card?, chips?}

/// The knowledge base: the built-in PCD guide with the restaurant's own edits on top.
ce.KnowledgeBase conciergeKb() => ce.KnowledgeBase.fromJson(ce.KnowledgeBase.merge(ce.pcdDefaultKnowledge, brandStore.config.concierge));

class ConciergeScreen extends ConsumerStatefulWidget {
  const ConciergeScreen({super.key, this.ask});
  final String? ask;
  @override
  ConsumerState<ConciergeScreen> createState() => _ConciergeState();
}

class _ConciergeState extends ConsumerState<ConciergeScreen> {
  late List<Msg> msgs;
  bool busy = false, hist = false;
  int? histIdx;
  final input = TextEditingController();
  final scroll = ScrollController();
  late final PcdStore store;
  Timer? _typing;
  late ce.KnowledgeBase kb = conciergeKb();
  late ce.Concierge bot = ce.Concierge(kb);
  ce.ConvState conv = const ce.ConvState();
  List<String> chips = const [];

  String get name => brandStore.config.text('concierge_name', kb.persona.name);
  List<String> get prompts => chips.isNotEmpty ? chips : (kb.persona.prompts.isNotEmpty ? kb.persona.prompts : const ['Book dinner tonight', 'What\'s open late?', 'Order sushi', 'My points']);

  ce.ConciergeContext _ctx() {
    final l = ref.read(liveProvider);
    return ce.ConciergeContext(
      now: DateTime.now(),
      firstName: l.first,
      member: l.isMember,
      tierName: l.isMember ? l.tierName : null,
      points: l.isMember ? l.points : null,
      pointsValueCents: l.isMember ? l.pointsValueCents : null,
      pointsLabel: l.pointsLabel,
      earnRate: l.earnRate,
      nextTierName: l.nextTier?['name'] as String?,
      toNextTier: l.nextTier == null ? null : l.toNextTier,
      perk: l.isMember && l.perks.isNotEmpty ? '${l.tierName} perk: ${l.perks.length > 1 ? l.perks[1] : l.perks.first}.' : null,
      offers: [
        for (final o in l.offers)
          if (o['source'] != 'TOAST') {'title': o['title'], 'subtitle': o['subtitle'], if (o['code'] != null) 'code': o['code']},
      ],
      upcoming: [
        for (final r in l.upcomingReservations) {'spot': r['store_name'], 'line': '${r['local_time']} · ${r['party_size']} guests', 'id': r['id']},
      ],
    );
  }

  Msg get _greeting => {'who': 'ai', 'text': bot.greeting(_ctx())};

  @override
  void initState() {
    super.initState();
    store = ref.read(pcdProvider.notifier);
    msgs = [_greeting];
    brandStore.addListener(_kbChanged);
    final q = widget.ask;
    if (q != null && q.trim().isNotEmpty) WidgetsBinding.instance.addPostFrameCallback((_) => _send(q));
  }

  void _kbChanged() {
    kb = conciergeKb();
    bot = ce.Concierge(kb);
  }

  @override
  void dispose() {
    brandStore.removeListener(_kbChanged);
    _typing?.cancel();
    _archive();
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  void _archive() {
    if (!msgs.any((m) => m['who'] == 'me')) return;
    final ms = msgs.where((m) => m['text'] != 'Typing…').map((m) => {'who': m['who'], 'text': m['text']}).toList();
    final h = store.chats();
    if (h.isEmpty || h.first['msgs'].toString() != ms.toString()) h.insert(0, {'at': DateTime.now().millisecondsSinceEpoch, 'msgs': ms});
    store.saveChats(h);
  }

  void _down() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (scroll.hasClients) scroll.animateTo(scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 260), curve: Curves.easeOut);
      });

  void _send(String text) {
    text = text.trim();
    if (text.isEmpty || busy) return;
    final r = bot.reply(text, conv, _ctx());
    conv = r.state;
    setState(() {
      busy = true;
      chips = const [];
      msgs = [
        ...msgs,
        {'who': 'me', 'text': text},
        {'who': 'ai', 'text': 'Typing…'},
      ];
    });
    _down();
    // a short pause so it reads like a reply, longer for longer answers
    _typing = Timer(Duration(milliseconds: (350 + r.text.length * 3).clamp(400, 1100)), () {
      if (!mounted) return;
      setState(() {
        msgs = [...msgs]..last = {'who': 'ai', 'text': r.text, 'card': ?r.card};
        chips = r.chips;
        busy = false;
      });
      _down();
    });
  }

  void _followUp(int i, Map<String, dynamic> patch, String line) {
    setState(() {
      msgs = [...msgs];
      msgs[i] = {...msgs[i], 'card': {...(msgs[i]['card'] as Map<String, dynamic>), ...patch}};
      if (line.isNotEmpty) {
        msgs.add({'who': 'ai', 'text': line});
        chips = const [];
      }
    });
    _down();
  }

  void _leave() => context.canPop() ? context.pop() : context.go('/home');

  ce.Venue? _venue(Object? key) => kb.venues.where((v) => v.key == key).firstOrNull;

  String? _storeFor(Map<String, dynamic> c) {
    final id = c['store_id'] as String?;
    if (id != null) return id;
    final key = c['venue_key'] ?? c['first'] ?? c['key'];
    return _venue(key)?.storeId ?? venues().where((v) => v.key == key).firstOrNull?.storeId;
  }

  /// Cards with a booking in flight (a second tap never starts a second booking).
  final Set<int> _booking = {};

  /// Looks up the card's time on OpenTable. An exact match with no cover books straight away;
  /// a cover is shown first (paid on Toast before OpenTable), and a different time is only
  /// offered, never booked without the guest choosing it.
  Future<void> _bookCard(int i, Map<String, dynamic> c) async {
    if (_booking.contains(i)) return;
    final storeId = _storeFor(c);
    final l = ref.read(liveProvider);
    if (storeId == null) {
      _followUp(i, {}, 'That one doesn\'t take online bookings yet. Want me to suggest another spot?');
      return;
    }
    if (!l.canTransact) {
      _followUp(i, {}, 'Sign in on The Cut (or add your name and number in Reserve) and I\'ll book it for you.');
      context.go('/reserve');
      return;
    }
    final date = DateTime.tryParse('${c['date']}') ?? DateTime.now();
    final party = (c['party'] as num?)?.toInt() ?? 2;
    final want = '${c['time'] ?? '19:30'}';
    _booking.add(i);
    _followUp(i, {'busy': true, 'store_id': storeId, 'spot': c['spot'], if (c['occ'] != null) 'occ': c['occ']}, '');
    try {
      final a = await api.availability(storeId, date, party);
      final slots = [
        for (final s in (a['slots'] as List? ?? const []))
          if ((s as Map)['available'] == true) asJson(s),
      ];
      if (slots.isEmpty) {
        _followUp(i, {'busy': false}, (a['message'] as String?) ?? 'Nothing is open for $party on that day at ${c['spot']}. Want to try another day or another restaurant?');
        return;
      }
      int mins(String t) => int.parse(t.split(':')[0]) * 60 + int.parse(t.split(':')[1]);
      slots.sort((x, y) => (mins('${x['time']}') - mins(want)).abs().compareTo((mins('${y['time']}') - mins(want)).abs()));
      // live OpenTable times carry no cover: the backend quotes the few we offer
      final exact = slots.first['time'] == want ? await quoteSlotCover(storeId, party, slots.first) : null;
      final alts = <Map<String, dynamic>>[];
      for (final s0 in slots.take(3)) {
        final s = await quoteSlotCover(storeId, party, s0);
        alts.add({...s, 'cover_view': _coverJson(coverFor(a, s, party))});
      }
      if (exact == null) {
        final names = [for (final s in alts) '${s['label']}'];
        _followUp(i, {'busy': false, 'alts': alts, 'party': party}, '${ce.clockFull(mins(want))} isn\'t open at ${c['spot']}. The closest times are ${_list(names)}. Tap one and I\'ll book it.');
        return;
      }
      final cover = coverFor(a, exact, party);
      if (cover.any) {
        _followUp(i, {'busy': false, 'pick': {...exact, 'cover_view': _coverJson(cover)}, 'party': party},
            '${exact['label']} is open. ${coverLine(cover, party, cents)}${cover.policy.isNotEmpty ? ' ${cover.policy}' : ''}');
        return;
      }
      _booking.remove(i);
      await _bookSlot(i, {...c, 'store_id': storeId, 'party': party}, exact);
    } catch (e) {
      _followUp(i, {'busy': false}, QsrApiException.from(e).friendly);
    } finally {
      _booking.remove(i);
    }
  }

  Map<String, dynamic> _coverJson(Cover c) => {'total_cents': c.totalCents, 'per_guest_cents': c.perGuestCents, 'label': c.label, 'policy': c.policy};

  String _list(List<String> xs) => xs.length < 2 ? xs.join() : '${xs.sublist(0, xs.length - 1).join(', ')} and ${xs.last}';

  /// Books one chosen time under the cover rule (Toast first when there is a cover).
  Future<void> _bookSlot(int i, Map<String, dynamic> c, Map<String, dynamic> slot) async {
    if (_booking.contains(i)) return;
    _booking.add(i);
    final party = (c['party'] as num?)?.toInt() ?? 2;
    final key = (c['key'] as String?) ?? const Uuid().v4();
    _followUp(i, {'busy': true, 'key': key}, '');
    try {
      final out = await bookTable(
        context,
        ref,
        {
          'store_id': c['store_id'],
          'start_at': slot['start_at'],
          'party_size': party,
          if ((c['occ'] as String?)?.isNotEmpty == true) 'occasion': c['occ'],
          ...slotBookingFields(slot, coverFor(const {}, slot, party)),
          'idempotency_key': key,
        },
        title: '${c['spot']} · ${slot['label']}',
      );
      if (!mounted) return;
      final r = out.reservation;
      if (out.ok) {
        final asked = out.state == BookingState.requested;
        _followUp(
          i,
          {'open': false, 'busy': false, 'requested': asked, 'line': '${r['local_time']} · $party guests', 'confirmation': r['confirmation'], 'alts': null, 'pick': null},
          asked
              ? 'Request sent to ${c['spot']} for ${r['local_time']}. OpenTable is confirming it; you\'ll see it as Confirmed in Reserve.'
              : 'Booked at ${c['spot']}, ${r['local_time']}.${r['confirmation'] != null ? ' Confirmation ${r['confirmation']}.' : ''} What else can I set up?',
        );
      } else {
        // a held deposit keeps its key (so paying later finishes the same booking); anything else starts fresh
        _followUp(i, {'busy': false, if (out.state != BookingState.payment) 'key': null}, bookingProblem(out));
      }
    } catch (e) {
      _followUp(i, {'busy': false}, QsrApiException.from(e).friendly);
    } finally {
      _booking.remove(i);
    }
  }

  Future<void> _cancelCard(int i, Map<String, dynamic> c) async {
    if (_booking.contains(i)) return;
    _booking.add(i);
    _followUp(i, {'busy': true}, '');
    try {
      final out = await ref.read(liveProvider.notifier).cancelReservation('${c['id']}');
      final money = '${out['message'] ?? ''}'.trim();
      _followUp(i, {'open': false, 'busy': false, 'confirm': false}, 'Done. It\'s cancelled and OpenTable has been told.${money.isEmpty ? '' : ' $money'}');
    } catch (e) {
      _followUp(i, {'busy': false, 'confirm': false}, QsrApiException.from(e).friendly);
    } finally {
      _booking.remove(i);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !hist,
        onPopInvokedWithResult: (did, _) {
          if (!did) setState(() => histIdx == null ? hist = false : histIdx = null);
        },
        child: Scaffold(
          backgroundColor: C.bg,
          resizeToAvoidBottomInset: true,
          body: Stack(children: [
            Column(children: [
              _head(),
              Expanded(
                child: ListView(
                  controller: scroll,
                  padding: const EdgeInsets.all(16),
                  children: [
                    Center(child: Tx('Today', size: 11, c: C.faint)),
                    for (final (i, m) in msgs.indexed) ...[
                      const SizedBox(height: 12),
                      _bubble(m),
                      if (m['card'] != null) ...[const SizedBox(height: 12), _card(i, Map<String, dynamic>.from(m['card'] as Map))],
                    ],
                  ],
                ),
              ),
              _composer(context),
            ]),
            if (hist) Positioned.fill(child: _history()),
          ]),
        ),
      );

  Widget _head() => Container(
        padding: EdgeInsets.fromLTRB(16, topPad(context) - 4, 16, 12),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
        child: Row(children: [
          RoundBtn(icon: Ic.chevronLeft, label: 'Back', onTap: _leave),
          const SizedBox(width: 12),
          Container(
            width: 44,
            height: 44,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: C.border)),
            child: Semantics(label: '$name, your PCD Concierge', image: true, child: Pic(A.prima)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              DotTitle(name, size: 18, h: 1.2),
              Tx('Your PCD Concierge · evenings, curated', size: 12, c: C.dim),
              const SizedBox(height: 2),
              Tx('● Answers from the PCD guide', size: 11, c: C.dim),
            ]),
          ),
          const SizedBox(width: 8),
          RoundBtn(icon: Ic.history, size: 38, label: 'Chat history', onTap: () => setState(() {
                hist = true;
                histIdx = null;
              })),
          const SizedBox(width: 8),
          RoundBtn(icon: Ic.pen, size: 38, label: 'New chat', onTap: () {
            _archive();
            _typing?.cancel();
            setState(() {
              busy = false;
              conv = const ce.ConvState();
              chips = const [];
              msgs = [_greeting];
            });
          }),
        ]),
      );

  Widget _bubble(Msg m) {
    final me = m['who'] == 'me';
    return Align(
      alignment: me ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: (MediaQuery.sizeOf(context).width.clamp(0, 390) - 32) * 0.86),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: me ? C.ink : C.card,
            border: Border.all(color: me ? C.ink : C.border),
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(18),
              topRight: const Radius.circular(18),
              bottomLeft: Radius.circular(me ? 18 : 6),
              bottomRight: Radius.circular(me ? 6 : 18),
            ),
          ),
          child: Tx(m['text'] as String, size: 14, h: 1.45, c: me ? C.bg : C.ink),
        ),
      ),
    );
  }

  Widget _shell(Widget child, {EdgeInsets pad = const EdgeInsets.all(14)}) => Align(
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: 0.86,
          child: Stack(children: [
            Positioned.fill(child: ClipRRect(borderRadius: BorderRadius.circular(18), child: const ColoredBox(color: C.black, child: Stripes(alpha: 0.04)))),
            Container(
              clipBehavior: Clip.antiAlias,
              padding: pad,
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(18), border: Border.all(color: C.border)),
              child: child,
            ),
          ]),
        ),
      );

  /// The other open times (and a chosen time's cover) on a booking or evening-plan card.
  List<Widget> _choices(int i, Map<String, dynamic> c) {
    final busyNow = c['busy'] == true;
    final alts = [for (final a in (c['alts'] as List? ?? const [])) asJson(a)];
    final pick = c['pick'] is Map ? asJson(c['pick']) : null;
    final pickCover = pick == null ? Cover.none : _coverOf(pick);
    return [
      if (alts.isNotEmpty) ...[
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final a in alts)
            Chip2(
              _coverOf(a).any ? '${a['label']} · ${cents(_coverOf(a).totalCents)}' : '${a['label']}',
              on: pick?['start_at'] == a['start_at'],
              h: 44,
              size: 13,
              pad: 14,
              onTap: busyNow ? null : () => _coverOf(a).any ? _followUp(i, {'pick': a}, '') : _bookSlot(i, c, a),
            ),
        ]),
      ],
      if (pick != null && pickCover.any) ...[
        const SizedBox(height: 10),
        Tx(coverLine(pickCover, (c['party'] as num?)?.toInt() ?? 2, cents), size: 12, c: C.soft, h: 1.45),
        if (pickCover.policy.isNotEmpty) Tx(pickCover.policy, size: 12, c: C.dim, h: 1.45),
        const SizedBox(height: 8),
        _btn(busyNow ? 'Opening Toast…' : 'Continue to ${pickCover.name} · ${cents(pickCover.totalCents)}', busyNow ? () {} : () => _bookSlot(i, c, pick)),
      ],
    ];
  }

  Cover _coverOf(Map<String, dynamic> slot) => slot['cover_view'] is Map ? coverFor(const {}, {'cover': slot['cover_view']}, 1) : Cover.none;

  Widget _lbl(String s) => Tx(s, size: 10, w: w7, ls: 2, c: C.red, upper: true);
  Widget _btn(String label, VoidCallback onTap, {bool outline = false, double h = 42}) => Pill(label, h: h, size: 12, w: outline ? w6 : w7, ls: 1, outline: outline, onTap: onTap);

  Widget _card(int i, Map<String, dynamic> c) {
    final open = c['open'] != false;
    final l = ref.watch(liveProvider);
    switch (c['type']) {
      case 'book':
        final occ = (c['occ'] ?? '') as String;
        final busyNow = c['busy'] == true;
        final alts = [for (final a in (c['alts'] as List? ?? const [])) asJson(a)];
        final pick = c['pick'] is Map ? asJson(c['pick']) : null;
        final pickCover = pick == null ? Cover.none : _coverOf(pick);
        return _shell(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _lbl(open ? (occ.isNotEmpty ? '$occ · Ready to Book' : 'Ready to Book') : (c['requested'] == true ? 'Requested · OpenTable' : 'Booked · OpenTable')),
          const SizedBox(height: 6),
          Tx('${c['spot']}', size: 16, w: w6),
          const SizedBox(height: 6),
          Tx('${c['line']}', size: 13, c: C.mute),
          if ((c['note'] as String?)?.isNotEmpty == true || !open) ...[
            const SizedBox(height: 6),
            Tx(open ? '${c['note']}' : 'Saved to My Reservations${c['confirmation'] != null ? ' · #${c['confirmation']}' : ''}.', size: 12, c: C.dim),
          ],
          if (open) ..._choices(i, c),
          if (open && !(pick != null && pickCover.any)) ...[
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: _btn(busyNow ? 'Booking…' : (alts.isNotEmpty ? 'Check Again' : 'Confirm'), busyNow ? () {} : () => _bookCard(i, c))),
              const SizedBox(width: 8),
              Expanded(child: _btn('Other times', () => context.go(_storeFor(c) == null ? '/reserve' : '/reserve?view=book:${_storeFor(c)}'), outline: true)),
            ]),
          ],
        ]));
      case 'order':
        final del = c['del'] == true;
        final storeId = _storeFor(c);
        return _shell(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _lbl(del ? 'Delivery' : 'Carry Out'),
          const SizedBox(height: 6),
          Tx('${c['spot']}', size: 16, w: w6),
          const SizedBox(height: 6),
          Tx('The live menu, paid through Toast. ${l.isMember ? 'You earn ${l.earnRate} ${l.pointsLabel == 'points' ? 'point' : l.pointsLabel} per \$1.' : ''}', size: 12, c: C.dim),
          const SizedBox(height: 10),
          _btn('Open the Menu', () => context.go(storeId == null ? '/order' : '/order?store=$storeId')),
        ]));
      case 'macro':
        return _shell(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _lbl('${c['title']}'),
          const SizedBox(height: 8),
          Row(children: [
            for (final (k, x) in (c['stats'] as List).indexed) ...[
              if (k > 0) const SizedBox(width: 6),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(color: C.bg, borderRadius: BorderRadius.circular(10)),
                  child: Column(children: [Tx('${(x as Map)['v']}', size: 16, w: w7), Tx('${x['k']}', size: 11, c: C.dim)]),
                ),
              ),
            ],
          ]),
          const SizedBox(height: 8),
          Tx('Estimates per serving. Ask your server about exact ingredients.', size: 12, c: C.dim),
        ]));
      case 'info':
        final v = _venue(c['venue_key'] ?? c['key']);
        if (v == null) return const SizedBox.shrink();
        final canCall = RegExp(r'\d').hasMatch(v.phone);
        return _shell(
          pad: EdgeInsets.zero,
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (v.image.isNotEmpty) SizedBox(height: 110, child: Pic(v.image)),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _lbl('Restaurant Details'),
                const SizedBox(height: 6),
                Tx(v.name, size: 16, w: w6),
                if (v.address.isNotEmpty) ...[const SizedBox(height: 6), Tx(v.address, size: 13, c: C.soft)],
                if (v.hours.isNotEmpty) ...[const SizedBox(height: 6), Tx(v.hours, size: 12, c: C.mute)],
                const SizedBox(height: 6),
                Tx([if (v.phone.isNotEmpty) v.phone, if (v.dress.isNotEmpty) v.dress].join(' · '), size: 12, c: C.dim),
                const SizedBox(height: 10),
                Row(children: [
                  if (canCall) ...[
                    Expanded(child: _btn('Call', () => launchTel(v.phone), h: 38)),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: _btn('Directions', () => launchUrl(Uri.parse('https://www.google.com/maps/search/?api=1&query=${Uri.encodeComponent('${v.name}, ${v.address}')}'), mode: LaunchMode.externalApplication),
                        outline: true, h: 38),
                  ),
                ]),
              ]),
            ),
          ]),
        );
      case 'plan':
        final first = _venue(c['first']);
        return _shell(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _lbl('Your Evening'),
          const SizedBox(height: 6),
          Tx('${c['title']}', size: 16, w: w6),
          const SizedBox(height: 6),
          for (final p in (c['steps'] as List? ?? const []))
            Container(
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: const BoxDecoration(border: Border(top: BorderSide(color: C.line))),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 64, child: Tx('${(p as Map)['time']}', size: 12, w: w7)),
                const SizedBox(width: 12),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx('${p['place']}', size: 14, w: w6), Tx('${p['note']}', size: 12, c: C.dim)])),
              ]),
            ),
          if (open) ..._choices(i, c),
          const SizedBox(height: 4),
          if (open && first != null && c['pick'] == null)
            _btn(c['busy'] == true ? 'Booking…' : 'Book ${first.short.isEmpty ? first.name : first.short}', c['busy'] == true || _booking.contains(i) ? () {} : () {
              final at = ce.parseClock('${c['at'] ?? '7:30 PM'}') ?? 19 * 60 + 30;
              final now = DateTime.now();
              _bookCard(i, {
                ...c,
                'store_id': first.storeId,
                'spot': first.name,
                'date': '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}',
                'time': '${(at ~/ 60).toString().padLeft(2, '0')}:${(at % 60).toString().padLeft(2, '0')}',
                'party': 2,
              });
            })
          else if (!open)
            Tx(c['requested'] == true ? 'Dinner requested · OpenTable is confirming it.' : 'Dinner booked · Saved to My Reservations.', size: 12, c: C.soft),
        ]));
      case 'rewards':
        return _shell(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _lbl(l.isMember ? '${l.tierName} Member' : 'The Cut'),
          const SizedBox(height: 6),
          Tx(l.isMember ? '${pts(l.points)} ${l.pointsLabel}' : 'Earn ${l.earnRate} point for every \$1', size: 16, w: w6),
          if (l.isMember && l.pointsValueCents > 0) Tx('Worth ${cents(l.pointsValueCents)} at checkout', size: 12, c: C.dim),
          const SizedBox(height: 10),
          _btn(l.isMember ? 'See Rewards' : 'Join The Cut', () => context.go('/cut')),
        ]));
      case 'offers':
        final offers = l.offers.where((o) => o['source'] != 'TOAST').toList();
        return _shell(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _lbl('Offers'),
          for (final (k, o) in offers.take(5).indexed)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: k < offers.length - 1 ? C.line : Colors.transparent))),
              child: Row(children: [
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx('${o['title']}', size: 14, w: w6), Tx('${o['subtitle'] ?? ''}', size: 12, c: C.dim)])),
                if (o['code'] != null) Tx('${o['code']}', size: 12, w: w7, ls: 1.5),
              ]),
            ),
          const SizedBox(height: 8),
          _btn('Order Now', () => context.go('/order')),
        ]));
      case 'wallet':
        return _shell(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _lbl('Wallet'),
          const SizedBox(height: 6),
          Tx('Gift cards, your member card and paying at the table.', size: 13, c: C.mute),
          const SizedBox(height: 10),
          _btn('Open Wallet', () => context.push('/wallet')),
        ]));
      case 'manage':
        final res = l.reservations.where((x) => x['id'] == c['id']).firstOrNull;
        final confirm = c['confirm'] == true;
        return _shell(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _lbl(open ? 'Your Reservation' : 'Cancelled'),
          const SizedBox(height: 6),
          Tx('${c['spot']}', size: 16, w: w6),
          Tx('${c['line']}', size: 13, c: C.mute),
          if (open && c['id'] != null && confirm) ...[
            const SizedBox(height: 10),
            Tx('Cancel your table at ${c['spot']}?${res != null && reservationCover(res).any ? ' ${reservationCover(res).policy.isNotEmpty ? reservationCover(res).policy : 'Your deposit is handled under the restaurant\'s cancellation policy.'}' : ''}', size: 13, c: C.soft, h: 1.45),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: _btn('Keep It', () => _followUp(i, {'confirm': false}, ''), outline: true)),
              const SizedBox(width: 8),
              Expanded(child: _btn(c['busy'] == true ? 'Cancelling…' : 'Yes, Cancel', c['busy'] == true ? () {} : () => _cancelCard(i, c))),
            ]),
          ] else if (open && c['id'] != null) ...[
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                child: _btn('Change', () => context.go(res != null && canChangeReservation(res) ? '/reserve?view=change:${c['id']}' : '/reserve'), outline: true),
              ),
              const SizedBox(width: 8),
              Expanded(child: _btn('Cancel It', () => _followUp(i, {'confirm': true}, ''))),
            ]),
          ],
        ]));
      case 'events':
        final evs = kb.events;
        Widget row(String a, String b, VoidCallback onTap, {bool line = true}) => Tap(
              onTap: onTap,
              label: a,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: line ? C.line : Colors.transparent))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx(a, size: 15, w: w6), Tx(b, size: 12, c: C.dim)]),
              ),
            );
        return _shell(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _lbl('Coming Up'),
          const SizedBox(height: 6),
          for (final (k, e) in evs.take(4).indexed)
            row(e.title, [e.when, e.where].where((x) => x.isNotEmpty).join(' · '), () => e.route.isNotEmpty ? context.push(e.route) : context.go('/reserve?view=events'),
                line: k < evs.take(4).length - 1),
        ]));
      case 'private':
        final title = '${c['title'] ?? 'Plan your event'}';
        return _shell(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _lbl('Private Events'),
          const SizedBox(height: 8),
          Tx(title, size: 15, w: w6),
          const SizedBox(height: 8),
          Tx('Send the details and our events team takes it from there.', size: 12, c: C.dim),
          const SizedBox(height: 8),
          _btn('Start an Inquiry', () => context.go('/events?note=${Uri.encodeComponent(title)}')),
        ]));
    }
    return const SizedBox.shrink();
  }

  Widget _composer(BuildContext context) => Container(
        padding: EdgeInsets.fromLTRB(16, 10, 16, MediaQuery.viewInsetsOf(context).bottom > 0 ? 10 : (MediaQuery.paddingOf(context).bottom + 12).clamp(16, 30)),
        decoration: const BoxDecoration(color: C.nav, border: Border(top: BorderSide(color: C.line))),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
            height: 34,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: prompts.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, k) => Tap(
                onTap: () => _send(prompts[k]),
                label: prompts[k],
                child: Container(
                  height: 34,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
                  child: Tx(prompts[k], size: 12),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: Container(
                height: 46,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                alignment: Alignment.centerLeft,
                decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
                child: TextField(
                  controller: input,
                  style: ts(14),
                  cursorColor: C.ink,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (v) {
                    input.clear();
                    _send(v);
                  },
                  decoration: InputDecoration.collapsed(hintText: 'Ask me anything…', hintStyle: ts(14, c: C.faint)).copyWith(semanticCounterText: 'Message the concierge'),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Tap(
              onTap: () {
                final v = input.text;
                input.clear();
                _send(v);
              },
              label: 'Send',
              child: Container(width: 46, height: 46, alignment: Alignment.center, decoration: const BoxDecoration(color: C.ink, shape: BoxShape.circle), child: const Ic(Ic.arrowUp, size: 18, color: C.bg, stroke: 2.2)),
            ),
          ]),
        ]),
      );

  String _fmtH(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    const wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const mo = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    return '${wd[d.weekday - 1]}, ${mo[d.month - 1]} ${d.day} · $h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
  }

  Widget _history() {
    final all = store.chats();
    final hv = histIdx != null && histIdx! < all.length ? all[histIdx!] : null;
    return ColoredBox(
      color: C.bg,
      child: Column(children: [
        Container(
          padding: EdgeInsets.fromLTRB(16, topPad(context) - 4, 16, 12),
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
          child: Row(children: [
            RoundBtn(icon: Ic.chevronLeft, label: 'Back', onTap: () => setState(() => hv != null ? histIdx = null : hist = false)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                DotTitle(hv != null ? 'Past Chat' : 'Chat History', size: 18),
                Tx(hv != null ? _fmtH(hv['at'] as int) : 'Your past conversations with $name', size: 12, c: C.dim),
              ]),
            ),
          ]),
        ),
        Expanded(
          child: ListView(padding: const EdgeInsets.all(16), children: [
            if (hv == null) ...[
              if (all.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 20),
                  child: Tx('No past chats yet. They\'ll show up here after you leave a conversation.', size: 13, c: C.dim, align: TextAlign.center),
                ),
              for (final (k, h) in all.indexed) ...[
                Tap(
                  onTap: () => setState(() => histIdx = k),
                  child: Panel(
                    r: 14,
                    pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    child: Builder(builder: (_) {
                      final ms = (h['msgs'] as List).cast<Map>();
                      final firstMe = ms.firstWhere((m) => m['who'] == 'me', orElse: () => {'text': 'Conversation'})['text'] as String;
                      final n = ms.where((m) => m['who'] == 'me').length;
                      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Tx(_fmtH(h['at'] as int), size: 11, c: C.dim),
                        const SizedBox(height: 4),
                        Tx(firstMe, size: 14, w: w6, max: 1),
                        const SizedBox(height: 4),
                        Tx('$n ${n == 1 ? 'message' : 'messages'}', size: 12, c: C.dim),
                      ]);
                    }),
                  ),
                ),
                const SizedBox(height: 10),
              ],
            ] else ...[
              for (final m in (hv['msgs'] as List).cast<Map>()) ...[_bubble(Map<String, dynamic>.from(m)), const SizedBox(height: 10)],
              const SizedBox(height: 8),
              Pill('Continue This Chat', h: 48, size: 12, w: w7, ls: 1, onTap: () {
                _archive();
                final rest = store.chats()..removeWhere((x) => x['at'] == hv['at']);
                store.saveChats(rest);
                setState(() {
                  msgs = (hv['msgs'] as List).map((m) => Map<String, dynamic>.from(m as Map)).toList();
                  hist = false;
                  histIdx = null;
                });
                _down();
              }),
            ],
          ]),
        ),
      ]),
    );
  }
}
