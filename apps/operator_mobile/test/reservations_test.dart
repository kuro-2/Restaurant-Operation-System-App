import 'package:api_contracts/api_contracts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operator_mobile/features/studio/reservations.dart';

import 'support.dart';

Json _r(String id, String first, int party, String clock, String status, {int deposit = 0, Json? checkout, String? dietary}) => {
      'id': id,
      'first_name': first,
      'last_name': '',
      'party_size': party,
      'local_clock': clock,
      'local_time': 'Tue, Dec 22 · $clock',
      'status': status,
      'source': 'OPENTABLE',
      'deposit_cents': deposit,
      'checkout': checkout,
      'dietary': dietary,
    };

Json _book() => {
      'covers': 10,
      'connection': {'mode': 'SIMULATED'},
      'reservations': [
        _r('a', 'Ava', 4, '17:00', 'CONFIRMED'),
        _r('b', 'Ben', 6, '18:30', 'PENDING_PAYMENT', deposit: 15000, checkout: {'status': 'OPEN', 'amount_cents': 15000}),
        _r('c', 'Cal', 2, '19:00', 'CONFIRMED', deposit: 5000, checkout: {'status': 'PAID', 'amount_cents': 5000, 'paid_at': '2026-12-22T15:00:00Z'}, dietary: 'Shellfish allergy'),
        _r('d', 'Dee', 3, '20:00', 'REQUESTED'),
        _r('e', 'Eve', 2, '20:30', 'FAILED'),
      ],
    };

void main() {
  setUp(setUpKitchen);

  testWidgets('day view: covers, covers by hour, deposits and friendly labels', (tester) async {
    await pumpKitchen(tester, const ReservationsBoard(), api: FakeApi(reservationsData: _book()));
    expect(find.text('10'), findsOneWidget); // covers
    expect(find.text('5 PM · 4'), findsOneWidget);
    expect(find.text('6 PM · 6'), findsOneWidget);
    expect(find.text('Deposit \$150.00 due'), findsOneWidget);
    expect(find.text('Deposit \$50.00 paid'), findsOneWidget);
    expect(find.text('Shellfish allergy'), findsOneWidget);
    expect(find.textContaining('Waiting for OpenTable'), findsOneWidget);
    expect(find.textContaining('Booking failed'), findsOneWidget);
    expect(find.textContaining('REQUESTED'), findsNothing);
  });

  testWidgets('a party with an unpaid deposit cannot be seated', (tester) async {
    final api = FakeApi(reservationsData: _book());
    await pumpKitchen(tester, const ReservationsBoard(), api: api);
    await tester.tap(find.textContaining('Ben'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Deposit not paid yet'), findsOneWidget);
    // PENDING_PAYMENT may only be cancelled (app.rsv_transition_ok): no seat, no table.
    expect(find.widgetWithText(ListTile, 'Seated'), findsNothing);
    expect(find.widgetWithText(ListTile, 'Set table'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'Cancel booking'), findsOneWidget);
    expect(api.calls, isNot(contains('updateReservation')));
  });

  testWidgets('a paid party can be seated', (tester) async {
    final api = FakeApi(reservationsData: _book());
    await pumpKitchen(tester, const ReservationsBoard(), api: api);
    await tester.tap(find.textContaining('Cal'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Seated'));
    await tester.pumpAndSettle();
    expect(api.args['updateReservation'], ['c', {'status': 'SEATED'}]);
  });

  testWidgets('cancelling asks first, with a reason, and warns about a paid deposit', (tester) async {
    final api = FakeApi(reservationsData: _book());
    await pumpKitchen(tester, const ReservationsBoard(), api: api);
    await tester.tap(find.textContaining('Cal'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(ListTile, 'Cancel booking'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Cancel booking'));
    await tester.pumpAndSettle();
    expect(find.textContaining('\$50.00 deposit on Toast'), findsOneWidget);
    await tester.tap(find.text('Keep booking'));
    await tester.pumpAndSettle();
    expect(api.calls, isNot(contains('updateReservation')));

    await tester.tap(find.textContaining('Cal'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(ListTile, 'Cancel booking'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Cancel booking'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Kitchen fire');
    await tester.tap(find.widgetWithText(FilledButton, 'Cancel booking'));
    await tester.pumpAndSettle();
    expect(api.args['updateReservation'], ['c', {'status': 'CANCELLED', 'reason': 'Kitchen fire'}]);
  });

  testWidgets('kitchen staff can read the book but not change it', (tester) async {
    final api = FakeApi(reservationsData: _book());
    await pumpKitchen(tester, const ReservationsBoard(), api: api, role: 'KITCHEN_STAFF');
    expect(find.byIcon(Icons.more_vert), findsNothing);
    await tester.tap(find.textContaining('Ava'));
    await tester.pumpAndSettle();
    expect(find.text('Seated'), findsNothing);
  });
}
