import 'package:concierge_engine/concierge_engine.dart';
import 'package:flutter_test/flutter_test.dart';

// The concierge screen runs the shared engine over the PCD guide (plus the brand's edits from
// App studio). These are the app-level scenarios; the engine has its own tests.
void main() {
  final prima = Concierge(KnowledgeBase.fromJson(pcdDefaultKnowledge));
  final ctx = ConciergeContext(now: DateTime(2026, 12, 18, 15), firstName: 'Rachel'); // a Friday afternoon

  test('Prima books Sexy Steak after a Red Wings game', () {
    final r = prima.reply('Where should we go after the Red Wings game?', const ConvState(), ctx);
    expect(r.card?['type'], anyOf('book', 'plan'));
    expect(r.text, contains('Sexy Steak'));
  });

  test('Prima sends private events to the inquiry', () {
    final r = prima.reply('We want to host a corporate dinner for 80 people in March', const ConvState(), ctx);
    expect(r.card?['type'], 'private');
  });

  test('Prima does not repeat the same card twice in a row', () {
    final first = prima.reply('Order dinner from Nara', const ConvState(), ctx);
    expect(first.card?['type'], 'order');
    final again = prima.reply('Order dinner from Nara', first.state, ctx);
    expect(again.card, isNull);
  });
}
