import 'package:api_contracts/api_contracts.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operator_mobile/features/customers.dart';
import 'package:operator_mobile/features/menu.dart';
import 'package:operator_mobile/features/orders.dart';

import 'support.dart';

Json _menu() => {
      'menu_source': 'API',
      'groups': [{'id': 'g', 'name': 'Mains'}],
      'items': [
        {'id': 'i1', 'name': 'Wagyu Burger', 'group_id': 'g', 'stock_status': 'OUT_OF_STOCK', 'price_cents': 2400, 'base_price_cents': 2400},
        {'id': 'i2', 'name': 'Truffle Fries', 'group_id': 'g', 'stock_status': 'OUT_OF_STOCK', 'price_cents': 900, 'base_price_cents': 900},
        {'id': 'i3', 'name': 'Caesar', 'group_id': 'g', 'stock_status': 'IN_STOCK', 'price_cents': 1200, 'base_price_cents': 1200},
      ],
      'promos': const <Json>[],
      'loyalty': const <String, dynamic>{},
    };

/// A refundable $85.40 order the way get_order returns it.
Json _order({List<Json> refunds = const []}) => {
      'id': 'o1',
      'order_number': 77,
      'status': 'COMPLETED',
      'fulfillment_mode': 'PICKUP',
      'total_cents': 8540,
      'items': const <Json>[],
      'events': const <Json>[],
      'payments': const <Json>[],
      'refunds': refunds,
    };

void main() {
  setUp(setUpKitchen);

  group('86 / stock', () {
    testWidgets('kitchen staff see stock but cannot 86 (the server needs a shift lead)', (tester) async {
      await pumpKitchen(tester, const MenuTab(), api: FakeApi(menuData: _menu()), role: 'KITCHEN_STAFF');
      expect(find.text('All back in stock'), findsNothing);
      await tester.tap(find.text('Wagyu Burger'));
      await tester.pumpAndSettle();
      expect(find.text('Save stock'), findsNothing);
      expect(find.text('Need to 86 this or put it back? Ask your shift lead.'), findsOneWidget);
    });

    testWidgets('a shift lead 86s an item from its sheet', (tester) async {
      final api = FakeApi(menuData: _menu());
      await pumpKitchen(tester, const MenuTab(), api: api);
      await tester.tap(find.text('Caesar'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('86 it'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save stock'));
      await tester.pumpAndSettle();
      expect(api.args['setStock:i3'], ['OUT_OF_STOCK', null]);
    });

    testWidgets('one tap at open puts every 86\'d item back', (tester) async {
      final api = FakeApi(menuData: _menu());
      await pumpKitchen(tester, const MenuTab(), api: api);
      expect(find.text('2 items are 86\'d right now.'), findsOneWidget);
      await tester.tap(find.text('All back in stock'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Wagyu Burger, Truffle Fries'), findsOneWidget);
      await tester.tap(find.text('Back in stock'));
      await tester.pumpAndSettle();
      expect(api.args['setStock:i1'], ['IN_STOCK', null]);
      expect(api.args['setStock:i2'], ['IN_STOCK', null]);
      expect(api.calls.where((c) => c.startsWith('setStock')).length, 2); // Caesar untouched
    });
  });

  group('refunds', () {
    Future<void> openRefund(WidgetTester tester, FakeApi api, String role) async {
      await pumpKitchen(
        tester,
        Consumer(builder: (context, ref, _) => Scaffold(body: Center(child: TextButton(onPressed: () => showRefundDialog(context, ref, _order(), 8540), child: const Text('open'))))),
        api: api,
        role: role,
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('points make-good sends 300 points, not \$85.40 × 100', (tester) async {
      final api = FakeApi();
      await openRefund(tester, api, 'STORE_MANAGER');
      await tester.tap(find.text('Points'));
      await tester.pumpAndSettle();
      expect(find.text('Points to add'), findsOneWidget);
      await tester.tap(find.text('Add points'));
      await tester.pumpAndSettle();
      expect(api.args['refund'], ['MAKE_GOOD_CREDIT', 'ITEM_MISSING', 300]);
    });

    testWidgets('a shift lead sees the \$20 limit before pressing the button', (tester) async {
      final api = FakeApi();
      await openRefund(tester, api, 'SHIFT_LEAD');
      expect(find.widgetWithText(TextField, '20.00'), findsOneWidget); // starts at the lead's limit
      await tester.enterText(find.byKey(const ValueKey('refund-amount')), '45');
      await tester.pumpAndSettle();
      expect(find.textContaining('Ask a manager'), findsOneWidget);
      final button = tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Request refund'));
      expect(button.onPressed, isNull);
    });

    testWidgets('after a refund staff are told it is requested, not done', (tester) async {
      final api = FakeApi();
      await openRefund(tester, api, 'STORE_MANAGER');
      await tester.tap(find.text('Request refund'));
      await tester.pumpAndSettle();
      expect(api.args['refund'], ['PARTIAL', 'ITEM_MISSING', 8540]);
      expect(find.textContaining('Refund requested'), findsOneWidget);
      expect(find.textContaining('Refund recorded'), findsNothing);
    });

    testWidgets('the refunds list says where each refund is, and leads can finish Toast ones', (tester) async {
      final api = FakeApi(ticketsData: {
        'tickets': const <Json>[],
        'refunds': [
          {'id': 'r1', 'order_number': 77, 'amount_cents': 1500, 'scope': 'PARTIAL', 'reason': 'ITEM_MISSING', 'psp': 'SUCCEEDED', 'toast': 'PENDING'},
          {'id': 'r2', 'order_number': 78, 'amount_cents': 900, 'scope': 'PARTIAL', 'reason': 'FOOD_QUALITY', 'psp': 'PENDING', 'toast': 'PENDING'},
          {'id': 'r3', 'order_number': 79, 'amount_cents': 300, 'scope': 'MAKE_GOOD_CREDIT', 'reason': 'LATE_DELIVERY', 'psp': 'NOT_APPLICABLE', 'toast': 'NOT_APPLICABLE'},
        ],
      });
      await pumpKitchen(tester, const CustomersTab(), api: api);
      await tester.tap(find.text('Refunds'));
      await tester.pumpAndSettle();
      expect(find.textContaining('finish it in Toast'), findsOneWidget);
      expect(find.textContaining('waiting on Toast'), findsOneWidget);
      expect(find.textContaining('300 pts'), findsOneWidget);
      expect(find.textContaining('· Refunded'), findsNothing);
      await tester.tap(find.text('Done in Toast'));
      await tester.pumpAndSettle();
      expect(api.args['markToastRefundDone'], ['r1', null]);
    });

    testWidgets('kitchen staff do not get the guests tools at all', (tester) async {
      await pumpKitchen(tester, const CustomersTab(), api: FakeApi(), role: 'KITCHEN_STAFF');
      expect(find.text('Shift leads and managers only'), findsOneWidget);
    });
  });
}
