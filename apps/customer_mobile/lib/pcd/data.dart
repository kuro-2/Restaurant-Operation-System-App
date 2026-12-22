// Content from the PCD design: restaurants, menu, events. Image names are the design export's.
// Also the reservation rules the screens share (the cover rule, statuses, calendar files).
import 'package:api_contracts/api_contracts.dart' show Json, QsrConfig, asJsonList;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'live.dart' show api, brandStore;

class Resto {
  const Resto(this.name, this.img, this.type, this.cat, {this.soon = false});
  final String name, img, type, cat;
  final bool soon;
}

const restaurants = [
  Resto('Prime29 Steakhouse', 'a98002abc58296f0d56bc7322bb8130d.jpg', 'Steakhouse', 'Steak'),
  Resto('Sexy Steak', 'a5b3559bd26450320208e3f7f29cdbe4.jpg', 'Steakhouse', 'Steak'),
  Resto('Aurora Italiana', '0491a7726b0d5e638f9b1dc91a596de0.jpg', 'Italian', 'Italian'),
  Resto('Nara Sushi & Hibachi Steakhouse', '2b964ef3dd0a63b87f35569d9e1bdc8a.jpg', 'Sushi & Hibachi', 'Sushi'),
  Resto('Stoli’s Tavern', 'a22ecaa9f54868b5089ab213f27e8f82.jpg', 'Tavern', 'Bar'),
  Resto('The Boat House', '9cf595b56189e9070b6e17b4bb0b4078.jpg', 'Kitchen & Bar · Walled Lake', 'Bar', soon: true),
];

class Dish {
  const Dish(this.id, this.name, this.price, this.img, {this.cal, this.p, this.f, this.c, this.from = 'Nara Sushi & Hibachi', this.prime = false});
  final String id, name, img, from;
  final int price;
  final int? cal;
  final String? p, f, c;
  final bool prime;
}

const dishes = [
  Dish('wt', 'White Tiger Roll', 19, '9af97208342e4456c51bf7463a547ab4.jpg', cal: 480, p: '22g', f: '14g', c: '64g'),
  Dish('ck', 'Chicken Katsu', 26, 'c76c0bc7a770d6143def6f03edaf2a26.jpg', cal: 820, p: '42g', f: '34g', c: '86g'),
  Dish('sh', 'Spring Hand Roll', 9, '96c649b16797baeac252fca84ff5a6f1.jpg', cal: 260, p: '14g', f: '8g', c: '32g'),
  Dish('tt', 'Steak Tartare', 25, 'cbc5ad7ee139d7ccb47f68ea8324e5a1.jpg', from: 'Sexy Steak', prime: true),
  Dish('fm', 'Fritto Misto', 22, '1329521208d3693eeb7fdc0ee282de00.jpg', from: 'Aurora Italiana', prime: true),
  Dish('mb', 'Meatball Siciliano', 23, '8c3bdf7158497eb22e8b01dc2adf62b1.jpg', from: 'Aurora Italiana', prime: true),
  Dish('ts', 'Spinach Dip', 14, 'a22ecaa9f54868b5089ab213f27e8f82.jpg', from: 'Stoli’s Tavern', prime: true),
  Dish('lc', 'Chocolate Lava Cake', 14, '8d78bad7b7e80ac935fd5c3cac3f5d25.jpg', from: 'Prime29 Steakhouse', prime: true),
];

Dish dish(String id) => dishes.firstWhere((d) => d.id == id);

String money(num n) => '\$${n.toStringAsFixed(2)}';

/// Home reel: one clip per restaurant.
class Slide {
  const Slide(this.name, this.video, this.poster, this.label);
  final String name, poster, label;
  final String? video;
}

const pcdSlides = [
  Slide('Prime29 Steakhouse', 'c5c3babbc6acec562ece7aa0e70b81d3.mp4', '186479e8248588de3d15e9e901d2bb60.jpg', 'Steak on the grill and plated at Prime29 Steakhouse'),
  Slide('Sexy Steak', '7944209eb07f507df7e70157ab1f11ed.mp4', 'f3795045bdeb399d295716a545f182bb.jpg', 'Australian Wagyu tomahawk at Sexy Steak'),
  Slide('Aurora Italiana', '9aa9a8f470a607b277c26826af546a6d.mp4', '933e676a479fa2e6103929e0c44c12e1.jpg', 'The kitchen and menu at Aurora Italiana'),
  // The fourth clip was missing from the design export; its poster frame is shown instead.
  Slide('Nara Sushi & Hibachi Steakhouse', null, '20b4ab352a81b481da92f36b076de720.jpg', 'Hibachi fire show at Nara Sushi & Hibachi Steakhouse'),
];

// ---------------------------------------------------------------------------------------------
// Reservations: the cover rule, statuses, calendar files and the restaurant directory.
// ---------------------------------------------------------------------------------------------
//
// THE COVER RULE (decided by PCD): when a booking carries a cover — a per-guest deposit, a
// party-size or date/holiday cover, or a ticketed event — the guest pays on Toast's hosted page
// first, the table is held meanwhile, and the OpenTable booking is made only after Toast confirms
// the payment (refunded automatically if OpenTable then says no). No cover: straight to OpenTable.

/// Money a booking needs up front, in integer cents. Read from what the backend sends: a slot's
/// `cover` {amount_cents, per_guest_cents, kind, label, refundable, refund_window_hours,
/// refundable_until, policy, summary} or a reservation's `deposit` {amount_cents, status, label,
/// kind, refundable, refundable_until, policy, refund}. Older field names are still understood.
class Cover {
  const Cover({
    required this.totalCents,
    this.perGuestCents = 0,
    this.label = '',
    this.policy = '',
    this.kind = '',
    this.summary = '',
    this.refundable = true,
    this.refundableUntil,
    this.status = '',
  });
  static const none = Cover(totalCents: 0);
  final int totalCents, perGuestCents;

  /// What it is ("Table deposit", "New Year's Eve cover", "Wine Series ticket").
  final String label;

  /// The restaurant's refund / cancellation wording, shown as-is (never invented here).
  final String policy;

  /// NONE | STORE | RULE | EVENT (slots) or the reservation's cover_kind.
  final String kind;

  /// "$100 for 4 guests ($25 each)" from the server, when it sends one.
  final String summary;
  final bool refundable;
  final DateTime? refundableUntil;

  /// For a saved reservation: NONE | DUE | PAID | REFUND_PENDING | REFUNDED | FORFEITED | VOID.
  final String status;

  bool get any => totalCents > 0;
  String get name => label.isEmpty ? 'Deposit' : label;
}

int _cents(Object? v) => v is num ? v.round() : int.tryParse('${v ?? ''}') ?? 0;
String _str(Object? v) => v == null ? '' : '$v'.trim();

Cover _coverFrom(Map<String, dynamic>? m, int party, {bool flat = false, bool deposit = false}) {
  if (m == null) return Cover.none;
  final per = _cents(m['per_guest_cents'] ?? m['cover_per_guest_cents'] ?? m['deposit_cents_per_guest']);
  var total = _cents(m['amount_cents'] ?? m['total_cents'] ?? m['cover_cents'] ?? (flat ? null : m['deposit_cents']));
  if (total <= 0 && per > 0) total = per * party;
  return Cover(
    totalCents: total < 0 ? 0 : total,
    perGuestCents: per,
    label: _str(m['label'] ?? m['cover_label'] ?? m['name']),
    policy: _str(m['policy'] ?? m['refund_policy'] ?? m['cancellation_policy'] ?? m['deposit_policy']),
    kind: _str(m['kind'] ?? m['cover_kind']),
    summary: _str(m['summary']),
    refundable: m['refundable'] != false,
    refundableUntil: DateTime.tryParse(_str(m['refundable_until']))?.toLocal(),
    // only a reservation's deposit{} has a deposit status (a reservation's own status is not one)
    status: deposit ? _str(m['status']) : '',
  );
}

/// The slot carries the server's own cover quote (simulated OpenTable always does; live slots
/// get one from reservation_cover when the guest picks them, see [quoteSlotCover]).
bool slotCoverKnown(Map<String, dynamic>? slot) => slot?['cover'] is Map;

/// The cover for one time slot. The slot's own cover wins (holiday nights, ticketed events,
/// party-size thresholds), then a cover for the whole day, then the store's per-guest deposit.
Cover coverFor(Map<String, dynamic> avail, Map<String, dynamic>? slot, int party) {
  final policy = _str(avail['refund_policy'] ?? avail['deposit_policy'] ?? avail['cancellation_policy']);
  Cover withPolicy(Cover c) => c.policy.isNotEmpty || policy.isEmpty || !c.any
      ? c
      : Cover(
          totalCents: c.totalCents,
          perGuestCents: c.perGuestCents,
          label: c.label,
          policy: policy,
          kind: c.kind,
          summary: c.summary,
          refundable: c.refundable,
          refundableUntil: c.refundableUntil,
        );
  if (slot != null) {
    if (slot['cover'] is Map) {
      final c = _coverFrom(Map<String, dynamic>.from(slot['cover'] as Map), party);
      return withPolicy(c);
    }
    final c = _coverFrom(slot, party);
    if (c.any) return withPolicy(c);
    if (slot.containsKey('cover_cents') || slot.containsKey('deposit_cents')) return Cover.none; // the slot says: no cover
  }
  if (avail['cover'] is Map) {
    final c = _coverFrom(Map<String, dynamic>.from(avail['cover'] as Map), party);
    if (c.any) return withPolicy(c);
  }
  final per = _cents(avail['deposit_cents_per_guest']);
  if (per > 0) return withPolicy(Cover(totalCents: per * party, perGuestCents: per));
  return Cover.none;
}

/// Live OpenTable slots come without a cover: asks the backend's reservation_cover for this slot
/// and returns the slot with its `cover`. A slot that already has one is returned as it is; when
/// the quote can't be had the slot comes back marked `cover_unknown` (see [slotCoverUnknown]):
/// the app must not say there is no deposit. book_reservation still charges the right cover, and
/// its payment page shows the amount before anything is paid.
Future<Map<String, dynamic>> quoteSlotCover(String storeId, int party, Map<String, dynamic> slot, {String? eventId}) async {
  if (slotCoverKnown(slot) || slot['start_at'] == null) return slot;
  try {
    final c = await pcdRpc('reservation_cover', {
      'p_store_id': storeId,
      'p_party_size': party,
      'p_start_at': '${slot['start_at']}',
      'p_event_id': eventId,
    });
    if (c is Map) return {...slot, 'cover': Map<String, dynamic>.from(c)}..remove('cover_unknown');
  } catch (_) {}
  return {...slot, 'cover_unknown': true};
}

/// The deposit check for this slot failed: whether there is a deposit isn't known yet.
bool slotCoverUnknown(Map<String, dynamic>? slot) => slot?['cover_unknown'] == true && !slotCoverKnown(slot);

/// What the booking form says under the chosen time when it has no deposit to show.
String noCoverLine({required bool quoting, required bool unknown}) => quoting
    ? 'Checking the deposit for this time…'
    : unknown
        ? 'We couldn\'t check the deposit for this time. Any deposit is shown before you pay.'
        : 'No deposit needed for this time.';

/// What a booking sends about the chosen slot: OpenTable's slot token (so the hold is on the
/// exact table OpenTable offered) and the cover the guest was shown (the server refuses the
/// booking if it no longer matches, instead of charging a different amount).
Map<String, dynamic> slotBookingFields(Map<String, dynamic>? slot, Cover cover) => {
      if (_str(slot?['token']).isNotEmpty) 'slot_token': _str(slot?['token']),
      if (slotCoverKnown(slot)) 'expected_cover_cents': cover.totalCents,
    };

/// book_reservation refused because the cover for that time changed since it was shown.
bool isCoverChanged(String message) => message.toLowerCase().contains('deposit for this time changed');

/// The cover on a saved reservation (reservation_json): what was asked for or paid.
Cover reservationCover(Map<String, dynamic> r) {
  if (r['deposit'] is Map) {
    final c = _coverFrom(Map<String, dynamic>.from(r['deposit'] as Map), asPartySize(r), flat: true, deposit: true);
    if (c.any) return c;
  }
  final c = _coverFrom(r['cover'] is Map ? Map<String, dynamic>.from(r['cover'] as Map) : r, asPartySize(r));
  if (c.any) return c;
  final total = _cents(r['deposit_cents']);
  return total > 0 ? Cover(totalCents: total, label: _str(r['cover_label']), policy: _str(r['refund_policy'])) : Cover.none;
}

/// Where a reservation's deposit stands: NONE | DUE | PAID | REFUND_PENDING | REFUNDED |
/// FORFEITED | VOID. Older answers without `deposit` are read from the status.
String depositStatus(Map<String, dynamic> r) {
  final c = reservationCover(r);
  if (!c.any) return 'NONE';
  if (c.status.isNotEmpty) return c.status;
  return switch ('${r['status']}') {
    'PENDING_PAYMENT' => 'DUE',
    'CANCELLED' when '${r['cancel_reason'] ?? ''}'.toLowerCase().contains('deposit') => 'VOID',
    _ => 'PAID',
  };
}

/// One line about a reservation's deposit for its card ("Deposit $50.00 paid on Toast.").
/// Empty when there is no deposit.
String depositLine(Map<String, dynamic> r, String Function(num) money) {
  final c = reservationCover(r);
  if (!c.any) return '';
  final a = '${c.name} ${money(c.totalCents)}';
  final refund = r['deposit'] is Map && (r['deposit'] as Map)['refund'] is Map ? Map<String, dynamic>.from((r['deposit'] as Map)['refund'] as Map) : const <String, dynamic>{};
  final back = _cents(refund['amount_cents']) > 0 && _cents(refund['amount_cents']) != c.totalCents ? ' (${money(_cents(refund['amount_cents']))})' : '';
  return switch (depositStatus(r)) {
    'DUE' => '$a due.',
    'REFUND_PENDING' => '$a: your refund$back is on its way to your card.',
    'REFUNDED' => '$a refunded$back.',
    'FORFEITED' => '$a kept under the cancellation policy.',
    'VOID' => '$a was not charged.',
    _ => '$a paid on Toast.${c.policy.isNotEmpty ? ' ${c.policy}' : ''}',
  };
}

/// What the guest told the restaurant with "Running late or on your way" (reservation_json eta).
String etaLine(Map<String, dynamic> r) {
  if (r['eta'] is! Map) return '';
  final e = Map<String, dynamic>.from(r['eta'] as Map);
  if (e['minutes'] == null) return '';
  final m = _cents(e['minutes']);
  return m == 0 ? 'You let them know you\'re on your way.' : 'You let them know you\'re about $m minutes away.';
}

/// "Running late or on your way" works from 3 hours before the table until an hour after it.
bool canSendEta(Map<String, dynamic> r, {DateTime? now}) {
  final start = reservationStart(r);
  if (start == null || !const {'REQUESTED', 'CONFIRMED', 'LATE'}.contains(r['status'])) return false;
  final t = now ?? DateTime.now();
  return t.isAfter(start.subtract(const Duration(hours: 3))) && t.isBefore(start.add(const Duration(minutes: 60)));
}

int asPartySize(Map<String, dynamic> r) => _cents(r['party_size']) < 1 ? 1 : _cents(r['party_size']);

/// "$25.00 a guest × 4 = $100.00" style line for a cover.
String coverLine(Cover c, int party, String Function(num) money) {
  if (!c.any) return 'No deposit needed. You\'re booked as soon as OpenTable confirms.';
  final each = c.perGuestCents > 0 && party > 1 ? ' (${money(c.perGuestCents)} × $party guests)' : '';
  return '${c.name} ${money(c.totalCents)}$each, paid on Toast\'s secure page. We hold your table while you pay, then book it on OpenTable.';
}

/// What a booking call (or a re-read of it) means for the guest.
enum BookingState { booked, requested, payment, failed, notPaid, cancelled }

BookingState bookingState(Map<String, dynamic> r) => switch ('${r['status']}') {
      'CONFIRMED' || 'ARRIVED' || 'LATE' || 'SEATED' || 'COMPLETED' => BookingState.booked,
      'REQUESTED' => BookingState.requested,
      'PENDING_PAYMENT' => BookingState.payment,
      'FAILED' => BookingState.failed,
      'CANCELLED' when '${r['cancel_reason'] ?? ''}'.toLowerCase().contains('deposit') => BookingState.notPaid,
      _ => BookingState.cancelled,
    };

/// The small tag on an upcoming reservation card: the server's status_label when it sends one.
String reservationStatusLabel(Map<String, dynamic> r) => _str(r['status_label']).isNotEmpty ? _str(r['status_label']) : reservationTag('${r['status']}');

/// The tag for a status when the server sent no label.
String reservationTag(String status) => switch (status) {
      'PENDING_PAYMENT' => 'Deposit due',
      'REQUESTED' => 'Requested',
      'ARRIVED' => 'Checked in',
      'LATE' => 'Running late',
      'SEATED' => 'Seated',
      _ => 'Confirmed',
    };

/// The tag on a past reservation. Never says "Visited" for something that didn't happen.
String pastTag(Map<String, dynamic> r) => switch ('${r['status']}') {
      'COMPLETED' || 'SEATED' || 'ARRIVED' => 'Visited',
      'CANCELLED' => 'Cancelled',
      'NO_SHOW' => 'Missed',
      'FAILED' || 'PENDING_PAYMENT' => 'Not booked',
      _ => 'Past',
    };

DateTime? reservationStart(Map<String, dynamic> r) => DateTime.tryParse('${r['start_at']}')?.toLocal();

bool _ahead(Map<String, dynamic> r, DateTime now) => reservationStart(r)?.isAfter(now) ?? false;

/// The guest can cancel online: the server's can_cancel when it sends it, otherwise the statuses
/// the backend allows before the start time.
bool canCancelReservation(Map<String, dynamic> r, {DateTime? now}) {
  if (r['can_cancel'] is bool && now == null) return r['can_cancel'] as bool;
  return const {'PENDING_PAYMENT', 'REQUESTED', 'CONFIRMED', 'LATE'}.contains(r['status']) && _ahead(r, now ?? DateTime.now());
}

/// The guest can change time or party in the app: booked, not started, and no cover was paid
/// (a paid cover is changed by the restaurant so it carries over).
bool canChangeReservation(Map<String, dynamic> r, {DateTime? now}) =>
    const {'REQUESTED', 'CONFIRMED'}.contains(r['status']) && _ahead(r, now ?? DateTime.now()) && !reservationCover(r).any;

/// A Toast checkout the guest can still finish for a 'Deposit due' reservation.
Map<String, dynamic>? openCheckout(Map<String, dynamic> r) {
  if (r['status'] != 'PENDING_PAYMENT' || r['checkout'] is! Map) return null;
  final c = Map<String, dynamic>.from(r['checkout'] as Map);
  final st = c['status'];
  return st == null || const {'CREATED', 'OPEN'}.contains(st) ? c : null;
}

// ---- calendar (.ics) ----

String _icsEsc(String s) => s.replaceAll('\\', '\\\\').replaceAll(';', '\\;').replaceAll(',', '\\,').replaceAll(RegExp(r'\r?\n'), '\\n');
String _p2(int n) => n.toString().padLeft(2, '0');

/// Calendar time in UTC ("20270116T010000Z") so it lands right in any time zone.
String icsUtc(DateTime t) {
  final u = t.toUtc();
  return '${u.year}${_p2(u.month)}${_p2(u.day)}T${_p2(u.hour)}${_p2(u.minute)}${_p2(u.second)}Z';
}

/// An iCalendar file for one booking. [uid] should be the reservation id so re-adding updates it.
String reservationIcs({required String uid, required String title, required String where, required String details, required DateTime start, Duration length = const Duration(hours: 2), DateTime? stamp}) => [
      'BEGIN:VCALENDAR',
      'VERSION:2.0',
      'PRODID:-//Prime Concepts Detroit//App//EN',
      'CALSCALE:GREGORIAN',
      'METHOD:PUBLISH',
      'BEGIN:VEVENT',
      'UID:${_icsEsc(uid)}@primeconceptsdetroit',
      'DTSTAMP:${icsUtc(stamp ?? DateTime.now())}',
      'DTSTART:${icsUtc(start)}',
      'DTEND:${icsUtc(start.add(length))}',
      'SUMMARY:${_icsEsc(title)}',
      'LOCATION:${_icsEsc(where)}',
      'DESCRIPTION:${_icsEsc(details)}',
      'BEGIN:VALARM',
      'TRIGGER:-PT2H',
      'ACTION:DISPLAY',
      'DESCRIPTION:${_icsEsc(title)}',
      'END:VALARM',
      'END:VEVENT',
      'END:VCALENDAR',
    ].join('\r\n');

/// A plain-text summary for sharing a booking with the people coming along.
String shareText({required String name, required String when, required int party, String? address, String? confirmation}) => [
      'Dinner at $name',
      '$when · $party ${party == 1 ? 'guest' : 'guests'}',
      if (address != null && address.isNotEmpty) address,
      if (confirmation != null && confirmation.isNotEmpty) 'OpenTable confirmation $confirmation',
    ].join('\n');

/// Restaurant phone numbers and addresses (customer_boot → stores), keyed by store id.
final storeDirectoryProvider = FutureProvider<Map<String, Json>>((ref) async {
  try {
    final b = await api.boot();
    return {for (final s in asJsonList(b.raw['stores'])) '${s['id']}': s};
  } catch (_) {
    return const {};
  }
});

/// A backend call that isn't on CustomerApi yet. Tests swap it for a fake.
Future<Object?> Function(String fn, Map<String, dynamic> params) pcdRpc = (fn, params) => QsrConfig.client.rpc(fn, params: params);

/// A members' night or ticketed dinner that is booked like a table (so OpenTable and the host
/// stand have the guest list, and any ticket or cover goes through the cover rule above).
class PcdEvent {
  const PcdEvent({
    required this.title,
    required this.storeName,
    required this.fallbackStoreId,
    required this.startAt,
    required this.whenLine,
    required this.where,
    required this.img,
    required this.closesAt,
    this.membersOnly = true,
  });
  final String title, storeName, fallbackStoreId, whenLine, where, img;

  /// UTC start, e.g. 2027-01-16T01:00:00Z (8:00 PM in Detroit).
  final String startAt;
  final DateTime closesAt;
  final bool membersOnly;

  /// Reservations for this event carry its title as the occasion.
  bool owns(Map<String, dynamic> r) => '${r['occasion'] ?? ''}' == title;
}

final cutSocials = PcdEvent(
  title: 'The Cut. Socials · Vol. 01',
  storeName: 'Sexy Steak',
  fallbackStoreId: 'e0000000-0000-4000-8000-000000000002',
  startAt: '2027-01-16T01:00:00Z',
  whenLine: 'Fri, Jan 15 · 8:00 PM',
  where: 'Sexy Steak, 1942 Grand River Ave, Detroit, MI 48226',
  img: '281989a53d0361fe739f4364488481fb.jpg',
  closesAt: DateTime.utc(2027, 1, 8, 22), // Friday, January 8 at 5:00 PM in Detroit
);

/// One event on Reserve → Events. The restaurant's own list (PCD Kitchen → Content, `events`)
/// wins over the built-in one. Fields: title, sub, when (the label), img, start_at (UTC ISO) and
/// date (the restaurant's own calendar day, YYYY-MM-DD, used to open the booking form) or weekday (1 = Monday … 7 = Sunday, for a weekly night), venue_key / store_id (which restaurant
/// to book), members_only, route (an in-app page instead of a table, e.g. /social), featured.
class ReserveEvent {
  const ReserveEvent({required this.title, this.sub = '', this.when = '', this.img = '', this.start, this.date, this.weekday, this.venueKey, this.storeId, this.membersOnly = false, this.route, this.featured = false});
  final String title, sub, when, img;
  final DateTime? start;

  /// The event's day at the restaurant (start_at is UTC; an 8 PM dinner is the next day in UTC).
  final DateTime? date;
  final int? weekday;
  final String? venueKey, storeId, route;
  final bool membersOnly, featured;

  factory ReserveEvent.fromJson(Map<String, dynamic> j) => ReserveEvent(
        title: _str(j['title']),
        sub: _str(j['sub'] ?? j['venue']),
        when: _str(j['when']),
        img: _str(j['img']),
        start: DateTime.tryParse(_str(j['start_at'])),
        date: DateTime.tryParse(_str(j['date'])),
        weekday: j['weekday'] is num ? (j['weekday'] as num).toInt() : null,
        venueKey: j['venue_key'] as String?,
        storeId: j['store_id'] as String?,
        membersOnly: j['members_only'] == true,
        route: j['route'] as String?,
        featured: j['featured'] == true,
      );

  /// The day this event's table is for: its own date, or the next one for a weekly night.
  DateTime? day(DateTime now) {
    if (date != null) return DateTime(date!.year, date!.month, date!.day);
    if (start != null) {
      final l = start!.toLocal();
      return DateTime(l.year, l.month, l.day);
    }
    if (weekday == null) return null;
    final t = DateTime(now.year, now.month, now.day);
    return t.add(Duration(days: (weekday! - t.weekday) % 7));
  }

  /// Gone: its start has passed (a weekly night never is).
  bool past(DateTime now) => start != null && !start!.isAfter(now);

  /// Within the next 7 days (and not over).
  bool thisWeek(DateTime now) {
    if (weekday != null && start == null) return true;
    return start != null && !past(now) && start!.difference(now) < const Duration(days: 7);
  }
}

const _builtInEvents = [
  {'title': 'Nara Nights', 'sub': 'Nara Sushi & Hibachi Steakhouse', 'when': 'Every Friday', 'img': 'f631d68b266e427a8da0fa2cdf31cdf2.jpg', 'weekday': 5, 'venue_key': 'nara', 'featured': true},
  {'title': 'Prime29 Wine Series Dinner', 'sub': 'Prime29 Steakhouse', 'when': 'Thu, Feb 11 · 7:00 PM', 'img': 'e84f05cbefb5b13bc552fc3428e163da.jpg', 'start_at': '2027-02-12T00:00:00Z', 'date': '2027-02-11', 'venue_key': 'prime'},
  {'title': 'The Cut. Socials · Vol. 01', 'sub': 'Sexy Steak, second floor', 'when': 'Members Only · Fri, Jan 15', 'img': '281989a53d0361fe739f4364488481fb.jpg', 'start_at': '2027-01-16T01:00:00Z', 'date': '2027-01-15', 'members_only': true, 'route': '/social'},
];

/// The events to list now: the restaurant's (or the built-in) ones whose start hasn't passed.
List<ReserveEvent> reserveEvents({DateTime? now, List<Map<String, dynamic>>? content}) {
  final t = now ?? DateTime.now();
  final list = content ?? brandStore.config.list('events') ?? [for (final e in _builtInEvents) Map<String, dynamic>.from(e)];
  return [
    for (final j in list)
      if (_str(j['title']).isNotEmpty) ReserveEvent.fromJson(j),
  ].where((e) => !e.past(t)).toList();
}
