// Payment issues screen (op_payment_issues), its entry points on Home and the Orders bar, the
// dashboard's money rule (C7) and the controls form pre-filled from op_store_controls (C6).
import 'package:api_contracts/api_contracts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operator_mobile/features/home.dart';
import 'package:operator_mobile/features/orders.dart';
import 'package:operator_mobile/features/payments.dart';

import 'support.dart';

Json _issues() => {
      'refunds_to_finish': [
        {
          'id': 'r1',
          'order_number': 101,
          'guest': 'Rachel',
          'amount_cents': 1250,
          'reason': 'ITEM_MISSING',
          'method': 'MANUAL',
          'psp': 'PENDING',
          'toast': 'PENDING',
          'created_at': testNow.toIso8601String(),
          'action': 'Refund \$12.50 in Toast, then mark it done.',
        },
        {
          'id': 'r2',
          'order_number': null,
          'reservation_id': 'res1',
          'guest': 'Ben Ray',
          'amount_cents': 10000,
          'reason': 'BOOKING_FAILED',
          'method': 'TOAST_API',
          'psp': 'PENDING',
          'toast': 'PENDING',
          'note': null,
          'created_at': testNow.toIso8601String(),
          'action': 'Toast is refunding this. Nothing to do yet.',
        },
      ],
      'late_payments': [
        {'session_ref': 's1', 'purpose': 'ORDER', 'order_id': 'o9', 'amount_cents': 3000, 'paid_at': testNow.toIso8601String(), 'session_status': 'EXPIRED', 'refund_id': 'r9'},
      ],
      'amount_mismatches': [
        {'session_ref': 's2', 'order_id': 'o8', 'due_cents': 4000, 'paid_cents': 3500, 'at': testNow.toIso8601String(), 'refund_id': null},
      ],
      'awaiting_payment': 2,
    };

void main() {
  setUp(setUpKitchen);

  test('only issues someone must act on are counted', () {
    expect(paymentIssueCount(null), 0);
    // r1 (manual) + the mismatch with no refund; r2 runs by itself, the late payment is refunded
    expect(paymentIssueCount(_issues()), 2);
    expect(refundRunsByItself({'method': 'TOAST_API', 'psp': 'PENDING', 'note': 'Toast said no'}), isFalse);
    // card payments: the money goes back by itself, but an order that reached Toast is still voided there by hand
    expect(refundRunsByItself({'method': 'PAY_API', 'psp': 'PENDING', 'toast': 'NOT_APPLICABLE'}), isTrue);
    expect(refundRunsByItself({'method': 'PAY_API', 'psp': 'PENDING', 'toast': 'PENDING'}), isFalse);
    expect(refundRunsByItself({'method': 'PAY_API', 'psp': 'SUCCEEDED', 'toast': 'PENDING'}), isFalse);
  });

  group('Payment issues screen', () {
    testWidgets('lists refunds to finish, late payments and wrong amounts', (tester) async {
      await pumpKitchen(tester, const PaymentIssuesScreen(), api: FakeApi(issuesData: _issues()), size: const Size(420, 1400));
      expect(find.text('#101 · Rachel'), findsOneWidget);
      expect(find.text('Booking · Ben Ray'), findsOneWidget);
      expect(find.text('On its way to the card'), findsOneWidget);
      expect(find.text('Done in Toast'), findsOneWidget); // only the manual one
      expect(find.textContaining('OpenTable could not book'), findsOneWidget);
      expect(find.textContaining('Order · \$30.00'), findsOneWidget);
      expect(find.text('Refund queued'), findsOneWidget);
      expect(find.textContaining('asked \$40.00, paid \$35.00'), findsOneWidget);
      expect(find.text('Needs a refund'), findsOneWidget);
      expect(find.textContaining('2 orders are waiting for the guest to pay'), findsOneWidget);
    });

    testWidgets('a card refund that failed is marked as refunded, not done in Toast', (tester) async {
      final d = _issues();
      final r = asJson(asJsonList(d['refunds_to_finish']).first);
      d['refunds_to_finish'] = [{...r, 'method': 'MANUAL', 'provider': 'PAYMENTS'}];
      await pumpKitchen(tester, const PaymentIssuesScreen(), api: FakeApi(issuesData: d), size: const Size(420, 1400));
      expect(find.text('Done in Toast'), findsNothing);
      await tester.tap(find.text('Mark as refunded'));
      await tester.pumpAndSettle();
      expect(find.textContaining('payments team'), findsWidgets);
    });

    testWidgets('"Done in Toast" sends the optional Toast reference', (tester) async {
      final api = FakeApi(issuesData: _issues());
      await pumpKitchen(tester, const PaymentIssuesScreen(), api: api, size: const Size(420, 1400));
      await tester.tap(find.text('Done in Toast'));
      await tester.pumpAndSettle();
      expect(find.text('Refunded \$12.50 in Toast?'), findsOneWidget);
      await tester.tap(find.text('Not yet'));
      await tester.pumpAndSettle();
      expect(api.calls, isNot(contains('markToastRefundDone')));

      await tester.tap(find.text('Done in Toast'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('toast-ref')), ' RF-2231 ');
      await tester.tap(find.widgetWithText(FilledButton, 'Done'));
      await tester.pumpAndSettle();
      expect(api.args['markToastRefundDone'], ['r1', 'RF-2231']);
    });

    testWidgets('without a reference it sends none', (tester) async {
      final api = FakeApi(issuesData: _issues());
      await pumpKitchen(tester, const PaymentIssuesScreen(), api: api, size: const Size(420, 1400));
      await tester.tap(find.text('Done in Toast'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Done'));
      await tester.pumpAndSettle();
      expect(api.args['markToastRefundDone'], ['r1', null]);
    });
  });

  group('Orders bar', () {
    testWidgets('shift leads see the payment issues badge and can open the screen', (tester) async {
      await pumpKitchen(tester, const OrdersTab(), api: FakeApi(issuesData: _issues()));
      expect(find.byTooltip('Payment issues (2)'), findsOneWidget);
      await tester.tap(find.byTooltip('Payment issues (2)'));
      await tester.pumpAndSettle();
      expect(find.text('#101 · Rachel'), findsOneWidget);
    });

    testWidgets('kitchen staff do not (op_payment_issues is shift lead and up)', (tester) async {
      final api = FakeApi(issuesData: _issues());
      await pumpKitchen(tester, const OrdersTab(), api: api, role: 'KITCHEN_STAFF');
      expect(find.byTooltip('Payment issues (2)'), findsNothing);
      expect(find.byTooltip('Payment issues'), findsNothing);
      expect(api.calls, isNot(contains('paymentIssues')));
    });
  });

  group('Home', () {
    Json dash({Object? sales = 12000, Object? avg = 4000, int? issues, int deposits = 0}) => {
          'state': {'accepting': true, 'eta_minutes': 15, 'active_orders': 0},
          'store': {'is_open': true, 'busy_extra_minutes': 0},
          'today': {'orders': 3, 'sales_cents': sales, 'avg_ticket_cents': avg},
          'counts': {'new': 1, 'cooking': 0, 'ready': 0, 'failed_pos': 0},
          'sold_out': const <String>[],
          'top_items': const <Json>[],
          'payment_issues_count': ?issues,
          'deposits_due': deposits,
        };

    testWidgets('money is hidden when the server sends none (below manager)', (tester) async {
      await pumpKitchen(tester, const HomeTab(), api: FakeApi(dashboardData: dash(sales: null, avg: null)), size: const Size(420, 1600));
      expect(find.text('Orders today'.toUpperCase()), findsOneWidget);
      expect(find.text('Sales today'.toUpperCase()), findsNothing);
      expect(find.text('Avg ticket'.toUpperCase()), findsNothing);
      expect(find.text('\$0.00'), findsNothing);
    });

    testWidgets('managers see sales and average ticket', (tester) async {
      await pumpKitchen(tester, const HomeTab(), api: FakeApi(dashboardData: dash()), role: 'STORE_MANAGER', size: const Size(420, 1600));
      expect(find.text('Sales today'.toUpperCase()), findsOneWidget);
      expect(find.text('\$120.00'), findsOneWidget);
      expect(find.text('\$40.00'), findsOneWidget);
    });

    testWidgets('payment issues card uses the dashboard count and opens the screen', (tester) async {
      await pumpKitchen(tester, const HomeTab(), api: FakeApi(dashboardData: dash(issues: 3, deposits: 2), issuesData: _issues()), size: const Size(420, 1600));
      expect(find.text('Payment issues'), findsOneWidget);
      expect(find.textContaining('3 to check'), findsOneWidget);
      expect(find.text('2 deposits due'), findsOneWidget);
      await tester.tap(find.text('Payment issues'));
      await tester.pumpAndSettle();
      expect(find.text('#101 · Rachel'), findsOneWidget);
    });

    testWidgets('without a dashboard count it falls back to op_payment_issues', (tester) async {
      await pumpKitchen(tester, const HomeTab(), api: FakeApi(dashboardData: dash(), issuesData: _issues()), size: const Size(420, 1600));
      expect(find.textContaining('2 to check'), findsOneWidget);
    });

    testWidgets('kitchen staff get no payment card', (tester) async {
      await pumpKitchen(tester, const HomeTab(), api: FakeApi(dashboardData: dash(issues: 3)), role: 'KITCHEN_STAFF', size: const Size(420, 1600));
      expect(find.text('Payment issues'), findsNothing);
    });

    testWidgets('capacity form starts from the saved controls', (tester) async {
      final api = FakeApi(
        dashboardData: dash(),
        controlsData: {'is_open': true, 'busy_extra_minutes': 30, 'max_orders_per_slot': 12, 'max_points_per_slot': 60, 'curbside_only': true, 'accepting': true},
      );
      await pumpKitchen(tester, const HomeTab(), api: api, role: 'STORE_MANAGER', size: const Size(420, 2200));
      expect(find.text('Orders: 12'), findsOneWidget);
      expect(find.text('Kitchen load points: 60'), findsOneWidget);
      expect(find.textContaining('No limit saved yet'), findsNothing);
      expect(tester.widget<SegmentedButton<int>>(find.byType(SegmentedButton<int>)).selected, {30});
      await tester.tap(find.text('Save capacity'));
      await tester.pumpAndSettle();
      expect(api.args['setCapacity'], [12, 60, true]);
    });

    testWidgets('a store with no limit yet starts from the suggested one', (tester) async {
      final api = FakeApi(dashboardData: dash());
      await pumpKitchen(tester, const HomeTab(), api: api, role: 'STORE_MANAGER', size: const Size(420, 2200));
      expect(find.textContaining('No limit saved yet'), findsOneWidget);
      expect(find.text('Orders: 8'), findsOneWidget);
      await tester.tap(find.text('Save capacity'));
      await tester.pumpAndSettle();
      expect(api.args['setCapacity'], [8, 40, false]);
    });

    testWidgets('shift leads get the rush controls but not capacity', (tester) async {
      final api = FakeApi(dashboardData: dash());
      await pumpKitchen(tester, const HomeTab(), api: api, size: const Size(420, 2200));
      expect(find.text('Save capacity'), findsNothing);
      await tester.tap(find.text('+15'));
      await tester.pumpAndSettle();
      expect(api.args['storeControls'], [null, null, 15]);
    });
  });
}
