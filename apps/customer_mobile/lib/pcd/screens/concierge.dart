// Prima, the PCD Concierge (Concierge.dc.html). The prototype tried a live model first and
// fell back to a local rule engine; the app ships the local engine only (no API keys in the
// client), so the status line reads "Offline replies" just as the prototype does without one.
// Cards: book, order, macro, info, plan, events, private. Past chats live in chat history.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../state.dart';
import '../ui.dart';

class _V {
  const _V(this.name, this.short, this.img, this.addr, this.where, this.phone, this.hours, this.close, this.dress, this.vibe, this.picks);
  final String name, short, img, addr, where, phone, hours, dress, vibe, picks;
  final List<int> close; // closing hour by weekday, Sunday first
}

const _venues = {
  'sexy': _V('Sexy Steak', 'Sexy Steak', 'a5b3559bd26450320208e3f7f29cdbe4.jpg', '1942 Grand River Ave, Detroit, MI 48226',
      'inside the historic GAR Building at Grand River & Adams, by Grand Circus Park', '(313) 403-1000', 'Sun–Thu 5–10 PM · Fri–Sat 5–11 PM', [22, 22, 22, 22, 22, 23, 23], 'Business casual',
      'Downtown’s Italian steakhouse, with prime & halal-certified beef, an oyster bar and fresh pasta. Valet parking.', 'Steak Tartare, Wagyu Meatballs, the 16 oz Prime Ribeye and the Fried Oreos'),
  'prime': _V('Prime29 Steakhouse', 'Prime29', 'a98002abc58296f0d56bc7322bb8130d.jpg', '6545 Orchard Lake Rd, West Bloomfield, MI 48322', 'at the Shops at Old Orchard, Maple & Orchard Lake',
      '(248) 737-7463', 'Mon & Sun 4–9 PM · Tue–Thu 4–10 PM · Fri–Sat 4–11 PM', [21, 21, 22, 22, 22, 23, 23], 'Business casual',
      'Aged to perfection since 2012: USDA Prime, certified halal and grass-fed steaks, an oyster and cold bar, live music Thursdays and jazz Fridays from 8 PM, and a covered patio with a 360° fireplace.',
      'the Seafood Tower or Beef Tartare to start, then the 16 oz Ribeye au Poivre or Filet Oscar, with Truffle Fries and Mac & Cheese'),
  'nara': _V('Nara Sushi & Hibachi Steakhouse', 'Nara', '2b964ef3dd0a63b87f35569d9e1bdc8a.jpg', '5656 W Maple Rd, West Bloomfield, MI 48322', 'on Maple at Orchard Lake', '(248) 847-0000',
      'Mon–Thu 4–10 PM · Fri–Sat 4 PM–12 AM · Sun 3–10 PM', [22, 22, 22, 22, 22, 24, 24], 'Business casual', 'Hibachi tables with a show, a sushi lounge with a DJ booth, and Nara Nights every Friday.',
      'the Red Dragon and NARA 101 rolls, Wagyu Beef Sliders and a Bang Bang Martini'),
  'aurorawb': _V('Aurora Italiana · West Bloomfield', 'Aurora Italiana', '0491a7726b0d5e638f9b1dc91a596de0.jpg', '6199 Orchard Lake Rd, West Bloomfield, MI 48322', 'on Orchard Lake Rd, just north of Maple',
      '(248) 782-3000', 'Mon–Thu 4–11 PM · Fri–Sat 4 PM–12 AM · Sun 4–10 PM', [22, 23, 23, 23, 23, 24, 24], 'Smart casual', 'Coastal Italian with the Capri Room, a lounge and a patio.',
      'Burrata al Pesto, Pasta Carbone, Frutti di Mare and an Aurora Old Fashioned'),
  'auroralake': _V('Aurora Italiana · Commerce', 'Aurora Italiana on Union Lake', '0491a7726b0d5e638f9b1dc91a596de0.jpg', '2323 Union Lake Rd, Commerce Twp, MI 48382', 'right on Union Lake',
      '(248) 360-6650', 'Mon–Thu 4–10 PM · Fri–Sat 4–11 PM · Sun 4–9 PM', [21, 22, 22, 22, 22, 23, 23], 'Casual', 'Waterfront Italian with a lakeside patio.', 'Fritto Misto, Truffle Risotto and the Branzino'),
  'stolis': _V('Stoli’s Tavern', 'Stoli’s', 'a22ecaa9f54868b5089ab213f27e8f82.jpg', '6203 Orchard Lake Rd, West Bloomfield, MI', 'on Orchard Lake Rd', 'Opening soon',
      'Mon–Thu 11 AM–10 PM · Fri–Sat 11 AM–1 AM · Sun 11 AM–9 PM', [21, 22, 22, 22, 22, 25, 25], 'Come as you are',
      'Our neighborhood tavern, where comfort creates company: pool tables, darts, trivia on Tuesdays and a late-night 13th Hour menu.', 'the Double Smashed Burger, Phil\'s Reuben and the Filet Mignon Bites'),
};

const _keys = [
  ('sexy steak', 'sexy'), ('sexy', 'sexy'), ('prime29', 'prime'), ('prime 29', 'prime'), ('p29', 'prime'), ('nara', 'nara'), ('sushi', 'nara'), ('hibachi', 'nara'),
  ('aurora on the lake', 'auroralake'), ('union lake', 'auroralake'), ('commerce', 'auroralake'), ('aurora', 'aurorawb'), ('stoli', 'stolis'),
];

const _menu = {
  'katsu': ('Chicken Katsu', '820', '42g', '86g'),
  'tiger': ('White Tiger Roll', '480', '22g', '64g'),
  'hand': ('Spring Hand Roll', '260', '14g', '32g'),
};

const _prompts = [
  'Where should we go after the Red Wings game?',
  'Plan a night out in West Bloomfield',
  'Our anniversary is Saturday',
  'Order dinner from Nara',
  'Is Prime29 open tonight?',
  'What\'s going on this weekend?',
];

const _days = ['sunday', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday'];
const _months = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december'];
String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
bool _re(String p, String t) => RegExp(p).hasMatch(t);

typedef Msg = Map<String, dynamic>; // {who: 'me'|'ai', text, card?}

/// The local reply engine: a port of the prototype's offline fallback.
(String, Map<String, dynamic>?) primaReply(String text, List<Msg> msgs, {String first = 'Rachel', DateTime? now}) {
  final t = text.toLowerCase();
  now ??= DateTime.now();
  String? vk;
  for (final (k, v) in _keys) {
    if (t.contains(k)) {
      vk = v;
      break;
    }
  }
  Map<String, dynamic>? card;
  var fallback = '';
  const words = {'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'eight': 8, 'ten': 10};
  final partyM = RegExp(r'for (\d+|two|three|four|five|six|eight|ten)').firstMatch(t);
  final party = partyM == null ? 2 : (words[partyM[1]] ?? int.parse(partyM[1]!));
  final timeM = RegExp(r'(?:at|@)\s*(\d{1,2})(:\d{2})?').firstMatch(t) ?? RegExp(r'(\d{1,2})(:\d{2})?\s*pm').firstMatch(t);
  final today = now.weekday % 7; // Sunday = 0
  final named = _days.indexWhere(t.contains);
  final dayIdx = t.contains('tomorrow') ? (today + 1) % 7 : (named >= 0 ? named : today);
  final day = t.contains('tomorrow') ? 'Tomorrow' : (named >= 0 ? _cap(_days[named]) : 'Tonight');
  final mIdx = _months.indexWhere((m) => RegExp('\\b$m\\b').hasMatch(t));
  final dNum = RegExp(r'\b(\d{1,2})(st|nd|rd|th)?\b').firstMatch(t)?[1];
  final dayLabel = mIdx >= 0
      ? '${named >= 0 ? '${_cap(_days[named]).substring(0, 3)}, ' : ''}${_cap(_months[mIdx]).substring(0, 3)}${dNum != null && int.parse(dNum) <= 31 ? ' $dNum' : ''}'
      : day;
  final month = mIdx >= 0 ? _cap(_months[mIdx]) : '';
  Map<String, dynamic> book(String key, String time, String occ, String note) =>
      {'type': 'book', 'spot': _venues[key]!.name, 'line': '$dayLabel · $time · $party guests', 'occ': occ, 'note': note, 'open': true};
  final isPrivate = _re(r'private|host(ing)? an? |buyout|rehearsal|shower|corporate|company|holiday party|our event|an event|event for|banquet|reception|wedding|graduation|guests\b|people\b|\b\d{2,3} (guests|people)', t) &&
      !_re(r'members-only|the cut\. socials|nara nights', t);
  final isBrunch = t.contains('brunch');
  final downtown = _re(
      r"red wings|wings game|pistons|little caesars|\blca\b|arena|hockey|basketball|tigers|comerica|lions|ford field|fox theat|concert|opera|campus martius|downtown|after the game|before the game|pregame|pre-game|the game",
      t);
  Map<String, dynamic>? prevCard;
  for (final m in msgs.reversed) {
    if (m['who'] == 'ai' && m['card'] != null) {
      prevCard = Map<String, dynamic>.from(m['card'] as Map);
      break;
    }
  }
  final headM = RegExp(r'\b(\d{1,3})\s*(people|guests|of us|ppl|person)?\b').firstMatch(t);

  if (_re(r"^(hi|hey|hello|hiya|yo|sup|heyy+|good (morning|afternoon|evening)|what'?s up|whats good)\b", t) && t.length < 30) {
    final meCount = msgs.where((m) => m['who'] == 'me').length;
    final p = prevCard;
    final topic = p == null
        ? ''
        : switch (p['type']) {
            'private' => (p['topic'] ?? 'your event') as String,
            'book' => 'your table at ${p['spot']}',
            'order' => 'your order from ${p['spot']}',
            'plan' => 'the night out we mapped',
            'events' => 'what\'s coming up',
            _ => '',
          };
    fallback = meCount > 0
        ? 'Hey${topic.isNotEmpty ? '! Still on $topic? Give me the next detail and we\'ll keep it moving, or switch it up, I\'m good either way.' : ' again. What else can I set up for you?'}'
        : '${t.contains('morning') ? 'Morning, $first. ' : 'Hey $first. '}What are we getting into? Dinner, drinks, an order, or something bigger?';
  } else if (_re(r"how are (you|u)|how'?s it going|how you doing|who are you|what'?s your name|your name", t)) {
    fallback = _re('who|name', t)
        ? 'I\'m Prima, your PCD concierge. I know every table, menu and late-night spot across Prime Concepts Detroit. What can I set up for you?'
        : (prevCard?['type'] == 'private'
            ? 'Doing great, thanks for asking. Even better once we lock in ${prevCard?['topic'] ?? 'your event'}. What else should I know?'
            : 'Doing great, thanks for asking. Better once we figure out your plans. Where\'s the night taking you?');
  } else if (_re(r'^(thanks|thank you|thx|ty|cool|perfect|awesome|amazing|great|ok|okay|sounds good|love it|nice)\b', t) && t.length < 40) {
    fallback = 'Anytime. Holler if you want to change anything or line up the rest of the night.';
  } else if (prevCard?['type'] == 'private' &&
      vk == null &&
      !downtown &&
      !_re('order|deliver|anniversary|birthday|hotel|insulin|carb', t) &&
      (headM != null || mIdx >= 0 || named >= 0 || _re('guest|people|date|budget|room|menu|bar|space|outdoor|patio|indoor|dj|music', t))) {
    final n = headM == null ? 0 : int.parse(headM[1]!);
    fallback = '${n > 0 ? '$n guests, love it. ' : 'Got it. '}'
        '${n >= 60 ? 'That\'s a Castle Hall or Wabeek-sized party, and both handle groups like that beautifully. ' : n >= 20 ? 'That\'s a great size for a private room, like the Capri Room at Aurora or the space at Sexy Steak. ' : n > 0 ? 'That\'s an easy one to host. ' : ''}'
        'Pop the date and any must-haves into the inquiry above, and our events team will come back with options and menus.';
  } else if (_re('insulin|carb|macro|calorie|protein|nutrition', t)) {
    final it = _menu[t.contains('tiger') ? 'tiger' : t.contains('hand') ? 'hand' : 'katsu']!;
    card = {
      'type': 'macro',
      'title': 'Nara · ${it.$1}',
      'stats': [
        {'k': 'Carbs', 'v': it.$4},
        {'k': 'Protein', 'v': it.$3},
        {'k': 'Calories', 'v': it.$2},
      ],
    };
    fallback = 'Love that pick. Here are the numbers on the ${it.$1}, so you and your care team\'s dosing plan are all set.';
  } else if (!t.contains('happy hour') && _re('hour|open|close|phone|number|call|address|where is|location|directions|dress|parking|valet', t) && vk != null) {
    final v = _venues[vk]!;
    card = {'type': 'info', 'key': vk};
    fallback = '${v.short} is ${v.where}. Doors are ${v.hours}. All the details are right here.';
  } else if (t.contains('happy hour')) {
    final k = vk ?? 'prime';
    const hh = {
      'prime': 'Prime29\'s happy hour runs Sunday to Thursday, 4 to 6 PM, at the bar and patio: \$12 Cosmopolitans, Old Fashioneds and the Out of Town, \$5 bottled beer and \$10 wine.',
      'aurorawb': 'Aurora Italiana\'s happy hour is at the interior bar: Arancini \$8, a Meatball Slider \$6, \$9 oysters and shrimp cocktail, Aperol Spritz and Negroni \$9, and \$8 house wines.',
      'auroralake': 'On Union Lake, happy hour is at the interior bar: the Aurora Prime Burger \$16, Meatball Siciliano \$10, \$9 oysters, Aperol Spritz \$9 and \$8 house wines.',
      'stolis': 'At Stoli\'s, the Mussel Bar runs 4 PM to close at the bar, and Happy Endings is Friday and Saturday from 11 PM to 1 AM.',
      'sexy': 'Sexy Steak doesn\'t run a happy hour, but the oyster bar is the perfect start: Calabrese oysters and a cocktail before dinner.',
      'nara': 'Ask me about Nara Nights on Fridays; that\'s the night to be at Nara.',
    };
    fallback = hh[k]!;
    card = {'type': 'info', 'key': k};
  } else if (_re(r'order|deliver|carry ?out|pick ?up|takeout|take out|hungry', t)) {
    final v = _venues[vk ?? 'nara']!;
    card = {'type': 'order', 'spot': v.name, 'del': !_re(r'carry|pick', t), 'open': true};
    fallback = 'Say less. I pulled the ${v.short} favorites below, and your Diamond 10% is already on it.';
  } else if (_re(r'hotel|stay the night|where can we stay|place to stay|sleep|room for the night|overnight', t)) {
    fallback = 'Hotels aren\'t my lane. I keep it to our PCD spots. But if you\'re staying downtown, Sexy Steak is the move, and I can hold you a late table.';
    card = book('sexy', '8:00 PM', '', 'Diamond priority seating');
  } else if (downtown) {
    final close = _venues['sexy']!.close[dayIdx];
    final before = _re(r'before|pregame|pre-game|ahead of', t);
    final venue = _re('fox', t)
        ? 'the Fox Theatre'
        : _re('comerica|tigers', t)
            ? 'Comerica Park'
            : _re('ford field|lions', t)
                ? 'Ford Field'
                : _re('opera', t)
                    ? 'the Detroit Opera House'
                    : _re(r'red wings|wings|hockey|pistons|basketball|little caesars|lca|arena|concert', t)
                        ? 'Little Caesars Arena'
                        : 'anywhere downtown';
    final what = _re('red wings|wings|hockey', t)
        ? 'the Red Wings game'
        : _re('pistons|basketball', t)
            ? 'the Pistons game'
            : _re('tigers|comerica', t)
                ? 'the Tigers game'
                : _re('lions|ford field', t)
                    ? 'the Lions game'
                    : _re('fox', t)
                        ? 'the show at the Fox'
                        : _re('concert', t)
                            ? 'the concert'
                            : 'your night downtown';
    if (before || close < 23) {
      card = book('sexy', '5:30 PM', '', 'Diamond priority seating · Plenty of time before ${what.replaceAll('your night downtown', 'your plans')}');
      fallback = '${before ? '' : 'Sexy Steak\'s kitchen closes at ${close - 12} PM ${day == 'Tonight' ? 'tonight' : 'that night'}, so for $what I\'d do dinner first. '}'
          'Sexy Steak is your spot. It\'s downtown in the historic GAR Building on Grand River, a quick ride from $venue. Start with the Steak Tartare and Wagyu Meatballs, then go for the 16 oz Prime Ribeye. '
          'I\'ve got a 5:30 held below, so you\'re seated well before ${_re('red wings|wings|hockey', t) ? 'puck drop' : 'it starts'}.';
    } else {
      card = book('sexy', '9:45 PM', '', 'Diamond priority seating · Kitchen open until 11 PM');
      fallback = 'After $what? Sexy Steak, easy. It\'s right downtown in the historic GAR Building on Grand River, a quick ride from $venue, and the kitchen goes until 11 on Fridays and Saturdays. '
          'Open with the Steak Tartare and Wagyu Meatballs, then split the 22 oz Bone-In New York. Your 9:45 is held below.';
    }
  } else if (isPrivate) {
    final dn = named >= 0 ? _cap(_days[named]) : '';
    card = {
      'type': 'private',
      'topic': 'that ${dn.isNotEmpty ? '$dn ' : ''}${isBrunch ? 'brunch' : 'event'}${month.isNotEmpty ? ' in $month' : ''}',
      'title': '${isBrunch ? 'Private brunch' : 'Your event'}${month.isNotEmpty ? ' · $month' : ''}${dn.isNotEmpty ? ', $dn' : ''}',
    };
    fallback = 'Love this. ${isBrunch ? 'A ${dn.isNotEmpty ? '$dn ' : ''}brunch ' : 'An event '}${month.isNotEmpty ? 'in $month ' : ''}'
        'is exactly what our events team does best. How many guests are you thinking, and do you have a vibe in mind: lakeside at Aurora, the Capri Room, or something downtown? '
        'Start the inquiry below and I\'ll make sure it lands with the right person.';
  } else if (isBrunch) {
    fallback = 'Brunch${month.isNotEmpty ? ' in $month' : ''}, I like it. Is this just you and a few people, or more of an event? Give me the headcount and the side of town, and I\'ll point you to the right PCD spot.';
  } else if (_re(r'plan|curate|night out|evening|itinerary|where should (we|i) go|what should we do', t)) {
    final lake = _re(r'lake|commerce|walled|milford|white lake', t);
    card = lake
        ? {
            'type': 'plan',
            'title': 'An Evening on the Lake',
            'steps': [
              {'time': '6:30 PM', 'place': 'Aurora Italiana on Union Lake', 'note': 'Patio table for sunset. Fritto Misto and Truffle Risotto.'},
              {'time': '8:30 PM', 'place': 'Stay for dessert', 'note': 'Tiramisu and an espresso martini by the water.'},
            ],
            'first': 'auroralake',
            'at': '6:30 PM',
          }
        : {
            'type': 'plan',
            'title': 'A Night on Orchard Lake',
            'steps': [
              {'time': '6:30 PM', 'place': 'Aurora Italiana', 'note': 'Aperol Spritz and Burrata al Pesto in the lounge.'},
              {'time': '7:30 PM', 'place': 'Prime29 Steakhouse', 'note': 'Dry-aged prime steak; jazz from 8 PM on Fridays.'},
              {'time': '10:00 PM', 'place': 'Nara', 'note': 'Nightcap in the sushi lounge; open until midnight Fri & Sat.'},
            ],
            'first': 'prime',
            'at': '7:30 PM',
          };
    fallback = lake
        ? 'Let\'s keep it on the water. Sunset at Aurora on Union Lake, and the night takes care of itself.'
        : 'Here\'s the play, all a few minutes apart on Orchard Lake Rd: cocktails at Aurora, dinner at Prime29, nightcap at Nara. Want me to lock in Prime29?';
  } else if (_re(r'event|weekend|going on|happening|social', t)) {
    card = {'type': 'events'};
    fallback = 'Here\'s the lineup. Nara Nights takes over every Friday, and The Cut. Socials, our first members-only night, hits Friday, January 15 at Sexy Steak. You\'ll want to be there.';
  } else {
    var key = vk;
    var why = '', occ = '';
    if (key == null) {
      if (_re(r'anniversary|date|romantic|propose|engag|valentine', t)) {
        key = _re(r'lake|water', t) ? 'auroralake' : 'prime';
        occ = t.contains('anniversary') ? 'Anniversary' : '';
        why = key == 'prime'
            ? 'Prime29 is where the big moments happen. Grab a quiet booth, and on Fridays there\'s live jazz from 8.'
            : 'Aurora on Union Lake, patio table, water views. It\'s made for this.';
      } else if (_re(r'birthday|celebrat|group|party|friends|girls|guys|bachelor|late|dance|dj|nightlife', t)) {
        key = 'nara';
        occ = t.contains('birthday') ? 'Birthday' : '';
        why = 'Nara brings the energy. The hibachi table puts on a show for the whole crew, and the sushi lounge goes until midnight on Fridays and Saturdays.';
      } else if (_re(r'kid|family|children', t)) {
        key = 'nara';
        why = 'Nara\'s hibachi tables are a hit with the whole family, and there\'s a kids\' hibachi menu too.';
      } else if (t.contains('halal')) {
        key = 'sexy';
        why = 'Sexy Steak serves prime, halal-certified beef.';
      } else if (_re(r'italian|pasta|pizza', t)) {
        key = _re(r'lake|water|commerce', t) ? 'auroralake' : 'aurorawb';
        why = 'Aurora Italiana is our coastal Italian. ${key == 'auroralake' ? 'The Union Lake location has a beautiful lakeside patio.' : 'Grab a table in the Capri Room or the lounge.'}';
      } else if (_re(r'lake|water|patio|sunset', t)) {
        key = 'auroralake';
        why = 'Aurora on Union Lake has the waterfront patio you\'re picturing.';
      } else if (_re(r'burger|casual|pool|darts|trivia|sports bar|watch the game|tavern|beer', t)) {
        key = 'stolis';
        why =
            'Stoli\'s is our new neighborhood tavern, opening this December: the Double Smashed Burger, pool tables, darts, trivia on Tuesdays, and the kitchen runs until 1 AM on Fridays and Saturdays.';
      } else if (_re(r'steak|business|client|meeting', t)) {
        key = 'prime';
        why = 'Prime29 is the classic: USDA Prime steaks aged to perfection since 2012, an oyster bar, and private rooms if you need privacy.';
      }
    }
    if (key != null) {
      final v = _venues[key]!;
      final at = timeM != null && int.parse(timeM[1]!) <= 12 ? '${timeM[1]}${timeM[2] ?? ':00'} PM' : '7:30 PM';
      card = book(key, at, occ, occ.isNotEmpty ? 'I\'ll let the team know it\'s your ${occ.toLowerCase()} before you arrive.' : 'Diamond priority seating applied.');
      fallback = '${occ == 'Anniversary' ? 'Happy anniversary! ' : occ == 'Birthday' ? 'Happy birthday! ' : ''}${why.isNotEmpty ? why : '${v.short} is a great call. ${v.vibe}'} Don\'t skip ${v.picks}. Your table\'s held below.';
    } else {
      fallback = 'I got you. Tell me where you\'ll be and what the occasion is, and I\'ll build the whole night: the right PCD spot, what to order and when to roll in.';
    }
  }
  // Don't repeat the same card twice in a row.
  final c = card, p = prevCard;
  if (c != null && p != null && c['type'] == p['type'] && (c['spot'] ?? c['key'] ?? c['title']) == (p['spot'] ?? p['key'] ?? p['title'])) {
    card = null;
    fallback = _re(r'thank|thanks|cool|great|perfect|awesome|ok|okay|sounds good', t)
        ? 'Anytime. Holler if you want to tweak the time, add people, or line up drinks after.'
        : '${fallback.replaceFirst(RegExp(r" ?(I've held|I've got|Your table's held|Your 9:45 is held|Start the inquiry below)[^.]*\.$"), '')} That table I held for you is still up there whenever you\'re ready.';
  }
  return (fallback, card);
}

class ConciergeScreen extends ConsumerStatefulWidget {
  const ConciergeScreen({super.key, this.ask});
  final String? ask;
  @override
  ConsumerState<ConciergeScreen> createState() => _ConciergeState();
}

class _ConciergeState extends ConsumerState<ConciergeScreen> {
  late List<Msg> msgs;
  bool busy = false, hist = false;
  int? histIdx;
  final input = TextEditingController();
  final scroll = ScrollController();
  late final PcdStore store;
  Timer? _typing;

  String get _first => ref.read(pcdProvider).guest ? ((ref.read(pcdProvider).obj('guest')?['first'] as String?) ?? 'Jordan') : 'Rachel';
  Msg get _greeting => {'who': 'ai', 'text': 'Good evening, $_first. What can I set up for you tonight?'};

  @override
  void initState() {
    super.initState();
    store = ref.read(pcdProvider.notifier);
    msgs = [_greeting];
    final q = widget.ask;
    if (q != null && q.trim().isNotEmpty) WidgetsBinding.instance.addPostFrameCallback((_) => _send(q));
  }

  @override
  void dispose() {
    _typing?.cancel();
    _archive();
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  void _archive() {
    if (!msgs.any((m) => m['who'] == 'me')) return;
    final ms = msgs.where((m) => m['text'] != 'Typing…').map((m) => {'who': m['who'], 'text': m['text']}).toList();
    final h = store.chats();
    if (h.isEmpty || h.first['msgs'].toString() != ms.toString()) h.insert(0, {'at': DateTime.now().millisecondsSinceEpoch, 'msgs': ms});
    store.saveChats(h);
  }

  void _down() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (scroll.hasClients) scroll.animateTo(scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 260), curve: Curves.easeOut);
      });

  void _send(String text) {
    text = text.trim();
    if (text.isEmpty || busy) return;
    final (reply, card) = primaReply(text, msgs, first: _first);
    setState(() {
      busy = true;
      msgs = [
        ...msgs,
        {'who': 'me', 'text': text},
        {'who': 'ai', 'text': 'Typing…'},
      ];
    });
    _down();
    _typing = Timer(const Duration(milliseconds: 700), () {
      if (!mounted) return;
      setState(() {
        msgs = [...msgs]..last = {'who': 'ai', 'text': reply, 'card': ?card};
        busy = false;
      });
      _down();
    });
  }

  void _followUp(int i, Map<String, dynamic> patch, String line) {
    setState(() {
      msgs = [...msgs];
      msgs[i] = {...msgs[i], 'card': {...(msgs[i]['card'] as Map<String, dynamic>), ...patch}};
      msgs.add({'who': 'ai', 'text': line});
    });
    _down();
  }

  void _leave() => context.canPop() ? context.pop() : context.go('/home');

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !hist,
        onPopInvokedWithResult: (did, _) {
          if (!did) setState(() => histIdx == null ? hist = false : histIdx = null);
        },
        child: Scaffold(
          backgroundColor: C.bg,
          resizeToAvoidBottomInset: true,
          body: Stack(children: [
            Column(children: [
              _head(),
              Expanded(
                child: ListView(
                  controller: scroll,
                  padding: const EdgeInsets.all(16),
                  children: [
                    Center(child: Tx('Today', size: 11, c: const Color(0xFF8A8A87))),
                    for (final (i, m) in msgs.indexed) ...[
                      const SizedBox(height: 12),
                      _bubble(m),
                      if (m['card'] != null) ...[const SizedBox(height: 12), _card(i, Map<String, dynamic>.from(m['card'] as Map))],
                    ],
                  ],
                ),
              ),
              _composer(context),
            ]),
            if (hist) Positioned.fill(child: _history()),
          ]),
        ),
      );

  Widget _head() => Container(
        padding: EdgeInsets.fromLTRB(16, topPad(context) - 4, 16, 12),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
        child: Row(children: [
          RoundBtn(icon: Ic.chevronLeft, label: 'Back', onTap: _leave),
          const SizedBox(width: 12),
          Container(
            width: 44,
            height: 44,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: C.border)),
            child: Semantics(label: 'Prima, your PCD Concierge', image: true, child: Pic(A.prima)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const DotTitle('Prima', size: 18, h: 1.2),
              Tx('Your PCD Concierge · evenings, curated', size: 12, c: C.dim),
              const SizedBox(height: 2),
              Tx('● Offline replies', size: 11, c: C.dim),
            ]),
          ),
          const SizedBox(width: 8),
          RoundBtn(icon: Ic.history, size: 38, label: 'Chat history', onTap: () => setState(() {
                hist = true;
                histIdx = null;
              })),
          const SizedBox(width: 8),
          RoundBtn(icon: Ic.pen, size: 38, label: 'New chat', onTap: () {
            _archive();
            _typing?.cancel();
            setState(() {
              busy = false;
              msgs = [_greeting];
            });
          }),
        ]),
      );

  Widget _bubble(Msg m) {
    final me = m['who'] == 'me';
    return Align(
      alignment: me ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: (MediaQuery.sizeOf(context).width.clamp(0, 390) - 32) * 0.86),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: me ? C.ink : C.card,
            border: Border.all(color: me ? C.ink : C.border),
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(18),
              topRight: const Radius.circular(18),
              bottomLeft: Radius.circular(me ? 18 : 6),
              bottomRight: Radius.circular(me ? 6 : 18),
            ),
          ),
          child: Tx(m['text'] as String, size: 14, h: 1.45, c: me ? C.bg : C.ink),
        ),
      ),
    );
  }

  Widget _shell(Widget child, {EdgeInsets pad = const EdgeInsets.all(14)}) => Align(
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: 0.86,
          child: Stack(children: [
            Positioned.fill(child: ClipRRect(borderRadius: BorderRadius.circular(18), child: const ColoredBox(color: C.black, child: Stripes(alpha: 0.04)))),
            Container(
              clipBehavior: Clip.antiAlias,
              padding: pad,
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(18), border: Border.all(color: C.border)),
              child: child,
            ),
          ]),
        ),
      );

  Widget _lbl(String s) => Tx(s, size: 10, w: w7, ls: 2, c: C.red, upper: true);
  Widget _btn(String label, VoidCallback onTap, {bool outline = false, double h = 42}) => Pill(label, h: h, size: 12, w: outline ? w6 : w7, ls: 1, outline: outline, onTap: onTap);

  Widget _card(int i, Map<String, dynamic> c) {
    final open = c['open'] != false;
    switch (c['type']) {
      case 'book':
        final occ = (c['occ'] ?? '') as String;
        return _shell(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _lbl(open ? (occ.isNotEmpty ? '$occ · Ready to Book' : 'Ready to Book') : 'Booked'),
          const SizedBox(height: 6),
          Tx(c['spot'] as String, size: 16, w: w6),
          const SizedBox(height: 6),
          Tx(c['line'] as String, size: 13, c: C.mute),
          const SizedBox(height: 6),
          Tx(open ? ((c['note'] ?? 'Diamond priority seating applied.') as String) : 'Saved to My Reservations.', size: 12, c: C.dim),
          if (open) ...[
            const SizedBox(height: 10),
            _btn('Confirm Reservation', () {
              final img = _venues.values.firstWhere((v) => v.name == c['spot'], orElse: () => _venues['prime']!).img;
              store.edit((d) => d['bookings'] = [
                    {'name': c['spot'], 'img': img, 'line': c['line']},
                    ...((d['bookings'] as List?) ?? []),
                  ]);
              _followUp(i, {'open': false}, 'Locked in at ${c['spot']}. What else are we doing tonight?');
            }),
          ],
        ]));
      case 'order':
        final del = c['del'] == true;
        return _shell(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _lbl(open ? 'Ready to Order' : (del ? 'Ordered · On the Way' : 'Ordered · Preparing')),
          const SizedBox(height: 6),
          Tx(c['spot'] as String, size: 16, w: w6),
          const SizedBox(height: 2),
          for (final (n, p) in const [('Chicken Katsu', '\$26'), ('White Tiger Roll', '\$19'), ('Diamond member 10%', '−\$4.50')])
            Container(
              padding: const EdgeInsets.symmetric(vertical: 6),
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
              child: Row(children: [Expanded(child: Tx(n, size: 14)), Tx(p, size: 14, w: w6)]),
            ),
          const SizedBox(height: 8),
          Tx(open ? (del ? 'Delivered by DoorDash · about 35 min · Visa •••• [0000]' : 'Carry out · ready in about 20 min · Visa •••• [0000]') : 'Saved to My Reservations.', size: 12, c: C.dim),
          if (open) ...[
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                child: _btn('Place Order', () {
                  store.edit((d) => d['orders'] = [
                        {
                          'placedAt': DateTime.now().millisecondsSinceEpoch,
                          'lvl': 1,
                          'eta': del ? '7:40 PM' : '7:25 PM',
                          'spot': c['spot'],
                          'isDel': del,
                          'cart': {'ck': 1},
                          'total': '\$40.50',
                          'summary': '1 × Chicken Katsu, 1 × White Tiger Roll',
                          'img': 'c76c0bc7a770d6143def6f03edaf2a26.jpg',
                          'line': '${del ? 'Arriving 7:40 PM' : 'Ready 7:25 PM'} · 2 items',
                        },
                        ...((d['orders'] as List?) ?? []),
                      ]);
                  _followUp(i, {'open': false}, 'Order\'s in. I\'ll keep an eye on it. What else do you need?');
                }),
              ),
              const SizedBox(width: 8),
              Expanded(child: _btn('Edit', () => context.go('/order'), outline: true)),
            ]),
          ],
        ]));
      case 'macro':
        return _shell(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _lbl(c['title'] as String),
          const SizedBox(height: 8),
          Row(children: [
            for (final (k, x) in (c['stats'] as List).indexed) ...[
              if (k > 0) const SizedBox(width: 6),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(color: C.bg, borderRadius: BorderRadius.circular(10)),
                  child: Column(children: [Tx('${x['v']}', size: 16, w: w7), Tx('${x['k']}', size: 11, c: C.dim)]),
                ),
              ),
            ],
          ]),
          const SizedBox(height: 8),
          Tx('A satisfying, protein-forward plate. Your care team can guide dose timing.', size: 12, c: C.dim),
        ]));
      case 'info':
        final v = _venues[c['key']]!;
        final canCall = RegExp(r'\d').hasMatch(v.phone);
        return _shell(
          pad: EdgeInsets.zero,
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SizedBox(height: 110, child: Pic(v.img)),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _lbl('Restaurant Details'),
                const SizedBox(height: 6),
                Tx(v.name, size: 16, w: w6),
                const SizedBox(height: 6),
                Tx(v.addr, size: 13, c: C.soft),
                const SizedBox(height: 6),
                Tx(v.hours, size: 12, c: C.mute),
                const SizedBox(height: 6),
                Tx('${v.phone} · ${v.dress}', size: 12, c: C.dim),
                const SizedBox(height: 10),
                Row(children: [
                  if (canCall) ...[
                    Expanded(child: _btn('Call', () => launchUrl(Uri.parse('tel:+1${v.phone.replaceAll(RegExp(r'[^0-9]'), '')}')), h: 38)),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: _btn('Directions', () => launchUrl(Uri.parse('https://maps.apple.com/?q=${Uri.encodeComponent('${v.name}, ${v.addr}')}'), mode: LaunchMode.externalApplication),
                        outline: true, h: 38),
                  ),
                ]),
              ]),
            ),
          ]),
        );
      case 'plan':
        return _shell(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _lbl('Your Evening'),
          const SizedBox(height: 6),
          Tx(c['title'] as String, size: 16, w: w6),
          const SizedBox(height: 6),
          for (final p in c['steps'] as List)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: const BoxDecoration(border: Border(top: BorderSide(color: C.line))),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 64, child: Tx('${p['time']}', size: 12, w: w7)),
                const SizedBox(width: 12),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx('${p['place']}', size: 14, w: w6), Tx('${p['note']}', size: 12, c: C.dim)])),
              ]),
            ),
          const SizedBox(height: 4),
          if (open)
            _btn('Book the Dinner', () {
              final v = _venues[c['first']]!;
              store.edit((d) => d['bookings'] = [
                    {'name': v.name, 'img': v.img, 'line': 'Tonight · ${c['at']} · 2 guests'},
                    ...((d['bookings'] as List?) ?? []),
                  ]);
              _followUp(i, {'open': false}, 'Dinner\'s booked. Want drinks before or a nightcap after?');
            })
          else
            Tx('Dinner booked · Saved to My Reservations.', size: 12, c: C.soft),
        ]));
      case 'events':
        Widget row(String a, String b, VoidCallback onTap, {bool line = true}) => Tap(
              onTap: onTap,
              label: a,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: line ? C.line : Colors.transparent))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx(a, size: 15, w: w6), Tx(b, size: 12, c: C.dim)]),
              ),
            );
        return _shell(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _lbl('Coming Up'),
          const SizedBox(height: 6),
          row('The Cut. Socials · Vol. 01', 'Members only · Fri, Jan 15 · 8:00 PM · RSVP ›', () => context.push('/social')),
          row('Nara Nights', 'Every Friday · Nara Sushi & Hibachi ›', () => context.go('/reserve?view=events'), line: false),
        ]));
      case 'private':
        final title = (c['title'] ?? 'Plan your event') as String;
        return _shell(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _lbl('Private Events'),
          const SizedBox(height: 8),
          Tx(title, size: 15, w: w6),
          const SizedBox(height: 8),
          Tx('Send the details and our events team takes it from there.', size: 12, c: C.dim),
          const SizedBox(height: 8),
          _btn('Start an Inquiry', () => context.go('/events?note=${Uri.encodeComponent(title)}')),
        ]));
    }
    return const SizedBox.shrink();
  }

  Widget _composer(BuildContext context) => Container(
        padding: EdgeInsets.fromLTRB(16, 10, 16, MediaQuery.viewInsetsOf(context).bottom > 0 ? 10 : (MediaQuery.paddingOf(context).bottom + 12).clamp(16, 30)),
        decoration: const BoxDecoration(color: C.nav, border: Border(top: BorderSide(color: C.line))),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
            height: 34,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _prompts.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, k) => Tap(
                onTap: () => _send(_prompts[k]),
                label: _prompts[k],
                child: Container(
                  height: 34,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
                  child: Tx(_prompts[k], size: 12),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: Container(
                height: 46,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                alignment: Alignment.centerLeft,
                decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
                child: TextField(
                  controller: input,
                  style: ts(14),
                  cursorColor: C.ink,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (v) {
                    input.clear();
                    _send(v);
                  },
                  decoration: InputDecoration.collapsed(hintText: 'Ask me anything…', hintStyle: ts(14, c: C.faint)).copyWith(semanticCounterText: 'Message the concierge'),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Tap(
              onTap: () {
                final v = input.text;
                input.clear();
                _send(v);
              },
              label: 'Send',
              child: Container(width: 46, height: 46, alignment: Alignment.center, decoration: const BoxDecoration(color: C.ink, shape: BoxShape.circle), child: const Ic(Ic.arrowUp, size: 18, color: C.bg, stroke: 2.2)),
            ),
          ]),
        ]),
      );

  String _fmtH(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    const wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const mo = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    return '${wd[d.weekday - 1]}, ${mo[d.month - 1]} ${d.day} · $h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
  }

  Widget _history() {
    final all = store.chats();
    final hv = histIdx != null && histIdx! < all.length ? all[histIdx!] : null;
    return ColoredBox(
      color: C.bg,
      child: Column(children: [
        Container(
          padding: EdgeInsets.fromLTRB(16, topPad(context) - 4, 16, 12),
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
          child: Row(children: [
            RoundBtn(icon: Ic.chevronLeft, label: 'Back', onTap: () => setState(() => hv != null ? histIdx = null : hist = false)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                DotTitle(hv != null ? 'Past Chat' : 'Chat History', size: 18),
                Tx(hv != null ? _fmtH(hv['at'] as int) : 'Your past conversations with Prima', size: 12, c: C.dim),
              ]),
            ),
          ]),
        ),
        Expanded(
          child: ListView(padding: const EdgeInsets.all(16), children: [
            if (hv == null) ...[
              if (all.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 20),
                  child: Tx('No past chats yet. They\'ll show up here after you leave a conversation.', size: 13, c: C.dim, align: TextAlign.center),
                ),
              for (final (k, h) in all.indexed) ...[
                Tap(
                  onTap: () => setState(() => histIdx = k),
                  child: Panel(
                    r: 14,
                    pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    child: Builder(builder: (_) {
                      final ms = (h['msgs'] as List).cast<Map>();
                      final firstMe = ms.firstWhere((m) => m['who'] == 'me', orElse: () => {'text': 'Conversation'})['text'] as String;
                      final n = ms.where((m) => m['who'] == 'me').length;
                      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Tx(_fmtH(h['at'] as int), size: 11, c: C.dim),
                        const SizedBox(height: 4),
                        Tx(firstMe, size: 14, w: w6, max: 1),
                        const SizedBox(height: 4),
                        Tx('$n ${n == 1 ? 'message' : 'messages'}', size: 12, c: C.dim),
                      ]);
                    }),
                  ),
                ),
                const SizedBox(height: 10),
              ],
            ] else ...[
              for (final m in (hv['msgs'] as List).cast<Map>()) ...[_bubble(Map<String, dynamic>.from(m)), const SizedBox(height: 10)],
              const SizedBox(height: 8),
              Pill('Continue This Chat', h: 48, size: 12, w: w7, ls: 1, onTap: () {
                _archive();
                final rest = store.chats()..removeWhere((x) => x['at'] == hv['at']);
                store.saveChats(rest);
                setState(() {
                  msgs = (hv['msgs'] as List).map((m) => Map<String, dynamic>.from(m as Map)).toList();
                  hist = false;
                  histIdx = null;
                });
                _down();
              }),
            ],
          ]),
        ),
      ]),
    );
  }
}
