// A fake PCD backend for the customer-app widget tests (reservations, wallet, profile, concierge),
// plus unit tests for the reservation rules in lib/pcd/data.dart. Nothing here touches the network.

import 'package:api_contracts/api_contracts.dart';
import 'package:brand_kit/brand_kit.dart' show pcdDefaultConfig;
import 'package:customer_mobile/pcd/data.dart';
import 'package:customer_mobile/pcd/live.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Ids that match the built-in PCD restaurants.
const prime29 = 'e0000000-0000-4000-8000-000000000001';
const sexySteak = 'e0000000-0000-4000-8000-000000000002';

/// A slot a few hours ahead (the fake doesn't check lead times).
String slotAt(int hour, {int addDays = 0}) {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day + addDays, hour).toUtc().toIso8601String();
}

Json slot(String label, int hour, {bool available = true, Json extra = const {}}) =>
    {'time': '${hour.toString().padLeft(2, '0')}:00', 'label': label, 'start_at': slotAt(hour), 'available': available, ...extra};

/// The fake: each handler can be replaced per test; every call is recorded.
class FakeApi implements CustomerApi {
  FakeApi({this.depositPerGuest = 0, List<Json>? slots, this.bookStatus = 'CONFIRMED', this.afterPaid = 'CONFIRMED'}) : slots = slots ?? [slot('7:00 PM', 19), slot('7:30 PM', 19, available: false)];

  int depositPerGuest;
  List<Json> slots;

  /// Status book_reservation gives a no-cover booking (CONFIRMED, REQUESTED or FAILED).
  String bookStatus;

  /// Status after a paid deposit (CONFIRMED in simulated OpenTable, REQUESTED live, FAILED if OpenTable says no).
  String afterPaid;
  String? failureReason = 'That time was taken while you were booking. Please pick another.';

  final reservations = <String, Json>{};
  final sessions = <String, Json>{};
  final bookCalls = <Json>[];
  final cancelCalls = <String>[];
  final profilePatches = <Json>[];
  final calls = <String>[];
  Json profile = {};
  Object? availabilityError;
  Duration availabilityDelay = Duration.zero;

  /// The next book call answers as a replay of this (ended) reservation.
  Json? replayOnce;
  int _n = 0;

  @override
  String get brandId => pcdBrandId;

  @override
  User? get currentUser => null;

  @override
  Stream<AuthState> get authChanges => const Stream.empty();

  @override
  Future<BootData> boot({String? storeId, String? themeEtag}) async => BootData({
        'stores': [
          {'id': prime29, 'name': 'Prime29 Steakhouse', 'address': '6545 Orchard Lake Rd, West Bloomfield, MI', 'phone': '(248) 737-7463'},
          {'id': sexySteak, 'name': 'Sexy Steak', 'address': '1942 Grand River Ave, Detroit, MI', 'phone': '(313) 403-1000'},
        ],
      });

  final availDates = <DateTime>[];

  @override
  Future<Json> availability(String storeId, DateTime date, int party) async {
    calls.add('availability');
    availDates.add(date);
    if (availabilityDelay > Duration.zero) await Future<void>.delayed(availabilityDelay);
    if (availabilityError != null) throw availabilityError!;
    return {'mode': 'SIMULATED', 'slots': slots, 'deposit_cents_per_guest': depositPerGuest, 'max_party': 10};
  }

  Json _json(Json r) => {...r, if (r['checkout_ref'] != null) 'checkout': sessions[r['checkout_ref']]};

  @override
  Future<Json> bookReservation(Json p) async {
    calls.add('book');
    bookCalls.add(p);
    final once = replayOnce;
    if (once != null) {
      replayOnce = null;
      return {...once, 'idempotent_replay': true};
    }
    final key = p['idempotency_key'];
    final prior = reservations.values.where((r) => r['idempotency_key'] == key).firstOrNull;
    if (prior != null) return {..._json(prior), 'idempotent_replay': true};
    final id = 'r${++_n}';
    final party = p['party_size'] as int;
    final dep = depositPerGuest * party;
    final r = <String, dynamic>{
      'id': id,
      'store_id': p['store_id'],
      'store_name': p['store_id'] == sexySteak ? 'Sexy Steak' : 'Prime29 Steakhouse',
      'party_size': party,
      'start_at': p['start_at'],
      'local_time': 'Fri, Jan 15 · 8:00 PM',
      'local_date': '2027-01-15',
      'occasion': p['occasion'],
      'special_request': p['special_request'],
      'dietary': p['dietary'],
      'deposit_cents': dep,
      'idempotency_key': key,
      'source': 'APP',
    };
    if (dep > 0) {
      final ref = 'cs_$id';
      sessions[ref] = {'session_ref': ref, 'status': 'OPEN', 'mode': 'SIMULATED', 'amount_cents': dep, 'purpose': 'RESERVATION_DEPOSIT', 'reservation_id': id};
      r['status'] = 'PENDING_PAYMENT';
      r['checkout_ref'] = ref;
    } else {
      r['status'] = bookStatus;
      if (bookStatus == 'CONFIRMED') r['confirmation'] = '4821$_n';
      if (bookStatus == 'FAILED') r['failure_reason'] = failureReason;
    }
    reservations[id] = r;
    return _json(r);
  }

  @override
  Future<Json> reservation(String id, {String? guestToken}) async {
    calls.add('reservation');
    final r = reservations[id];
    if (r == null) throw const QsrApiException('Reservation not found.');
    return _json(r);
  }

  @override
  Future<List<Json>> myReservations({String? guestToken}) async => [
        // a reservation with an `_owner` belongs to that guest session only
        for (final r in reservations.values)
          if (r['_owner'] == null || r['_owner'] == guestToken) _json(r),
      ];

  @override
  Future<List<Json>> myOrders({String? guestToken, int limit = 20}) async => const [];

  @override
  Future<Json?> myProfile() async => profile.isEmpty ? null : profile;

  @override
  Future<Json?> ensureProfile({String? guestToken}) async => profile;

  @override
  Future<List<Json>> myVouchers() async => const [];

  /// activate_membership: the codes that work, and what a wrong one answers.
  final activationCodes = <String>{'CUT2026'};
  final activateCalls = <String>[];
  Object? activationError;
  @override
  Future<Json?> activateMembership(String code) async {
    activateCalls.add(code);
    if (activationError != null) throw activationError!;
    if (!activationCodes.contains(code.trim().toUpperCase())) throw const QsrApiException('No invitation matches that code for this email.');
    profile = {...profile, 'membership': {'status': 'ACTIVE', 'since': '2026-12-22'}};
    return profile;
  }

  @override
  Future<Json?> updateProfile(Json patch) async {
    profilePatches.add(patch);
    profile = {...profile, ...patch};
    return profile;
  }

  final cancelTokens = <String?>[];
  @override
  Future<Json> cancelReservation(String id, {String? guestToken, String? reason}) async {
    cancelCalls.add(id);
    cancelTokens.add(guestToken);
    final r = reservations[id];
    if (r == null) throw const QsrApiException('Reservation not found.');
    r['status'] = 'CANCELLED';
    r['cancel_reason'] = reason;
    return _json(r);
  }

  @override
  Future<Json> checkoutStatus(String sessionRef) async => Map<String, dynamic>.from(sessions[sessionRef] ?? const {});

  @override
  Future<Json> checkoutSimulate(String sessionRef, String outcome) async {
    calls.add('simulate:$outcome');
    final s = sessions[sessionRef]!;
    final r = reservations[s['reservation_id']]!;
    if (outcome == 'PAID') {
      s['status'] = 'PAID';
      r['status'] = afterPaid;
      if (afterPaid == 'CONFIRMED') r['confirmation'] = '7700${r['id']}';
      if (afterPaid == 'FAILED') r['failure_reason'] = 'OpenTable could not hold that table.';
    } else {
      s['status'] = 'FAILED';
      s['failure_reason'] = 'Card declined.';
      r['status'] = 'CANCELLED';
      r['cancel_reason'] = 'Deposit not paid';
    }
    return Map<String, dynamic>.from(s);
  }

  @override
  Future<Json> checkoutCancel(String sessionRef) async {
    final s = sessions[sessionRef]!;
    s['status'] = 'CANCELLED';
    final r = reservations[s['reservation_id']]!;
    r['status'] = 'CANCELLED';
    r['cancel_reason'] = 'Deposit not paid';
    return Map<String, dynamic>.from(s);
  }

  @override
  Future<Json> checkoutLive(String sessionRef, String action, {String? provider}) async => throw const QsrApiException('Not in tests.');

  final guestSessions = <Json>[];
  @override
  Future<Json> createGuestSession({required String name, required String phone, String? email, String? deviceFingerprint}) async {
    guestSessions.add({'name': name, 'phone': phone, 'email': email});
    return {'token': guestSessions.length == 1 ? 'g-token' : 'g-token-${guestSessions.length}'};
  }

  // auth
  final authCalls = <String>[];
  @override
  Future<void> sendPasswordReset(String email) async => authCalls.add('reset:$email');
  @override
  Future<void> resetPasswordWithCode(String email, String code, String newPassword) async => authCalls.add('code:$email:$code:$newPassword');

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('FakeApi: ${i.memberName}');
}

/// The account state without the real connection (no timers, no Supabase).
class TestLive extends LiveStore {
  TestLive(this.seed);
  final Live seed;
  @override
  Live build() => seed;
}

/// An active member of The Cut (my_profile.membership.status ACTIVE).
const activeMembership = {'status': 'ACTIVE', 'since': '2026-01-05'};
const member = Live(userId: 'u1', email: 'rachel@example.com', profile: {'first_name': 'Rachel', 'last_name': 'Moss', 'membership': activeMembership});

/// Signed in, but the account has no membership (no invitation activated yet).
const accountOnly = Live(userId: 'u2', email: 'sam@example.com', profile: {'first_name': 'Sam', 'last_name': 'Lee', 'phone': '2485550100', 'membership': {'status': 'NONE'}});

/// The restaurant's settings for one test: app wording (content.strings), content lists and
/// feature switches on top of the built-in PCD ones. Put back after the test.
void useConfig({Map<String, String> strings = const {}, Map<String, dynamic> content = const {}, Map<String, dynamic> features = const {}}) {
  final d = pcdDefaultConfig();
  final c = asJson(d['content']);
  brandStore.preview({
    ...d,
    'content': {...c, ...content, 'strings': {...asJson(c['strings']), ...strings}},
    'features': {...asJson(d['features']), ...features},
  });
  addTearDown(() => brandStore.preview(null));
}

/// Pumps [screen] the way the app shows it, against [fake].
/// With [router], the screen sits at '/' of a GoRouter and any other route shows its path, so
/// context.go / context.push work and tests can see where the screen sent the guest.
Future<ProviderContainer> pumpPcd(WidgetTester t, Widget screen, {FakeApi? fake, Live live = member, Map<String, Object> prefs = const {}, bool router = false}) async {
  SharedPreferences.setMockInitialValues(prefs);
  debugUseApi(fake ?? FakeApi());
  await t.binding.setSurfaceSize(const Size(430, 2600));
  addTearDown(() async {
    debugUseApi(null);
    await t.binding.setSurfaceSize(null);
  });
  final c = ProviderContainer(overrides: [liveProvider.overrideWith(() => TestLive(live))]);
  addTearDown(c.dispose);
  final app = router
      ? MaterialApp.router(
          routerConfig: GoRouter(
            routes: [GoRoute(path: '/', builder: (_, _) => Scaffold(body: screen))],
            errorBuilder: (_, s) => Scaffold(body: Text('route ${s.uri}')),
          ),
        )
      : MaterialApp(home: Scaffold(body: screen));
  await t.pumpWidget(UncontrolledProviderScope(container: c, child: app));
  await t.pump();
  await t.pump(const Duration(milliseconds: 300));
  return c;
}

/// Lets futures, sheets and short timers finish.
Future<void> settle(WidgetTester t, {int frames = 12}) async {
  for (var i = 0; i < frames; i++) {
    await t.pump(const Duration(milliseconds: 250));
  }
}

/// Unmounts everything so no timer outlives the test.
Future<void> done(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 5));
}

void main() {
  group('cover rule', () {
    test('per-guest deposit becomes the total for the party', () {
      final c = coverFor({'deposit_cents_per_guest': 2500}, {'label': '7:00 PM'}, 4);
      expect(c.totalCents, 10000);
      expect(c.perGuestCents, 2500);
      expect(c.name, 'Deposit');
    });

    test('a slot cover (holiday, ticketed event) wins over the store deposit', () {
      final c = coverFor({'deposit_cents_per_guest': 1000, 'refund_policy': 'Refundable until 24 hours before.'},
          {'cover': {'per_guest_cents': 5000, 'label': 'New Year\'s Eve cover'}}, 2);
      expect(c.totalCents, 10000);
      expect(c.label, 'New Year\'s Eve cover');
      expect(c.policy, 'Refundable until 24 hours before.');
    });

    test('a slot that says no cover has none, and no deposit means a direct booking', () {
      expect(coverFor({'deposit_cents_per_guest': 1000}, {'cover_cents': 0}, 2).any, isFalse);
      expect(coverFor({'deposit_cents_per_guest': 0}, {'label': '7 PM'}, 2).any, isFalse);
      expect(coverFor(const {}, null, 2).any, isFalse);
    });

    test('a party-size threshold cover comes through as a total', () {
      final c = coverFor(const {}, {'cover_cents': 12000, 'cover_label': 'Large party deposit'}, 8);
      expect(c.totalCents, 12000);
      expect(c.name, 'Large party deposit');
    });

    test('saved reservations show their cover', () {
      expect(reservationCover({'deposit_cents': 5000, 'party_size': 2}).totalCents, 5000);
      expect(reservationCover({'deposit_cents': 0, 'party_size': 2}).any, isFalse);
    });
  });

  group('statuses', () {
    test('only CONFIRMED-like statuses count as booked', () {
      expect(bookingState({'status': 'CONFIRMED'}), BookingState.booked);
      expect(bookingState({'status': 'REQUESTED'}), BookingState.requested);
      expect(bookingState({'status': 'FAILED'}), BookingState.failed);
      expect(bookingState({'status': 'PENDING_PAYMENT'}), BookingState.payment);
      expect(bookingState({'status': 'CANCELLED', 'cancel_reason': 'Deposit not paid'}), BookingState.notPaid);
      expect(bookingState({'status': 'CANCELLED'}), BookingState.cancelled);
    });

    test('upcoming keeps REQUESTED, ARRIVED and LATE and drops ended or past ones', () {
      final soon = DateTime.now().add(const Duration(days: 1)).toUtc().toIso8601String();
      final old = DateTime.now().subtract(const Duration(days: 3)).toUtc().toIso8601String();
      final l = Live(reservations: [
        for (final s in ['REQUESTED', 'ARRIVED', 'LATE', 'CONFIRMED', 'PENDING_PAYMENT', 'CANCELLED', 'FAILED', 'NO_SHOW', 'COMPLETED']) {'id': s, 'status': s, 'start_at': soon},
        {'id': 'old', 'status': 'CONFIRMED', 'start_at': old},
      ]);
      expect({for (final r in l.upcomingReservations) r['id']}, {'REQUESTED', 'ARRIVED', 'LATE', 'CONFIRMED', 'PENDING_PAYMENT'});
    });

    test('past labels never claim a visit that did not happen', () {
      expect(pastTag({'status': 'COMPLETED'}), 'Visited');
      expect(pastTag({'status': 'REQUESTED'}), 'Past');
      expect(pastTag({'status': 'CONFIRMED'}), 'Past');
      expect(pastTag({'status': 'FAILED'}), 'Not booked');
      expect(pastTag({'status': 'NO_SHOW'}), 'Missed');
      expect(reservationTag('REQUESTED'), 'Requested');
    });

    test('cancel and change are offered only while they can work', () {
      final soon = DateTime.now().add(const Duration(days: 1)).toUtc().toIso8601String();
      final gone = DateTime.now().subtract(const Duration(hours: 1)).toUtc().toIso8601String();
      expect(canCancelReservation({'status': 'CONFIRMED', 'start_at': soon}), isTrue);
      expect(canCancelReservation({'status': 'SEATED', 'start_at': soon}), isFalse);
      expect(canCancelReservation({'status': 'CONFIRMED', 'start_at': gone}), isFalse);
      expect(canChangeReservation({'status': 'CONFIRMED', 'start_at': soon, 'deposit_cents': 0}), isTrue);
      expect(canChangeReservation({'status': 'CONFIRMED', 'start_at': soon, 'deposit_cents': 5000, 'party_size': 2}), isFalse);
    });
  });

  group('calendar file', () {
    test('uses UTC times, the reservation id and escapes text', () {
      final start = DateTime.utc(2027, 1, 16, 1); // 8 PM in Detroit
      final ics = reservationIcs(uid: 'res-42', title: 'Dinner, Sexy Steak', where: '1942 Grand River Ave; Detroit', details: 'Party of 2', start: start, stamp: DateTime.utc(2026, 12, 22));
      expect(ics, contains('DTSTART:20270116T010000Z'));
      expect(ics, contains('DTEND:20270116T030000Z'));
      expect(ics, contains('UID:res-42@primeconceptsdetroit'));
      expect(ics, contains('SUMMARY:Dinner\\, Sexy Steak'));
      expect(ics, contains('LOCATION:1942 Grand River Ave\\; Detroit'));
      expect(ics.split('\r\n').first, 'BEGIN:VCALENDAR');
    });

    test('share text has what the party needs', () {
      final s = shareText(name: 'Prime29 Steakhouse', when: 'Fri, Jan 15 · 8:00 PM', party: 4, address: '6545 Orchard Lake Rd', confirmation: '123456');
      expect(s, contains('4 guests'));
      expect(s, contains('OpenTable confirmation 123456'));
    });
  });

  test('the fake backend replays an idempotency key like the server', () async {
    final f = FakeApi();
    final a = await f.bookReservation({'store_id': prime29, 'party_size': 2, 'start_at': slotAt(19), 'idempotency_key': 'k1'});
    final b = await f.bookReservation({'store_id': prime29, 'party_size': 2, 'start_at': slotAt(20), 'idempotency_key': 'k1'});
    expect(b['id'], a['id']);
    expect(b['idempotent_replay'], isTrue);
  });
}
