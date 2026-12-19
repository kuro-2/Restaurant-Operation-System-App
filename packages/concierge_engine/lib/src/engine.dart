// The concierge: understands a message (intent + details), keeps track of the conversation, looks
// things up in the knowledge base and answers with text, an action card and follow-up suggestions.
import 'kb.dart';
import 'search.dart';
import 'slots.dart';
import 'text.dart';

/// What the app knows about the guest right now. Everything optional.
class ConciergeContext {
  ConciergeContext({
    required this.now,
    this.firstName = '',
    this.member = false,
    this.tierName,
    this.points,
    this.pointsValueCents,
    this.pointsLabel = 'points',
    this.earnRate,
    this.nextTierName,
    this.toNextTier,
    this.offers = const [],
    this.upcoming = const [],
    this.perk,
  });

  /// Local time at the restaurants.
  final DateTime now;
  final String firstName;
  final bool member;
  final String? tierName, nextTierName, perk;
  final int? points, pointsValueCents, toNextTier;
  final String pointsLabel;
  final num? earnRate;

  /// Live offers: {title, subtitle, code?}.
  final List<Map<String, dynamic>> offers;

  /// Upcoming reservations: {spot, line, id?}.
  final List<Map<String, dynamic>> upcoming;
}

/// Conversation memory carried from one message to the next.
class ConvState {
  const ConvState({this.venue, this.intent, this.date, this.minutes, this.party, this.occasion, this.lastCard, this.turns = 0, this.asked});
  final String? venue, intent, occasion, lastCard, asked;
  final DateTime? date;
  final int? minutes, party;
  final int turns;

  ConvState copy({String? venue, String? intent, DateTime? date, int? minutes, int? party, String? occasion, String? lastCard, int? turns, String? asked, bool clearAsk = false}) =>
      ConvState(
        venue: venue ?? this.venue,
        intent: intent ?? this.intent,
        date: date ?? this.date,
        minutes: minutes ?? this.minutes,
        party: party ?? this.party,
        occasion: occasion ?? this.occasion,
        lastCard: lastCard ?? this.lastCard,
        turns: turns ?? this.turns,
        asked: clearAsk ? null : (asked ?? this.asked),
      );

  Map<String, dynamic> toJson() => {
        'venue': venue,
        'intent': intent,
        'date': date?.toIso8601String(),
        'minutes': minutes,
        'party': party,
        'occasion': occasion,
        'lastCard': lastCard,
        'turns': turns,
        'asked': asked,
      };
  factory ConvState.fromJson(Map<String, dynamic> j) => ConvState(
        venue: j['venue'] as String?,
        intent: j['intent'] as String?,
        date: j['date'] == null ? null : DateTime.tryParse(j['date'] as String),
        minutes: j['minutes'] as int?,
        party: j['party'] as int?,
        occasion: j['occasion'] as String?,
        lastCard: j['lastCard'] as String?,
        turns: (j['turns'] as int?) ?? 0,
        asked: j['asked'] as String?,
      );
}

class Reply {
  Reply(this.text, {this.card, this.chips = const [], required this.intent, this.confidence = 1, required this.state});
  final String text;
  final Map<String, dynamic>? card;
  final List<String> chips;
  final String intent;
  final double confidence;
  final ConvState state;
  @override
  String toString() => '[$intent ${confidence.toStringAsFixed(2)}] $text${card == null ? '' : ' {${card!['type']}}'}';
}

bool _re(String p, String t) => RegExp(p).hasMatch(t);

class Concierge {
  Concierge(this.kb)
      : _syn = Synonyms(kb.synonyms),
        _index = Bm25Index(_docs(kb), synonyms: Synonyms(kb.synonyms));

  final KnowledgeBase kb;
  final Synonyms _syn;
  final Bm25Index _index;

  static List<Doc> _docs(KnowledgeBase kb) => [
        for (final f in kb.faqs) Doc(f.id, 'faq', {for (final q in f.questions) q: 3.0, f.answer: 0.25, for (final t in f.tags) t: 1.5}),
        for (final d in kb.dishes)
          Doc(d.name, 'dish', {d.name: 3.0, d.description: 1.0, for (final t in d.tags) t: 1.5, kb.venue(d.venue)?.short ?? d.venue: 0.8}),
        for (final v in kb.venues)
          Doc(v.key, 'venue', {v.name: 2.0, for (final a in v.aliases) a: 2.0, v.vibe: 1.0, v.picks: 0.8, for (final t in v.tags) t: 2.0, v.where: 0.5}),
        for (final e in kb.events) Doc(e.title, 'event', {e.title: 2.5, e.about: 1.0, e.where: 0.6, e.when: 0.6}),
      ];

  String get greetingTemplate => kb.persona.greeting;

  String greeting(ConciergeContext ctx) {
    final h = ctx.now.hour;
    final part = h < 12 ? 'morning' : (h < 17 ? 'afternoon' : 'evening');
    return _fill(kb.persona.greeting, ctx, extra: {'part': part});
  }

  // ---------------------------------------------------------------------------------------------
  String _fill(String tpl, ConciergeContext ctx, {Venue? v, Map<String, String> extra = const {}}) {
    var s = tpl;
    final vals = <String, String>{
      'first': ctx.firstName.isEmpty ? 'there' : ctx.firstName,
      'name': kb.persona.name,
      'role': kb.persona.role,
      'tier': ctx.tierName ?? 'member',
      'points': ctx.points?.toString() ?? '0',
      'points_label': ctx.pointsLabel,
      'points_value': ctx.pointsValueCents == null ? '' : '\$${(ctx.pointsValueCents! / 100).toStringAsFixed(2)}',
      'perk': ctx.perk ?? '',
      if (v != null) ...{
        'venue': v.name,
        'short': v.short,
        'address': v.address,
        'where': v.where,
        'phone': v.phone,
        'hours': v.hours,
        'dress': v.dress,
        'vibe': v.vibe,
        'picks': v.picks,
        'happy_hour': v.happyHour,
      },
      ...extra,
    };
    vals.forEach((k, val) => s = s.replaceAll('{$k}', val));
    return s.replaceAll(RegExp(r'\{[a-z_]+\}'), '').replaceAll(RegExp(r' {2,}'), ' ').replaceAll(' .', '.').trim();
  }

  String _p(String key, String d) => kb.phrase(key, d);

  /// Restaurant named in the text (name, short name or alias; typo tolerant).
  Venue? findVenue(String text) {
    final w = words(text);
    Venue? best;
    var bestLen = 0;
    for (final v in kb.venues) {
      for (final name in {v.name, v.short, ...v.aliases}) {
        final n = words(name).length;
        if (n == 0) continue;
        if (containsPhrase(w, name, fuzzy: name.length >= 5) && n * 10 + name.length > bestLen) {
          best = v;
          bestLen = n * 10 + name.length;
        }
      }
    }
    return best;
  }

  /// Venues whose tags/vibe best fit the request ("italian", "lake", "halal", "sushi").
  Venue? _fitVenue(String text, {bool reservableOnly = false}) {
    final hits = _index.search(text, kinds: {'venue'}, limit: 3);
    for (final h in hits) {
      final v = kb.venue(h.doc.id);
      if (v == null || v.soon || (reservableOnly && !v.reservable)) continue;
      if (h.score >= 1.2) return v;
    }
    return null;
  }

  // ---- opening hours ------------------------------------------------------------------------------
  String _openLine(Venue v, DateTime now, DateTime? day) {
    final d = day ?? DateTime(now.year, now.month, now.day);
    final today = DateTime(now.year, now.month, now.day);
    final isToday = d == today;
    final dow = d.weekday % 7;
    final h = v.hoursOn(dow);
    const names = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
    if (v.soon) return _fill(_p('venue_soon', '{short} is opening soon. Ask me again closer to opening and I\'ll get you in first.'), _noCtx(now), v: v);
    if (h == null) {
      if (v.open.isEmpty) return '${v.short}\'s hours: ${v.hours}.';
      for (var i = 1; i <= 7; i++) {
        final n = v.hoursOn((dow + i) % 7);
        if (n != null) return '${v.short} is closed ${isToday ? 'today' : 'on ${names[dow]}s'}. It\'s open ${names[(dow + i) % 7]} from ${clock(n.$1)}.';
      }
      return '${v.short}\'s hours: ${v.hours}.';
    }
    final nowMin = now.hour * 60 + now.minute;
    if (isToday) {
      if (nowMin < h.$1) return '${v.short} opens today at ${clock(h.$1)} and the kitchen goes until ${clock(h.$2)}.';
      if (nowMin < h.$2) return 'Yes, ${v.short} is open right now, until ${clock(h.$2)} tonight.';
      final n = v.hoursOn((dow + 1) % 7);
      return '${v.short} has closed for tonight (it closed at ${clock(h.$2)}).${n == null ? '' : ' Tomorrow it opens at ${clock(n.$1)}.'}';
    }
    return 'On ${names[dow]} ${v.short} is open ${clock(h.$1)} to ${clock(h.$2)}.';
  }

  ConciergeContext _noCtx(DateTime now) => ConciergeContext(now: now);

  // ---- cards ----------------------------------------------------------------------------------------
  String _ymd(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// A table suggestion that respects the restaurant's hours. Returns the card and a note when the
  /// time had to move.
  (Map<String, dynamic>, String) _book(Venue v, ConciergeContext ctx, {DateTime? date, int? minutes, int? party, String occ = '', String note = ''}) {
    final now = ctx.now;
    final today = DateTime(now.year, now.month, now.day);
    var d = date ?? today;
    var m = minutes ?? parseClock(kb.persona.defaultTime) ?? 19 * 60 + 30;
    var adj = '';
    final p = party ?? kb.persona.defaultParty;
    if (v.open.isNotEmpty) {
      var h = v.hoursOn(d.weekday % 7);
      if (h == null) {
        for (var i = 1; i <= 7 && h == null; i++) {
          final nd = d.add(Duration(days: i));
          h = v.hoursOn(nd.weekday % 7);
          if (h != null) {
            adj = '${v.short} is closed ${d == today ? 'today' : 'that day'}, so I went with ${dayLabel(nd, now).toLowerCase()} instead. ';
            d = nd;
          }
        }
      }
      if (h != null) {
        final last = h.$2 - 60;
        final earliestToday = d == today ? ((now.hour * 60 + now.minute + 75) ~/ 15) * 15 : 0;
        if (m > last) {
          adj += 'Last seating at ${v.short} is around ${clock(last)}, so I held that. ';
          m = last;
        }
        if (m < h.$1) {
          adj += '${v.short} opens at ${clock(h.$1)}, so I held the first table. ';
          m = h.$1;
        }
        if (d == today && m < earliestToday) {
          if (earliestToday <= last) {
            adj += 'The earliest I can get you in tonight is ${clock(earliestToday)}. ';
            m = earliestToday;
          } else {
            final nd = d.add(const Duration(days: 1));
            adj += 'Tonight is booked up at ${v.short}, so I looked at ${dayLabel(nd, now).toLowerCase()}. ';
            d = nd;
          }
        }
      }
    }
    final perkNote = ctx.perk == null || ctx.perk!.isEmpty ? '' : ctx.perk!;
    return (
      {
        'type': 'book',
        'venue_key': v.key,
        if (v.storeId != null) 'store_id': v.storeId,
        'spot': v.name,
        'date': _ymd(d),
        'time': '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}',
        'party': p,
        'line': '${dayLabel(d, now)} · ${clockFull(m)} · $p ${p == 1 ? 'guest' : 'guests'}',
        'occ': occ,
        'note': note.isNotEmpty ? note : (occ.isNotEmpty ? 'I\'ll let the team know it\'s your ${occ.toLowerCase()} before you arrive.' : perkNote),
        'open': true,
      },
      adj
    );
  }

  Map<String, dynamic> _order(Venue v, String? mode) =>
      {'type': 'order', 'venue_key': v.key, if (v.storeId != null) 'store_id': v.storeId, 'spot': v.name, 'del': mode != 'PICKUP', 'open': true};

  Map<String, dynamic> _info(Venue v) => {'type': 'info', 'key': v.key, 'venue_key': v.key, if (v.storeId != null) 'store_id': v.storeId};

  // ---------------------------------------------------------------------------------------------
  Reply reply(String input, ConvState st, ConciergeContext ctx) {
    final text = input.trim();
    final t = normalize(text);
    final s = extractSlots(text, ctx.now);
    final named = findVenue(text);
    final turns = st.turns + 1;
    var state = st.copy(
      turns: turns,
      venue: named?.key,
      date: s.date,
      minutes: s.minutes,
      party: s.party,
      occasion: s.occasion,
    );

    Reply out(String txt, String intent, {Map<String, dynamic>? card, List<String> chips = const [], double conf = 1, String? asked, bool clearAsk = true}) {
      var c = card;
      var reply = txt;
      // Don't show the same card twice in a row; point back to it instead.
      final key = c == null ? null : '${c['type']}|${c['spot'] ?? c['key'] ?? c['title']}|${c['line'] ?? ''}|${c['del'] ?? ''}';
      if (c != null && key == st.lastCard && c['type'] != 'macro') {
        c = null;
        reply = '$reply ${_p('card_still_up', 'It\'s still up there whenever you\'re ready.')}';
      }
      return Reply(reply.trim(),
          card: c,
          chips: chips,
          intent: intent,
          confidence: conf,
          state: state.copy(intent: intent, lastCard: key ?? st.lastCard, asked: asked, clearAsk: asked == null && clearAsk));
    }

    if (t.isEmpty) return out(greeting(ctx), 'greet');

    // ---- small talk --------------------------------------------------------------------------------
    final short = t.length < 40;
    if (short && _re(r"^(hi|hey|hello|hiya|yo|sup|heyy+|howdy|good (morning|afternoon|evening)|what'?s up|whats good)\b", t) && s.isEmpty && named == null) {
      final topic = switch (st.intent) {
        'book' => st.venue == null ? '' : 'your table at ${kb.venue(st.venue)?.short}',
        'order' => st.venue == null ? '' : 'your order from ${kb.venue(st.venue)?.short}',
        'private' => 'your event',
        'plan' => 'the night we mapped out',
        _ => '',
      };
      return out(
          st.turns > 0
              ? (topic.isNotEmpty ? 'Hey again! Still on $topic? Give me the next detail, or switch it up.' : 'Hey again. What else can I set up for you?')
              : greeting(ctx),
          'greet',
          chips: kb.persona.prompts.take(3).toList());
    }
    if (short && _re(r'^(thanks|thank you|thx|ty|tysm|cool|perfect|awesome|amazing|great|ok|okay|k|sounds good|love it|nice|got it|bet)\b', t) && named == null && s.isEmpty) {
      return out(_p('thanks', 'Anytime. Holler if you want to change anything or line up the rest of the night.'), 'thanks');
    }
    if (_re(r"who are you|what'?s your name|your name|are you (a )?(bot|robot|human|real|person|ai)|what can you do|what do you do|^help$|how does this work", t)) {
      return out(
          _fill(_p('identity', 'I\'m {name}, {role}. I can find you a table, start an order, tell you hours and what to eat, plan a night out, check your {points_label}, and pass event inquiries to our team. What do you need?'), ctx),
          'identity',
          chips: kb.persona.prompts.take(4).toList());
    }
    if (short && _re(r"how are (you|u)|how'?s it going|how you doing|hows your day", t)) {
      return out(_p('how_are_you', 'Doing great, thanks for asking. Better once we figure out your plans. Where\'s the night taking you?'), 'smalltalk');
    }
    if (_re(r'(talk|speak|chat) (to|with) (a |an )?(human|person|someone|manager|staff|real person)|customer service|complain', t)) {
      final v = named ?? kb.venue(st.venue);
      return out(
          v != null && v.phone.isNotEmpty && !v.phone.toLowerCase().contains('soon')
              ? 'Of course. The team at ${v.short} can help directly at ${v.phone}. ${kb.persona.handoff}'
              : _p('handoff', 'Of course. Tell me which restaurant and I\'ll give you their number, or call the restaurant directly. ${kb.persona.handoff}'),
          'handoff',
          card: v == null ? null : _info(v));
    }

    // ---- follow-ups that only add details ("tomorrow at 8", "make it 6") ----------------------------
    final onlyDetails = !s.isEmpty &&
        _re(r'^(?:(?:make it|change (it )?to|actually|how about|what about|instead|ok|okay|and|maybe|can we do|can you do|do|try|for|at|on|this|next|a|the|party of|table for|us|people|guests|ppl|of|pm|am|o\x27?clock|tonight|today|tomorrow|weekend|instead|please|then|[a-z]*day|[0-9:]+|one|two|three|four|five|six|seven|eight|nine|ten|twelve|couple|jan\w*|feb\w*|mar\w*|apr\w*|may|jun\w*|jul\w*|aug\w*|sep\w*|oct\w*|nov\w*|dec\w*|st|nd|rd|th|\?|,)\s*)+$',
            t.replaceAll(RegExp(r'[?!.]'), ''));
    if ((onlyDetails || (named != null && words(text).length <= 4 && _re(r'^(what about|how about|and|or|maybe|instead)', t))) &&
        (st.intent == 'book' || st.intent == 'topic' || st.asked == 'book')) {
      final v = named ?? kb.venue(st.venue);
      if (v != null) {
        final (card, adj) = _book(v, ctx,
            date: s.date ?? st.date, minutes: s.minutes ?? st.minutes, party: s.party ?? st.party, occ: s.occasion ?? st.occasion ?? '');
        state = state.copy(venue: v.key, date: DateTime.parse(card['date'] as String), minutes: parseClock(card['time'] as String), party: card['party'] as int);
        return out('$adj${_p('book_updated', 'Done. Updated below.')}', 'book', card: card, chips: const ['Book it', 'Try a different time', 'What should I order?']);
      }
    }
    if ((onlyDetails || words(text).length <= 5) && st.intent == 'order' && s.mode != null && st.venue != null && named == null) {
      final v = kb.venue(st.venue)!;
      return out(s.mode == 'PICKUP' ? 'Pickup it is. ${v.short} will have it ready.' : 'Delivery it is.', 'order', card: _order(v, s.mode));
    }

    // ---- knowledge: topics (keywords) ------------------------------------------------------------
    final w = words(text);
    Topic? topic;
    var topicScore = 0;
    for (final tp in kb.topics) {
      var hits = 0;
      for (final k in tp.keywords) {
        if (containsPhrase(w, k)) hits++;
      }
      if (hits == 0) continue;
      if (tp.requires.isNotEmpty && !tp.requires.any((k) => containsPhrase(w, k))) continue;
      final sc = hits * 10 + tp.priority;
      if (sc > topicScore) {
        topic = tp;
        topicScore = sc;
      }
    }

    // ---- intents -----------------------------------------------------------------------------------
    final wantsBook = _re(r'\b(book|booking|reserve|reservation|reservations|rez|res|table|seat|seating|get (us|me) in|availability|available)\b', t);
    final wantsOrder = _re(r'\b(order|ordering|deliver|delivery|carry ?out|pick ?up|takeout|take out|to go|hungry|grab food|food to)\b', t) && !_re(r'order (of|at the table)', t) && !_re(r"what (should|do) (i|we) (order|get)|what to (order|get)|what'?s good", t);
    final wantsHours = _re(r'\b(hours?|open|opens|opening|close|closes|closing|still open)\b', t);
    final wantsInfo = _re(r'\b(phone|number|call|address|where is|located|location|directions|dress|dress code|attire|parking|park|valet|wear)\b', t);
    final wantsNutrition = _re(r'\b(insulin|carbs?|macros?|calories|calorie|protein|nutrition|nutritional|fat|kcal)\b', t);
    final wantsPrivate = _re(r'private|buyout|buy out|rehearsal|shower|corporate|company (party|dinner|event)|holiday party|banquet|reception|wedding|graduation party|host(ing)? an? |our event|an event|event for|large group|big group', t) ||
        (s.headcount != null && s.headcount! > 20);
    final wantsEvents = _re(r"\b(events?|what'?s (on|happening|going on)|going on|happening|socials?|live music|jazz|dj|this week|lineup|line-up)\b", t);
    final wantsPlan = _re(r'\b(plan|planning|curate|night out|itinerary|where should (we|i) go|what should (we|i) do|evening out|bar hop|crawl)\b', t);
    final wantsPoints = _re(r'\b(points?|rewards?|tier|level|status|balance|loyalty|member(ship)?|the cut|diamond|gold|perks?)\b', t) && !_re(r'members?-only night', t);
    final wantsOffers = _re(r'\b(offers?|deals?|promos?|promo code|discounts?|coupons?|specials?|savings)\b', t);
    final wantsGift = _re(r'gift ?cards?|egift', t);
    final wantsHappy = _re(r'happy hour|happy-hour', t);
    final wantsCancel = _re(r'\b(cancel|cancellation|reschedule|change my (reservation|booking|table)|modify|move my (reservation|booking))\b', t) && !_re(r'policy|fee|refund|deposit|how (do|can) (i|you)', t);
    final wantsMenu = _re(r"\b(menu|what'?s good|what to (order|get|eat)|what should (i|we) (order|get|eat)|signature|best (dish|thing|item)|must try|recommend(ation)? (a )?(dish|something to eat)|do (you|they) (have|serve)|dishes?)\b", t);
    final wantsDiet = _re(r'\b(allerg\w*|gluten|celiac|vegan|vegetarian|halal|kosher|nut|nuts|dairy|lactose|shellfish|pescatarian|keto|dietary)\b', t);
    final wantsRecommend = _re(r'\b(where (should|can|to)|recommend|suggest|best place|spot for|somewhere|ideas?|which (one|restaurant|place))\b', t);
    final whenDay = s.date;

    // nutrition for a dish
    if (wantsNutrition) {
      final hits = _index.search(text, kinds: {'dish'}, limit: 1);
      final d = hits.isEmpty ? kb.dishes.where((x) => x.calories != null).firstOrNull : kb.dishes.firstWhere((x) => x.name == hits.first.doc.id);
      if (d != null) {
        final v = kb.venue(d.venue);
        final stats = [
          if (d.carbs != null) {'k': 'Carbs', 'v': d.carbs},
          if (d.protein != null) {'k': 'Protein', 'v': d.protein},
          if (d.fat != null) {'k': 'Fat', 'v': d.fat},
          if (d.calories != null) {'k': 'Calories', 'v': d.calories},
        ];
        if (stats.isEmpty) {
          return out('I don\'t have the numbers for the ${d.name} yet. The team at ${v?.short ?? 'the restaurant'} can tell you exactly${v?.phone.isNotEmpty == true ? ' at ${v!.phone}' : ''}.', 'nutrition');
        }
        state = state.copy(venue: v?.key);
        return out(_p('nutrition', 'Here are the numbers on the {dish}, so you and your care team\'s plan are all set.').replaceAll('{dish}', d.name), 'nutrition',
            card: {'type': 'macro', 'title': '${v?.short ?? ''} · ${d.name}', 'stats': stats}, chips: ['Order the ${d.name}', 'Lower-carb options?']);
      }
    }

    if (wantsCancel) {
      if (ctx.upcoming.isNotEmpty) {
        final u = ctx.upcoming.first;
        return out('You have ${u['spot']} on ${u['line']}. Open it in Reserve → Upcoming to change or cancel it; OpenTable is updated right away.', 'cancel',
            card: {'type': 'manage', 'id': u['id'], 'spot': u['spot'], 'line': u['line']});
      }
      return out(_p('cancel_none', 'I don\'t see an upcoming reservation on your account. If you booked by phone or on OpenTable, it shows up here within a few minutes. You can also call the restaurant directly.'), 'cancel');
    }

    if (wantsHappy) {
      final v = named ?? kb.venue(st.venue);
      if (v != null) {
        state = state.copy(venue: v.key);
        return out(v.happyHour.isNotEmpty ? v.happyHour : '${v.short} doesn\'t run a happy hour right now.', 'happy_hour', card: _info(v));
      }
      final list = kb.venues.where((x) => x.happyHour.isNotEmpty && !x.soon).map((x) => '• ${x.happyHour}').join('\n');
      return out(list.isEmpty ? 'None of our spots are running a happy hour right now.' : 'Here\'s happy hour across PCD:\n$list', 'happy_hour');
    }

    if (wantsPoints && !wantsBook && !wantsOrder) {
      if (!ctx.member) {
        return out(_p('points_guest', 'Join The Cut and you earn on every visit and order: points add up to money off, free dishes and members-only nights. Sign up from your profile; it takes a minute.'), 'points',
            chips: const ['How do points work?']);
      }
      final tierBit = ctx.tierName == null ? '' : ' You\'re ${ctx.tierName}';
      final next = ctx.nextTierName != null && ctx.toNextTier != null && ctx.toNextTier! > 0
          ? ', ${ctx.toNextTier} ${ctx.pointsLabel} from ${ctx.nextTierName}.'
          : (tierBit.isEmpty ? '' : '.');
      final worth = ctx.pointsValueCents != null && ctx.pointsValueCents! > 0 ? ' That\'s worth \$${(ctx.pointsValueCents! / 100).toStringAsFixed(2)} off.' : '';
      final how = _re(r'how (do|does|to)|work|earn|redeem|use', t)
          ? ' ${_fill(_p('points_how', 'You earn {rate} {points_label} for every \$1 you spend, and you can use them at checkout or trade them for rewards in your wallet.'), ctx, extra: {'rate': '${ctx.earnRate ?? 1}'})}'
          : '';
      return out('You have ${ctx.points ?? 0} ${ctx.pointsLabel}.$worth$tierBit$next$how', 'points', card: {'type': 'rewards'}, chips: const ['Show my rewards', 'How do I earn more?']);
    }

    if (wantsOffers) {
      if (ctx.offers.isEmpty) return out(_p('offers_none', 'No offers running right now. Members get first word when there are, so keep notifications on.'), 'offers');
      final lines = ctx.offers.take(4).map((o) => '• ${o['title']}${(o['subtitle'] ?? '').toString().isNotEmpty ? ': ${o['subtitle']}' : ''}${o['code'] != null ? ' (code ${o['code']})' : ''}').join('\n');
      return out('Here\'s what\'s on right now:\n$lines', 'offers', card: {'type': 'offers'});
    }

    if (wantsGift) {
      return out(_p('gift', 'Gift cards work at every PCD restaurant. Buy or check a balance in Wallet → Gift cards, and they can be used on app orders too.'), 'gift', card: {'type': 'wallet'});
    }

    if ((wantsHours || wantsInfo) && !wantsBook && !wantsOrder && !wantsHappy) {
      final v = named ?? kb.venue(st.venue);
      if (v != null) {
        state = state.copy(venue: v.key);
        final parts = <String>[];
        if (wantsHours) parts.add(_openLine(v, ctx.now, whenDay));
        if (_re(r'address|where is|located|location|directions', t)) parts.add('It\'s at ${v.address}${v.where.isNotEmpty ? ', ${v.where}' : ''}.');
        if (_re(r'phone|number|call', t)) parts.add('Call them at ${v.phone}.');
        if (_re(r'dress|attire|wear', t)) parts.add('Dress code: ${v.dress}.');
        if (_re(r'park|valet', t)) {
          final pf = kb.faqs.where((f) => f.venue == v.key && f.tags.contains('parking')).firstOrNull;
          parts.add(pf?.answer ?? 'Parking details are on the card below; the host stand can help when you arrive.');
        }
        if (parts.isEmpty) parts.add('${v.short} is ${v.where}. Hours: ${v.hours}.');
        return out(parts.join(' '), 'info', card: _info(v), chips: [if (v.reservable) 'Book a table at ${v.short}', 'What should I order?']);
      }
      if (wantsHours) {
        final lines = kb.venues.where((x) => !x.soon).map((x) => '• ${_openLine(x, ctx.now, whenDay)}').join('\n');
        return out('Here\'s where everyone stands:\n$lines', 'info', chips: const ['Book a table']);
      }
      final gf = _bestFaq(text, minScore: 1.8);
      if (gf != null) return out(_fill(gf.answer, ctx, v: kb.venue(gf.venue)), 'faq', card: gf.card, chips: gf.chips);
      return out('Which restaurant? ${kb.venues.where((x) => !x.soon).map((x) => x.short).join(', ')}.', 'info', asked: 'info');
    }

    if (wantsOrder && !wantsBook) {
      final v = named ?? kb.venue(st.venue) ?? _fitVenue(text) ?? kb.venues.where((x) => x.orderable && !x.soon).firstOrNull;
      if (v != null) {
        state = state.copy(venue: v.key);
        if (!v.orderable || v.soon) return out('${v.short} isn\'t taking app orders yet. ${_p('order_alt', 'Want me to pull up another PCD kitchen?')}', 'order');
        return out(
            _fill(_p('order', 'Say less. I pulled up {short} below; your favorites are a tap away.{perk_line}'), ctx, v: v,
                extra: {'perk_line': ctx.perk == null || ctx.perk!.isEmpty ? '' : ' ${ctx.perk} applies.'}),
            'order',
            card: _order(v, s.mode),
            chips: const ['Delivery or pickup?', 'What\'s good there?']);
      }
    }

    if (wantsPrivate && !(topic != null && topic.card == 'book' && !wantsBook && s.headcount == null)) {
      final n = s.headcount;
      final when = s.dayWord == null ? '' : ' ${s.dayWord}';
      final big = n == null ? '' : (n >= 60 ? _p('private_large', ' That\'s a big one, and our larger rooms handle groups like that beautifully.') : (n >= 20 ? _p('private_mid', ' That\'s a great size for one of our private rooms.') : _p('private_small', ' That\'s an easy one to host.')));
      final isBrunch = t.contains('brunch');
      state = state.copy(intent: 'private');
      return out(
          '${n != null ? '$n guests, love it.' : 'Love this.'}$big ${_p('private', 'Tell me the date, headcount and the vibe you want, then send the inquiry below and our events team will come back with options and menus.')}',
          'private',
          card: {'type': 'private', 'topic': 'that${when.isEmpty ? '' : when} ${isBrunch ? 'brunch' : 'event'}', 'title': '${isBrunch ? 'Private brunch' : 'Your event'}${when.isEmpty ? '' : ' ·$when'}', if (n != null) 'guests': n},
          chips: const ['What rooms do you have?', 'Can we see menus?']);
    }
    if (st.intent == 'private' && (s.headcount != null || s.date != null || _re(r'guest|people|budget|room|menu|bar|space|outdoor|patio|indoor|dj|music|date', t)) && named == null && !wantsBook && !wantsOrder) {
      final n = s.headcount;
      return out(
          '${n != null ? '$n guests, got it. ' : 'Got it. '}${n != null && n >= 60 ? _p('private_large', 'That\'s a big one, and our larger rooms handle groups like that beautifully.') : n != null && n >= 20 ? _p('private_mid', 'That\'s a great size for one of our private rooms.') : ''} ${_p('private_follow', 'Pop that into the inquiry above and our events team will take it from there.')}',
          'private');
    }

    if (wantsEvents && !wantsBook && topic == null) {
      if (kb.events.isEmpty) return out('Nothing on the calendar right now. I\'ll let you know when something\'s coming.', 'events');
      final lines = kb.events.take(4).map((e) => '• ${e.title}${e.when.isNotEmpty ? ', ${e.when}' : ''}${e.where.isNotEmpty ? ' at ${e.where}' : ''}').join('\n');
      return out('Here\'s the lineup:\n$lines', 'events', card: {'type': 'events'}, chips: const ['RSVP', 'Book dinner before']);
    }

    // ---- a recognised situation ------------------------------------------------------------------
    if (topic != null && !(wantsBook && named != null && topic.venue != named.key && topic.card == 'book')) {
      final v = kb.venue(topic.venue) ?? named;
      final occ = s.occasion ?? topic.occasion;
      Map<String, dynamic>? card;
      var adj = '';
      switch (topic.card) {
        case 'book':
          if (v != null) {
            final tm = s.minutes ?? (topic.time == null ? null : parseClock(topic.time!));
            final r = _book(v, ctx, date: s.date ?? st.date, minutes: tm, party: s.party ?? st.party, occ: occ, note: _fill(topic.note, ctx, v: v));
            card = r.$1;
            adj = r.$2;
          }
        case 'order':
          if (v != null) card = _order(v, s.mode);
        case 'info':
          if (v != null) card = _info(v);
        case 'events':
          card = {'type': 'events'};
        case 'private':
          card = {'type': 'private', 'topic': 'your event', 'title': 'Your event'};
        case 'plan':
          if (topic.plan != null) card = {'type': 'plan', ...topic.plan!};
      }
      state = state.copy(venue: v?.key ?? (topic.plan?['first'] as String?), occasion: occ.isEmpty ? null : occ);
      final greet = occ == 'Anniversary' ? 'Happy anniversary! ' : (occ == 'Birthday' ? 'Happy birthday! ' : '');
      final dayHint = s.dayWord == null ? 'tonight' : s.dayWord!;
      return out(
          '$greet$adj${_fill(topic.answer, ctx, v: v, extra: {'day': dayHint, 'time': card?['line']?.toString().split(' · ').elementAtOrNull(1) ?? ''})}',
          topic.card == 'book' ? 'book' : 'topic',
          card: card,
          chips: topic.chips.isNotEmpty ? topic.chips : (card?['type'] == 'book' ? const ['Book it', 'Make it later', 'What should I order there?'] : const []));
    }

    if (wantsPlan) {
      final plan = kb.topics.where((x) => x.plan != null).firstOrNull;
      if (plan != null) {
        final v = kb.venue(plan.plan!['first'] as String?);
        state = state.copy(venue: v?.key);
        return out(_fill(plan.answer, ctx, v: v), 'plan', card: {'type': 'plan', ...plan.plan!}, chips: ['Book ${v?.short ?? 'it'}', 'Somewhere on the lake instead']);
      }
    }

    // ---- menu questions ----------------------------------------------------------------------------
    if (wantsMenu || wantsDiet) {
      final v = named ?? kb.venue(st.venue);
      if (wantsDiet) {
        final f = _bestFaq(text, minScore: 2.0);
        if (f != null) {
          final fv = kb.venue(f.venue) ?? v;
          return out(_fill(f.answer, ctx, v: fv), 'faq', card: f.card ?? (fv == null ? null : _info(fv)), chips: f.chips);
        }
      }
      final pool = kb.dishes.where((d) => v == null || d.venue == v.key).toList();
      final hits = _index.search(text, kinds: {'dish'}, limit: 6).map((h) => kb.dishes.firstWhere((d) => d.name == h.doc.id)).where((d) => v == null || d.venue == v.key).toList();
      if (v != null) {
        state = state.copy(venue: v.key);
        final picks = hits.isNotEmpty ? hits.take(3).map((d) => d.name).join(', ') : v.picks;
        return out('At ${v.short}, don\'t skip $picks.${wantsDiet ? ' Tell your server about any allergies; the kitchen will take care of you.' : ''}', 'menu',
            card: _order(v, null), chips: ['Book a table at ${v.short}', 'Order from ${v.short}']);
      }
      if (hits.isNotEmpty) {
        final d = hits.first;
        final dv = kb.venue(d.venue);
        state = state.copy(venue: dv?.key);
        return out('The ${d.name} at ${dv?.short ?? d.venue}${d.description.isNotEmpty ? ': ${d.description}' : ''}${d.price != null ? ' (\$${d.price})' : ''}.', 'menu',
            card: dv == null ? null : _order(dv, null), chips: ['Order it', if (dv != null) 'Book ${dv.short}']);
      }
      if (pool.isEmpty) {
        return out('Which restaurant are you thinking? ${kb.venues.where((x) => !x.soon).map((x) => x.short).join(', ')}.', 'menu', asked: 'menu');
      }
    }

    // ---- "where's good for sushi?", "best steak in Detroit" ------------------------------------------
    final asksForPlace = wantsRecommend || _re(r'\b(best|good|great|top|favorite|favourite|nice|craving|in the mood for)\b', t);
    if (asksForPlace && !wantsBook && !wantsHours && !wantsInfo) {
      final fit = named ?? _fitVenue(text, reservableOnly: true);
      if (fit != null) {
        final occ = s.occasion ?? '';
        final (card, adj) = _book(fit, ctx, date: s.date, minutes: s.minutes, party: s.party, occ: occ);
        state = state.copy(venue: fit.key);
        return out('$adj${fit.short} is the one. ${fit.vibe} Don\'t skip ${fit.picks}. I\'ve held a table below if you want it.', 'book',
            card: card, chips: ['Book it', 'Order from ${fit.short}', 'Somewhere else?'], conf: 0.8);
      }
    }

    // ---- FAQ ---------------------------------------------------------------------------------------
    final bookCtx = wantsBook && (named != null || st.venue != null);
    final faq = bookCtx ? null : _bestFaq(text, minScore: wantsBook ? 4.0 : 2.4);
    if (faq != null) {
      final fv = kb.venue(faq.venue) ?? named;
      return out(_fill(faq.answer, ctx, v: fv), 'faq', card: faq.card ?? (fv == null ? null : null), chips: faq.chips);
    }

    // ---- a table -----------------------------------------------------------------------------------
    if (wantsBook || named != null || (st.asked == 'venue' && (s.occasion != null || wantsRecommend))) {
      final v = named ?? kb.venue(st.venue) ?? _fitVenue(text, reservableOnly: true);
      if (v == null) {
        state = state.copy(intent: 'book');
        return out(
            _p('ask_venue', 'Happy to. Which spot are you feeling, or tell me the vibe (steak, Italian, sushi, a tavern night, something on the lake) and I\'ll pick.'),
            'book',
            asked: 'venue',
            chips: kb.venues.where((x) => x.reservable && !x.soon).take(4).map((x) => x.short).toList());
      }
      if (v.soon) return out(_openLine(v, ctx.now, null), 'info', card: _info(v));
      if (!v.reservable) return out('${v.short} doesn\'t take reservations; just walk in. ${_openLine(v, ctx.now, s.date)}', 'info', card: _info(v));
      final occ = s.occasion ?? st.occasion ?? '';
      final (card, adj) = _book(v, ctx, date: s.date ?? st.date, minutes: s.minutes ?? st.minutes, party: s.party ?? st.party, occ: occ);
      state = state.copy(venue: v.key, date: DateTime.parse(card['date'] as String), party: card['party'] as int);
      final missing = s.party == null && st.party == null ? ' How many of you?' : '';
      final why = named != null ? '${v.short} is a great call. ${v.vibe}' : _p('book_fit', '{short} fits that perfectly. {vibe}');
      return out('${occ == 'Anniversary' ? 'Happy anniversary! ' : occ == 'Birthday' ? 'Happy birthday! ' : ''}$adj${_fill(why, ctx, v: v)} Don\'t skip ${v.picks}. I\'ve held this below.$missing', 'book',
          card: card, chips: const ['Book it', 'Different time', 'What should I order?'], asked: missing.isEmpty ? null : 'book', clearAsk: missing.isEmpty);
    }

    // ---- recommendations by vibe ----------------------------------------------------------------
    final fit = _fitVenue(text);
    if (fit != null && (wantsRecommend || s.occasion != null || tokens(text).length <= 6)) {
      final occ = s.occasion ?? '';
      final (card, adj) = _book(fit, ctx, date: s.date, minutes: s.minutes, party: s.party, occ: occ);
      state = state.copy(venue: fit.key);
      return out('$adj${fit.short} is the one. ${fit.vibe} Don\'t skip ${fit.picks}. I\'ve held a table below.', 'book', card: card, chips: const ['Book it', 'Somewhere else?'], conf: 0.7);
    }

    // ---- last resort: closest FAQ, else steer ----------------------------------------------------
    final weak = _bestFaq(text, minScore: 1.2);
    if (weak != null) {
      return out('${_fill(weak.answer, ctx, v: kb.venue(weak.venue))}', 'faq', conf: 0.5, chips: weak.chips);
    }
    return out(_fill(kb.persona.fallback, ctx), 'fallback', conf: 0.2, chips: kb.persona.prompts.take(3).toList());
  }

  Faq? _bestFaq(String text, {double minScore = 2.4}) {
    final hits = _index.search(text, kinds: {'faq'}, limit: 2);
    if (hits.isEmpty || hits.first.score < minScore) return null;
    if (_index.coverage(text, hits.first.doc) < 0.34) return null;
    return kb.faqs.firstWhere((f) => f.id == hits.first.doc.id);
  }

  /// Debug: the ranked documents for a query.
  List<Hit> explain(String query) => _index.search(query, limit: 8);

  /// Synonyms the engine is using (for the editor's preview).
  List<String> expand(String query) => _syn.expand(tokens(query));
}
