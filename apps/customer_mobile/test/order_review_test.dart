// Ordering fixes from the customer-UX review: pay at the counter offered up front from the store's
// checkout state (customer_boot stores[].state), Call never pretends without a phone number,
// Reorder follows serving hours like adding by hand, and a dish with no serving label reads
// plainly.
import 'package:api_contracts/api_contracts.dart';
import 'package:customer_mobile/pcd/live.dart';
import 'package:customer_mobile/pcd/screens/order.dart' show payAtCounterUpFront;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'order_flow_test.dart' as o;

/// customer_boot says checkout is OFF at this store and pickup can be paid at the counter.
class CounterOffApi extends o.FakeApi {
  @override
  Future<BootData> boot({String? storeId, String? themeEtag}) async {
    final b = await super.boot(storeId: storeId, themeEtag: themeEtag);
    return BootData({
      ...b.raw,
      'stores': [
        for (final s in asJsonList(b.raw['stores'])) {...s, 'state': {...asJson(s['state']), 'checkout_mode': 'OFF', 'pay_at_counter': true}},
      ],
    });
  }

  @override
  Future<Json> placeOrder(Json p) async {
    final r = await super.placeOrder(p);
    final ord = {...r}..remove('checkout');
    orders['${r['id']}'] = {...ord, 'status': 'RECEIVED', 'payment_state': 'PAY_AT_COUNTER'};
    return {...orders['${r['id']}']!};
  }
}

/// A store with a phone number in customer_boot (the restaurant directory).
class PhoneApi extends o.FakeApi {
  @override
  Future<BootData> boot({String? storeId, String? themeEtag}) async {
    final b = await super.boot(storeId: storeId, themeEtag: themeEtag);
    return BootData({
      ...b.raw,
      'stores': [for (final s in asJsonList(b.raw['stores'])) {...s, 'phone': '(248) 737-7463'}],
    });
  }
}

/// A lunch-only dish and a dish that is off with no serving label.
class HoursApi extends o.FakeApi {
  @override
  Future<BootData> boot({String? storeId, String? themeEtag}) async {
    final b = await super.boot(storeId: storeId, themeEtag: themeEtag);
    return BootData({
      ...b.raw,
      'items': [
        ...asJsonList(b.raw['items']),
        {'id': 'i-lunch', 'group_id': 'g1', 'name': 'Lunch Box', 'price_cents': 1800, 'available_now': false, 'available_label': 'Served 11 AM–3 PM'},
        {'id': 'i-off', 'group_id': 'g1', 'name': 'Chef Special', 'price_cents': 3000, 'available_now': false, 'available_label': ''},
      ],
    });
  }

  @override
  Future<Json> order(String orderId, {String? guestToken}) async => {
        'id': orderId,
        'status': 'COMPLETED',
        'store': {'id': o.prime29, 'name': 'Prime29 Steakhouse'},
        'items': [
          {'catalog_item_id': 'i-salad', 'name': 'House Salad', 'quantity': 1, 'selections': []},
          {'catalog_item_id': 'i-lunch', 'name': 'Lunch Box', 'quantity': 1, 'selections': []},
        ],
      };
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    brandStore.preview(null);
  });
  tearDown(() {
    debugUseApi(null);
    brandStore.preview(null);
  });

  void use(o.FakeApi f) {
    o.fake = f;
    debugUseApi(f);
  }

  test('pay at the counter is read from the store state, only when the server says so', () {
    BootData boot(Json state) => BootData({
          'stores': [
            {'id': 's1', 'name': 'S', 'state': state},
          ],
        });
    expect(payAtCounterUpFront(boot({'checkout_mode': 'OFF', 'pay_at_counter': true}), 's1'), isTrue);
    expect(payAtCounterUpFront(boot({'checkout_mode': 'PRODUCTION', 'pay_at_counter': false}), 's1'), isFalse);
    expect(payAtCounterUpFront(boot({}), 's1'), isFalse);
    expect(payAtCounterUpFront(null, 's1'), isFalse);
  });

  testWidgets('checkout off: the counter is offered up front, with no failed Toast attempt first', (t) async {
    use(CounterOffApi());
    await o.openApp(t);
    await o.tapText(t, 'House Salad');
    await o.toCheckout(t);
    expect(find.text('PLACE ORDER · PAY \$14.88 AT THE COUNTER'), findsOneWidget);
    expect(o.payButton(), findsNothing, reason: 'no Toast button when Toast checkout is off');
    await o.tapText(t, 'PLACE ORDER · PAY \$14.88 AT THE COUNTER');
    await o.settle(t);
    expect(o.fake.placed, hasLength(1), reason: 'one call, straight to the counter');
    expect(asJson(o.fake.placed.single['payment'])['method'], 'PAY_AT_COUNTER');
    expect(find.text('You pay at the counter when you pick it up.'), findsOneWidget);
    await o.close(t);
  });

  testWidgets('tracking: no phone number means no pretend call', (t) async {
    use(o.FakeApi());
    await o.openApp(t);
    await o.addFilet(t);
    await o.toCheckout(t);
    await t.tap(o.payButton());
    await o.settle(t);
    await t.tap(find.text('PAY \$62.00'));
    await o.settle(t, 15);
    expect(find.text('Order placed'), findsWidgets);
    expect(find.text('NO PHONE ON FILE'), findsOneWidget);
    expect(find.textContaining('Calling'), findsNothing);
    await o.close(t);
  });

  testWidgets('tracking: the restaurant directory\'s phone is used when the order has none', (t) async {
    use(PhoneApi());
    await o.openApp(t);
    await o.addFilet(t);
    await o.toCheckout(t);
    await t.tap(o.payButton());
    await o.settle(t);
    await t.tap(find.text('PAY \$62.00'));
    await o.settle(t, 15);
    expect(find.text('CALL PRIME29'), findsOneWidget);
    await o.close(t);
  });

  testWidgets('reorder leaves out a dish outside its serving hours, and says so', (t) async {
    use(HoursApi());
    await o.openApp(
      t,
      live: Live(guest: o.guest.guest, orders: [
        {'id': 'old1', 'order_number': 12, 'status': 'COMPLETED', 'summary': '1× House Salad, 1× Lunch Box', 'total_cents': 3000, 'placed_at': DateTime.now().subtract(const Duration(days: 3)).toIso8601String(), 'reorder_items': [
          {'catalog_item_id': 'i-salad', 'quantity': 1, 'selections': []},
          {'catalog_item_id': 'i-lunch', 'quantity': 1, 'selections': []},
        ]},
      ]),
    );
    await o.tapText(t, 'REORDER');
    expect(find.text('Added to your bag. Lunch Box isn\'t available right now.'), findsOneWidget);
    expect(find.text('Lunch Box'), findsNothing, reason: 'not in the bag at checkout');
    await o.close(t);
  });

  testWidgets('a dish that is off with no serving label says it isn\'t served right now', (t) async {
    use(HoursApi());
    await o.openApp(t);
    await o.tapText(t, 'Chef Special');
    expect(find.textContaining('Chef Special isn\'t served right now.'), findsOneWidget);
    expect(find.textContaining('is at other times'), findsNothing);
    await o.close(t);
  });
}
