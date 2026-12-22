// The saved order bag (state.dart) and the "which order is live" rule (live.dart).
import 'dart:convert';

import 'package:customer_mobile/pcd/live.dart';
import 'package:customer_mobile/pcd/state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const a = 'store-a', b = 'store-b';

BagLine filet({int qty = 1, String temp = 'o-mr'}) => BagLine(
      itemId: 'i-steak',
      name: 'Filet',
      qty: qty,
      unit: 5000,
      selections: [
        {'group_id': 'm-temp', 'option_id': temp},
      ],
      summary: 'Medium rare',
    );

Future<ProviderContainer> fresh() async {
  final c = ProviderContainer();
  addTearDown(c.dispose);
  await c.read(bagProvider.notifier).ready;
  return c;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('the same item with the same options merges into one line', () async {
    final c = await fresh();
    final n = c.read(bagProvider.notifier);
    n.add(a, filet());
    n.add(a, filet(qty: 2));
    n.add(a, filet(temp: 'o-wd'));
    expect(c.read(bagProvider).lines(a).map((l) => l.qty), [3, 1]);
    expect(c.read(bagProvider).count(a), 4);
    expect(c.read(bagProvider).subtotal(a), 20000);
    n.setQty(a, filet(temp: 'o-wd').key, 0);
    expect(c.read(bagProvider).lines(a), hasLength(1));
  });

  test('each restaurant keeps its own bag; switching resets offers, rewards, time and the order key', () async {
    final c = await fresh();
    final n = c.read(bagProvider.notifier);
    n.setStore(a);
    n.add(a, filet());
    n.setPromo('save5');
    n.setReward('r1');
    n.setUsePoints(true);
    n.setSchedule('2999-01-01T19:00:00Z', 'Tomorrow · 7:00 PM');
    final key = c.read(bagProvider).checkoutKey;
    expect(c.read(bagProvider).promo, 'SAVE5');
    n.setStore(b);
    final s = c.read(bagProvider);
    expect(s.lines(a), hasLength(1), reason: 'the other bag is kept');
    expect(s.lines(b), isEmpty);
    expect(s.promo, isNull);
    expect(s.rewardId, isNull);
    expect(s.usePoints, isFalse);
    expect(s.scheduledFor, isNull);
    expect(s.checkoutKey, isNot(key));
  });

  test('the order key stays the same until the order is settled', () async {
    final c = await fresh();
    final n = c.read(bagProvider.notifier);
    n.setStore(a);
    n.add(a, filet());
    final key = c.read(bagProvider).checkoutKey;
    n.setPending({'order_id': 'o1', 'store_id': a});
    n.setTip(20);
    expect(c.read(bagProvider).checkoutKey, key);
    n.ordered(a);
    final s = c.read(bagProvider);
    expect(s.checkoutKey, isNot(key));
    expect(s.pending, isNull);
    expect(s.lines(a), isEmpty);
  });

  test('the bag is saved on the device and read back after a restart', () async {
    final c1 = await fresh();
    final n = c1.read(bagProvider.notifier);
    n.setStore(a);
    n.add(a, filet(qty: 2));
    n.setPending({'order_id': 'o1', 'store_id': a, 'checkout': {'session_ref': 'cs_1'}});
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    final c2 = await fresh();
    final s = c2.read(bagProvider);
    expect(s.storeId, a);
    expect(s.lines(a).single.qty, 2);
    expect(s.lines(a).single.summary, 'Medium rare');
    expect(s.pending?['order_id'], 'o1');
    expect(s.checkoutKey, c1.read(bagProvider).checkoutKey);
  });

  test('a saved later time that has passed is dropped', () async {
    SharedPreferences.setMockInitialValues({
      'pcdBag': jsonEncode({
        'store_id': a,
        'key': 'k1',
        'scheduled_for': '2020-01-01T19:00:00Z',
        'scheduled_label': 'Today · 7:00 PM',
        'bags': {},
      }),
    });
    final c = await fresh();
    expect(c.read(bagProvider).scheduledFor, isNull);
    expect(c.read(bagProvider).scheduledLabel, isNull);
    expect(c.read(bagProvider).checkoutKey, 'k1');
  });

  test('payload lines carry the item, quantity and options', () {
    expect(filet(qty: 2).toPayload(), {
      'catalog_item_id': 'i-steak',
      'quantity': 2,
      'selections': [
        {'group_id': 'm-temp', 'option_id': 'o-mr'},
      ],
    });
  });

  group('Live.activeOrder', () {
    String ago(Duration d) => DateTime.now().subtract(d).toUtc().toIso8601String();

    test('skips unpaid, finished and stale orders', () {
      final l = Live(orders: [
        {'id': 'unpaid', 'status': 'PENDING_PAYMENT', 'promised_at': ago(Duration.zero)},
        {'id': 'stale', 'status': 'READY', 'promised_at': ago(const Duration(days: 2))},
        {'id': 'done', 'status': 'COMPLETED', 'promised_at': ago(Duration.zero)},
      ]);
      expect(l.activeOrder, isNull);
    });

    test('picks the newest order that is still moving', () {
      final l = Live(orders: [
        {'id': 'now', 'status': 'PREPARING', 'promised_at': ago(const Duration(minutes: -15))},
        {'id': 'older', 'status': 'RECEIVED', 'promised_at': ago(const Duration(hours: 1))},
      ]);
      expect(l.activeOrder?['id'], 'now');
    });
  });
}
