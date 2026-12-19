// Concierge: what the assistant knows and how it talks. Starts from the built-in PCD guide;
// anything changed here is layered on top, and a test box runs the same engine the phones use.
import 'package:api_contracts/api_contracts.dart';
import 'package:concierge_engine/concierge_engine.dart' as ce;
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:material_ui/material_ui.dart';

import '../../pcd.dart';
import '../../widgets.dart';
import 'kit.dart';

const _lists = [
  ('venues', 'Restaurants', 'Address, hours, phone, dress code, what to order, and the words guests use for each place.', 'key'),
  ('faqs', 'Questions & answers', 'Add the ways guests ask (one per line) and the answer. Tags help it match.', 'id'),
  ('topics', 'Recommendations', 'Situations ("after the game", "anniversary") and what to suggest, with an optional booking card.', 'id'),
  ('events', 'Events', 'What\'s coming up. Route opens an app page.', 'title'),
  ('dishes', 'Dishes & nutrition', 'Calories and macros the assistant can quote.', 'name'),
];

class ConciergeStudio extends StatelessWidget {
  const ConciergeStudio({super.key});

  @override
  Widget build(BuildContext context) => SectionPage(
        section: 'concierge',
        title: 'Concierge',
        sub: 'What the assistant knows and says',
        prepare: (over) {
          final merged = deepCopy(ce.KnowledgeBase.merge(deepCopy(ce.pcdDefaultKnowledge), over));
          for (final (k, _, _, _) in _lists) {
            merged[k] = merged[k] is List ? [for (final e in merged[k] as List) if (asJson(e)['deleted'] != true) e] : <dynamic>[];
          }
          merged['persona'] = asJson(merged['persona']);
          merged['_removed'] = <String, dynamic>{};
          return merged;
        },
        beforeSave: (d) {
          final removed = asJson(d.remove('_removed'));
          for (final e in removed.entries) {
            (d[e.key] as List).addAll(e.value as List);
          }
          return d;
        },
        builder: (context, d, touch) => [
          _TryIt(kb: d),
          const SectionTitle('Personality'),
          JsonFields(
            data: d['persona'] as Json,
            touch: touch,
            order: const ['name', 'role', 'greeting', 'fallback', 'unsure', 'handoff', 'prompts', 'default_time', 'default_party'],
            labels: const {
              'greeting': 'Greeting ({part} = morning/afternoon/evening, {first} = first name)',
              'fallback': 'When it doesn\'t understand',
              'prompts': 'Suggestion chips',
              'handoff': 'Hand-off to the team',
            },
          ),
          for (final (k, title, help, idKey) in _lists)
            ListEditor(
              title: title,
              help: help,
              items: d[k] as List,
              touch: touch,
              canHide: false,
              titleOf: (j) => '${j['name'] ?? j['title'] ?? j['id'] ?? j['key'] ?? ''}',
              subOf: (j) => k == 'faqs' ? '${(j['questions'] as List?)?.firstOrNull ?? ''}' : (k == 'venues' ? '${j['hours'] ?? ''}' : '${j['when'] ?? j['venue'] ?? ''}'),
              onRemoved: (j) {
                final id = j[idKey];
                if (id == null || '$id'.isEmpty) return;
                final r = asJson(d['_removed']);
                d['_removed'] = r;
                (r[k] ??= <dynamic>[]) as List;
                (r[k] as List).add({idKey: id, 'deleted': true});
              },
              order: const ['key', 'id', 'name', 'title', 'short', 'aliases', 'store_id', 'questions', 'keywords', 'requires', 'answer', 'address', 'where', 'phone', 'hours', 'open', 'dress', 'vibe', 'picks', 'tags'],
              labels: const {'store_id': 'Location ID (for bookings and orders)', 'aliases': 'Other names guests use', 'open': 'Opening hours by weekday (0 = Sunday)', 'requires': 'Only when the message also says'},
            ),
          const SectionTitle('Words it understands'),
          JsonFields(data: d, touch: touch, skip: {'persona', '_removed', for (final l in _lists) l.$1}, labels: const {'synonyms': 'Synonyms', 'phrases': 'Stock phrases'}),
        ],
      );
}

class _TryIt extends StatefulWidget {
  const _TryIt({required this.kb});
  final Json kb;
  @override
  State<_TryIt> createState() => _TryItState();
}

class _TryItState extends State<_TryIt> {
  final ctl = TextEditingController();
  var state = const ce.ConvState();
  final log = <(String, String)>[];

  @override
  void dispose() {
    ctl.dispose();
    super.dispose();
  }

  void _ask() {
    final q = ctl.text.trim();
    if (q.isEmpty) return;
    final kb = Map<String, dynamic>.from(widget.kb)..remove('_removed');
    final bot = ce.Concierge(ce.KnowledgeBase.fromJson(kb));
    final r = bot.reply(q, state, ce.ConciergeContext(now: DateTime.now(), firstName: 'Alex', member: true, tierName: 'Gold', points: 820, pointsValueCents: 8200));
    setState(() {
      state = r.state;
      log.add((q, '${r.text}${r.card == null ? '' : '\n[card: ${r.card!['type']}]'}   · ${r.intent} ${(r.confidence * 100).round()}%'));
      ctl.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    return QsrCard(
      color: t.blush,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Try it', style: ts(15, w: w6, c: t.ink)),
        Text('Uses your edits before you publish. Replies are worked out on the phone from this guide; nothing is sent anywhere.', style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 8),
        for (final (q, a) in log.reversed.take(4).toList().reversed) ...[
          Align(alignment: Alignment.centerRight, child: Text(q, style: ts(13, w: w6, c: t.ink))),
          const SizedBox(height: 4),
          Text(a, style: ts(13, c: t.ink)),
          const Divider(),
        ],
        Row(children: [
          Expanded(child: TextField(controller: ctl, decoration: const InputDecoration(hintText: 'e.g. is prime29 open sunday?', isDense: true), onSubmitted: (_) => _ask())),
          const SizedBox(width: 8),
          IconButton.filled(
            tooltip: 'Ask',
            style: IconButton.styleFrom(backgroundColor: t.ink, foregroundColor: t.ground),
            onPressed: _ask,
            icon: Icon(Icons.send, color: t.ground),
          ),
        ]),
        if (log.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(onPressed: () => setState(() {
              log.clear();
              state = const ce.ConvState();
            }), child: const Text('Clear')),
          ),
      ]),
    );
  }
}

