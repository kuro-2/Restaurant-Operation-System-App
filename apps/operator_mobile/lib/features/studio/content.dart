// Content and features: the customer app's home reel, restaurant list, The Edit, wording,
// and which parts of the app are switched on.
import 'package:api_contracts/api_contracts.dart';
import 'package:brand_kit/brand_kit.dart';
import 'package:material_ui/material_ui.dart';

import '../../widgets.dart';
import 'kit.dart';

const _stringLabels = {
  'home_greeting': 'Home greeting ({first} = guest\'s first name)',
  'nav_home': 'Tab: Home',
  'nav_reserve': 'Tab: Reserve',
  'nav_order': 'Tab: Order',
  'nav_edit': 'Tab: The Edit',
  'nav_cut': 'Tab: Rewards',
  'membership_name': 'Rewards club name',
  'concierge_name': 'Concierge name',
  'checkout_note': 'Note above the Pay button',
};

const _lists = [
  ('slides', 'Home reel', 'Full-screen videos or pictures on the home screen, in order.'),
  ('restaurants', 'Restaurants', 'The list in Reserve and Order. Link each one to a location so it can take bookings and orders.'),
  ('edit_stories', 'The Edit · stories', 'Category, headline (two lines), story, picture and an optional button (link or app page).'),
  ('edit_specials', 'The Edit · weekly specials', null),
  ('edit_dishes', 'Featured dishes', null),
];

class ContentStudio extends StatelessWidget {
  const ContentStudio({super.key});

  @override
  Widget build(BuildContext context) => SectionPage(
        section: 'content',
        title: 'Home & content',
        sub: 'Home reel, restaurants, The Edit, wording',
        prepare: (j) {
          j['strings'] = {...asJson(asJson(pcdDefaultConfig()['content'])['strings']).map((k, v) => MapEntry(k, '')), ...asJson(j['strings'])};
          for (final (k, _, _) in _lists) {
            j[k] = j[k] is List ? j[k] : <dynamic>[];
          }
          return j;
        },
        builder: (context, d, touch) => [
          StringsEditor(map: d['strings'] as Json, touch: touch, labels: _stringLabels),
          for (final (k, title, help) in _lists)
            ListEditor(
              title: title,
              help: help,
              items: d[k] as List,
              touch: touch,
              titleOf: (j) => '${j['name'] ?? j['h1'] ?? j['title'] ?? ''}${j['h2'] != null ? ' ${j['h2']}' : ''}',
              subOf: (j) => [if (j['soon'] == true) 'Coming soon', if (j['cat'] != null) '${j['cat']}', if (j['spot'] != null) '${j['spot']}', if (j['from'] != null) '${j['from']}', if (j['store_id'] == null && k == 'restaurants') 'Not linked to a location']
                  .join(' · '),
              labels: const {'h1': 'Headline line 1', 'h2': 'Headline line 2', 'kick': 'Small label above', 'img': 'Picture', 'cta': 'Button text', 'href': 'Button opens (link or /page)', 'store_id': 'Location ID', 'venue_key': 'Concierge key', 'cat': 'Category', 'desc': 'Description', 'spot': 'Restaurant'},
            ),
        ],
      );
}

const _featureLabels = {
  'ordering': ('Ordering', 'Order tab, carry out and delivery'),
  'pickup': ('Carry out', null),
  'delivery': ('Delivery', null),
  'reservations': ('Reservations', 'Reserve tab and booking'),
  'rewards': ('Rewards', 'The Cut tab, points and rewards'),
  'pay_with_points': ('Pay with points at checkout', null),
  'offers': ('Offers', 'Offer cards and promo codes'),
  'gift_cards': ('Gift cards', null),
  'wallet': ('Wallet', null),
  'the_edit': ('The Edit', 'Stories and specials tab'),
  'events': ('Events & private dining', null),
  'socials': ('Members-only socials', null),
  'concierge': ('Concierge', 'The assistant'),
  'tips': ('Tips at checkout', null),
  'guest_checkout': ('Guest checkout', 'Order or book without an account'),
  'home_video': ('Home videos', 'Off shows the still pictures (saves data)'),
  'holiday_effects': ('Holiday falling effects', 'Snow, hearts, fireworks…'),
  'holiday_banner': ('Holiday banner on Home', null),
};

class FeatureStudio extends StatelessWidget {
  const FeatureStudio({super.key});

  @override
  Widget build(BuildContext context) => SectionPage(
        section: 'features',
        title: 'Features',
        sub: 'Switch parts of the customer app on or off',
        prepare: (j) {
          for (final k in _featureLabels.keys) {
            j.putIfAbsent(k, () => true);
          }
          j.putIfAbsent('default_tip', () => 18);
          j.putIfAbsent('tip_presets', () => [15, 18, 20, 25]);
          j.putIfAbsent('geocoder_url', () => 'https://nominatim.openstreetmap.org/search');
          return j;
        },
        builder: (context, d, touch) => [
          _FeatureSwitches(d: d, touch: touch),
          const SectionTitle('Tips'),
          Field(label: 'Default tip %', value: '${d['default_tip']}', number: true, onChanged: (v) {
            final n = int.tryParse(v);
            if (n != null && n >= 0 && n <= 50) {
              d['default_tip'] = n;
              touch();
            }
          }),
          Field(label: 'Tip choices %', value: (d['tip_presets'] as List).join(', '), helper: 'Separate with commas, e.g. 15, 18, 20, 25', onChanged: (v) {
            final l = [for (final p in v.split(',')) int.tryParse(p.trim())].whereType<int>().where((n) => n > 0 && n <= 50).toList();
            if (l.isNotEmpty) {
              d['tip_presets'] = l;
              touch();
            }
          }),
          const SectionTitle('Delivery address lookup'),
          Field(
            label: 'Address search service',
            value: '${d['geocoder_url']}',
            helper: 'Turns typed addresses into a map pin. The free OpenStreetMap service is fine for testing; use a paid one (Google, Mapbox) in production.',
            onChanged: (v) {
              d['geocoder_url'] = v.trim();
              touch();
            },
          ),
        ],
      );
}

class _FeatureSwitches extends StatefulWidget {
  const _FeatureSwitches({required this.d, required this.touch});
  final Json d;
  final VoidCallback touch;
  @override
  State<_FeatureSwitches> createState() => _FeatureSwitchesState();
}

class _FeatureSwitchesState extends State<_FeatureSwitches> {
  @override
  Widget build(BuildContext context) => Column(children: [
        for (final e in _featureLabels.entries)
          Toggle(label: e.value.$1, sub: e.value.$2, value: widget.d[e.key] != false, onChanged: (v) {
            setState(() => widget.d[e.key] = v);
            widget.touch();
          }),
      ]);
}

/// Used by the hub's summary line.
String featureSummary(BrandConfig c) => '${_featureLabels.keys.where((k) => c.feature(k)).length} of ${_featureLabels.length} on';

