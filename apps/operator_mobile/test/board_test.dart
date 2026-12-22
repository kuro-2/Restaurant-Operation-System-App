import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operator_mobile/features/orders.dart';
import 'package:operator_mobile/kitchen.dart';
import 'package:operator_mobile/main.dart';
import 'package:operator_mobile/pcd.dart';
import 'package:operator_mobile/state.dart';

import 'support.dart';

void main() {
  setUp(setUpKitchen);

  group('board actions by role', () {
    final board = [
      order(id: 'n', number: 101),
      order(id: 'r', number: 102, status: 'READY'),
      order(id: 'f', number: 103, status: 'FAILED_POS_HANDOFF'),
    ];

    testWidgets('kitchen staff cook, but are told to ask a lead about a rescue', (tester) async {
      final api = FakeApi(active: board);
      await pumpKitchen(tester, const OrdersTab(), api: api, role: 'KITCHEN_STAFF', size: const Size(1280, 900));
      expect(find.text('Start cooking'), findsOneWidget);
      expect(find.text('Picked up'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      expect(find.byTooltip('More rescue options'), findsNothing);
      expect(find.text('Ask your shift lead to rescue this order.'), findsOneWidget);
      await tester.tap(find.text('Start cooking'));
      await tester.pumpAndSettle();
      expect(api.args['advance'], ['n', 'PREPARING']);
    });

    testWidgets('a curbside runner only hands orders over', (tester) async {
      await pumpKitchen(tester, const OrdersTab(), api: FakeApi(active: board), role: 'CURBSIDE_RUNNER', size: const Size(1280, 900));
      expect(find.text('Start cooking'), findsNothing);
      expect(find.text('Picked up'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
    });

    for (final role in ['SHIFT_LEAD', 'STORE_MANAGER', 'BRAND_HQ_ADMIN']) {
      testWidgets('$role can rescue a POS failure', (tester) async {
        final api = FakeApi(active: board);
        await pumpKitchen(tester, const OrdersTab(), api: api, role: role, size: const Size(1280, 900));
        expect(find.text('Retry'), findsOneWidget);
        expect(find.byTooltip('More rescue options'), findsOneWidget);
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(api.calls, contains('retryPos'));
      });
    }
  });

  testWidgets('History is one tap away on a wide tablet', (tester) async {
    await pumpKitchen(tester, const OrdersTab(), api: FakeApi(active: [order()]), size: const Size(1280, 900));
    expect(find.byType(TabBar), findsNothing); // four columns, no tabs
    await tester.tap(find.byTooltip('Order history'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Order history'), findsOneWidget);
    expect(find.text('#90'), findsOneWidget);
  });

  testWidgets('phones keep the History tab', (tester) async {
    await pumpKitchen(tester, const OrdersTab(), api: FakeApi(active: [order()]));
    expect(find.byTooltip('Order history'), findsNothing);
    expect(find.text('History'), findsOneWidget);
    expect(find.text('New (1)'), findsOneWidget);
  });

  testWidgets('tablet tickets have bump-bar sized buttons', (tester) async {
    await pumpKitchen(tester, const OrdersTab(), api: FakeApi(active: [order()]), role: 'KITCHEN_STAFF', size: const Size(1280, 900));
    final size = tester.getSize(find.widgetWithText(FilledButton, 'Start cooking'));
    expect(size.height, greaterThanOrEqualTo(64));
  });

  testWidgets('allergies sit at the top of the ticket in red', (tester) async {
    await pumpKitchen(tester, const OrdersTab(), api: FakeApi(active: [order(note: 'Peanut allergy, please be careful')]));
    expect(find.text('ALLERGY · NUTS'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('allergy: nuts')), findsOneWidget);
  });

  testWidgets('ticket timers turn red once the order is late', (tester) async {
    await pumpKitchen(
      tester,
      const OrdersTab(),
      api: FakeApi(active: [order(promised: testNow.subtract(const Duration(minutes: 3)), placed: testNow.subtract(const Duration(minutes: 25)))]),
    );
    expect(find.textContaining('Late · due'), findsOneWidget);
    expect(find.text('25 min'), findsOneWidget);
  });

  testWidgets('a new order chimes once; the mute switch silences it', (tester) async {
    final chime = CountingChime();
    final api = FakeApi(active: [order(id: 'a')]);
    final c = await pumpKitchen(tester, const Workspace(), api: api, role: 'KITCHEN_STAFF', chime: chime);
    expect(chime.newOrders, 0); // orders already waiting at start-up do not ring

    api.active = [order(id: 'a'), order(id: 'b', number: 102)];
    c.invalidate(activeOrdersProvider);
    await tester.pumpAndSettle();
    expect(chime.newOrders, 1);

    c.read(chimeMutedProvider.notifier).toggle();
    api.active = [...api.active, order(id: 'c', number: 103)];
    c.invalidate(activeOrdersProvider);
    await tester.pumpAndSettle();
    expect(chime.newOrders, 1);
    expect(testPrefs.getBool('op.chime.muted'), isTrue);
  });

  testWidgets('a runner ranks with kitchen staff, so gets the Menu tab', (tester) async {
    await pumpKitchen(tester, const Workspace(), api: FakeApi(), role: 'CURBSIDE_RUNNER');
    expect(find.bySemanticsLabel('Menu'), findsOneWidget);
    expect(find.bySemanticsLabel('Orders'), findsOneWidget);
  });

  testWidgets('a franchise owner signs in to the full workspace, not an empty screen', (tester) async {
    await pumpKitchen(tester, const Workspace(), api: FakeApi(), role: 'FRANCHISE_OWNER');
    for (final tab in ['Home', 'Orders', 'Menu', 'Guests', 'More']) {
      expect(find.bySemanticsLabel(tab), findsOneWidget, reason: tab);
    }
  });

  testWidgets('a full app rebuild (branding publish) keeps the tablet on Orders', (tester) async {
    final api = FakeApi(active: [order()]);
    final overrides = kitchenOverrides(api, 'KITCHEN_STAFF');
    Widget app(int look) => ProviderScope(
          overrides: overrides,
          child: MaterialApp(key: ValueKey(look), theme: pcdTheme(pcdDark), home: const Workspace()),
        );
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(1));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Orders'));
    await tester.pumpAndSettle();
    expect(find.text('Start cooking'), findsOneWidget);
    await tester.pumpWidget(app(2)); // new MaterialApp: the old code lost the tab here
    await tester.pumpAndSettle();
    expect(find.text('Start cooking'), findsOneWidget);
  });
}
