// Ordering in the PCD customer app, end to end against a fake backend (nothing touches the
// network): browse, options, the saved bag, promo, points, tips, Toast checkout (paid, declined,
// closed after paying, timed out), a replayed order, live tracking, reorder, a later pickup time
// and a closed restaurant.
import 'dart:async';

import 'package:api_contracts/api_contracts.dart';
import 'package:brand_kit/brand_kit.dart';
import 'package:customer_mobile/pcd/app.dart' show Shell;
import 'package:customer_mobile/pcd/live.dart';
import 'package:customer_mobile/pcd/screens/order.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:toast_modifier_engine/toast_modifier_engine.dart';

const prime29 = 'e0000000-0000-4000-8000-000000000001';

// ---------------------------------------------------------------------------------------------
// Fake backend
// ---------------------------------------------------------------------------------------------

final _menu = <String, dynamic>{
  'groups': [
    {'id': 'g1', 'name': 'Steaks'},
  ],
  'items': [
    {'id': 'i-steak', 'group_id': 'g1', 'name': 'Filet', 'price_cents': 5000, 'modifier_group_ids': ['m-temp', 'm-sauce'], 'allergens': ['Dairy'], 'diet': []},
    {'id': 'i-salad', 'group_id': 'g1', 'name': 'House Salad', 'price_cents': 1200, 'diet': ['vg'], 'allergens': []},
    {'id': 'i-gone', 'group_id': 'g1', 'name': 'Lobster', 'price_cents': 9000, 'stock_status': 'OUT_OF_STOCK'},
  ],
  'modifier_groups': [
    {
      'id': 'm-temp',
      'name': 'Temperature',
      'min': 1,
      'max': 1,
      'options': [
        {'id': 'o-mr', 'name': 'Medium rare', 'price_cents': 0},
        {'id': 'o-wd', 'name': 'Well done', 'price_cents': 0},
      ],
    },
    {
      // Toast sequence pricing: the first sauce is free, each one after is $3
      'id': 'm-sauce',
      'name': 'Sauces',
      'min': 0,
      'max': 2,
      'pricing_strategy': 'SEQUENCE_PRICE',
      'sequence_prices': [0, 300, 300],
      'options': [
        {'id': 'o-bea', 'name': 'Bearnaise', 'price_cents': 300},
        {'id': 'o-pep', 'name': 'Peppercorn', 'price_cents': 300},
        {'id': 'o-chim', 'name': 'Chimichurri', 'price_cents': 300},
      ],
    },
  ],
  'offers': [],
  'loyalty': {},
};

class FakeApi extends Fake implements CustomerApi {
  bool open = true;
  String checkoutMode = 'SIMULATED';

  /// What the simulated Toast page answers for "Pay" (PAID or EXPIRED).
  String payResult = 'PAID';

  /// Live mode: whether Toast has seen the guest pay.
  bool livePaid = false;
  final liveProviders = <String?>{}; // whose payment page the app asked for

  /// The next place_order commits but its answer never reaches the phone.
  bool dropNextAnswer = false;

  final quotes = <Json>[];
  final placed = <Json>[];
  final orders = <String, Json>{};
  final byKey = <String, String>{};
  final sessions = <String, Json>{};
  final watch = StreamController<Json>.broadcast();
  final engine = BootData(_menu).engine;
  int _n = 0;

  @override
  String get brandId => pcdBrandId;
  @override
  User? get currentUser => null;
  @override
  Stream<AuthState> get authChanges => const Stream.empty();

  @override
  Future<BootData> boot({String? storeId, String? themeEtag}) async => BootData({
        ..._menu,
        'stores': [
          {
            'id': prime29,
            'name': 'Prime29 Steakhouse',
            'address': '6545 Orchard Lake Rd',
            'max_future_schedule_days': 7,
            'state': {'accepting': open, 'eta_minutes': 20, if (!open) 'reason': 'Closed now.'},
          },
        ],
      });

  int _unit(Json it) {
    final item = asJsonList(_menu['items']).firstWhere((i) => i['id'] == it['catalog_item_id']);
    final sel = [for (final s in (it['selections'] as List? ?? const [])) Selection.fromJson(asJson(s))];
    return asInt(item['price_cents']) + engine.evaluate([for (final m in (item['modifier_group_ids'] as List? ?? const [])) '$m'], sel).totalCents;
  }

  @override
  Future<Json> quote(Json p) async {
    quotes.add(p);
    final sub = [for (final it in asJsonList(p['items'])) _unit(it) * asInt(it['quantity'])].fold(0, (a, b) => a + b);
    final warnings = <String>[];
    final applied = <Json>[];
    var discount = 0;
    final code = p['promo_code'] as String?;
    if (code == 'SAVE5') {
      discount = 500;
      applied.add({'code': 'SAVE5', 'title': '\$5 off'});
    } else if (code != null) {
      warnings.add('That code is not valid or has expired.');
    }
    final pts = asInt(p['redeem_points']);
    final ptsValue = pts ~/ 10;
    final tip = (sub * asInt(p['tip_percent']) / 100).round();
    final tax = ((sub - discount - ptsValue) * 0.06).round();
    return {
      'ok': true,
      'errors': [if (!open && p['scheduled_for'] == null) 'Closed now.'],
      'warnings': warnings,
      'subtotal_cents': sub,
      'discount_cents': discount + ptsValue,
      'discount_label': code == 'SAVE5' ? 'SAVE5 · \$5 off' : null,
      'points_redeemed': pts,
      'points_discount_cents': ptsValue,
      'tax_cents': tax,
      'tip_cents': tip,
      'delivery_fee_cents': 0,
      'total_cents': sub - discount - ptsValue + tax + tip,
      'applied_offers': applied,
      'earn_points_estimate': 0,
    };
  }

  Json _session(String orderId, int amount) {
    final ref = 'cs_${++_n}';
    return sessions[ref] = {
      'session_ref': ref,
      'status': checkoutMode == 'SIMULATED' ? 'CREATED' : 'OPEN',
      'mode': checkoutMode,
      'provider': checkoutMode == 'SIMULATED' ? 'TOAST_CHECKOUT' : 'PAYMENTS',
      'amount_cents': amount,
      'order_id': orderId,
      if (checkoutMode != 'SIMULATED') 'checkout_url': 'https://pay.test/$ref',
    };
  }

  @override
  Future<Json> placeOrder(Json p) async {
    placed.add(p);
    final key = p['idempotency_key'] as String;
    final existing = byKey[key];
    if (existing != null) return {...orders[existing]!, 'idempotent_replay': true}; // like the server: no checkout on a replay
    final id = 'ord_${++_n}';
    final o = <String, dynamic>{
      'id': id,
      'order_number': 40 + _n,
      'status': 'PENDING_PAYMENT',
      'fulfillment_mode': p['fulfillment_mode'],
      'promised_at': DateTime.now().add(const Duration(minutes: 20)).toUtc().toIso8601String(),
      'placed_at': DateTime.now().toUtc().toIso8601String(),
      'store': {'id': prime29, 'name': 'Prime29 Steakhouse'},
      'items': [for (final it in asJsonList(p['items'])) {'catalog_item_id': it['catalog_item_id'], 'name': 'Item', 'quantity': it['quantity'], 'line_total_cents': _unit(it) * asInt(it['quantity'])}],
      'total_cents': p['expected_total_cents'],
    };
    orders[id] = o;
    byKey[key] = id;
    final cs = _session(id, asInt(p['expected_total_cents']));
    if (dropNextAnswer) {
      dropNextAnswer = false;
      throw const QsrApiException('You\'re offline. Check your connection and try again.');
    }
    return {...o, 'checkout': cs};
  }

  void _finalize(String ref, String status) {
    final cs = sessions[ref]!;
    cs['status'] = status;
    final o = orders[cs['order_id']];
    if (o != null) o['status'] = status == 'PAID' ? 'RECEIVED' : 'CANCELLED';
  }

  Json _status(String ref) {
    final cs = sessions[ref]!;
    final o = orders[cs['order_id']];
    return {...cs, if (o != null) 'order': {'id': o['id'], 'status': o['status'], 'order_number': o['order_number']}};
  }

  @override
  Future<Json> checkoutStatus(String sessionRef) async => _status(sessionRef);

  @override
  Future<Json> checkoutSimulate(String sessionRef, String outcome) async {
    _finalize(sessionRef, outcome == 'PAID' ? payResult : 'FAILED');
    if (outcome != 'PAID') sessions[sessionRef]!['failure_reason'] = 'Your card was declined.';
    return _status(sessionRef);
  }

  @override
  Future<Json> checkoutCancel(String sessionRef) async {
    final cs = sessions[sessionRef]!;
    if (cs['mode'] != 'SIMULATED' && cs['status'] == 'OPEN') return _status(sessionRef); // a live page may still be paid
    _finalize(sessionRef, 'CANCELLED');
    return _status(sessionRef);
  }

  @override
  Future<Json> checkoutLive(String sessionRef, String action, {String? provider}) async {
    liveProviders.add(provider);
    if (action == 'verify' && livePaid && sessions[sessionRef]!['status'] == 'OPEN') _finalize(sessionRef, 'PAID');
    return {};
  }

  @override
  Future<Json> order(String orderId, {String? guestToken}) async =>
      orders[orderId] ??
      {
        'id': orderId,
        'status': 'COMPLETED',
        'store': {'id': prime29, 'name': 'Prime29 Steakhouse'},
        'items': [
          {'catalog_item_id': 'i-steak', 'name': 'Filet', 'quantity': 1, 'selections': [{'group_id': 'm-temp', 'option_id': 'o-mr'}]},
          {'catalog_item_id': 'i-gone', 'name': 'Lobster', 'quantity': 1, 'selections': []},
        ],
      };

  @override
  Stream<Json> watchOrder(String orderId, {String? guestToken}) => watch.stream;

  @override
  Future<Json> pickupSlots(String storeId, {int dayOffset = 0}) async => {
        'asap': open && dayOffset == 0 ? 20 : null,
        'slots': [
          {'starts_at': DateTime.now().add(Duration(days: dayOffset, hours: 3)).toUtc().toIso8601String(), 'label': '7:15 PM', 'full': false},
          {'starts_at': DateTime.now().add(Duration(days: dayOffset, hours: 4)).toUtc().toIso8601String(), 'label': '7:30 PM', 'full': true},
        ],
      };
}

/// The guest's account, fixed for a test.
class TestLive extends LiveStore {
  TestLive(this.start);
  final Live start;
  @override
  Live build() => start;
  @override
  Future<void> refresh({bool quiet = false}) async {}
}

const guest = Live(guest: {'token': 'guest-1', 'name': 'Jordan Lee', 'phone': '2485550100'});

// ---------------------------------------------------------------------------------------------
// Harness
// ---------------------------------------------------------------------------------------------

late FakeApi fake;

void setFeatures(Map<String, dynamic> f) {
  final d = pcdDefaultConfig();
  brandStore.preview({...d, 'features': {...asJson(d['features']), ...f}});
}

Future<void> openApp(WidgetTester t, {Live live = guest, String at = '/order'}) async {
  t.view.physicalSize = const Size(1200, 5200);
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
  final router = GoRouter(initialLocation: at, routes: [
    ShellRoute(
      builder: (c, s, child) => Shell(location: s.uri.path, child: child),
      routes: [
        GoRoute(path: '/home', builder: (_, s) => const ColoredBox(color: Color(0xFF000000), child: Center(child: Text('HOME SCREEN')))),
        GoRoute(path: '/order', builder: (_, s) => OrderScreen(key: ValueKey(s.uri.query), storeId: s.uri.queryParameters['store'], start: s.uri.queryParameters['track'] == '1' ? 'track' : null)),
        GoRoute(path: '/cut', builder: (_, s) => const Center(child: Text('CUT SCREEN'))),
      ],
    ),
  ]);
  await t.pumpWidget(ProviderScope(
    overrides: [liveProvider.overrideWith(() => TestLive(live))],
    child: MaterialApp.router(routerConfig: router),
  ));
  await settle(t);
}

/// Lets futures and short animations finish (the screens have long-running timers, so no pumpAndSettle).
Future<void> settle(WidgetTester t, [int frames = 12]) async {
  for (var i = 0; i < frames; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> tapText(WidgetTester t, String text) async {
  final f = find.text(text);
  await t.ensureVisible(f.last);
  await t.tap(f.last);
  await settle(t);
}

/// Adds a Filet, medium rare.
Future<void> addFilet(WidgetTester t, {List<String> sauces = const []}) async {
  await tapText(t, 'Filet');
  await tapText(t, 'Medium rare');
  for (final s in sauces) {
    await tapText(t, s);
  }
  await t.tap(find.textContaining('ADD ·'));
  await settle(t);
}

Future<void> toCheckout(WidgetTester t) async {
  await t.tap(find.textContaining('VIEW ORDER'));
  await settle(t);
}

Finder payButton() => find.textContaining(RegExp(r'^PAY \$'));

Future<void> close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 1));
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fake = FakeApi();
    debugUseApi(fake);
    brandStore.preview(null);
  });
  tearDown(() {
    debugUseApi(null);
    brandStore.preview(null);
  });

  testWidgets('browse: the menu shows prices, diet marks and sold-out items', (t) async {
    await openApp(t);
    expect(find.text('Filet'), findsOneWidget);
    expect(find.text('\$50.00'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Vegan')), findsWidgets);
    expect(find.text('Sold out'), findsOneWidget);
    await tapText(t, 'Lobster');
    expect(find.text('Lobster is sold out right now.'), findsOneWidget);
    expect(find.text('ADD ITEMS TO START'), findsOneWidget);
    await close(t);
  });

  testWidgets('options: priced like Toast (sequence price) with required and max feedback', (t) async {
    await openApp(t);
    await tapText(t, 'Filet');
    expect(find.text('Choose a temperature'), findsOneWidget);
    expect(find.text('Contains: Dairy'), findsOneWidget);
    await tapText(t, 'Medium rare');
    await tapText(t, 'Bearnaise');
    expect(find.text('ADD · \$50.00'), findsOneWidget); // first sauce free
    await tapText(t, 'Peppercorn');
    expect(find.text('ADD · \$53.00'), findsOneWidget); // second one $3
    await tapText(t, 'Chimichurri');
    expect(find.text('Choose up to 2 sauces.'), findsOneWidget);
    await t.tap(find.text('ADD · \$53.00'));
    await settle(t);
    expect(find.text('VIEW ORDER · 1 ITEM · \$53.00'), findsOneWidget);
    await close(t);
  });

  testWidgets('bag survives a tab switch and an app restart', (t) async {
    await openApp(t);
    await tapText(t, 'House Salad');
    expect(find.text('VIEW ORDER · 1 ITEM · \$12.00'), findsOneWidget);
    await t.tap(find.text('Home'));
    await settle(t);
    expect(find.text('HOME SCREEN'), findsOneWidget);
    await t.tap(find.text('Order'));
    await settle(t);
    expect(find.text('VIEW ORDER · 1 ITEM · \$12.00'), findsOneWidget);
    // restart: a new app reads the bag back from the device
    await close(t);
    await openApp(t);
    expect(find.text('VIEW ORDER · 1 ITEM · \$12.00'), findsOneWidget);
    await close(t);
  });

  testWidgets('tips off: no tip choice and no tip charged', (t) async {
    setFeatures({'tips': false});
    await openApp(t);
    await tapText(t, 'House Salad');
    await toCheckout(t);
    expect(find.text('TIP'), findsNothing);
    expect(find.text('Tip'), findsNothing);
    expect(fake.quotes.last['tip_percent'], 0);
    await close(t);
  });

  testWidgets('tips on: the chosen tip is sent', (t) async {
    await openApp(t);
    await tapText(t, 'House Salad');
    await toCheckout(t);
    expect(fake.quotes.last['tip_percent'], 18);
    await tapText(t, '20%');
    expect(fake.quotes.last['tip_percent'], 20);
    expect(find.text('Tip'), findsOneWidget);
    await close(t);
  });

  testWidgets('promo: a bad code is not shown as applied; a good one is', (t) async {
    await openApp(t);
    await tapText(t, 'House Salad');
    await toCheckout(t);
    await t.enterText(find.byType(TextField).at(0), 'bogus');
    await tapText(t, 'APPLY');
    expect(find.text('That code is not valid or has expired.'), findsOneWidget);
    expect(find.text('APPLY'), findsOneWidget);
    expect(find.text('REMOVE'), findsNothing);
    expect(fake.quotes.last.containsKey('promo_code'), isFalse);
    await t.enterText(find.byType(TextField).at(0), 'save5');
    await tapText(t, 'APPLY');
    expect(find.text('REMOVE'), findsOneWidget);
    expect(find.text('SAVE5 applied.'), findsOneWidget);
    expect(find.text('SAVE5 · \$5 off'), findsOneWidget);
    await close(t);
  });

  testWidgets('points: a member can pay with points', (t) async {
    await openApp(
      t,
      live: const Live(
        userId: 'u1',
        profile: {'first_name': 'Rachel', 'loyalty': {'available': 500}, 'membership': {'status': 'ACTIVE'}},
        program: {'redeem_points_per_dollar': 10},
      ),
    );
    await tapText(t, 'House Salad');
    await toCheckout(t);
    await tapText(t, 'Pay with points (500 = \$50.00)');
    expect(fake.quotes.last['redeem_points'], 500);
    expect(find.text('500 points'), findsOneWidget);
    // only points were used: no empty "Discount −$0.00" row
    expect(find.text('−\$0.00'), findsNothing);
    await close(t);
  });

  testWidgets('checkout paid: the order is tracked live and the bag empties', (t) async {
    await openApp(t);
    await addFilet(t);
    await toCheckout(t);
    await t.tap(payButton());
    await settle(t);
    expect(find.textContaining('Pay by card'), findsOneWidget);
    // the sheet covers the bottom navigation: a stray tap can't close it mid-payment
    await t.tap(find.text('Home'), warnIfMissed: false);
    await settle(t);
    expect(find.textContaining('Pay by card'), findsOneWidget);
    expect(find.text('HOME SCREEN'), findsNothing);
    await t.tap(find.text('PAY \$62.00'));
    await settle(t, 15);
    expect(find.text('Order placed'), findsWidgets);
    expect(find.textContaining('Ready in about'), findsOneWidget);
    fake.watch.add({'status': 'READY'});
    await settle(t);
    expect(find.text('Your order is ready for pickup.'), findsOneWidget);
    await t.tap(find.text('Home'));
    await settle(t);
    await t.tap(find.text('Order'));
    await settle(t);
    expect(find.text('ADD ITEMS TO START'), findsOneWidget);
    expect(fake.placed, hasLength(1));
    await close(t);
  });

  testWidgets('checkout declined: the bag stays and the next try is a new order', (t) async {
    await openApp(t);
    await tapText(t, 'House Salad');
    await toCheckout(t);
    await t.tap(payButton());
    await settle(t);
    await tapText(t, 'CARD DECLINED (TEST)');
    expect(find.textContaining('Payment not completed'), findsOneWidget);
    await tapText(t, 'CLOSE');
    expect(find.text('The payment didn\'t go through, so the order wasn\'t sent. Nothing was charged.'), findsOneWidget);
    expect(find.text('House Salad'), findsOneWidget);
    await t.tap(payButton());
    await settle(t);
    expect(fake.placed, hasLength(2));
    expect(fake.placed[1]['idempotency_key'], isNot(fake.placed[0]['idempotency_key']));
    await tapText(t, 'Cancel');
    expect(find.text('Payment cancelled. Your bag is still here.'), findsOneWidget);
    await close(t);
  });

  testWidgets('checkout timed out: nothing charged, bag kept', (t) async {
    fake.payResult = 'EXPIRED';
    await openApp(t);
    await tapText(t, 'House Salad');
    await toCheckout(t);
    await t.tap(payButton());
    await settle(t);
    await t.tap(find.text('PAY \$14.88'));
    await settle(t);
    expect(find.text('The payment page timed out. Nothing was charged.'), findsOneWidget);
    await tapText(t, 'CLOSE');
    expect(find.text('The payment page timed out. Nothing was charged. Your bag is still here.'), findsOneWidget);
    await close(t);
  });

  testWidgets('closing the sheet after paying still places the order', (t) async {
    fake.checkoutMode = 'PRODUCTION';
    await openApp(t);
    await tapText(t, 'House Salad');
    await toCheckout(t);
    await t.tap(payButton());
    await settle(t);
    expect(find.text('I\'VE PAID'), findsOneWidget);
    fake.livePaid = true; // paid on Toast's page; the webhook hasn't landed yet
    await tapText(t, 'Close');
    await settle(t);
    expect(find.text('Payment cancelled. Your bag is still here.'), findsNothing);
    expect(find.text('Order placed'), findsWidgets);
    expect(fake.placed, hasLength(1));
    expect(fake.liveProviders, {'PAYMENTS'});
    await close(t);
  });

  testWidgets('closing before the payment is confirmed keeps the same order and never asks to pay twice', (t) async {
    fake.checkoutMode = 'PRODUCTION';
    await openApp(t);
    await tapText(t, 'House Salad');
    await toCheckout(t);
    await t.tap(payButton());
    await settle(t);
    await tapText(t, 'Close');
    expect(find.text('Payment cancelled. Your bag is still here.'), findsNothing);
    expect(find.text('CHECKING YOUR PAYMENT'), findsOneWidget);
    await t.tap(payButton()); // Pay is off while Toast is checked
    await settle(t);
    expect(fake.placed, hasLength(1));
    // the guest restarts the app: the open payment is remembered
    await close(t);
    await openApp(t);
    await toCheckout(t);
    expect(find.text('CHECKING YOUR PAYMENT'), findsOneWidget);
    fake.livePaid = true;
    await tapText(t, 'CHECK PAYMENT');
    await settle(t, 15);
    expect(find.text('Order placed'), findsWidgets);
    expect(fake.placed, hasLength(1));
    expect(fake.liveProviders, {'PAYMENTS'});
    await close(t);
  });

  testWidgets('a replayed order with no payment page is never treated as placed', (t) async {
    fake.dropNextAnswer = true;
    await openApp(t);
    await tapText(t, 'House Salad');
    await toCheckout(t);
    await t.tap(payButton());
    await settle(t);
    expect(find.textContaining('You\'re offline'), findsOneWidget);
    await t.tap(payButton());
    await settle(t);
    // the replay came back unpaid with no checkout: the app starts a fresh payment, not "Order placed"
    expect(find.textContaining('Pay by card'), findsOneWidget);
    expect(find.text('Order placed'), findsNothing);
    expect(fake.placed, hasLength(3));
    expect(fake.placed[1]['idempotency_key'], fake.placed[0]['idempotency_key']);
    expect(fake.placed[2]['idempotency_key'], isNot(fake.placed[0]['idempotency_key']));
    await close(t);
  });

  testWidgets('a double tap on Pay places one order', (t) async {
    await openApp(t);
    await tapText(t, 'House Salad');
    await toCheckout(t);
    await t.tap(payButton());
    await t.tap(payButton(), warnIfMissed: false);
    await settle(t);
    expect(fake.placed, hasLength(1));
    await close(t);
  });

  testWidgets('reorder: a past order goes back in the bag; missing dishes are named', (t) async {
    await openApp(
      t,
      live: Live(guest: guest.guest, orders: [
        {
          'id': 'old1',
          'order_number': 12,
          'status': 'COMPLETED',
          'summary': '1× Filet, 1× Lobster',
          'total_cents': 14000,
          'placed_at': DateTime.now().subtract(const Duration(days: 3)).toIso8601String(),
          'reorder_items': [
            {'catalog_item_id': 'i-steak', 'quantity': 1, 'selections': []},
          ],
        },
      ]),
    );
    expect(find.text('ORDER AGAIN'), findsOneWidget);
    await tapText(t, 'REORDER');
    expect(find.text('Added to your bag. Lobster isn\'t available right now.'), findsOneWidget);
    expect(find.textContaining('Checkout'), findsOneWidget);
    expect(find.text('Medium rare'), findsOneWidget);
    await close(t);
  });

  testWidgets('schedule: pick a later pickup time', (t) async {
    await openApp(t);
    await tapText(t, 'Later');
    expect(find.text('7:30 PM · Full'), findsOneWidget);
    await tapText(t, '7:15 PM');
    expect(find.text('Ready Today · 7:15 PM'), findsOneWidget);
    await tapText(t, 'House Salad');
    await toCheckout(t);
    expect(fake.quotes.last['scheduled_for'], isNotNull);
    await close(t);
  });

  testWidgets('closed restaurant: says so, shows the next time and offers order ahead', (t) async {
    fake.open = false;
    await openApp(t);
    expect(find.text('Not taking orders right now'), findsOneWidget);
    expect(find.text('Next pickup: Today · 7:15 PM'), findsOneWidget);
    await tapText(t, 'House Salad');
    expect(find.text('ORDER AHEAD · PICK A TIME'), findsOneWidget);
    await tapText(t, 'ORDER AHEAD · PICK A TIME');
    await tapText(t, '7:15 PM');
    await toCheckout(t);
    expect(find.text('Closed now.'), findsNothing);
    expect(payButton(), findsOneWidget);
    await close(t);
  });

  testWidgets('gift cards: hidden unless the restaurant links its own gift card page', (t) async {
    await openApp(t);
    expect(find.text('Gift Card'), findsNothing);
    await close(t);
    setFeatures({});
    final d = pcdDefaultConfig();
    brandStore.preview({
      ...d,
      'content': {
        ...asJson(d['content']),
        'strings': {...asJson(asJson(d['content'])['strings']), 'gift_card_url': 'https://www.toasttab.com/prime29/giftcards'},
      },
    });
    await openApp(t);
    expect(find.text('Gift Card'), findsOneWidget);
    await tapText(t, 'Gift Card');
    expect(find.text('BUY A GIFT CARD'), findsOneWidget);
    expect(find.textContaining('Gift card sent'), findsNothing);
    await close(t);
  });
}
