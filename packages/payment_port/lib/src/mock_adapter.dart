import 'dart:math';

import 'port.dart';

/// Test-mode adapter. No money moves; the server records a MOCK payment intent.
///
/// Test cards (any future expiry, any 3-digit CVC):
///   4242 4242 4242 4242  → approved
///   4000 0000 0000 0002  → declined at checkout ("Your card was declined")
class MockPaymentAdapter implements PaymentGatewayPort {
  MockPaymentAdapter({DateTime Function()? clock, Random? random})
      : _clock = clock ?? DateTime.now,
        _random = random ?? Random();

  static const approveCard = '4242424242424242';
  static const declineCard = '4000000000000002';

  final DateTime Function() _clock;
  final Random _random;
  final List<PaymentMethod> _added = [];

  static const visa = PaymentMethod(id: 'pm_visa_4242', kind: PaymentMethodKind.card, label: 'Visa •• 4242', last4: '4242', brand: 'Visa');
  static const declining = PaymentMethod(
      id: 'pm_visa_0002', kind: PaymentMethodKind.card, label: 'Visa •• 0002 (test decline)', last4: '0002', brand: 'Visa');
  static const applePay = PaymentMethod(id: 'pm_apple_pay', kind: PaymentMethodKind.applePay, label: 'Apple Pay (test)');
  static const googlePay = PaymentMethod(id: 'pm_google_pay', kind: PaymentMethodKind.googlePay, label: 'Google Pay (test)');

  @override
  String get providerName => 'Test payments';

  @override
  bool get isLive => false;

  @override
  Future<List<PaymentMethod>> availableMethods() async => [visa, applePay, googlePay, declining, ..._added];

  PaymentMethod addCard(String number, String expiry, String cvc) {
    final err = validateCard(number, expiry, cvc);
    if (err != null) throw PaymentException(err, code: 'INVALID_CARD');
    final digits = number.replaceAll(RegExp(r'\D'), '');
    final m = PaymentMethod(
      id: 'pm_card_${digits.substring(digits.length - 4)}_${_added.length}',
      kind: PaymentMethodKind.card,
      label: '${_brandOf(digits)} •• ${digits.substring(digits.length - 4)}',
      last4: digits.substring(digits.length - 4),
      brand: _brandOf(digits),
    );
    _added.add(m);
    return m;
  }

  @override
  Future<PaymentToken> tokenize(PaymentMethod method, {required int amountCents}) async {
    if (amountCents < 0) throw const PaymentException('Amount cannot be negative.', code: 'INVALID_AMOUNT');
    await Future<void>.delayed(const Duration(milliseconds: 250)); // feels like a real sheet
    final token = 'tok_test_${_clock().millisecondsSinceEpoch}_${_random.nextInt(0x7fffffff).toRadixString(16)}';
    return PaymentToken(token: token, method: method, simulateDecline: method.last4 == '0002');
  }

  @override
  String? validateCard(String number, String expiryMmYy, String cvc) {
    final digits = number.replaceAll(RegExp(r'\D'), '');
    if (digits.length < 13 || digits.length > 19 || !luhnValid(digits)) return 'Check the card number.';
    final m = RegExp(r'^(\d{2})\s*/\s*(\d{2})$').firstMatch(expiryMmYy.trim());
    if (m == null) return 'Use MM/YY for the expiry date.';
    final month = int.parse(m.group(1)!);
    final year = 2000 + int.parse(m.group(2)!);
    if (month < 1 || month > 12) return 'Use MM/YY for the expiry date.';
    final now = _clock();
    if (year < now.year || (year == now.year && month < now.month)) return 'This card has expired.';
    if (!RegExp(r'^\d{3,4}$').hasMatch(cvc.trim())) return 'Check the security code.';
    return null;
  }

  static bool luhnValid(String digits) {
    var sum = 0;
    var alt = false;
    for (var i = digits.length - 1; i >= 0; i--) {
      var n = int.parse(digits[i]);
      if (alt) {
        n *= 2;
        if (n > 9) n -= 9;
      }
      sum += n;
      alt = !alt;
    }
    return sum % 10 == 0;
  }

  static String _brandOf(String d) => d.startsWith('4')
      ? 'Visa'
      : RegExp(r'^5[1-5]').hasMatch(d)
          ? 'Mastercard'
          : RegExp(r'^3[47]').hasMatch(d)
              ? 'Amex'
              : 'Card';
}
