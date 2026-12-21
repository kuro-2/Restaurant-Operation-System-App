// The Prime Edit (PrimeEdit.dc.html): the monthly magazine with weekly specials,
// stories by category, the newsletter sign-up and the careers application.
import 'package:api_contracts/api_contracts.dart' show QsrApiException;
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../live.dart';
import '../ui.dart';

class _Story {
  const _Story(this.cat, this.kick, this.h1, this.h2, this.body, this.img, this.alt, {this.cta, this.href, this.apply = false});
  final String cat, kick, h1, h2, body, img, alt;
  final String? cta, href;
  final bool apply;

  static _Story fromJson(Map<String, dynamic> j) => _Story('${j['cat'] ?? 'Stories'}', '${j['kick'] ?? ''}', '${j['h1'] ?? j['title'] ?? ''}', '${j['h2'] ?? ''}', '${j['body'] ?? ''}',
      '${j['img'] ?? ''}', '${j['alt'] ?? j['h1'] ?? ''}', cta: j['cta'] as String?, href: j['href'] as String?, apply: j['apply'] == true);
}

/// Stories and specials come from PCD Kitchen → Content (edit_stories / edit_specials); the
/// design's own copy is the fallback.
List<_Story> get _stories {
  final l = brandStore.config.list('edit_stories');
  return l == null || l.isEmpty ? _defaultStories : [for (final j in l) _Story.fromJson(j)];
}

List<(String, String, String, String)> get _specials {
  final l = brandStore.config.list('edit_specials');
  return l == null || l.isEmpty ? _defaultSpecials : [for (final j in l) ('${j['spot'] ?? ''}', '${j['name'] ?? ''}', '${j['desc'] ?? ''}', '${j['img'] ?? ''}')];
}

const _defaultStories = [
  _Story('Openings', 'Opening December', 'Everybody knows', 'your name.',
      'Stoli’s West Bloomfield, our neighborhood tavern named for our own Stoli, opens this December at 6203 Orchard Lake Rd. The Double Smashed Burger, pool, darts, trivia Tuesdays and a 13th Hour late-night menu.',
      'a22ecaa9f54868b5089ab213f27e8f82.jpg', 'Stoli’s West Bloomfield', cta: 'eatatstolis.com', href: 'https://eatatstolis.com/'),
  _Story('Openings', 'The Latest Concept', 'The Boat House', 'on Walled Lake.',
      'Prime Concepts Detroit has acquired The Beach Tiki Bar & Boil on the shores of Walled Lake. The Beach stays open as it is until renovation begins in spring 2027, then reopens as The Boat House, a kitchen, bar & café.',
      '596c0108a95b03f66d490646c512159b.jpg', 'Sunset over Walled Lake with The Boat House logo'),
  _Story('Openings', 'Opening this winter', 'Aurora Italiana', 'comes to Detroit.', 'Our third Aurora address is coming to downtown Detroit this winter, joining West Bloomfield and Commerce.',
      '73dd15b3917d3c714f8856409e586d19.jpg', 'Rendering of the Aurora Italiana Detroit dining room and bar'),
  _Story('Events', 'Members only · Fri, Jan 15', 'The Cut.', 'Socials · Vol. 01', 'Our first members-only night, on the second floor at Sexy Steak. 8 PM to midnight. Cocktail attire, all black encouraged.',
      '281989a53d0361fe739f4364488481fb.jpg', 'Members dancing at The Cut. Socials', cta: 'RSVP', href: '/social'),
  _Story('Events', 'Every Friday', 'Nara Nights.', 'Stays at Nara.', 'What happens at Nara stays at Nara. Fridays get louder in the sushi lounge, open until midnight.',
      '02a32e5168cf4903184659fbeafea6a2.jpg', 'Sparklers and guests on Nara Nights', cta: 'Reserve', href: '/reserve'),
  _Story('Events', 'Thursdays', 'Ladies Night', 'at Aurora.', 'Every Thursday at Aurora Italiana West Bloomfield, with a different local host each week.',
      'ca20a7b42bea98c82c2dcdd3eb2509bb.jpg', 'Friends sharing champagne and cocktails at a booth', cta: 'Reserve', href: '/reserve'),
  _Story('Events', 'Thu, Feb 11 · 7 PM', 'Prime29', 'Wine Series.', 'An evening of wine and USDA Prime at Prime29 Steakhouse.',
      '2b2bf90a1a5080e1244e3e4f27a1d5f1.jpg', 'Red wine poured into a row of glasses', cta: 'See events', href: '/reserve?view=events'),
  _Story('Giving', 'Every PCD restaurant', 'Give back', 'while you dine.',
      'A portion of select dishes across our restaurants supports local kids through the Joe & Nora Barbat Family Foundation. Every meal is an opportunity to give.',
      '0d0ef32ad721827a172b19feca119c82.jpg', 'The Giving Dish: one dish per restaurant, 10% gives back'),
  _Story('People', '500+ strong', 'People over', 'product.', 'Prime Concepts Detroit proudly employs more than 500 people behind every plate, every pour and every service.',
      '553646a43a593277092d8ab8dfe33d8e.jpg', 'An Aurora Italiana chef smiling on the line', cta: 'Join the 500+', apply: true),
];

const _defaultSpecials = [
  ('Aurora Italiana · West Bloomfield', 'Pan Seared Halibut', 'Pan-seared halibut accompanied with sweet corn, fresh spinach, cherry tomatoes and a creamy saffron sauce.', '3454a777b15ef5f6053dd09dd46928b7.jpg'),
  ('Aurora Italiana · West Bloomfield', 'Costolette d’Agnello con Risotto',
      'Char-broiled Colorado lamb chops paired with a velvety red wine-braised lamb ragù risotto, finished with butter, Parmesan cheese and lamb mint jus.', '4532ef933bdfb1cbb84c2b2ac6f582fc.jpg'),
  ('Sexy Steak · Detroit', 'Lobster Fra Diavolo', '5 oz split South African lobster tail, lobster chunks simmered in our spicy tomato pan sauce tossed with spaghetti.', '46a76d5dea660cb27df973dc73a17747.jpg'),
  ('Sexy Steak · Detroit', 'Crab Grilled Oysters', 'Fresh oysters topped with lump crab, seasoned bread crumbs, garlic butter and grilled to perfection.', '342cb5b52c4be3d2edea561df1d4b3bf.jpg'),
];

String _month() {
  const m = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
  final d = DateTime.now();
  return '${m[d.month - 1]} ${d.year}';
}

class EditScreen extends StatefulWidget {
  const EditScreen({super.key});
  @override
  State<EditScreen> createState() => _EditState();
}

class _EditState extends State<EditScreen> {
  String cat = 'All';
  bool subbed = false, subbing = false;

  /// Signs the member up for marketing email (a consent record on the account).
  Future<void> _subscribe() async {
    if (api.currentUser == null) {
      toast(context, 'Sign in to The Cut and we\'ll send the Edit to your inbox.');
      context.go('/cut');
      return;
    }
    setState(() => subbing = true);
    try {
      await api.recordConsent('EMAIL_MARKETING', true);
      if (mounted) setState(() => subbed = true);
    } catch (e) {
      if (mounted) toast(context, QsrApiException.from(e).friendly);
    } finally {
      if (mounted) setState(() => subbing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final stories = _stories.where((s) => cat == 'All' || s.cat == cat || (cat == 'Careers' && s.cat == 'People')).toList();
    return PcdPage(pad: const EdgeInsets.fromLTRB(20, 0, 20, 28), children: [
      Row(children: [
        BackBtn(size: 40, onTap: () => context.go('/home')),
        const Spacer(),
        Kicker(_month()),
      ]),
      Container(
        height: 430,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(20), border: Border.all(color: C.border)),
        child: Stack(fit: StackFit.expand, children: [
          Semantics(label: 'A chef at work, seen through the kitchen door window', image: true, child: Pic('963bcafcdb6db526fe5be7d82df811ff.jpg')),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x9E000000), Color(0x47000000), Color(0x0D000000), Color(0x59000000), Color(0xB3000000)],
                stops: [0, 0.38, 0.58, 0.8, 1],
              ),
            ),
          ),
          Positioned(
            left: 20,
            right: 20,
            top: 22,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Semantics(label: 'The Prime Edit', image: true, child: Pic(A.editLogo, w: 250, fit: BoxFit.contain)),
              const SizedBox(height: 10),
              Text.rich(TextSpan(children: [
                TextSpan(text: '● ', style: ts(10, w: w7, c: C.red)),
                TextSpan(text: '${_month().toUpperCase()} · BY PRIME CONCEPTS DETROIT', style: ts(10, w: w7, ls: 2)),
              ])),
            ]),
          ),
          Positioned(
            left: 20,
            right: 20,
            bottom: 18,
            child: Tx('Openings, events and first looks across every Prime Concepts Detroit concept, so you\'re always in the know.', size: 14, h: 1.45),
          ),
        ]),
      ),
      SizedBox(
        height: 36,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final c in const ['All', 'Specials', 'Openings', 'Events', 'Giving', 'People', 'Careers'])
            Padding(padding: const EdgeInsets.only(right: 8), child: Chip2(c, on: c == cat, h: 36, size: 13, pad: 14, w: w6, onTap: () => setState(() => cat = c))),
        ]),
      ),
      if (cat == 'All' || cat == 'Specials')
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [const Expanded(child: Kicker('Weekly Specials')), Tx('This week only', size: 12, c: C.dim)]),
          const SizedBox(height: 12),
          SizedBox(
            height: 336,
            child: ListView(scrollDirection: Axis.horizontal, clipBehavior: Clip.none, children: [
              for (final (spot, name, desc, img) in _specials)
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Tap(
                    onTap: () => context.go('/reserve'),
                    label: name,
                    child: Container(
                      width: 240,
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(18), border: Border.all(color: C.border)),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Pic(img, w: 240, h: 200),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Tx(spot, size: 10, w: w7, ls: 2, c: C.red, upper: true, max: 1),
                            const SizedBox(height: 4),
                            Tx(name, size: 16, w: w7, h: 1.25, max: 1),
                            const SizedBox(height: 4),
                            Tx(desc, size: 12, c: C.mute, h: 1.45, max: 3),
                          ]),
                        ),
                      ]),
                    ),
                  ),
                ),
            ]),
          ),
        ]),
      for (final (i, s) in stories.indexed) _story(context, s, i + 1),
      Stack(children: [
        Positioned.fill(child: ClipRRect(borderRadius: BorderRadius.circular(18), child: const ColoredBox(color: C.black, child: Stripes(alpha: 0.04)))),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(18), border: Border.all(color: C.border)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Tx('The Newsletter', size: 10, w: w7, ls: 2, c: C.dim, upper: true),
            const SizedBox(height: 10),
            _headline('Get the Edit', 'in your inbox.'),
            const SizedBox(height: 10),
            Tx('Openings, events and first looks across Prime Concepts Detroit, once a month.', size: 13, c: C.mute, h: 1.5),
            const SizedBox(height: 10),
            Pill(subbed ? 'Subscribed ✓' : (subbing ? 'Subscribing…' : 'Subscribe'), h: 44, size: 12, w: w7, ls: 1, expand: false, onTap: subbed || subbing ? null : _subscribe),
          ]),
        ),
      ]),
      Tx('Where hospitality meets a vibe.', size: 13, c: C.dim, align: TextAlign.center).withItalic(),
    ]);
  }

  Widget _headline(String a, String b) => Text.rich(
        TextSpan(children: [
          TextSpan(text: '${a.toUpperCase()}\n', style: ts(26, w: w7, h: 1.05)),
          TextSpan(text: b.toUpperCase(), style: ts(26, w: FontWeight.w300, h: 1.05).copyWith(fontStyle: FontStyle.italic)),
        ]),
      );

  Widget _story(BuildContext context, _Story s, int n) => Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(18), border: Border.all(color: C.border)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Semantics(label: s.alt, image: true, child: ColoredBox(color: C.black, child: Pic(s.img, h: 210))),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.rich(TextSpan(children: [
                TextSpan(text: '${n.toString().padLeft(2, '0')} — ', style: ts(10, w: w7, ls: 2, c: C.red)),
                TextSpan(text: '${s.cat} · ${s.kick}'.toUpperCase(), style: ts(10, w: w7, ls: 2, c: C.dim)),
              ])),
              const SizedBox(height: 8),
              _headline(s.h1, s.h2),
              const SizedBox(height: 8),
              Tx(s.body, size: 14, c: C.soft, h: 1.55),
              if (s.apply) ...[
                const SizedBox(height: 12),
                Pill('Apply in the App', h: 42, size: 12, w: w7, ls: 1, expand: false, pad: 18, onTap: () => Navigator.of(context, rootNavigator: true).push(_fadeRoute(const _ApplyPage()))),
              ] else if (s.cta != null) ...[
                const SizedBox(height: 10),
                Tap(
                  onTap: () => s.href!.startsWith('http')
                      ? launchUrl(Uri.parse(s.href!), mode: LaunchMode.externalApplication)
                      : (s.href == '/social' ? context.push(s.href!) : context.go(s.href!)),
                  child: Tx(s.cta!, size: 13, w: w6, deco: TextDecoration.underline),
                ),
              ],
            ]),
          ),
        ]),
      );
}

extension on Tx {
  Widget withItalic() => DefaultTextStyle.merge(style: const TextStyle(fontStyle: FontStyle.italic), child: Text(text, textAlign: align, style: ts(size, w: w, c: c).copyWith(fontStyle: FontStyle.italic)));
}

PageRoute<T> _fadeRoute<T>(Widget child) => PageRouteBuilder<T>(
      pageBuilder: (_, _, _) => child,
      transitionDuration: const Duration(milliseconds: 220),
      transitionsBuilder: (_, a, _, c) => FadeTransition(opacity: a, child: c),
    );

class _ApplyPage extends StatefulWidget {
  const _ApplyPage();
  @override
  State<_ApplyPage> createState() => _ApplyPageState();
}

class _ApplyPageState extends State<_ApplyPage> {
  String? role, spot, err, doneName;
  bool sentByEmail = false;

  /// The careers inbox, when the restaurant has set one (brand config `careers_email`).
  String get _careers => brandStore.config.text('careers_email', '');

  Future<void> _submit() async {
    var ok = false;
    if (_careers.isNotEmpty) {
      final body = 'Position: $role\nRestaurant: $spot\nName: ${name.text.trim()}\nEmail: ${email.text.trim()}\nPhone: ${phone.text.trim()}';
      try {
        ok = await launchUrl(Uri.parse('mailto:$_careers?subject=${Uri.encodeComponent('Application · $role · $spot')}&body=${Uri.encodeComponent(body)}'));
      } catch (_) {}
    }
    if (mounted) {
      setState(() {
        sentByEmail = ok;
        doneName = name.text.trim();
      });
    }
  }

  final name = TextEditingController(), email = TextEditingController(), phone = TextEditingController();

  @override
  void dispose() {
    name.dispose();
    email.dispose();
    phone.dispose();
    super.dispose();
  }

  Widget _chips(String label, List<String> items, String? value, ValueChanged<String> pick) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Kicker(label),
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final it in items) Semantics(selected: it == value, child: Chip2(it, on: it == value, h: 36, size: 12, pad: 12, onTap: () => pick(it))),
        ]),
      ]);

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: C.bg,
        body: PcdPage(pad: const EdgeInsets.fromLTRB(20, 0, 20, 30), children: [
          const Header('Join the 500+', sub: 'Apply to any Prime Concepts Detroit restaurant.', back: true),
          if (doneName == null) ...[
            _chips('Position', const ['Server', 'Bartender', 'Host', 'Line Cook', 'Sushi Chef', 'Management', 'Other'], role, (v) => setState(() {
                  role = v;
                  err = null;
                })),
            _chips('Restaurant', const ['Prime29', 'Sexy Steak', 'Aurora Italiana', 'Nara', 'Stoli’s', 'Wabeek Club', 'Castle Hall', 'Any'], spot, (v) => setState(() {
                  spot = v;
                  err = null;
                })),
            const Kicker('About You'),
            Field(controller: name, hint: 'Full name', h: 46, autofill: const [AutofillHints.name]),
            Field(controller: email, hint: 'Email', h: 46, keyboard: TextInputType.emailAddress, autofill: const [AutofillHints.email]),
            Field(controller: phone, hint: 'Phone', h: 46, keyboard: TextInputType.phone, autofill: const [AutofillHints.telephoneNumber]),
            if (_careers.isNotEmpty) Tx('Your email opens with these details. Attach your résumé there if you like.', size: 12, c: C.dim, h: 1.45),
            if (err != null) Tx(err!, size: 13, c: C.red),
            Pill('Submit Application', onTap: () {
              String? e;
              if (role == null) {
                e = 'Choose a position.';
              } else if (spot == null) {
                e = 'Choose a restaurant.';
              } else if (name.text.trim().isEmpty) {
                e = 'Add your name.';
              } else if (!RegExp(r'^\S+@\S+\.\S+$').hasMatch(email.text.trim())) {
                e = 'Add a valid email.';
              }
              setState(() => err = e);
              if (e == null) _submit();
            }),
          ] else ...[
            const SizedBox(height: 14),
            DotTitle(sentByEmail ? 'Thank you, ${doneName!.split(' ').first}' : 'Thanks, ${doneName!.split(' ').first}', size: 26),
            Tx(
              sentByEmail
                  ? 'Your application for $role at ${spot == 'Any' ? 'any PCD restaurant' : spot} is ready in your email. Send it and our team will reach out if it\'s a fit.'
                  : 'Applications can\'t be sent from the app yet. Please stop by ${spot == 'Any' || spot == null ? 'any of our restaurants' : spot} or give them a call, and mention you\'re applying for $role.',
              size: 14,
              c: C.mute,
              h: 1.5,
            ),
            Pill('Back to The Edit', onTap: () => Navigator.pop(context)),
          ],
        ]),
      );
}
