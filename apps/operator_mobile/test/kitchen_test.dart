import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:operator_mobile/features/orders.dart';
import 'package:operator_mobile/kitchen.dart';
import 'package:operator_mobile/main.dart';

import 'support.dart';

void main() {
  group('ticket ageing', () {
    test('due badge goes neutral → gold → chili as the promised time nears and passes', () {
      expect(dueTone(testNow.add(const Duration(minutes: 12)), testNow), QsrTone.neutral);
      expect(dueTone(testNow.add(const Duration(minutes: 4)), testNow), QsrTone.gold);
      expect(dueTone(testNow.subtract(const Duration(minutes: 1)), testNow), QsrTone.chili);
      expect(dueTone(null, testNow), QsrTone.neutral);
    });

    test('age reads in minutes, then hours', () {
      expect(ageLabel(testNow, testNow), 'just in');
      expect(ageLabel(testNow.subtract(const Duration(minutes: 7)), testNow), '7 min');
      expect(ageLabel(testNow.subtract(const Duration(minutes: 65)), testNow), '1 h 05');
    });
  });

  group('allergy flags', () {
    test('named allergens in the note are flagged', () {
      expect(allergyFlags(order(note: 'Severe peanut allergy please')), ['nuts']);
      expect(allergyFlags(order(note: 'Gluten free bun, no dairy')), containsAll(['gluten', 'dairy']));
      expect(allergyFlags(order(note: 'celiac')), ['gluten']);
    });

    test('a vague allergy note still raises the flag', () {
      expect(allergyFlags(order(note: 'Allergic, ask me')), ['allergy']);
    });

    test('toppings and plain requests are not allergies', () {
      expect(allergyFlags(order(note: 'Extra cheese and an egg on top')), isEmpty);
      expect(allergyFlags(order(note: 'No onions')), isEmpty);
      expect(allergyFlags(order()), isEmpty);
    });

    test('item choices count too', () {
      expect(allergyFlags(order(items: [{'name': 'Salad', 'qty': 1, 'summary': 'No nuts (allergy)'}])), ['nuts']);
    });
  });

  group('refunds are honest', () {
    test('only SUCCEEDED + Toast done reads as refunded', () {
      expect(refundStage({'psp': 'SUCCEEDED', 'toast': 'VOIDED_API'}), RefundStage.done);
      expect(refundStage({'psp': 'SUCCEEDED', 'toast': 'MANUAL_POS_DONE'}), RefundStage.done);
      expect(refundStage({'psp': 'SUCCEEDED', 'toast': 'NOT_APPLICABLE'}), RefundStage.done);
      expect(refundStage({'psp': 'PENDING', 'toast': 'PENDING'}), RefundStage.requested);
      expect(refundStage({'psp': 'SUCCEEDED', 'toast': 'PENDING'}), RefundStage.finishInToast);
      expect(refundStage({'psp': 'FAILED', 'toast': 'PENDING'}), RefundStage.failed);
      expect(refundStage({'scope': 'MAKE_GOOD_CREDIT', 'psp': 'NOT_APPLICABLE'}), RefundStage.points);
      expect(refundStageLabel(RefundStage.finishInToast), contains('finish it in Toast'));
    });

    test('the message after a refund follows the row the server returned', () {
      expect(refundDoneMessage({'refund_scope': 'PARTIAL', 'psp_refund_status': 'PENDING', 'toast_void_refund_status': 'PENDING'}), startsWith('Refund requested'));
      expect(refundDoneMessage({'refund_scope': 'FULL', 'psp_refund_status': 'SUCCEEDED', 'toast_void_refund_status': 'PENDING'}), contains('Finish it in Toast'));
      expect(refundDoneMessage({'refund_scope': 'FULL', 'psp_refund_status': 'SUCCEEDED', 'toast_void_refund_status': 'VOIDED_API'}), startsWith('Refunded'));
    });

    test('points credits do not use up the refundable amount', () {
      expect(refundedCents([
        {'scope': 'PARTIAL', 'amount_cents': 500},
        {'scope': 'MAKE_GOOD_CREDIT', 'amount_cents': 300},
      ]), 500);
    });

    test('a points make-good sends whole points, never dollars × 100', () {
      final r = refundRequest(scope: 'MAKE_GOOD_CREDIT', amountText: '85.40', pointsText: '300', maxCents: 8540, manager: true);
      expect(r.amount, 300);
      expect(refundRequest(scope: 'MAKE_GOOD_CREDIT', amountText: '', pointsText: '0', maxCents: 8540, manager: true).error, isNotNull);
      expect(refundRequest(scope: 'MAKE_GOOD_CREDIT', amountText: '', pointsText: '20000', maxCents: 8540, manager: true).error, isNotNull);
    });

    test('shift leads are stopped at \$20 before they press Refund', () {
      expect(refundRequest(scope: 'PARTIAL', amountText: '20.00', pointsText: '', maxCents: 8540, manager: false).amount, 2000);
      expect(refundRequest(scope: 'PARTIAL', amountText: '20.01', pointsText: '', maxCents: 8540, manager: false).error, contains('manager'));
      expect(refundRequest(scope: 'FULL', amountText: '', pointsText: '', maxCents: 8540, manager: false).error, contains('manager'));
      expect(refundRequest(scope: 'FULL', amountText: '', pointsText: '', maxCents: 8540, manager: true).amount, 8540);
      expect(refundRequest(scope: 'PARTIAL', amountText: '90', pointsText: '', maxCents: 8540, manager: true).error, contains('left'));
    });
  });

  group('reservation cover charge', () {
    test('deposit states', () {
      expect(depositState({'deposit_cents': 0}), DepositState.none);
      expect(depositState({'deposit_cents': 10000, 'checkout': {'status': 'OPEN', 'amount_cents': 10000}}), DepositState.waiting);
      expect(depositState({'deposit_cents': 10000, 'checkout': {'status': 'PAID', 'amount_cents': 10000}}), DepositState.paid);
      expect(depositState({'deposit_cents': 10000, 'checkout': {'status': 'EXPIRED'}}), DepositState.failed);
      expect(depositState({'deposit_cents': 10000}), DepositState.waiting);
    });

    test('unpaid deposits block seating; paid or no deposit do not', () {
      expect(seatingBlocked({'deposit_cents': 10000, 'checkout': {'status': 'OPEN'}}), isTrue);
      expect(seatingBlocked({'deposit_cents': 10000, 'checkout': {'status': 'PAID'}}), isFalse);
      expect(seatingBlocked({'deposit_cents': 0}), isFalse);
    });

    test('covers by hour skip cancelled bookings', () {
      expect(coversByHour([
        {'local_clock': '17:00', 'party_size': 4, 'status': 'CONFIRMED'},
        {'local_clock': '17:30', 'party_size': 2, 'status': 'SEATED'},
        {'local_clock': '19:15', 'party_size': 6, 'status': 'CANCELLED'},
        {'local_clock': '12:00', 'party_size': 3, 'status': 'CONFIRMED'},
      ]), [('12 PM', 3), ('5 PM', 6)]);
    });
  });

  test('the board rings once per new order and stays quiet on the first load', () {
    final w = BoardWatcher();
    expect(w.see([order(id: 'a')]).newOrder, isFalse); // already waiting when the app opened
    expect(w.see([order(id: 'a')]).newOrder, isFalse);
    expect(w.see([order(id: 'a'), order(id: 'b')]).newOrder, isTrue);
    expect(w.see([order(id: 'b', status: 'PREPARING')]).newOrder, isFalse);
    expect(w.see([order(id: 'c', status: 'FAILED_POS_HANDOFF')]).posFailure, isTrue);
  });

  test('the look key ignores config versions and Map identity', () {
    final a = lookSignature({'logo': 'x', 'radius': 14}, dark: true);
    final b = lookSignature(Map<String, dynamic>.from({'logo': 'x', 'radius': 14}), dark: true);
    expect(a, b);
    expect(lookSignature({'logo': 'y'}, dark: true), isNot(a));
    expect(lookSignature({'logo': 'x', 'radius': 14}, dark: false), isNot(a));
  });
}
