import 'package:customer_mobile/state/providers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toast_modifier_engine/toast_modifier_engine.dart';

void main() {
  test('cart survives a JSON round trip (persisted bag)', () {
    final cart = CartState(
      lines: [
        CartLine(
          id: 'l1',
          itemId: 'item-1',
          quantity: 2,
          selections: const [Selection(groupId: 'g', optionId: 'o', nested: [Selection(groupId: 'g2', optionId: 'o2')])],
          summary: 'Double',
          unitCents: 899,
          note: 'cut in half',
        ),
      ],
      promoCode: 'PIP10',
      tipPercent: 20,
    );
    final back = CartState.fromJson(cart.toJson());
    expect(back.count, 2);
    expect(back.estimateCents, 1798);
    expect(back.promoCode, 'PIP10');
    expect(back.tipPercent, 20);
    expect(back.lines.single.selections.single.nested.single.optionId, 'o2');
    expect(back.lines.single.toPayload()['special_instructions'], 'cut in half');
  });

  test('changing the bag drops the idempotency key; vehicle does not', () {
    const s = CartState(idempotencyKey: 'k1');
    expect(s.copyWith(tipPercent: 10, newKey: true).idempotencyKey, isNull);
    expect(s.copyWith(vehicle: 'Blue Civic').idempotencyKey, 'k1');
  });
}
