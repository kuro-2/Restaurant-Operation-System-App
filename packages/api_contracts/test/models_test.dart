import 'dart:typed_data';

import 'package:api_contracts/api_contracts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException, AuthException;

void main() {
  test('BootData parses the customer_boot payload', () {
    final boot = BootData({
      'brand': {'name': "Pip's"},
      'store_id': 's1',
      'stores': [
        {'id': 's1', 'name': 'Main St', 'address': '120 Main St', 'modes': ['PICKUP', 'CURBSIDE'], 'state': {'accepting': true, 'eta_minutes': 14}},
      ],
      'groups': [{'id': 'g1', 'name': 'Burgers'}],
      'items': [
        {'id': 'i1', 'group_id': 'g1', 'name': 'Smash Burger', 'price_cents': 649, 'calories': 540, 'art_key': 'burger',
         'diet': [], 'spice': 0, 'allergens': ['Dairy', 'Gluten'], 'modifier_group_ids': ['m1'], 'stock_status': 'QUANTITY', 'quantity': 3},
      ],
      'modifier_groups': [
        {'id': 'm1', 'name': 'Patty', 'min': 1, 'max': 1, 'options': [{'id': 'o1', 'name': 'Single', 'price_cents': 0, 'is_default': true}]},
      ],
      'offers': [{'id': 'f', 'title': 'Free fries on \$15+', 'kind': 'THRESHOLD_FREE_ITEM', 'min_subtotal_cents': 1500}],
      'loyalty': {'earn_points_per_dollar': 10, 'rewards': [{'id': 'r', 'name': 'Free fries', 'points_cost': 300, 'item_id': 'x'}]},
      'flags': {'group_ordering': true},
    });
    expect(boot.store('s1')!.state.etaMinutes, 14);
    expect(boot.item('i1')!.lowStock, isTrue);
    expect(boot.item('i1')!.fitsAllergies({'dairy'}), isFalse);
    expect(boot.thresholdOffer!.minSubtotalCents, 1500);
    expect(boot.engine.evaluate(['m1'], boot.engine.defaultsFor(['m1'])).isValid, isTrue);
    expect(boot.flag('group_ordering'), isTrue);
    expect(boot.rewards.single.pointsCost, 300);
  });

  test('loyalty tier progress', () {
    final l = LoyaltyInfo.fromJson({'balance': 1620, 'held': 300, 'lifetime': 1620, 'tier': 'GOLD'});
    expect(l.available, 1320);
    expect(l.nextTier.$1, 'VIP');
    expect(l.nextTier.$2, 3380);
  });

  test('errors are made friendly', () {
    expect(QsrApiException.from(const PostgrestException(message: 'PAYMENT_DECLINED: Your card was declined.')).friendly, 'Your card was declined.');
    expect(QsrApiException.from(const PostgrestException(message: 'PRICE_CHANGED: x')).isPriceChanged, isTrue);
    expect(QsrApiException.from(const AuthException('Invalid login credentials')).message, 'That email and password do not match.');
    expect(QsrApiException.from(const PostgrestException(message: 'permission denied', code: '42501')).isForbidden, isTrue);
  });

  test('labels', () {
    expect(statusLabel('PREPARING'), 'Cooking');
    expect(modeLabel('DRIVE_THRU'), 'Drive-thru');
  });

  test('menu photos: type is read from the bytes, blank photo address means no photo', () {
    expect(OperatorApi.imageTypeOf(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0, 0]))?.mime, 'image/jpeg');
    expect(OperatorApi.imageTypeOf(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0]))?.ext, 'png');
    expect(OperatorApi.imageTypeOf(Uint8List.fromList([0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50, 0x56]))?.ext, 'webp');
    expect(OperatorApi.imageTypeOf(Uint8List.fromList('GIF89a......'.codeUnits)), isNull);
    final base = {'id': 'i', 'name': 'Tots', 'price_cents': 100};
    expect(MenuItem.fromJson({...base, 'image_url': '  '}).imageUrl, isNull);
    expect(MenuItem.fromJson({...base, 'image_url': 'https://x.test/a.jpg'}).imageUrl, 'https://x.test/a.jpg');
    expect(MenuItem.fromJson(base).imageUrl, isNull);
  });
}
