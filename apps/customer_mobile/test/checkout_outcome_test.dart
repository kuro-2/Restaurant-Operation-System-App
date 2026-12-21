// How the app reads Toast's answer: only PAID is paid, only a clear "no" frees the guest to pay
// again; anything else means "still checking" (they may have paid on Toast's page).
import 'package:customer_mobile/pcd/checkout.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('paid, not paid and unsure', () {
    expect(payOutcome({'status': 'PAID'}), PayOutcome.paid);
    for (final s in ['FAILED', 'CANCELLED', 'EXPIRED']) {
      expect(payOutcome({'status': s}), PayOutcome.notPaid, reason: s);
    }
    for (final s in ['OPEN', 'CREATED', null]) {
      expect(payOutcome({'status': s}), PayOutcome.unsure, reason: '$s');
    }
    expect(payOutcome(null), PayOutcome.unsure, reason: 'the sheet went away without an answer');
  });

  test('test checkouts are allowed in debug and test builds', () {
    expect(testCheckoutAllowed, isTrue);
  });
}
