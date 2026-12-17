import 'package:customer_mobile/pcd/screens/concierge.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Prima books Sexy Steak after a Red Wings game', () {
    final (reply, card) = primaReply('Where should we go after the Red Wings game?', [], now: DateTime(2026, 12, 18)); // a Friday
    expect(card?['type'], 'book');
    expect(card?['spot'], 'Sexy Steak');
    expect(reply, contains('Sexy Steak'));
  });

  test('Prima sends private events to the inquiry', () {
    final (_, card) = primaReply('We want to host a corporate dinner for 80 people in March', []);
    expect(card?['type'], 'private');
  });

  test('Prima does not repeat the same card twice in a row', () {
    final first = primaReply('Order dinner from Nara', []);
    final msgs = [
      {'who': 'me', 'text': 'Order dinner from Nara'},
      {'who': 'ai', 'text': first.$1, 'card': first.$2},
    ];
    final (_, again) = primaReply('Order dinner from Nara', msgs);
    expect(again, isNull);
  });
}
