// Test harness for PCD Kitchen: a fake OperatorApi (no network), a fixed clock, a silent chime
// that counts, and a helper that pumps any screen in the PCD theme for a given role.
import 'package:api_contracts/api_contracts.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operator_mobile/kitchen.dart';
import 'package:operator_mobile/pcd.dart';
import 'package:operator_mobile/state.dart';
import 'package:shared_preferences/shared_preferences.dart';

final testNow = DateTime(2026, 12, 22, 18, 0);

/// Records every call; returns canned data. Any method not overridden throws, so a screen that
/// calls something unexpected fails loudly.
class FakeApi implements OperatorApi {
  FakeApi({this.active = const [], this.menuData, this.reservationsData, this.orderData, this.ticketsData});

  List<Json> active;
  Json? menuData, reservationsData, orderData, ticketsData;
  final calls = <String>[];
  final args = <String, List<Object?>>{};
  Json refundResult = {'refund_scope': 'PARTIAL', 'psp_refund_status': 'PENDING', 'toast_void_refund_status': 'PENDING'};

  void _log(String name, [List<Object?> a = const []]) {
    calls.add(name);
    args[name] = a;
  }

  @override
  Future<Json> dashboard(String storeId) async => {
        'state': {'accepting': true, 'eta_minutes': 15, 'active_orders': active.length},
        'store': {'is_open': true, 'busy_extra_minutes': 0},
        'today': {'orders': 3, 'sales_cents': 12000, 'avg_ticket_cents': 4000},
        'counts': {'new': 1, 'cooking': 0, 'ready': 0, 'failed_pos': 0},
        'sold_out': const <String>[],
        'top_items': const <Json>[],
      };

  @override
  Future<List<Json>> orders(String storeId, {String scope = 'ACTIVE', int limit = 60}) async {
    _log('orders:$scope');
    return scope == 'ACTIVE' ? active : [historyOrder()];
  }

  @override
  Future<Json> order(String orderId) async => orderData ?? {'id': orderId, 'order_number': 1, 'status': 'COMPLETED', 'fulfillment_mode': 'PICKUP', 'total_cents': 5000};

  @override
  Future<Json> advance(String orderId, String toStatus, {String? note}) async {
    _log('advance', [orderId, toStatus]);
    return {};
  }

  @override
  Future<Json> retryPos(String orderId) async {
    _log('retryPos', [orderId]);
    return {};
  }

  @override
  Future<Json> menu(String storeId) async {
    _log('menu');
    return menuData ?? {'menu_source': 'API', 'groups': const <Json>[], 'items': const <Json>[], 'promos': const <Json>[], 'loyalty': const <String, dynamic>{}};
  }

  @override
  Future<Json> setStock(String storeId, String itemId, String status, {int? quantity}) async {
    _log('setStock:$itemId', [status, quantity]);
    return {};
  }

  @override
  Future<Json> tickets(String storeId) async => ticketsData ?? {'tickets': const <Json>[], 'refunds': const <Json>[]};

  @override
  Future<Json> markToastRefundDone(String refundId) async {
    _log('markToastRefundDone', [refundId]);
    return {};
  }

  @override
  Future<Json> refund(String orderId, {required String scope, required String reason, int? amountCents, String? note}) async {
    _log('refund', [scope, reason, amountCents]);
    return refundResult;
  }

  @override
  Future<Json> reservations(String storeId, {DateTime? from, int days = 1}) async => reservationsData ?? {'reservations': const <Json>[], 'connection': const <String, dynamic>{}};

  @override
  Future<Json> updateReservation(String reservationId, Json patch) async {
    _log('updateReservation', [reservationId, patch]);
    return {};
  }

  @override
  Future<List<Json>> customers(String brandId, {String? query}) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('FakeApi: ${invocation.memberName}');
}

Json historyOrder() => order(id: 'h1', number: 90, status: 'COMPLETED');

/// An order row shaped like op_orders.
Json order({
  String id = 'o1',
  int number = 101,
  String status = 'RECEIVED',
  String mode = 'PICKUP',
  String? note,
  DateTime? promised,
  DateTime? placed,
  List<Json>? items,
}) =>
    {
      'id': id,
      'order_number': number,
      'status': status,
      'fulfillment_mode': mode,
      'customer_name': 'Rachel',
      'total_cents': 4250,
      'special_instructions': note,
      'promised_at': (promised ?? testNow.add(const Duration(minutes: 20))).toIso8601String(),
      'placed_at': (placed ?? testNow.subtract(const Duration(minutes: 4))).toIso8601String(),
      'items': items ?? [{'name': 'Wagyu Burger', 'qty': 2, 'summary': 'Medium rare'}],
      'refunded_cents': 0,
    };

class CountingChime implements Chime {
  int newOrders = 0, failures = 0;
  @override
  Future<void> newOrder() async => newOrders++;
  @override
  Future<void> posFailure() async => failures++;
}

class QuietTick extends LiveTick {
  @override
  int build() => 0;
}

StoreContext storeAs(String role, {bool training = false}) => StoreContext(
      membership: {'role': role, 'brand_id': 'b1', 'brand_name': 'PCD', 'display_name': 'Sam'},
      store: {'id': 's1', 'name': 'Prime 29', 'is_training_mode': training},
    );

late SharedPreferences testPrefs;

Future<void> setUpKitchen() async {
  GoogleFonts.config.allowRuntimeFetching = false;
  SharedPreferences.setMockInitialValues({});
  testPrefs = await SharedPreferences.getInstance();
}

List<Override> kitchenOverrides(FakeApi api, String role, {CountingChime? chime}) => [
      prefsProvider.overrideWithValue(testPrefs),
      opApiProvider.overrideWithValue(api),
      storeContextProvider.overrideWithValue(storeAs(role)),
      bootstrapProvider.overrideWith((ref) async => [storeAs(role).membership..['stores'] = [storeAs(role).store]]),
      liveTickProvider.overrideWith(QuietTick.new),
      chimeProvider.overrideWithValue(chime ?? CountingChime()),
      nowProvider.overrideWithValue(() => testNow),
      ageTickProvider.overrideWith((ref) => const Stream<int>.empty()),
    ];

/// Pumps [child] as a full screen in the PCD dark theme.
Future<ProviderContainer> pumpKitchen(WidgetTester tester, Widget child, {required FakeApi api, String role = 'SHIFT_LEAD', Size size = const Size(420, 900), CountingChime? chime}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final scope = ProviderScope(
    overrides: kitchenOverrides(api, role, chime: chime),
    child: MaterialApp(theme: pcdTheme(pcdDark), home: child),
  );
  await tester.pumpWidget(scope);
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
}

/// Lets futures resolve without waiting on endless animations.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  await Future<void>.delayed(Duration.zero);
}
