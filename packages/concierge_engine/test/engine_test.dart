import 'package:concierge_engine/concierge_engine.dart';
import 'package:test/test.dart';

void main() {
  // Friday, December 18 2026, 3 PM in Detroit.
  final now = DateTime(2026, 12, 18, 15, 0);
  final kb = KnowledgeBase.fromJson(pcdDefaultKnowledge);
  final prima = Concierge(kb);
  final ctx = ConciergeContext(
    now: now,
    firstName: 'Rachel',
    member: true,
    tierName: 'Diamond',
    points: 1840,
    pointsValueCents: 18400,
    nextTierName: null,
    perk: 'Diamond priority seating',
    offers: const [
      {'title': 'Double points Tuesdays', 'subtitle': 'Earn 2x on every order'},
      {'title': 'Welcome to PCD', 'subtitle': '15% off your first order', 'code': 'WELCOME15'},
    ],
  );

  Reply ask(String q, [ConvState st = const ConvState()]) => prima.reply(q, st, ctx);

  group('details', () {
    test('party, day and time', () {
      final s = extractSlots('table for 4 tomorrow at 7:30', now);
      expect(s.party, 4);
      expect(s.date, DateTime(2026, 12, 19));
      expect(s.minutes, 19 * 60 + 30);
    });
    test('words and weekdays', () {
      final s = extractSlots('six of us on saturday around 8pm', now);
      expect(s.party, 6);
      expect(s.date, DateTime(2026, 12, 19));
      expect(s.minutes, 20 * 60);
    });
    test('dates and occasions', () {
      final s = extractSlots('our anniversary is Dec 24th', now);
      expect(s.date, DateTime(2026, 12, 24));
      expect(s.occasion, 'Anniversary');
      expect(extractSlots('jan 3 for 2', now).date, DateTime(2027, 1, 3));
      expect(extractSlots('me and my wife', now).party, 2);
    });
    test('large groups are a headcount, not a table', () {
      final s = extractSlots('holiday party for 80 people', now);
      expect(s.headcount, 80);
      expect(s.party, isNull);
    });
  });

  group('answers', () {
    test('greets by name', () {
      expect(prima.greeting(ctx), contains('Rachel'));
      expect(ask('hey').intent, 'greet');
    });

    test('downtown after the game → late table at Sexy Steak', () {
      final r = ask('Where should we go after the Red Wings game?');
      expect(r.card?['type'], 'book');
      expect(r.card?['venue_key'], 'sexy');
      expect(r.card?['time'], '21:45');
      expect(r.card?['store_id'], 'e0000000-0000-4000-8000-000000000002');
    });

    test('before the game → early table', () {
      final r = ask('dinner before the pistons game');
      expect(r.card?['venue_key'], 'sexy');
      expect(r.card?['time'], '17:30');
    });

    test('opening hours use the real schedule', () {
      final r = ask('Is Prime29 open tonight?');
      expect(r.intent, 'info');
      expect(r.text, contains('opens today at 4 PM'));
      expect(r.card?['type'], 'info');
    });

    test('typos still find the restaurant', () {
      final r = ask('is prime 29 opn tonite');
      expect(r.card?['venue_key'], 'prime');
      expect(ask('book aurora italianna tomorrow').card?['venue_key'], 'aurorawb');
    });

    test('anniversary with a day books Prime29 that day', () {
      final r = ask('Our anniversary is Saturday');
      expect(r.text, startsWith('Happy anniversary!'));
      expect(r.card?['venue_key'], 'prime');
      expect(r.card?['date'], '2026-12-19');
      expect(r.card?['occ'], 'Anniversary');
    });

    test('follow-up changes the same booking', () {
      final r1 = ask('book Nara for 2 tomorrow at 7');
      expect(r1.card?['party'], 2);
      final r2 = ask('make it 6 people at 8:30', r1.state);
      expect(r2.intent, 'book');
      expect(r2.card?['venue_key'], 'nara');
      expect(r2.card?['party'], 6);
      expect(r2.card?['time'], '20:30');
      expect(r2.card?['date'], '2026-12-19');
      final r3 = ask('what about Sexy Steak?', r2.state);
      expect(r3.card?['venue_key'], 'sexy');
      expect(r3.card?['party'], 6);
    });

    test('times after last seating move to the last table', () {
      final r = ask('Prime29 tonight at 11pm for 2');
      expect(r.card?['time'], '22:00');
      expect(r.text, contains('Last seating'));
    });

    test('orders open the right kitchen', () {
      final r = ask('Order dinner from Nara');
      expect(r.intent, 'order');
      expect(r.card?['type'], 'order');
      expect(r.card?['venue_key'], 'nara');
      expect(ask('pickup from stolis').card?['del'], false);
    });

    test('nutrition', () {
      final r = ask('how many carbs in the white tiger roll? need to dose insulin');
      expect(r.card?['type'], 'macro');
      expect(r.card?['title'], contains('White Tiger Roll'));
    });

    test('points use the live balance', () {
      final r = ask('how many points do I have?');
      expect(r.intent, 'points');
      expect(r.text, contains('1840'));
      expect(r.text, contains('\$184.00'));
    });

    test('offers come from the app', () {
      expect(ask('any deals right now?').text, contains('Double points Tuesdays'));
    });

    test('private events', () {
      final r = ask('we want to host a holiday party for 80 people in December');
      expect(r.intent, 'private');
      expect(r.card?['type'], 'private');
      expect(r.text, contains('80 guests'));
    });

    test('FAQ retrieval', () {
      expect(ask('do you have gluten free stuff').intent, 'faq');
      expect(ask('can i bring my own wine').text, contains('Corkage'));
      expect(ask('whats the dress code').text, contains('Business casual'));
    });

    test('happy hour per venue', () {
      expect(ask('happy hour at prime29').text, contains('4 to 6 PM'));
    });

    test('plans', () {
      final r = ask('Plan a night out in West Bloomfield');
      expect(r.card?['type'], 'plan');
      expect(r.card?['first'], 'prime');
    });

    test('out of scope is redirected kindly', () {
      expect(ask('can you find us a hotel downtown').text, contains('Hotels aren'));
    });

    test('vibe recommendations', () {
      expect(ask('somewhere italian on the water').card?['venue_key'], 'auroralake');
      expect(ask('recommend a sushi place').card?['venue_key'], 'nara');
    });

    test('coming-soon venue is not bookable', () {
      final r = ask('book the boat house friday');
      expect(r.card?['type'], isNot('book'));
    });

    test('the same card is not repeated', () {
      final r1 = ask('book Nara tomorrow at 7 for 2');
      final r2 = ask('book Nara tomorrow at 7 for 2', r1.state);
      expect(r2.card, isNull);
      expect(r2.text, contains('still up there'));
    });

    test('real conversation: sushi → what to order → book it → details', () {
      final r1 = ask('where can i get good sushi');
      expect(r1.card?['venue_key'], 'nara');
      final r2 = ask('what should i order there', r1.state);
      expect(r2.intent, 'menu');
      expect(r2.text, contains('Red Dragon'));
      final r3 = ask('ok book it for saturday', r2.state);
      expect(r3.intent, 'book');
      expect(r3.card?['venue_key'], 'nara');
      expect(r3.card?['date'], '2026-12-19');
      final r4 = ask('for 5 at 8', r3.state);
      expect(r4.card?['party'], 5);
      expect(r4.card?['time'], '20:00');
    });

    test('policy questions are answered, not acted on', () {
      expect(ask('whats ur cancellation policy').intent, 'faq');
      expect(ask('best steak in detroit?').card?['venue_key'], 'sexy');
    });

    test('unknown things fall back gracefully', () {
      final r = ask('qwerty zzz');
      expect(r.intent, 'fallback');
      expect(r.chips, isNotEmpty);
    });
  });

  test('restaurant edits merge over the defaults', () {
    final merged = KnowledgeBase.merge(pcdDefaultKnowledge, {
      'faqs': [
        {'id': 'corkage', 'questions': ['corkage fee', 'bring my own wine'], 'answer': 'No corkage on Mondays.'},
        {'id': 'dress_code', 'deleted': true},
        {'id': 'new_one', 'questions': ['do you have wifi'], 'answer': 'Yes, ask your server for the password.'},
      ],
      'persona': {'name': 'Ava'},
    });
    final p2 = Concierge(KnowledgeBase.fromJson(merged));
    expect(p2.reply('can I bring my own wine', const ConvState(), ctx).text, 'No corkage on Mondays.');
    expect(p2.reply('is there wifi', const ConvState(), ctx).text, contains('password'));
    expect(p2.kb.persona.name, 'Ava');
    expect(p2.kb.persona.greeting, contains('{part}'));
    expect(p2.kb.faqs.any((f) => f.id == 'dress_code'), isFalse);
  });
}
