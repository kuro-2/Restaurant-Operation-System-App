// Orders read the server's shapes exactly: customer_boot items (available_now, available_label,
// price_is_from), place_order payment_state and the pay-at-the-counter answer, checkout_status
// late_payment / refund / message, and checkout_cancel still_open.
import 'package:api_contracts/api_contracts.dart';
import 'package:customer_mobile/pcd/live.dart';
import 'package:customer_mobile/pcd/screens/order.dart' show paymentStateLine;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'order_flow_test.dart' as o;

class MenuApi extends o.FakeApi {
  @override
  Future<BootData> boot({String? storeId, String? themeEtag}) async {
    final b = await super.boot(storeId: storeId, themeEtag: themeEtag);
    return BootData({
      ...b.raw,
      'items': [
        ...asJsonList(b.raw['items']),
        {'id': 'i-lunch', 'group_id': 'g1', 'name': 'Lunch Box', 'price_cents': 1800, 'available_now': false, 'available_label': 'Served 11 AM–3 PM'},
        {'id': 'i-rib', 'group_id': 'g1', 'name': 'Ribeye', 'price_cents': 6200, 'price_is_from': true, 'pricing_strategy': 'SIZE_PRICE', 'available_now': true, 'available_label': null},
      ],
    });
  }
}

/// A restaurant whose Toast checkout is off: place_order says so, and takes pay-at-the-counter.
class CounterApi extends o.FakeApi {
  @override
  Future<Json> placeOrder(Json p) async {
    final method = '${asJson(p['payment'])['method'] ?? ''}';
    if (method != 'PAY_AT_COUNTER') {
      placed.add(p);
      throw const QsrApiException('Online payment is not set up for this restaurant yet. Choose pay at the counter, or try again later.');
    }
    final r = await super.placeOrder(p);
    final ord = {...r}..remove('checkout');
    orders['${r['id']}'] = {...ord, 'status': 'RECEIVED', 'payment_state': 'PAY_AT_COUNTER'};
    return {...orders['${r['id']}']!};
  }
}

/// Toast's money arrived after the order timed out: the server refunds it and says so.
class LatePayApi extends o.FakeApi {
  static const said = 'Your payment reached us after your order timed out, so we are refunding it in full.';
  @override
  Future<Json> checkoutSimulate(String sessionRef, String outcome) async {
    sessions[sessionRef]!.addAll({'late_payment': {'paid_at': 'now', 'amount_cents': 1488}, 'message': said});
    return super.checkoutSimulate(sessionRef, outcome);
  }
}

/// checkout_cancel on a live page the guest opened: left open, with the server's words.
class StillOpenApi extends o.FakeApi {
  static const said = 'If you already paid on the Toast page, we will finish your order as soon as Toast confirms it.';
  @override
  Future<Json> checkoutCancel(String sessionRef) async => {...await super.checkoutCancel(sessionRef), 'still_open': true, 'message': said};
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

  testWidgets('menu: serving hours are shown, an item outside them is greyed and explained; sized items say "from"', (t) async {
    use(MenuApi());
    await o.openApp(t);
    expect(find.text('from \$62.00'), findsOneWidget);
    expect(find.text('Served 11 AM–3 PM'), findsOneWidget);
    await o.tapText(t, 'Lunch Box');
    expect(find.textContaining('Lunch Box is served 11 AM–3 PM.'), findsOneWidget);
    expect(find.text('ADD ITEMS TO START'), findsOneWidget, reason: 'not added for now');
    await o.close(t);
  });

  testWidgets('Toast checkout off: pickup can be paid at the counter, and the order says so', (t) async {
    use(CounterApi());
    await o.openApp(t);
    await o.tapText(t, 'House Salad');
    await o.toCheckout(t);
    expect(find.textContaining('AT THE COUNTER'), findsNothing, reason: 'never offered before the server says checkout is off');
    await t.tap(o.payButton());
    await o.settle(t);
    expect(find.textContaining('Choose pay at the counter'), findsOneWidget);
    await o.tapText(t, 'PLACE ORDER · PAY \$14.88 AT THE COUNTER');
    await o.settle(t);
    final last = o.fake.placed.last;
    expect(asJson(last['payment'])['method'], 'PAY_AT_COUNTER');
    expect(last['idempotency_key'], o.fake.placed.first['idempotency_key'], reason: 'the refused try created nothing');
    expect(find.text('Order placed'), findsWidgets);
    expect(find.text('You pay at the counter when you pick it up.'), findsOneWidget);
    await o.close(t);
  });

  testWidgets('a late payment is explained as refunded, in the server\'s words', (t) async {
    final f = LatePayApi()..payResult = 'EXPIRED';
    use(f);
    await o.openApp(t);
    await o.tapText(t, 'House Salad');
    await o.toCheckout(t);
    await t.tap(o.payButton());
    await o.settle(t);
    await t.tap(find.text('PAY \$14.88'));
    await o.settle(t);
    expect(find.text(LatePayApi.said), findsOneWidget);
    await o.tapText(t, 'CLOSE');
    expect(find.text('${LatePayApi.said} Your bag is still here.'), findsOneWidget);
    await o.close(t);
  });

  testWidgets('closing an opened Toast page that is still open says what happens next', (t) async {
    final f = StillOpenApi()..checkoutMode = 'PRODUCTION';
    use(f);
    await o.openApp(t);
    await o.tapText(t, 'House Salad');
    await o.toCheckout(t);
    await t.tap(o.payButton());
    await o.settle(t);
    await o.tapText(t, 'Close');
    expect(find.text('CHECKING YOUR PAYMENT'), findsOneWidget);
    expect(find.text(StillOpenApi.said), findsOneWidget);
    expect(o.fake.placed, hasLength(1));
    await o.close(t);
  });

  test('payment_state lines', () {
    expect(paymentLine('PAID'), 'Paid by card.');
    expect(paymentLine('PAY_AT_COUNTER'), contains('at the counter'));
    expect(paymentLine('REFUNDED'), contains('Refunded'));
    expect(paymentLine('NOTHING_DUE'), contains('Nothing to pay'));
    expect(paymentLine('AWAITING_PAYMENT'), contains('Waiting for your payment'));
  });
}

String paymentLine(String s) => paymentStateLine({'payment_state': s});
