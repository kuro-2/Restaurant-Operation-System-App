// Regression tests for the kitchen-UX review: reservation moves the server allows, the store's
// business day and timezone, honest OpenTable wording, the 200-order board, lead refund caps,
// who sees money, and The Cut invitations.
import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operator_mobile/features/orders.dart';
import 'package:operator_mobile/features/studio/members.dart';
import 'package:operator_mobile/features/studio/reservations.dart';
import 'package:operator_mobile/features/studio/studio.dart';
import 'package:operator_mobile/kitchen.dart';
import 'package:share_plus/share_plus.dart';

import 'support.dart';

Json _r(String id, String first, String status, {Json? deposit, Json? eta}) => {
      'id': id,
      'first_name': first,
      'last_name': '',
      'party_size': 2,
      'local_clock': '19:00',
      'local_time': 'Tue, Dec 22 · 19:00',
      'status': status,
      'source': 'APP',
      'deposit': deposit,
      'eta': eta,
    };

Json _bookOf(List<Json> rows, {String mode = 'SANDBOX', String? date, String? zone}) => {
      'covers': 2,
      'connection': {'mode': mode},
      'date': ?date,
      'timezone': ?zone,
      'reservations': rows,
    };

Future<void> _openSheet(WidgetTester tester, FakeApi api, String who, {String role = 'SHIFT_LEAD'}) async {
  await pumpKitchen(tester, const ReservationsBoard(), api: api, role: role, size: const Size(420, 1400));
  await tester.tap(find.textContaining(who));
  await tester.pumpAndSettle();
}

List<String> _sheetTiles(WidgetTester tester) => [
      for (final l in tester.widgetList<ListTile>(find.descendant(of: find.byType(BottomSheet), matching: find.byType(ListTile))))
        if (l.title is Text && l.leading != null) (l.title as Text).data ?? '',
    ];

void main() {
  setUp(setUpKitchen);

  group('reservation moves follow app.rsv_transition_ok', () {
    // The server's allowed pairs (20261222000200 rsv_transition_ok), minus "undo" moves.
    const server = {
      'PENDING_PAYMENT': {'CANCELLED'},
      'REQUESTED': {'CONFIRMED', 'ARRIVED', 'LATE', 'SEATED', 'NO_SHOW', 'CANCELLED'},
      'CONFIRMED': {'ARRIVED', 'LATE', 'SEATED', 'NO_SHOW', 'CANCELLED'},
      'LATE': {'ARRIVED', 'SEATED', 'CONFIRMED', 'NO_SHOW', 'CANCELLED'},
      'ARRIVED': {'SEATED', 'CONFIRMED', 'COMPLETED', 'CANCELLED'},
      'SEATED': {'COMPLETED', 'ARRIVED'},
      'COMPLETED': {'SEATED'},
      'NO_SHOW': {'ARRIVED', 'SEATED', 'CONFIRMED'},
      'FAILED': {'CANCELLED'},
      'CANCELLED': <String>{},
    };

    test('every offered move is one the server accepts', () {
      for (final e in server.entries) {
        expect(reservationMoves[e.key]!.toSet(), e.value, reason: e.key);
        for (final to in reservationActions({'status': e.key})) {
          expect(e.value, contains(to), reason: '${e.key} → $to');
        }
      }
    });

    test('moves the server refuses are never offered', () {
      expect(reservationActions({'status': 'CONFIRMED'}), isNot(contains('COMPLETED')));
      expect(reservationActions({'status': 'REQUESTED'}), isNot(contains('COMPLETED')));
      expect(reservationActions({'status': 'ARRIVED'}), isNot(anyOf(contains('LATE'), contains('NO_SHOW'))));
      expect(reservationActions({'status': 'SEATED'}), ['COMPLETED']); // SEATED → ARRIVED is an undo
      expect(reservationActions({'status': 'PENDING_PAYMENT'}), ['CANCELLED']);
      expect(reservationActions({'status': 'FAILED'}), ['CANCELLED']);
      expect(reservationActions({'status': 'COMPLETED'}), isEmpty);
    });

    testWidgets('a FAILED booking offers only Cancel', (tester) async {
      await _openSheet(tester, FakeApi(reservationsData: _bookOf([_r('f', 'Fio', 'FAILED')])), 'Fio');
      expect(_sheetTiles(tester), ['Cancel booking']);
    });

    testWidgets('a seated table offers Finished, not Running late or No-show', (tester) async {
      await _openSheet(tester, FakeApi(reservationsData: _bookOf([_r('s', 'Sol', 'SEATED')])), 'Sol');
      expect(_sheetTiles(tester), ['Finished', 'Set table']);
    });

    testWidgets('a confirmed booking cannot jump to Finished', (tester) async {
      await _openSheet(tester, FakeApi(reservationsData: _bookOf([_r('c', 'Cyd', 'CONFIRMED')])), 'Cyd');
      expect(_sheetTiles(tester), ['Arrived', 'Running late', 'Seated', 'No-show', 'Set table', 'Cancel booking']);
    });

    testWidgets('a finished booking has nothing more to do', (tester) async {
      await _openSheet(tester, FakeApi(reservationsData: _bookOf([_r('d', 'Dot', 'COMPLETED')])), 'Dot');
      expect(_sheetTiles(tester), isEmpty);
      expect(find.textContaining('Nothing more to do'), findsOneWidget);
    });
  });

  group('deposit blocks seating only where the server does', () {
    test('PENDING_PAYMENT and DUE block; VOID does not', () {
      expect(seatingBlocked({'status': 'PENDING_PAYMENT'}), isTrue);
      expect(seatingBlocked({'status': 'CONFIRMED', 'deposit': {'status': 'DUE', 'amount_cents': 5000}}), isTrue);
      expect(seatingBlocked({'status': 'CONFIRMED', 'deposit': {'status': 'VOID', 'amount_cents': 5000}}), isFalse);
      expect(seatingBlocked({'status': 'REQUESTED', 'deposit_cents': 5000, 'checkout': {'status': 'EXPIRED'}}), isFalse);
      expect(depositBadge({'status': 'CONFIRMED', 'deposit': {'status': 'VOID', 'amount_cents': 5000, 'label': 'Table deposit'}}), ('Table deposit not taken', QsrTone.neutral));
    });

    testWidgets('a booking whose checkout lapsed (VOID) can be seated', (tester) async {
      final api = FakeApi(reservationsData: _bookOf([_r('v', 'Vic', 'CONFIRMED', deposit: {'status': 'VOID', 'amount_cents': 5000})]));
      await _openSheet(tester, api, 'Vic');
      expect(find.textContaining('Deposit not paid yet'), findsNothing);
      expect(tester.widget<ListTile>(find.widgetWithText(ListTile, 'Seated')).enabled, isTrue);
      await tester.tap(find.widgetWithText(ListTile, 'Seated'));
      await tester.pumpAndSettle();
      expect(api.args['updateReservation'], ['v', {'status': 'SEATED'}]);
    });

    testWidgets('a confirmed booking with a DUE deposit shows the table moves disabled', (tester) async {
      await _openSheet(tester, FakeApi(reservationsData: _bookOf([_r('u', 'Uma', 'CONFIRMED', deposit: {'status': 'DUE', 'amount_cents': 5000})])), 'Uma');
      expect(find.textContaining('Deposit not paid yet'), findsOneWidget);
      expect(tester.widget<ListTile>(find.widgetWithText(ListTile, 'Seated')).enabled, isFalse);
      expect(tester.widget<ListTile>(find.widgetWithText(ListTile, 'No-show')).enabled, isTrue);
    });
  });

  group('store business day and timezone', () {
    test('the business day runs 4 AM to 4 AM in the store\'s timezone', () {
      expect(storeBusinessDate('America/Detroit', DateTime.utc(2026, 12, 23, 5, 30)), DateTime(2026, 12, 22)); // 00:30 Dec 23 in Detroit
      expect(storeBusinessDate('America/Detroit', DateTime.utc(2026, 12, 23, 9, 30)), DateTime(2026, 12, 23)); // 04:30
      expect(storeBusinessDate('Asia/Kolkata', DateTime.utc(2026, 12, 22, 20)), DateTime(2026, 12, 22)); // 01:30 Dec 23 in India
    });

    test('a phone booking time is the restaurant\'s clock, not the phone\'s', () {
      Json? at(String zone, DateTime wall) =>
          staffBookingRequest(walkIn: false, name: 'Ann', phone: '3135550199', email: '', party: '2', at: wall, now: DateTime.utc(2026, 1, 1), timezone: zone).payload;
      expect(at('America/Detroit', DateTime(2026, 12, 22, 19))!['start_at'], '2026-12-23T00:00:00.000Z'); // EST
      expect(at('America/Detroit', DateTime(2026, 7, 4, 19))!['start_at'], '2026-07-04T23:00:00.000Z'); // EDT
      expect(at('America/Los_Angeles', DateTime(2026, 12, 22, 19))!['start_at'], '2026-12-23T03:00:00.000Z');
      expect(at('America/Detroit', DateTime(2026, 12, 23, 1, 30))!['start_at'], '2026-12-23T06:30:00.000Z'); // after midnight, same service day
    });

    test('the guest ETA shows in store time', () {
      final eta = {'eta': {'minutes': 15, 'at': '2026-12-23T00:15:00Z'}};
      expect(etaBadge(eta, timezone: 'America/Detroit')!.$1, 'Running 15 min late · ~7:15 PM');
      expect(etaBadge(eta, timezone: 'America/Los_Angeles')!.$1, 'Running 15 min late · ~4:15 PM');
    });

    testWidgets('"Today" asks the server for its business day and anchors the chips on it', (tester) async {
      final api = FakeApi(reservationsData: _bookOf([_r('a', 'Ava', 'CONFIRMED')], date: '2026-12-21', zone: 'America/Detroit'));
      await pumpKitchen(tester, const ReservationsBoard(), api: api);
      expect(api.args['reservations'], [null]); // p_from null: the server picks the day
      // The server said Mon Dec 21 is today (it is still before 4 AM at the store), so "Tomorrow"
      // is Dec 22, whatever the phone's own calendar says.
      await tester.tap(find.text('Tomorrow'));
      await tester.pumpAndSettle();
      expect(api.args['reservations'], [DateTime(2026, 12, 22)]);
      await tester.tap(find.text('Today'));
      await tester.pumpAndSettle();
      expect(api.args['reservations'], [null]);
    });

    testWidgets('a phone booking from the board is sent in the store\'s timezone', (tester) async {
      final api = FakeApi(reservationsData: _bookOf(const [], date: '2026-12-22', zone: 'America/Los_Angeles'));
      await pumpKitchen(tester, const ReservationsBoard(), api: api, size: const Size(420, 1400));
      await tester.tap(find.text('New booking'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Restaurant time (America/Los_Angeles)'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('bk-name')), 'Ann Lee');
      await tester.enterText(find.byKey(const ValueKey('bk-phone')), '313 555 0199');
      await tester.tap(find.text('Book table'));
      await tester.pumpAndSettle();
      expect((api.args['createReservation']!.first as Json)['start_at'], '2026-12-23T03:00:00.000Z'); // 7 PM Pacific
    });
  });

  group('honest OpenTable wording', () {
    test('update message follows sent_to_opentable', () {
      expect(reservationUpdateMessage({'sent_to_opentable': true}, cancelled: false), 'Updated and sent to OpenTable.');
      expect(reservationUpdateMessage({'sent_to_opentable': false}, cancelled: false), 'Updated.');
      expect(reservationUpdateMessage(const {}, cancelled: false), 'Updated.');
      expect(reservationUpdateMessage({'sent_to_opentable': true}, cancelled: true), 'Booking cancelled. OpenTable was told.');
      expect(reservationUpdateMessage({'sent_to_opentable': false}, cancelled: true), 'Booking cancelled.');
    });

    test('sync message: the server\'s sentence, skipped, and queued:false as a failure', () {
      expect(syncResultMessage({'ok': true, 'queued': true, 'message': 'Asked OpenTable for 3 days of bookings.'}).text, 'Asked OpenTable for 3 days of bookings.');
      expect(syncResultMessage({'ok': true, 'skipped': true}).text, contains('OpenTable is off'));
      expect(syncResultMessage({'ok': true, 'skipped': true}).failed, isFalse);
      final down = syncResultMessage({'ok': false, 'queued': false});
      expect(down.failed, isTrue);
      expect(down.text, contains('Nothing was synced'));
      expect(syncResultMessage({'queued': false}).failed, isTrue);
    });

    testWidgets('seating a table that OpenTable was not told about does not claim it was', (tester) async {
      final api = FakeApi(reservationsData: _bookOf([_r('c', 'Cyd', 'CONFIRMED')]))..updateResult = {'sent_to_opentable': false};
      await _openSheet(tester, api, 'Cyd');
      await tester.tap(find.widgetWithText(ListTile, 'Seated'));
      await tester.pumpAndSettle();
      expect(find.text('Updated.'), findsOneWidget);
      expect(find.textContaining('sent to OpenTable'), findsNothing);
    });

    testWidgets('a change the server sent to OpenTable says so', (tester) async {
      final api = FakeApi(reservationsData: _bookOf([_r('c', 'Cyd', 'CONFIRMED')]))..updateResult = {'sent_to_opentable': true};
      await _openSheet(tester, api, 'Cyd');
      await tester.tap(find.widgetWithText(ListTile, 'Seated'));
      await tester.pumpAndSettle();
      expect(find.text('Updated and sent to OpenTable.'), findsOneWidget);
    });

    testWidgets('the sync button shows what the server said', (tester) async {
      final api = FakeApi(reservationsData: _bookOf(const []))..syncResult = {'ok': true, 'skipped': true, 'queued': false, 'message': 'OpenTable is off for Prime 29.'};
      await pumpKitchen(tester, const ReservationsBoard(), api: api);
      await tester.tap(find.byTooltip('Sync with OpenTable'));
      await tester.pumpAndSettle();
      expect(api.calls, contains('syncOpenTable'));
      expect(find.text('OpenTable is off for Prime 29.'), findsOneWidget);
      expect(find.text('Synced with OpenTable.'), findsNothing);
    });

    for (final role in ['CURBSIDE_RUNNER', 'KITCHEN_STAFF']) {
      testWidgets('$role gets no sync button (op_sync_opentable needs a shift lead)', (tester) async {
        await pumpKitchen(tester, const ReservationsBoard(), api: FakeApi(reservationsData: _bookOf(const [])), role: role);
        expect(find.byTooltip('Sync with OpenTable'), findsNothing);
      });
    }

    testWidgets('with OpenTable off, the cancel dialog does not promise OpenTable is told', (tester) async {
      await _openSheet(tester, FakeApi(reservationsData: _bookOf([_r('c', 'Cyd', 'CONFIRMED')], mode: 'OFF')), 'Cyd');
      await tester.ensureVisible(find.widgetWithText(ListTile, 'Cancel booking'));
      await tester.tap(find.widgetWithText(ListTile, 'Cancel booking'));
      await tester.pumpAndSettle();
      expect(find.textContaining('OpenTable is told'), findsNothing);
    });
  });

  group('board: 200 most urgent orders', () {
    testWidgets('asks for the server maximum and says when more are not shown', (tester) async {
      final api = FakeApi(active: [order()])..activeHasMore = true;
      await pumpKitchen(tester, const OrdersTab(), api: api);
      expect(api.args['orders:ACTIVE'], [200]);
      expect(find.textContaining('More orders are open than the board can show'), findsOneWidget);
    });

    testWidgets('no note when everything fits', (tester) async {
      await pumpKitchen(tester, const OrdersTab(), api: FakeApi(active: [order()]));
      expect(find.textContaining('More orders are open'), findsNothing);
    });

    test('older servers: a bare list that fills the limit may have more', () {
      expect((OrderPage.parse(List.generate(200, (i) => {'id': '$i'}), limit: 200)).hasMore, isTrue);
      expect((OrderPage.parse([{'id': 'a'}], limit: 200)).hasMore, isFalse);
      final p = OrderPage.parse({'orders': [{'id': 'a'}], 'has_more': true}, limit: 200);
      expect(p.length, 1);
      expect(p.hasMore, isTrue);
    });
  });

  group('lead refund caps (op_create_refund)', () {
    test('a make-good over 2,000 points needs a manager', () {
      expect(refundRequest(scope: 'MAKE_GOOD_CREDIT', amountText: '', pointsText: '2000', maxCents: 8540, manager: false).amount, 2000);
      expect(refundRequest(scope: 'MAKE_GOOD_CREDIT', amountText: '', pointsText: '2001', maxCents: 8540, manager: false).error, contains('manager'));
      expect(refundRequest(scope: 'MAKE_GOOD_CREDIT', amountText: '', pointsText: '3000', maxCents: 8540, manager: true).amount, 3000);
    });

    test('the \$20 lead limit counts refunds already on the order', () {
      expect(refundRequest(scope: 'PARTIAL', amountText: '5.00', pointsText: '', maxCents: 7040, manager: false, alreadyRefundedCents: 1500).amount, 500);
      expect(refundRequest(scope: 'PARTIAL', amountText: '5.01', pointsText: '', maxCents: 7040, manager: false, alreadyRefundedCents: 1500).error, contains('already refunded'));
      expect(refundRequest(scope: 'PARTIAL', amountText: '50', pointsText: '', maxCents: 7040, manager: true, alreadyRefundedCents: 1500).amount, 5000);
      expect(leadRefundLeft(7040, 1500), 500);
      expect(leadRefundLeft(7040, 2500), 0);
      expect(leadRefundLeft(300, 0), 300);
    });

    testWidgets('a lead\'s dialog starts at what is left of the \$20', (tester) async {
      final o = {'id': 'o1', 'order_number': 7, 'total_cents': 8540};
      await pumpKitchen(
        tester,
        Consumer(builder: (context, ref, _) => Scaffold(body: Center(child: TextButton(onPressed: () => showRefundDialog(context, ref, o, 7040, alreadyRefundedCents: 1500), child: const Text('open'))))),
        api: FakeApi(),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, '5.00'), findsOneWidget);
      await tester.tap(find.text('Points'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('refund-points')), '2500');
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Add points')).onPressed, isNull);
    });
  });

  group('money reaches managers only', () {
    testWidgets('a manager sees the ticket total; a lead does not', (tester) async {
      await pumpKitchen(tester, const OrdersTab(), api: FakeApi(active: [order()]), role: 'STORE_MANAGER');
      expect(find.textContaining('\$42.50'), findsOneWidget);
    });

    for (final role in ['SHIFT_LEAD', 'KITCHEN_STAFF', 'CURBSIDE_RUNNER']) {
      testWidgets('$role sees no order total', (tester) async {
        await pumpKitchen(tester, const OrdersTab(), api: FakeApi(active: [order()]), role: role);
        expect(find.textContaining('\$42.50'), findsNothing);
        expect(find.textContaining('placed'), findsWidgets);
      });
    }

    testWidgets('the order detail hides totals and payments below manager', (tester) async {
      final api = FakeApi(active: [order()])
        ..orderData = {
          'id': 'o1', 'order_number': 101, 'status': 'READY', 'fulfillment_mode': 'PICKUP', 'pos_status': 'SENT',
          'items': [{'name': 'Wagyu Burger', 'quantity': 1, 'line_total_cents': 3800}],
          'subtotal_cents': 3800, 'tax_cents': 228, 'total_cents': 4250,
          'payments': [{'label': 'Visa', 'amount_cents': 4250, 'status': 'CAPTURED'}],
        };
      await pumpKitchen(tester, const OrdersTab(), api: api, role: 'KITCHEN_STAFF');
      await tester.tap(find.text('#101'));
      await tester.pumpAndSettle();
      expect(find.text('Order #101'), findsOneWidget);
      expect(find.text('Total'), findsNothing);
      expect(find.textContaining('Paid: Visa'), findsNothing);
      expect(find.text('\$38.00'), findsNothing);
    });

    testWidgets('a runner still cannot start cooking (runner-only rule)', (tester) async {
      await pumpKitchen(tester, const OrdersTab(), api: FakeApi(active: [order(), order(id: 'p', number: 102, status: 'PREPARING')]), role: 'CURBSIDE_RUNNER', size: const Size(1280, 900));
      expect(find.text('Start cooking'), findsNothing);
      expect(find.text('Mark ready'), findsNothing);
    });
  });

  group('App studio → Members (The Cut by invitation)', () {
    final share = memberShare;
    tearDown(() => memberShare = share);

    testWidgets('managers see Members; shift leads do not', (tester) async {
      await pumpKitchen(tester, const StudioScreen(), api: FakeApi(), role: 'STORE_MANAGER', size: const Size(420, 1600));
      expect(find.text('Members'), findsOneWidget);
    });

    testWidgets('shift leads do not get Members', (tester) async {
      await pumpKitchen(tester, const StudioScreen(), api: FakeApi(), role: 'SHIFT_LEAD', size: const Size(420, 1600));
      expect(find.text('Members'), findsNothing);
    });

    test('invite form check', () {
      expect(memberInviteError(''), 'Enter the guest\'s email.');
      expect(memberInviteError('rachel'), 'That email does not look right.');
      expect(memberInviteError(' rachel@pcd.test '), isNull);
    });

    test('invitation status', () {
      final now = DateTime.utc(2026, 12, 22);
      expect(invitationStatus({'used_at': '2026-12-20T00:00:00Z'}, now).$1, 'Joined');
      expect(invitationStatus({'expires_at': '2026-12-01T00:00:00Z'}, now).$1, 'Expired');
      expect(invitationStatus({'expires_at': '2027-01-21T00:00:00Z'}, now).$1, 'Waiting');
    });

    testWidgets('lists invitations without codes', (tester) async {
      final api = FakeApi()
        ..invitations = [
          {'email': 'rachel@pcd.test', 'name': 'Rachel', 'invited_by': 'Sam', 'created_at': '2026-12-20T18:00:00Z', 'expires_at': '2027-01-19T18:00:00Z', 'used_at': '2026-12-21T18:00:00Z'},
          {'email': 'leo@pcd.test', 'name': null, 'created_at': '2026-12-21T18:00:00Z', 'expires_at': '2027-01-20T18:00:00Z', 'used_at': null},
        ];
      await pumpKitchen(tester, const MembersStudio(), api: api, role: 'STORE_MANAGER');
      expect(api.args['memberInvitations'], ['b1']);
      expect(find.text('Rachel · rachel@pcd.test'), findsOneWidget);
      expect(find.text('Joined'), findsOneWidget);
      expect(find.text('leo@pcd.test'), findsOneWidget);
      expect(find.text('Waiting'), findsOneWidget);
    });

    testWidgets('inviting shows the code once, with Share', (tester) async {
      final shared = <ShareParams>[];
      memberShare = (p) async => shared.add(p);
      final api = FakeApi();
      await pumpKitchen(tester, const MembersStudio(), api: api, role: 'STORE_MANAGER');
      await tester.tap(find.text('INVITE MEMBER'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Get invite code'));
      await tester.pumpAndSettle();
      expect(find.text('Enter the guest\'s email.'), findsOneWidget);
      expect(api.calls, isNot(contains('inviteMember')));

      await tester.enterText(find.byKey(const ValueKey('member-email')), ' Rachel@PCD.test ');
      await tester.enterText(find.byKey(const ValueKey('member-name')), 'Rachel');
      await tester.tap(find.text('Get invite code'));
      await tester.pumpAndSettle();
      expect(api.args['inviteMember'], ['b1', 'rachel@pcd.test', 'Rachel']);
      expect(find.text('K7MPQ3'), findsOneWidget);
      expect(find.textContaining('It isn\'t shown again'), findsOneWidget);
      await tester.tap(find.text('Share'));
      await tester.pumpAndSettle();
      expect(shared.single.text, contains('K7MPQ3'));
      expect(shared.single.text, contains('rachel@pcd.test'));
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('K7MPQ3'), findsNothing);
      expect(api.calls.where((c) => c == 'memberInvitations').length, greaterThanOrEqualTo(2)); // list reloaded
    });
  });
}
