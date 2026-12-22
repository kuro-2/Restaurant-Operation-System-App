// Reservations board against the migration-200 contract (deposit{} object, status_label, eta),
// phone / walk-in bookings (op_create_reservation) and event inquiries.
import 'package:api_contracts/api_contracts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operator_mobile/features/studio/reservations.dart';
import 'package:operator_mobile/kitchen.dart';
import 'package:operator_mobile/widgets.dart';

import 'support.dart';

Json _r(String id, String first, String clock, String status, {Json? deposit, Json? eta, String? label}) => {
      'id': id,
      'first_name': first,
      'last_name': '',
      'party_size': 4,
      'local_clock': clock,
      'local_time': 'Tue, Dec 22 · $clock',
      'status': status,
      'status_label': label,
      'source': 'APP',
      'deposit_cents': asInt(deposit?['amount_cents']),
      'deposit': deposit,
      'eta': eta,
    };

Json _dep(String status, {int cents = 10000, String label = 'NYE gala', bool refundable = true, String? until, String? policy}) => {
      'amount_cents': cents,
      'status': status,
      'label': label,
      'kind': 'EVENT',
      'refundable': refundable,
      'refundable_until': until,
      'policy': policy,
      'refund': null,
    };

Json _book() => {
      'covers': 8,
      'deposits_due': 1,
      'refunds_pending': 1,
      'connection': {'mode': 'SIMULATED'},
      'reservations': [
        _r('a', 'Ava', '17:00', 'CONFIRMED', deposit: _dep('PAID', policy: 'Free cancellation until Dec 21, 7 PM.')),
        _r('b', 'Ben', '18:00', 'PENDING_PAYMENT', deposit: _dep('DUE', label: 'Table deposit', cents: 5000)),
        _r('c', 'Cal', '18:30', 'CANCELLED', deposit: _dep('REFUND_PENDING')),
        _r('d', 'Dee', '19:00', 'LATE', eta: {'minutes': 15, 'at': testNow.add(const Duration(minutes: 15)).toUtc().toIso8601String(), 'note': 'Parking'}),
        _r('e', 'Eve', '19:30', 'CONFIRMED', eta: {'minutes': 0, 'at': null, 'note': null}),
        _r('f', 'Fay', '20:00', 'MYSTERY', label: 'Something new'),
        _r('g', 'Gus', '20:30', 'CONFIRMED', deposit: _dep('PAID', refundable: false, label: 'Table deposit', cents: 8000)),
      ],
    };

void main() {
  setUp(setUpKitchen);

  group('deposit object', () {
    test('states come from deposit.status', () {
      expect(depositState({'deposit': _dep('DUE')}), DepositState.waiting);
      expect(depositState({'deposit': _dep('PAID')}), DepositState.paid);
      expect(depositState({'deposit': _dep('REFUND_PENDING')}), DepositState.refundPending);
      expect(depositState({'deposit': _dep('REFUNDED')}), DepositState.refunded);
      expect(depositState({'deposit': _dep('FORFEITED')}), DepositState.forfeited);
      expect(depositState({'deposit': _dep('VOID')}), DepositState.failed);
      expect(depositState({'deposit': null, 'deposit_cents': 0}), DepositState.none);
      expect(depositCents({'deposit': _dep('PAID', cents: 4200)}), 4200);
      expect(seatingBlocked({'status': 'PENDING_PAYMENT', 'deposit': _dep('DUE')}), isTrue);
      expect(seatingBlocked({'status': 'CONFIRMED', 'deposit': _dep('PAID')}), isFalse);
    });

    test('a deposit may be kept only after free cancellation ends', () {
      final now = DateTime.utc(2026, 12, 22, 23); // 6 PM at the restaurant (Detroit)
      expect(canKeepDeposit({'deposit': _dep('PAID', refundable: false)}, now), isTrue);
      expect(canKeepDeposit({'deposit': _dep('PAID', until: '2026-12-22T10:00:00Z')}, now), isTrue);
      expect(canKeepDeposit({'deposit': _dep('PAID', until: '2026-12-30T10:00:00Z')}, now), isFalse);
      expect(canKeepDeposit({'deposit': _dep('DUE', refundable: false)}, now), isFalse);
    });

    test('ETA badge', () {
      expect(etaBadge({'eta': null}), isNull);
      expect(etaBadge({'eta': {'minutes': 0}})!.$1, 'On the way');
      final late = etaBadge({'eta': {'minutes': 20}})!;
      expect(late.$1, 'Running 20 min late');
      expect(late.$2, isTrue);
      expect(etaBadge({'eta': {'minutes': 5}})!.$2, isFalse);
    });
  });

  testWidgets('board shows deposit labels, refunds, ETA and server status words', (tester) async {
    await pumpKitchen(tester, const ReservationsBoard(), api: FakeApi(reservationsData: _book()), size: const Size(420, 1600));
    expect(find.text('NYE gala \$100.00 paid'), findsOneWidget);
    expect(find.text('Table deposit \$50.00 due'), findsOneWidget);
    expect(find.textContaining('Running 15 min late'), findsOneWidget);
    expect(find.text('On the way'), findsOneWidget);
    expect(find.textContaining('Something new'), findsOneWidget); // unknown status → server's label
    expect(find.textContaining('1 deposit refund pending'), findsOneWidget);
    // deposits_due comes from the server
    expect(tester.widget<StatTile>(find.byWidgetPredicate((w) => w is StatTile && w.label == 'Deposits due')).value, '1');
  });

  testWidgets('the sheet shows the guest note and the deposit policy', (tester) async {
    await pumpKitchen(tester, const ReservationsBoard(), api: FakeApi(reservationsData: _book()), size: const Size(420, 1600));
    await tester.tap(find.textContaining('Dee'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Guest says: “Parking”'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Ava'));
    await tester.pumpAndSettle();
    expect(find.text('Free cancellation until Dec 21, 7 PM.'), findsOneWidget);
  });

  testWidgets('a manager may keep a non-refundable deposit when cancelling', (tester) async {
    final api = FakeApi(reservationsData: _book());
    await pumpKitchen(tester, const ReservationsBoard(), api: api, role: 'STORE_MANAGER', size: const Size(420, 1600));
    await tester.tap(find.textContaining('Gus'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(ListTile, 'Cancel booking'));
    await tester.tap(find.widgetWithText(ListTile, 'Cancel booking'));
    await tester.pumpAndSettle();
    expect(find.textContaining('\$80.00 deposit on Toast'), findsOneWidget);
    await tester.tap(find.text('Keep the deposit'));
    await tester.pumpAndSettle();
    expect(find.textContaining('It will be kept'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Cancel booking'));
    await tester.pumpAndSettle();
    expect(api.args['updateReservation'], ['g', {'status': 'CANCELLED', 'reason': 'Cancelled by the restaurant', 'keep_deposit': true}]);
  });

  testWidgets('a shift lead cannot keep a deposit', (tester) async {
    await pumpKitchen(tester, const ReservationsBoard(), api: FakeApi(reservationsData: _book()), size: const Size(420, 1600));
    await tester.tap(find.textContaining('Gus'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(ListTile, 'Cancel booking'));
    await tester.tap(find.widgetWithText(ListTile, 'Cancel booking'));
    await tester.pumpAndSettle();
    expect(find.text('Keep the deposit'), findsNothing);
  });

  group('phone and walk-in bookings', () {
    test('request validation', () {
      final now = DateTime.utc(2026, 12, 22, 23); // 6 PM at the restaurant (Detroit)
      final at = DateTime(2026, 12, 22, 19, 30);
      ({Json? payload, String? error}) req({bool walkIn = false, String name = 'Ann', String phone = '(313) 555-0199', String email = '', String party = '4', DateTime? when}) =>
          staffBookingRequest(walkIn: walkIn, name: name, phone: phone, email: email, party: party, at: when ?? at, now: now);
      expect(req(name: ' ').error, 'Enter the guest\'s name.');
      expect(req(phone: '555-0199').error, 'Enter a 10-digit phone number.');
      expect(req(phone: '').error, 'Enter a 10-digit phone number.');
      expect(req(walkIn: true, phone: '').payload!.containsKey('phone'), isFalse); // walk-ins may skip it
      expect(req(walkIn: true, phone: '123').error, 'Enter a 10-digit phone number.');
      expect(req(phone: '+1 313 555 0199').payload!['phone'], '3135550199');
      expect(req(email: 'nope').error, 'That email does not look right.');
      expect(req(party: '0').error, 'Party size is 1 to 50.');
      expect(req(party: '51').error, 'Party size is 1 to 50.');
      expect(req(when: DateTime(2026, 12, 22, 12)).error, contains('passed'));
      final ok = req(email: 'ann@x.com').payload!;
      // 7:30 PM is the store's clock (America/Detroit, EST in December): 00:30 UTC the next day.
      expect(ok, {'name': 'Ann', 'phone': '3135550199', 'email': 'ann@x.com', 'party_size': 4, 'start_at': '2026-12-23T00:30:00.000Z', 'source': 'PHONE'});
      final walk = req(walkIn: true, when: DateTime(2020)).payload!;
      expect(walk['source'], 'WALK_IN');
      expect(walk['start_at'], now.toUtc().toIso8601String());
    });

    test('done message says no deposit was taken', () {
      expect(staffBookingDone({'status': 'CONFIRMED', 'cover_kind': 'WAIVED_BY_STAFF'}, walkIn: false), 'Booked. No deposit taken (staff booking).');
      expect(staffBookingDone({'status': 'SEATED'}, walkIn: true), 'Walk-in seated.');
      expect(staffBookingDone({'status': 'REQUESTED'}, walkIn: false), startsWith('Sent to OpenTable'));
      expect(staffBookingDone({'status': 'FAILED', 'failure_reason': 'No tables'}, walkIn: false), contains('No tables'));
    });

    test('times cover the late-night service day', () {
      final times = bookingTimes(DateTime(2026, 12, 22));
      expect(times.first, DateTime(2026, 12, 22, 4));
      expect(times.last, DateTime(2026, 12, 23, 3, 45));
      expect(times, contains(DateTime(2026, 12, 22, 19)));
    });

    testWidgets('a phone booking goes to op_create_reservation', (tester) async {
      final api = FakeApi(reservationsData: _book())..createdReservation = {'id': 'n', 'status': 'CONFIRMED', 'cover_kind': 'WAIVED_BY_STAFF'};
      await pumpKitchen(tester, const ReservationsBoard(), api: api, size: const Size(420, 1400));
      await tester.tap(find.text('New booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Book table'));
      await tester.pumpAndSettle();
      expect(find.text('Enter the guest\'s name.'), findsOneWidget);
      expect(api.calls, isNot(contains('createReservation')));

      await tester.enterText(find.byKey(const ValueKey('bk-name')), 'Ann Lee');
      await tester.enterText(find.byKey(const ValueKey('bk-phone')), '313 555 0199');
      await tester.enterText(find.byKey(const ValueKey('bk-party')), '6');
      await tester.enterText(find.byKey(const ValueKey('bk-table')), '12');
      await tester.tap(find.text('Book table'));
      await tester.pumpAndSettle();
      final sent = api.args['createReservation']!.first as Json;
      expect(sent['source'], 'PHONE');
      expect(sent['party_size'], 6);
      expect(sent['phone'], '3135550199');
      expect(sent['table_label'], '12');
      expect(sent['start_at'], '2026-12-23T00:00:00.000Z'); // 7 PM at the restaurant (Detroit), whatever the phone's zone
      expect('${sent['idempotency_key']}', startsWith('staff-'));
      expect(find.text('Booked. No deposit taken (staff booking).'), findsOneWidget);
      expect(find.text('Book table'), findsNothing); // back on the board
    });

    testWidgets('a walk-in is seated now', (tester) async {
      final api = FakeApi(reservationsData: _book())..createdReservation = {'id': 'n', 'status': 'SEATED'};
      await pumpKitchen(tester, const ReservationsBoard(), api: api, size: const Size(420, 1400));
      await tester.tap(find.text('New booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Walk-in'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('bk-time')), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('bk-name')), 'Walk Guest');
      await tester.enterText(find.byKey(const ValueKey('bk-phone')), '3135550100');
      await tester.tap(find.text('Seat walk-in'));
      await tester.pumpAndSettle();
      final sent = api.args['createReservation']!.first as Json;
      expect(sent['source'], 'WALK_IN');
      expect(sent['start_at'], testNow.toUtc().toIso8601String());
      expect(find.text('Walk-in seated.'), findsOneWidget);
    });

    testWidgets('kitchen staff cannot book or see inquiries', (tester) async {
      await pumpKitchen(tester, const ReservationsBoard(), api: FakeApi(reservationsData: _book()), role: 'KITCHEN_STAFF');
      expect(find.text('New booking'), findsNothing);
      expect(find.byTooltip('Event inquiries'), findsNothing);
    });
  });

  testWidgets('event inquiries: list, filter and move on with a note', (tester) async {
    final api = FakeApi(reservationsData: _book())
      ..inquiries = [
        {
          'id': 'q1',
          'reference': 'EV-12345',
          'status': 'NEW',
          'occasion': 'Birthday',
          'venue': 'Private room',
          'date': '2027-01-15',
          'guests': 30,
          'time_of_day': 'Evening',
          'name': 'Mia',
          'email': 'mia@example.com',
          'phone': '3135550111',
          'reach_by': 'PHONE',
          'notes': 'Vegetarian options',
          'staff_notes': [
            {'at': testNow.toIso8601String(), 'by': 'Sam', 'from': 'NEW', 'to': 'NEW', 'note': 'Left a voicemail'},
          ],
          'created_at': testNow.toIso8601String(),
        },
        {'id': 'q2', 'reference': 'EV-22222', 'status': 'BOOKED', 'occasion': 'Gala', 'name': 'Zed', 'created_at': testNow.toIso8601String()},
      ];
    await pumpKitchen(tester, const ReservationsBoard(), api: api, size: const Size(420, 1400));
    await tester.tap(find.byTooltip('Event inquiries'));
    await tester.pumpAndSettle();
    expect(api.args['eventInquiries'], ['s1', 'NEW']);
    expect(find.text('Birthday · Mia'), findsOneWidget);
    expect(find.textContaining('EV-12345 · 2027-01-15 · Evening · 30 guests · Private room'), findsOneWidget);
    expect(find.textContaining('prefers phone'), findsOneWidget);
    expect(find.text('Note: Left a voicemail (Sam)'), findsOneWidget);
    expect(find.text('Gala · Zed'), findsNothing);

    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(find.text('Gala · Zed'), findsOneWidget);
    await tester.tap(find.text('Only this restaurant'));
    await tester.pumpAndSettle();
    expect(api.args['eventInquiries'], [null, null]);

    await tester.tap(find.widgetWithText(TextButton, 'Contacted').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('inq-note')), 'Called, sending menu');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(api.args['updateEventInquiry'], ['q1', 'CONTACTED', 'Called, sending menu']);
  });
}
