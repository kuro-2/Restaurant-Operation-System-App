import 'package:payment_port/payment_port.dart';
import 'package:test/test.dart';

void main() {
  final adapter = MockPaymentAdapter(clock: () => DateTime(2026, 12, 13));

  test('luhn', () {
    expect(MockPaymentAdapter.luhnValid(MockPaymentAdapter.approveCard), isTrue);
    expect(MockPaymentAdapter.luhnValid(MockPaymentAdapter.declineCard), isTrue);
    expect(MockPaymentAdapter.luhnValid('4242424242424241'), isFalse);
  });

  test('card validation messages', () {
    expect(adapter.validateCard('4242 4242 4242 4242', '12/28', '123'), isNull);
    expect(adapter.validateCard('4242 4242 4242 4241', '12/28', '123'), 'Check the card number.');
    expect(adapter.validateCard('4242424242424242', '11/26', '123'), 'This card has expired.');
    expect(adapter.validateCard('4242424242424242', '13/28', '123'), 'Use MM/YY for the expiry date.');
    expect(adapter.validateCard('4242424242424242', '12/28', '12'), 'Check the security code.');
  });

  test('decline card tokenizes with simulate_decline so the server saga rejects it', () async {
    final m = adapter.addCard(MockPaymentAdapter.declineCard, '12/28', '123');
    final t = await adapter.tokenize(m, amountCents: 1299);
    expect(t.toCheckoutJson()['simulate_decline'], isTrue);
    expect(t.toCheckoutJson()['tender'], 'OTHER');
  });

  test('approved card has no decline flag and is never live', () async {
    final t = await adapter.tokenize(MockPaymentAdapter.visa, amountCents: 999);
    expect(t.toCheckoutJson().containsKey('simulate_decline'), isFalse);
    expect(adapter.isLive, isFalse);
    expect((await adapter.availableMethods()).first.label, 'Visa •• 4242');
  });
}
