// Reservations read the server's shapes exactly (reservation_availability slots with cover and
// token, reservation_json with status_label / can_cancel / is_upcoming / deposit{} / eta) and send
// what book_reservation, reservation_cover, reservation_guest_eta and submit_event_inquiry expect.
import 'package:api_contracts/api_contracts.dart' hide statusLabel;
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import 'package:customer_mobile/pcd/data.dart';
import 'package:customer_mobile/pcd/live.dart';
import 'package:customer_mobile/pcd/screens/events.dart';
import 'package:customer_mobile/pcd/screens/reserve.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'reserve_fake_backend_test.dart';

String _inHours(num h) => DateTime.now().add(Duration(minutes: (h * 60).round())).toUtc().toIso8601String();

Finder pill(String startsWith) => find.byWidgetPredicate((w) => w is Text && (w.data ?? '').startsWith(startsWith));

Future<void> openPrime29(WidgetTester t) async {
  await t.tap(find.text('RESERVE').first);
  await settle(t);
}

/// A slot cover exactly as reservation_availability / reservation_cover send it.
Json serverCover(int amount, {int per = 0, String kind = 'STORE', String? label, String? policy, String? summary, bool refundable = true}) => {
      'amount_cents': amount,
      'per_guest_cents': per,
      'kind': amount > 0 ? kind : 'NONE',
      'label': label,
      'refundable': refundable,
      'refund_window_hours': 24,
      'refundable_until': amount > 0 ? _inHours(24) : null,
      'policy': policy,
      'summary': summary,
    };

class CoverChangedApi extends FakeApi {
  CoverChangedApi({super.slots});
  bool refused = false;
  @override
  Future<Json> bookReservation(Json p) async {
    if (!refused) {
      refused = true;
      bookCalls.add(p);
      throw const QsrApiException('The deposit for this time changed to \$60. Please check and book again.');
    }
    return super.bookReservation(p);
  }
}

class RefundingApi extends FakeApi {
  @override
  Future<Json> cancelReservation(String id, {String? guestToken, String? reason}) async {
    final r = await super.cancelReservation(id, guestToken: guestToken, reason: reason);
    return {...r, 'refund': {'deposit_status': 'REFUND_PENDING'}, 'message': 'Your \$50 deposit is on its way back to your card.'};
  }
}

void main() {
  final rpc = pcdRpc, eta = pcdEtaRpc;
  setUp(() {
    requestedWait = Duration.zero;
    requestedPoll = const Duration(milliseconds: 10);
  });
  tearDown(() {
    pcdRpc = rpc;
    pcdEtaRpc = eta;
  });

  group('server shapes', () {
    test('coverFor reads slot.cover amount_cents / per_guest_cents / label / policy / summary', () {
      final c = coverFor({'deposit_cents_per_guest': 1000}, {
        'start_at': 'x',
        'cover': serverCover(10000, per: 2500, kind: 'RULE', label: 'New Year\'s Eve cover', policy: 'Cancel by Thu for a full refund.', summary: '\$100 for 4 guests (\$25 each)'),
      }, 4);
      expect(c.totalCents, 10000);
      expect(c.perGuestCents, 2500);
      expect(c.name, 'New Year\'s Eve cover');
      expect(c.policy, 'Cancel by Thu for a full refund.');
      expect(c.summary, contains('4 guests'));
      expect(c.kind, 'RULE');
      expect(c.refundable, isTrue);
      expect(c.refundableUntil, isNotNull);
    });

    test('a slot cover of 0 means no cover, even when the store has a deposit', () {
      expect(coverFor({'deposit_cents_per_guest': 2500}, {'cover': serverCover(0)}, 2).any, isFalse);
    });

    test('a saved reservation is read from deposit{} and its status', () {
      Json r(String st, {Json refund = const {}}) => {
            'status': 'CONFIRMED',
            'party_size': 2,
            'deposit_cents': 5000,
            'deposit': {'amount_cents': 5000, 'status': st, 'label': 'Table deposit', 'kind': 'STORE', 'refundable': true, 'policy': 'Cancel by Fri, Jan 15 at 8:00 PM for a full refund.', 'refund': refund.isEmpty ? null : refund},
          };
      expect(reservationCover(r('PAID')).name, 'Table deposit');
      expect(depositStatus(r('PAID')), 'PAID');
      expect(depositLine(r('PAID'), cents), 'Table deposit \$50.00 paid on Toast. Cancel by Fri, Jan 15 at 8:00 PM for a full refund.');
      expect(depositLine(r('DUE'), cents), 'Table deposit \$50.00 due.');
      expect(depositLine(r('REFUND_PENDING'), cents), contains('refund is on its way'));
      expect(depositLine(r('REFUNDED', refund: {'amount_cents': 2500}), cents), 'Table deposit \$50.00 refunded (\$25.00).');
      expect(depositLine(r('FORFEITED'), cents), contains('kept under the cancellation policy'));
      expect(depositLine(r('VOID'), cents), contains('was not charged'));
      expect(depositLine({'status': 'CONFIRMED', 'deposit': null, 'deposit_cents': 0}, cents), isEmpty);
    });

    test('older answers without deposit{} still work', () {
      expect(depositStatus({'status': 'PENDING_PAYMENT', 'deposit_cents': 5000, 'party_size': 2}), 'DUE');
      expect(depositStatus({'status': 'CONFIRMED', 'deposit_cents': 5000, 'party_size': 2}), 'PAID');
    });

    test('status_label, can_cancel and is_upcoming come from the server', () {
      final soon = _inHours(48);
      expect(reservationStatusLabel({'status': 'FAILED', 'status_label': 'Didn\'t go through'}), 'Didn\'t go through');
      expect(reservationStatusLabel({'status': 'REQUESTED'}), 'Requested');
      expect(canCancelReservation({'status': 'CONFIRMED', 'start_at': soon, 'can_cancel': false}), isFalse);
      expect(canCancelReservation({'status': 'LATE', 'start_at': soon}), isTrue);
      final l = Live(reservations: [
        {'id': 'a', 'status': 'SEATED', 'start_at': _inHours(-5), 'is_upcoming': true},
        {'id': 'b', 'status': 'CONFIRMED', 'start_at': soon, 'is_upcoming': false},
      ]);
      expect([for (final r in l.upcomingReservations) r['id']], ['a']);
    });

    test('booking sends the slot token and the cover it showed, never a guessed one', () {
      final known = {'start_at': 'x', 'token': 'ot-123', 'cover': serverCover(6000, per: 3000)};
      expect(slotBookingFields(known, coverFor(const {}, known, 2)), {'slot_token': 'ot-123', 'expected_cover_cents': 6000});
      expect(slotBookingFields({'start_at': 'x'}, const Cover(totalCents: 5000)), isEmpty, reason: 'no quote: the server decides and Toast shows the amount');
      expect(isCoverChanged('The deposit for this time changed to \$60. Please check and book again.'), isTrue);
    });

    test('eta line and the running-late window', () {
      expect(etaLine({'eta': {'minutes': 0, 'at': 'x'}}), contains('on your way'));
      expect(etaLine({'eta': {'minutes': 15}}), contains('about 15 minutes'));
      expect(etaLine({'eta': null}), isEmpty);
      expect(canSendEta({'status': 'CONFIRMED', 'start_at': _inHours(1)}), isTrue);
      expect(canSendEta({'status': 'LATE', 'start_at': _inHours(-0.5)}), isTrue);
      expect(canSendEta({'status': 'CONFIRMED', 'start_at': _inHours(5)}), isFalse);
      expect(canSendEta({'status': 'CONFIRMED', 'start_at': _inHours(-2)}), isFalse);
      expect(canSendEta({'status': 'PENDING_PAYMENT', 'start_at': _inHours(1)}), isFalse);
    });

    test('a live slot is quoted with reservation_cover(p_store_id, p_party_size, p_start_at, p_event_id)', () async {
      final calls = <(String, Map<String, dynamic>)>[];
      pcdRpc = (fn, p) async {
        calls.add((fn, p));
        return serverCover(5000, per: 2500, label: 'Table deposit');
      };
      final q = await quoteSlotCover(prime29, 2, {'start_at': '2027-01-16T01:00:00Z', 'token': 't'});
      expect(calls.single.$1, 'reservation_cover');
      expect(calls.single.$2, {'p_store_id': prime29, 'p_party_size': 2, 'p_start_at': '2027-01-16T01:00:00Z', 'p_event_id': null});
      expect(q['token'], 't');
      expect(coverFor(const {}, q, 2).totalCents, 5000);
      // a slot that already has its cover is not asked about again
      await quoteSlotCover(prime29, 2, q);
      expect(calls, hasLength(1));
    });
  });

  testWidgets('booking sends slot_token and expected_cover_cents from the slot', (t) async {
    final fake = FakeApi(slots: [slot('7:00 PM', 19, extra: {'token': 'ot-tok-1', 'cover': serverCover(0)})]);
    final asked = <String>[];
    pcdRpc = (fn, p) async {
      asked.add(fn);
      return null;
    };
    await pumpPcd(t, const ReserveScreen(), fake: fake);
    await openPrime29(t);
    await t.tap(find.text('7:00 PM'));
    await t.pump();
    expect(find.text('No deposit needed for this time.'), findsOneWidget);
    await t.tap(pill('CONFIRM ·'));
    await settle(t);
    expect(fake.bookCalls.single['slot_token'], 'ot-tok-1');
    expect(fake.bookCalls.single['expected_cover_cents'], 0);
    expect(asked, isNot(contains('reservation_cover')), reason: 'the slot already carried its cover');
    await done(t);
  });

  testWidgets('a live time is quoted before booking, and the quoted cover is what is expected', (t) async {
    final fake = FakeApi(slots: [slot('7:00 PM', 19, extra: {'token': 'live-1'})]);
    pcdRpc = (fn, p) async => fn == 'reservation_cover' ? serverCover(12000, per: 6000, kind: 'RULE', label: 'New Year\'s Eve cover', policy: 'Cancel by Wed for a full refund.') : null;
    await pumpPcd(t, const ReserveScreen(), fake: fake);
    await openPrime29(t);
    await t.tap(find.text('7:00 PM'));
    await settle(t, frames: 2);
    expect(pill('CONTINUE TO NEW YEAR\'S EVE COVER · \$120.00'), findsOneWidget);
    expect(find.text('Cancel by Wed for a full refund.'), findsOneWidget);
    await t.tap(pill('CONTINUE TO'));
    await settle(t);
    expect(fake.bookCalls.single['expected_cover_cents'], 12000);
    expect(fake.bookCalls.single['slot_token'], 'live-1');
    await done(t);
  });

  testWidgets('a changed deposit is explained, the times are fetched again and nothing is booked', (t) async {
    final fake = CoverChangedApi(slots: [slot('7:00 PM', 19, extra: {'cover': serverCover(5000, per: 2500)})]);
    await pumpPcd(t, const ReserveScreen(), fake: fake);
    await openPrime29(t);
    final before = fake.calls.where((c) => c == 'availability').length;
    await t.tap(find.text('7:00 PM'));
    await t.pump();
    await t.tap(pill('CONTINUE TO'));
    await settle(t);
    expect(find.textContaining('The deposit for this time changed to \$60'), findsOneWidget);
    expect(fake.calls.where((c) => c == 'availability').length, greaterThan(before), reason: 'fresh times and covers');
    expect(pill('PICK A TIME'), findsOneWidget, reason: 'the guest picks again and sees the new amount');
    expect(find.textContaining('Pay with Toast'), findsNothing);
    await done(t);
  });

  testWidgets('the booking card reads status_label, deposit{}, can_cancel and eta', (t) async {
    final r = {
      'id': 'b1',
      'store_id': prime29,
      'store_name': 'Prime29 Steakhouse',
      'status': 'LATE',
      'status_label': 'Running late',
      'is_upcoming': true,
      'can_cancel': false,
      'party_size': 2,
      'start_at': _inHours(-0.2),
      'local_time': 'Fri, Jan 15 · 8:00 PM',
      'deposit_cents': 5000,
      'deposit': {'amount_cents': 5000, 'status': 'PAID', 'label': 'Table deposit', 'policy': 'It\'s less than 24 hours away, so this can\'t be refunded if you cancel.'},
      'eta': {'minutes': 10, 'at': _inHours(0), 'note': null},
      'source': 'APP',
    };
    await pumpPcd(t, const ReserveScreen(), live: Live(userId: 'u1', reservations: [r]));
    expect(find.text('RUNNING LATE'), findsOneWidget);
    expect(find.textContaining('Table deposit \$50.00 paid on Toast. It\'s less than 24 hours away'), findsOneWidget);
    expect(find.textContaining('about 10 minutes away'), findsOneWidget);
    await t.tap(find.text('MANAGE'));
    await settle(t);
    expect(find.text('Cancel booking'), findsNothing, reason: 'can_cancel is false');
    expect(find.text('Running late or on your way'), findsOneWidget);
    await done(t);
  });

  testWidgets('cancelling shows what happens to the deposit, in the server\'s words', (t) async {
    final fake = RefundingApi();
    final r = {
      'id': 'c1',
      'store_id': prime29,
      'store_name': 'Prime29 Steakhouse',
      'status': 'CONFIRMED',
      'party_size': 2,
      'start_at': _inHours(72),
      'local_time': 'Mon · 8:00 PM',
      'deposit_cents': 5000,
      'deposit': {'amount_cents': 5000, 'status': 'PAID', 'label': 'Deposit'},
    };
    fake.reservations['c1'] = r;
    await pumpPcd(t, const ReserveScreen(), fake: fake, live: Live(userId: 'u1', reservations: [r]));
    await t.tap(find.text('MANAGE'));
    await settle(t);
    await t.tap(find.text('Cancel booking'));
    await settle(t);
    await t.tap(find.text('YES, CANCEL'));
    await settle(t, frames: 4);
    expect(fake.cancelCalls, ['c1']);
    expect(find.textContaining('Your \$50 deposit is on its way back to your card.'), findsOneWidget);
    await done(t);
  });

  testWidgets('running late calls reservation_guest_eta with p_reservation_id, p_guest_token, p_minutes', (t) async {
    final sent = <(String, String?, int)>[];
    pcdEtaRpc = (id, token, minutes) async {
      sent.add((id, token, minutes));
      return {'id': id, 'status': 'CONFIRMED', 'eta': {'minutes': minutes}};
    };
    final r = {'id': 'e1', 'store_id': prime29, 'store_name': 'Prime29 Steakhouse', 'status': 'CONFIRMED', 'party_size': 2, 'start_at': _inHours(1), 'local_time': 'Tonight · 8:00 PM', 'deposit_cents': 0};
    // a guest (no account): the guest token goes with it
    await pumpPcd(t, const ReserveScreen(), live: Live(guest: const {'token': 'g-7', 'name': 'Sam Lee'}, reservations: [r]));
    await settle(t);
    await t.tap(find.text('MANAGE'));
    await settle(t);
    await t.tap(find.text('Running late or on your way'));
    await settle(t);
    await t.tap(find.text('15 min'));
    await settle(t);
    expect(sent, [('e1', 'g-7', 15)]);
    expect(find.textContaining('knows you\'re about 15 minutes away'), findsOneWidget);
    await done(t);
  });

  testWidgets('event inquiry: the server\'s validation shows on the form; the store is sent', (t) async {
    final sent = <Map<String, dynamic>>[];
    pcdRpc = (fn, params) async {
      sent.add(params);
      throw const PostgrestException(message: 'Please check the email address.', code: 'P0001');
    };
    await pumpPcd(t, const PrivateEventsScreen(note: 'birthday for 40'));
    await t.tap(find.text('Sexy Steak'));
    await t.pump();
    await t.tap(find.text('SEND INQUIRY'));
    await settle(t);
    expect((sent.single['p'] as Map)['store_id'], sexySteak);
    expect(find.text('Please check the email address.'), findsOneWidget);
    expect(find.textContaining('Your email is ready to send'), findsNothing, reason: 'a fixable answer is not an outage');
    await done(t);
  });
}
