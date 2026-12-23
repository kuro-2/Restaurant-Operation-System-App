// Board keeps the screen awake (wakelock_plus behind KeepAwake), and the App studio connection
// editors: OpenTable covers / events and Toast menu filters, saved through op_save_integration.
import 'package:api_contracts/api_contracts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operator_mobile/features/orders.dart';
import 'package:operator_mobile/features/studio/cover_editor.dart';
import 'package:operator_mobile/features/studio/integrations.dart';
import 'package:operator_mobile/kitchen.dart';

import 'support.dart';

void main() {
  setUp(setUpKitchen);

  group('keep the board awake', () {
    test('on by default for floor roles only', () {
      for (final r in ['CURBSIDE_RUNNER', 'KITCHEN_STAFF', 'SHIFT_LEAD']) {
        expect(keepAwakeDefault(r), isTrue, reason: r);
      }
      expect(keepAwakeDefault('STORE_MANAGER'), isFalse);
      expect(keepAwakeDefault('BRAND_HQ_ADMIN'), isFalse);
    });

    testWidgets('kitchen staff: on while the board is open, off when it closes', (tester) async {
      final awake = RecordingKeepAwake();
      await pumpKitchen(tester, const OrdersTab(), api: FakeApi(), role: 'KITCHEN_STAFF', awake: awake);
      expect(awake.on, isTrue);
      await tester.pumpWidget(const SizedBox());
      expect(awake.calls.last, isFalse);
    });

    testWidgets('the toggle turns it off and remembers it on this device', (tester) async {
      final awake = RecordingKeepAwake();
      await pumpKitchen(tester, const OrdersTab(), api: FakeApi(), role: 'KITCHEN_STAFF', awake: awake);
      await tester.tap(find.byTooltip('Let the screen sleep'));
      await tester.pumpAndSettle();
      expect(awake.on, isFalse);
      expect(testPrefs.getBool('op.board.awake'), isFalse);
      await tester.tap(find.byTooltip('Keep the screen on while the board is open'));
      await tester.pumpAndSettle();
      expect(awake.on, isTrue);
    });

    testWidgets('a manager\'s phone sleeps as usual unless they turn it on', (tester) async {
      final awake = RecordingKeepAwake();
      await pumpKitchen(tester, const OrdersTab(), api: FakeApi(), role: 'STORE_MANAGER', awake: awake);
      expect(awake.calls, isEmpty);
      expect(find.byTooltip('Keep the screen on while the board is open'), findsOneWidget);
    });

    testWidgets('a hidden board (another workspace page in front) does not hold the screen', (tester) async {
      final awake = RecordingKeepAwake();
      await pumpKitchen(tester, const TickerMode(enabled: false, child: OrdersTab()), api: FakeApi(), role: 'KITCHEN_STAFF', awake: awake);
      expect(awake.calls, isEmpty);
    });
  });

  group('cover settings validation', () {
    test('good settings pass', () {
      expect(
        coverSettingsErrors({
          'deposit_cents_per_guest': 2500,
          'deposit_min_party': 6,
          'refund_window_hours': 48,
          'cover_rules': [
            {'label': 'NYE', 'cents_per_guest': 5000, 'dates': ['2026-12-31'], 'from': '17:00', 'to': '02:00', 'weekdays': [5, 6]},
          ],
          'events': [
            {'id': 'ev-1', 'title': 'Gala', 'date': '2026-12-31', 'cents_per_guest': 15000, 'capacity': 120},
          ],
        }),
        isEmpty,
      );
    });

    test('each mistake is named', () {
      final e = coverSettingsErrors({
        'deposit_cents_per_guest': '12.3.4',
        'deposit_min_party': 0,
        'refund_window_hours': 9999,
        'cover_rules': [
          {'label': '', 'cents_per_guest': 0, 'dates': ['2026-02-30'], 'from': '25:00'},
        ],
        'events': [
          {'id': 'a', 'title': '', 'date': '31/12/2026', 'cents_per_guest': 200000, 'capacity': -1},
          {'id': 'a', 'title': 'Dup', 'date': '2026-12-31', 'cents_per_guest': 0},
        ],
      });
      expect(e, contains('Deposit per guest must be an amount from \$0 to \$1,000.'));
      expect(e, contains('The deposit starts at a party size from 1 to 50.'));
      expect(e, contains('Free cancellation must be 0 to 720 hours before the table.'));
      expect(e.where((x) => x.startsWith('Cover rule 1')).length, 4); // name, price, date, time
      expect(e.where((x) => x.startsWith('Event 1')).length, 4); // name, date, price, capacity
      expect(e, contains('Event 2 (Dup): needs its own id.'));
    });

    test('menu names: split, de-duplicated, empty removes the key', () {
      expect(splitNames('Dinner, brunch\nDINNER, '), ['Dinner', 'brunch']);
      final m = <String, dynamic>{'menu_exclude': ['x']};
      setNames(m, 'menu_exclude', ' , ');
      expect(m.containsKey('menu_exclude'), isFalse);
      expect(menuFilterErrors({'menu_include': ['a' * 61]}), isNotEmpty);
      expect(menuFilterErrors({'menu_include': ['Dinner'], 'menu_filters': {'s1': {'menu_exclude': ['Bar']}}}), isEmpty);
    });
  });

  group('Connections editors', () {
    Json data() => {
          'connections': [
            {'provider': 'TOAST', 'store_id': null, 'mode': 'SIMULATED', 'status': 'CONNECTED', 'settings': {'restaurant_guid': 'g'}},
            {
              'provider': 'OPENTABLE',
              'store_id': null,
              'mode': 'SIMULATED',
              'status': 'CONNECTED',
              'sync_interval_minutes': 3,
              'settings': {'rid': '1', 'deposit_cents_per_guest': 1000, 'events': <Json>[]},
            },
          ],
          'stores': [
            {'id': 's1', 'name': 'Prime 29'},
          ],
          'runs': const <Json>[],
          'guest360': const <String, dynamic>{},
          'can_edit': true,
          'functions_ready': true,
        };

    Future<FakeApi> open(WidgetTester tester, int card) async {
      final api = FakeApi(integrationsData: data());
      await pumpKitchen(tester, const IntegrationsStudio(), api: api, role: 'BRAND_HQ_ADMIN', size: const Size(900, 6000));
      await tester.tap(find.text('All locations (defaults)').at(card));
      await tester.pumpAndSettle();
      return api;
    }

    Finder field(String label) => find.widgetWithText(TextFormField, label);

    testWidgets('Card payments: restaurant names, no simulated mode, a location only switches', (tester) async {
      final api = await open(tester, 1);
      expect(find.text('Access key'), findsOneWidget);
      expect(find.textContaining('/functions/v1/pcd-pay?action=update'), findsOneWidget);
      await tester.enterText(field('Prime 29'), ' prime-29 ');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      final sent = api.args['saveIntegration:PAYMENTS']![2] as Json;
      expect(sent, {'session_minutes': 15, 'price_check': true, 'restaurants': {'s1': 'prime-29'}});

      await tester.tap(find.text('All locations (defaults)').at(1)); // close it, open the restaurant's own
      await tester.pumpAndSettle();
      await tester.tap(find.text('Prime 29').at(1));
      await tester.pumpAndSettle();
      expect(find.text('Access key'), findsNothing);
    });

    testWidgets('OpenTable: deposit, rule and event are saved as cents', (tester) async {
      final api = await open(tester, 2);
      expect(find.text('Deposit per guest'), findsOneWidget);
      expect(tester.widget<EditableText>(find.descendant(of: field('Deposit per guest'), matching: find.byType(EditableText))).controller.text, '10');
      await tester.enterText(field('Deposit per guest'), '25.50');
      await tester.enterText(field('Deposit from party size'), '6');
      await tester.tap(find.text('Add rule'));
      await tester.pumpAndSettle();
      // a blank rule cannot be saved
      expect(find.textContaining('Cover rule 1: give it a name'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save')).onPressed, isNull);
      await tester.enterText(field('Rule name guests see'), 'Valentine\'s');
      await tester.enterText(field('Price per guest'), '40');
      await tester.enterText(field('Dates (YYYY-MM-DD, comma separated)'), '2027-02-14');
      await tester.tap(find.widgetWithText(FilterChip, 'Sat'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add event'));
      await tester.pumpAndSettle();
      await tester.enterText(field('Event name'), 'NYE Gala');
      await tester.enterText(field('Date (YYYY-MM-DD)'), '2026-12-31');
      await tester.enterText(find.widgetWithText(TextFormField, 'Price per guest').last, '150');
      await tester.enterText(field('Capacity (guests)'), '120');
      await tester.pumpAndSettle();
      expect(find.textContaining('Cover rule 1'), findsNothing);
      final save = find.widgetWithText(FilledButton, 'Save');
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
      await tester.tap(save);
      await tester.pumpAndSettle();
      final sent = api.args['saveIntegration:OPENTABLE']![2] as Json;
      expect(sent['rid'], '1');
      expect(sent['deposit_cents_per_guest'], 2550);
      expect(sent['deposit_min_party'], 6);
      final rule = asJson(asJsonList(sent['cover_rules']).single);
      expect(rule['label'], 'Valentine\'s');
      expect(rule['cents_per_guest'], 4000);
      expect(rule['dates'], ['2027-02-14']);
      expect(rule['weekdays'], [6]);
      final ev = asJson(asJsonList(sent['events']).single);
      expect(ev['title'], 'NYE Gala');
      expect(ev['date'], '2026-12-31');
      expect(ev['cents_per_guest'], 15000);
      expect(ev['capacity'], 120);
      expect('${ev['id']}', startsWith('ev-'));
    });

    testWidgets('OpenTable: a typo in an amount blocks the save', (tester) async {
      await open(tester, 2);
      await tester.enterText(field('Deposit per guest'), '1.2.3');
      await tester.pumpAndSettle();
      expect(find.textContaining('Deposit per guest must be an amount'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save')).onPressed, isNull);
    });

    testWidgets('Toast: menu include / exclude and per-restaurant filters', (tester) async {
      final api = await open(tester, 0);
      await tester.enterText(field('Only menus named'), 'Dinner, Brunch');
      await tester.enterText(field('Leave out menus named'), 'Banquet');
      await tester.tap(find.text('Prime 29: own menu filters'));
      await tester.pumpAndSettle();
      await tester.enterText(field('Prime 29: Leave out menus named'), 'Bar');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save').first);
      await tester.pumpAndSettle();
      final sent = api.args['saveIntegration:TOAST']![2] as Json;
      expect(sent['restaurant_guid'], 'g');
      expect(sent['menu_include'], ['Dinner', 'Brunch']);
      expect(sent['menu_exclude'], ['Banquet']);
      expect(sent['menu_filters'], {'s1': {'menu_exclude': ['Bar']}});
    });
  });
}
