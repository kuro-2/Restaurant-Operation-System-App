// The concierge's knowledge base. Everything Prima knows and says is data: restaurants, answers to
// common questions, topics (game nights, anniversaries…), events, dishes, synonyms and her own voice.
// The restaurant edits it in PCD Kitchen → Concierge; the app merges the saved version over the
// defaults (by id/key), so a restaurant can change one answer without retyping the rest.

T? _as<T>(Object? v) => v is T ? v : null;
String _s(Object? v, [String d = '']) => v is String ? v : (v == null ? d : v.toString());
List<String> _ls(Object? v) => v is List ? v.map((e) => e.toString()).where((e) => e.isNotEmpty).toList() : const [];
Map<String, dynamic> _m(Object? v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

class Venue {
  Venue({
    required this.key,
    required this.name,
    required this.short,
    this.aliases = const [],
    this.address = '',
    this.where = '',
    this.phone = '',
    this.hours = '',
    this.open = const {},
    this.dress = '',
    this.vibe = '',
    this.picks = '',
    this.tags = const [],
    this.image = '',
    this.storeId,
    this.reservable = true,
    this.orderable = true,
    this.happyHour = '',
    this.soon = false,
  });
  final String key, name, short, address, where, phone, hours, dress, vibe, picks, image, happyHour;
  final List<String> aliases, tags;

  /// Opening times by weekday, Sunday = 0: {"0": ["16:00", "21:00"]}. Closing after midnight: "25:00".
  final Map<String, List<String>> open;
  final String? storeId;
  final bool reservable, orderable, soon;

  factory Venue.fromJson(Map<String, dynamic> j) => Venue(
        key: _s(j['key']),
        name: _s(j['name']),
        short: _s(j['short'], _s(j['name'])),
        aliases: _ls(j['aliases']),
        address: _s(j['address']),
        where: _s(j['where']),
        phone: _s(j['phone']),
        hours: _s(j['hours']),
        open: _m(j['open']).map((k, v) => MapEntry(k, _ls(v))),
        dress: _s(j['dress']),
        vibe: _s(j['vibe']),
        picks: _s(j['picks']),
        tags: _ls(j['tags']),
        image: _s(j['image']),
        storeId: _as<String>(j['store_id']),
        reservable: j['reservable'] != false,
        orderable: j['orderable'] != false,
        happyHour: _s(j['happy_hour']),
        soon: j['soon'] == true,
      );

  /// Minutes from midnight the kitchen opens / closes on [weekday] (Sunday = 0), or null when closed.
  (int, int)? hoursOn(int weekday) {
    final h = open['$weekday'];
    if (h == null || h.length < 2) return null;
    int mins(String t) {
      final p = t.split(':');
      return int.parse(p[0]) * 60 + (p.length > 1 ? int.parse(p[1]) : 0);
    }

    return (mins(h[0]), mins(h[1]));
  }
}

class Faq {
  Faq({required this.id, required this.questions, required this.answer, this.tags = const [], this.venue, this.card, this.chips = const []});
  final String id, answer;
  final List<String> questions, tags, chips;
  final String? venue;
  final Map<String, dynamic>? card;
  factory Faq.fromJson(Map<String, dynamic> j) => Faq(
        id: _s(j['id']),
        questions: _ls(j['questions']),
        answer: _s(j['answer']),
        tags: _ls(j['tags']),
        venue: _as<String>(j['venue']),
        card: j['card'] is Map ? _m(j['card']) : null,
        chips: _ls(j['chips']),
      );
}

/// A situation Prima recognises by keywords ("after the Red Wings game", "our anniversary") and the
/// suggestion she makes: a restaurant, a time and a card to act on.
class Topic {
  Topic({
    required this.id,
    required this.keywords,
    required this.answer,
    this.venue,
    this.time,
    this.note = '',
    this.card,
    this.occasion = '',
    this.priority = 0,
    this.plan,
    this.requires = const [],
    this.chips = const [],
  });
  final String id, answer, note, occasion;
  final List<String> keywords, requires, chips;
  final String? venue, time, card;
  final int priority;
  final Map<String, dynamic>? plan;
  factory Topic.fromJson(Map<String, dynamic> j) => Topic(
        id: _s(j['id']),
        keywords: _ls(j['keywords']),
        requires: _ls(j['requires']),
        answer: _s(j['answer']),
        venue: _as<String>(j['venue']),
        time: _as<String>(j['time']),
        note: _s(j['note']),
        card: _as<String>(j['card']),
        occasion: _s(j['occasion']),
        priority: (j['priority'] as num?)?.toInt() ?? 0,
        plan: j['plan'] is Map ? _m(j['plan']) : null,
        chips: _ls(j['chips']),
      );
}

class EventItem {
  EventItem({required this.title, this.when = '', this.where = '', this.about = '', this.route = ''});
  final String title, when, where, about, route;
  factory EventItem.fromJson(Map<String, dynamic> j) =>
      EventItem(title: _s(j['title']), when: _s(j['when']), where: _s(j['where']), about: _s(j['about']), route: _s(j['route']));
}

class DishFact {
  DishFact({required this.name, required this.venue, this.description = '', this.price, this.calories, this.protein, this.carbs, this.fat, this.tags = const []});
  final String name, venue, description;
  final num? price;
  final String? calories, protein, carbs, fat;
  final List<String> tags;
  factory DishFact.fromJson(Map<String, dynamic> j) => DishFact(
        name: _s(j['name']),
        venue: _s(j['venue']),
        description: _s(j['description']),
        price: j['price'] as num?,
        calories: j['calories']?.toString(),
        protein: j['protein']?.toString(),
        carbs: j['carbs']?.toString(),
        fat: j['fat']?.toString(),
        tags: _ls(j['tags']),
      );
}

class Persona {
  Persona({
    this.name = 'Prima',
    this.role = 'your concierge',
    this.greeting = 'Hi {first}. What can I set up for you?',
    this.fallback = 'Tell me where you\'ll be and what the occasion is, and I\'ll find the right spot.',
    this.unsure = 'I want to get this right.',
    this.prompts = const [],
    this.handoff = '',
    this.defaultTime = '7:30 PM',
    this.defaultParty = 2,
  });
  final String name, role, greeting, fallback, unsure, handoff, defaultTime;
  final List<String> prompts;
  final int defaultParty;
  factory Persona.fromJson(Map<String, dynamic> j) => Persona(
        name: _s(j['name'], 'Prima'),
        role: _s(j['role'], 'your concierge'),
        greeting: _s(j['greeting'], 'Hi {first}. What can I set up for you?'),
        fallback: _s(j['fallback'], 'Tell me where you\'ll be and what the occasion is, and I\'ll find the right spot.'),
        unsure: _s(j['unsure'], 'I want to get this right.'),
        prompts: _ls(j['prompts']),
        handoff: _s(j['handoff']),
        defaultTime: _s(j['default_time'], '7:30 PM'),
        defaultParty: (j['default_party'] as num?)?.toInt() ?? 2,
      );
}

class KnowledgeBase {
  KnowledgeBase({
    required this.persona,
    required this.venues,
    this.faqs = const [],
    this.topics = const [],
    this.events = const [],
    this.dishes = const [],
    this.synonyms = const {},
    this.phrases = const {},
  });
  final Persona persona;
  final List<Venue> venues;
  final List<Faq> faqs;
  final List<Topic> topics;
  final List<EventItem> events;
  final List<DishFact> dishes;
  final Map<String, List<String>> synonyms;

  /// Reply wording the restaurant can change (see default_kb.dart for every key).
  final Map<String, String> phrases;

  Venue? venue(String? key) => key == null ? null : venues.where((v) => v.key == key).firstOrNull;
  String phrase(String key, String fallback) => phrases[key] ?? fallback;

  factory KnowledgeBase.fromJson(Map<String, dynamic> j) => KnowledgeBase(
        persona: Persona.fromJson(_m(j['persona'])),
        venues: [for (final v in (j['venues'] as List? ?? const [])) if (v is Map) Venue.fromJson(_m(v))],
        faqs: [for (final v in (j['faqs'] as List? ?? const [])) if (v is Map) Faq.fromJson(_m(v))],
        topics: [for (final v in (j['topics'] as List? ?? const [])) if (v is Map) Topic.fromJson(_m(v))],
        events: [for (final v in (j['events'] as List? ?? const [])) if (v is Map) EventItem.fromJson(_m(v))],
        dishes: [for (final v in (j['dishes'] as List? ?? const [])) if (v is Map) DishFact.fromJson(_m(v))],
        synonyms: _m(j['synonyms']).map((k, v) => MapEntry(k, _ls(v))),
        phrases: _m(j['phrases']).map((k, v) => MapEntry(k, _s(v))),
      );

  /// The saved knowledge laid over the defaults: lists merge by id/key/title (a saved entry with
  /// "deleted": true removes the default), maps merge by key, the persona merges field by field.
  static Map<String, dynamic> merge(Map<String, dynamic> base, Map<String, dynamic>? over) {
    if (over == null || over.isEmpty) return base;
    final out = Map<String, dynamic>.from(base);
    String idOf(Object? e) {
      final m = _m(e);
      return _s(m['id'] ?? m['key'] ?? m['title'] ?? m['name']);
    }

    over.forEach((k, v) {
      final b = out[k];
      if (v is List && b is List) {
        final byId = <String, dynamic>{for (final e in b) idOf(e): e};
        final order = [for (final e in b) idOf(e)];
        for (final e in v) {
          final id = idOf(e);
          if (_m(e)['deleted'] == true) {
            byId.remove(id);
            order.remove(id);
            continue;
          }
          if (!byId.containsKey(id)) order.add(id);
          byId[id] = e;
        }
        out[k] = [for (final id in order) if (byId.containsKey(id)) byId[id]];
      } else if (v is Map && b is Map) {
        out[k] = {...Map<String, dynamic>.from(b), ...Map<String, dynamic>.from(v)};
      } else if (v != null) {
        out[k] = v;
      }
    });
    return out;
  }
}
