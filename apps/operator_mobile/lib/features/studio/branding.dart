// Branding: names, logo and mark, fonts, corners, and the colours of both apps in dark and
// light. A preview shows the result before it goes live.
import 'package:api_contracts/api_contracts.dart';
import 'package:brand_kit/brand_kit.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:material_ui/material_ui.dart';

import '../../pcd.dart';
import '../../widgets.dart';
import 'kit.dart';

class BrandingStudio extends StatelessWidget {
  const BrandingStudio({super.key});

  @override
  Widget build(BuildContext context) => SectionPage(
        section: 'branding',
        title: 'Branding',
        sub: 'Logo, fonts and colours for both apps',
        prepare: (j) {
          final d = asJson(pcdDefaultConfig()['branding']);
          for (final e in d.entries) {
            j.putIfAbsent(e.key, () => deepCopy({'v': e.value})['v']);
          }
          for (final app in ['customer', 'restaurant']) {
            final a = j[app] = asJson(j[app]);
            final da = asJson(d[app]);
            for (final m in ['dark', 'light']) {
              final p = a[m] = asJson(a[m]);
              for (final k in Palette.keys) {
                p.putIfAbsent(k, () => asJson(da[m])[k] ?? colorHex((m == 'dark' ? Palette.pcdDark : Palette.pcdLight).get(k)));
              }
            }
            a.putIfAbsent('default_mode', () => 'dark');
            a.putIfAbsent('allow_toggle', () => app == 'restaurant');
          }
          j['fonts'] = asJson(j['fonts']);
          j['radius'] = asJson(j['radius']);
          return j;
        },
        builder: (context, d, touch) => [_BrandingBody(d: d, touch: touch)],
      );
}

class _BrandingBody extends StatefulWidget {
  const _BrandingBody({required this.d, required this.touch});
  final Json d;
  final VoidCallback touch;
  @override
  State<_BrandingBody> createState() => _BrandingBodyState();
}

class _BrandingBodyState extends State<_BrandingBody> {
  String app = 'customer', mode = 'dark';

  void _t() {
    widget.touch();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.d;
    final fonts = sub(d, 'fonts');
    final radius = sub(d, 'radius');
    final a = sub(d, app);
    final pal = sub(a, mode);
    final p = Palette.fromJson(pal, dark: mode == 'dark');
    final fontItems = {for (final f in {...brandFonts, '${fonts['display']}', '${fonts['body']}'}) f: f};
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Preview(p: p, display: '${fonts['display']}', body: '${fonts['body']}', radius: (radius['card'] as num?)?.toDouble() ?? 22, logo: '${d['logo_url']}', name: app == 'customer' ? '${d['app_name']}' : '${d['kitchen_name']}', dot: d['title_dot'] != false),
      const SizedBox(height: 8),
      const SectionTitle('Names'),
      Field(label: 'App name (customer app)', value: '${d['app_name'] ?? ''}', onChanged: (v) => {d['app_name'] = v, _t()}),
      Field(label: 'Short name', value: '${d['short_name'] ?? ''}', onChanged: (v) => {d['short_name'] = v, _t()}),
      Field(label: 'Restaurant app name', value: '${d['kitchen_name'] ?? ''}', onChanged: (v) => {d['kitchen_name'] = v, _t()}),
      Field(label: 'Tagline', value: '${d['tagline'] ?? ''}', onChanged: (v) => {d['tagline'] = v, _t()}),
      const SectionTitle('Logo'),
      AssetField(label: 'Logo (light artwork for dark screens)', value: '${d['logo_url'] ?? ''}', contain: true, onChanged: (v) => {d['logo_url'] = v, _t()}),
      AssetField(label: 'App mark / icon', value: '${d['mark_url'] ?? ''}', contain: true, onChanged: (v) => {d['mark_url'] = v, _t()}),
      Text('The phone home-screen icon is part of the installed app; a new icon needs a new build. Everything else here updates live.', style: Theme.of(context).textTheme.bodySmall),
      const SectionTitle('Type'),
      Pick<String>(label: 'Headings font', value: '${fonts['display']}', items: fontItems, onChanged: (v) => {fonts['display'] = v, _t()}),
      Pick<String>(label: 'Body font', value: '${fonts['body']}', items: fontItems, onChanged: (v) => {fonts['body'] = v, _t()}),
      Toggle(label: 'Accent full stop after titles', sub: 'The red "." after "Orders."', value: d['title_dot'] != false, onChanged: (v) => {d['title_dot'] = v, _t()}),
      const SectionTitle('Corners'),
      for (final (k, label, max) in const [('card', 'Cards', 32.0), ('input', 'Fields', 24.0), ('button', 'Buttons (999 = pill)', 999.0)])
        Row(children: [
          SizedBox(width: 150, child: Text(label)),
          Expanded(
            child: Slider(
              value: ((radius[k] as num?)?.toDouble() ?? (k == 'button' ? 999 : 16)).clamp(0, max),
              max: max,
              divisions: k == 'button' ? 37 : max.toInt(),
              label: '${(radius[k] as num?)?.round() ?? ''}',
              onChanged: (v) => {radius[k] = v.round(), _t()},
            ),
          ),
          SizedBox(width: 40, child: Text('${(radius[k] as num?)?.round() ?? ''}', textAlign: TextAlign.end)),
        ]),
      const SectionTitle('Colours'),
      SegmentedButton<String>(
        segments: const [ButtonSegment(value: 'customer', label: Text('Customer app')), ButtonSegment(value: 'restaurant', label: Text('Restaurant app'))],
        selected: {app},
        onSelectionChanged: (v) => setState(() => app = v.first),
      ),
      const SizedBox(height: 10),
      SegmentedButton<String>(
        segments: const [ButtonSegment(value: 'dark', label: Text('Dark'), icon: Icon(Icons.dark_mode)), ButtonSegment(value: 'light', label: Text('Light'), icon: Icon(Icons.light_mode))],
        selected: {mode},
        onSelectionChanged: (v) => setState(() => mode = v.first),
      ),
      const SizedBox(height: 10),
      Pick<String>(
        label: 'Opens in',
        value: '${a['default_mode'] ?? 'dark'}',
        items: const {'dark': 'Dark', 'light': 'Light', 'system': 'Follow the phone'},
        onChanged: (v) => {a['default_mode'] = v, _t()},
      ),
      Toggle(label: 'Let people switch light / dark', value: a['allow_toggle'] == true, onChanged: (v) => {a['allow_toggle'] = v, _t()}),
      _Contrast(p: p),
      const SizedBox(height: 8),
      for (final k in Palette.keys)
        ColorField(key: ValueKey('$app$mode$k'), label: Palette.labels[k] ?? nice(k), value: '${pal[k] ?? ''}', onChanged: (v) => {pal[k] = v, _t()}),
      Wrap(spacing: 8, children: [
        OutlinedButton(
          onPressed: () {
            a[mode] = asJson(asJson(asJson(pcdDefaultConfig()['branding'])[app])[mode]);
            _t();
          },
          child: const Text('Reset to PCD colours'),
        ),
        OutlinedButton(
          onPressed: () {
            final other = app == 'customer' ? 'restaurant' : 'customer';
            d[other] = deepCopy(d[app])..['allow_toggle'] = asJson(d[other])['allow_toggle'];
            _t();
            snack(context, 'Copied to the ${other == 'customer' ? 'customer' : 'restaurant'} app.');
          },
          child: Text('Use these colours in the ${app == 'customer' ? 'restaurant' : 'customer'} app too'),
        ),
      ]),
    ]);
  }
}

/// WCAG contrast check for the pairs people read.
class _Contrast extends StatelessWidget {
  const _Contrast({required this.p});
  final Palette p;
  static double _ratio(Color a, Color b) {
    final l1 = a.computeLuminance(), l2 = b.computeLuminance();
    final hi = l1 > l2 ? l1 : l2, lo = l1 > l2 ? l2 : l1;
    return (hi + 0.05) / (lo + 0.05);
  }

  @override
  Widget build(BuildContext context) {
    final checks = [
      ('Text on background', _ratio(p.ink, p.bg), 4.5),
      ('Text on cards', _ratio(p.ink, p.card), 4.5),
      ('Quiet text on background', _ratio(p.dim, p.bg), 4.5),
      ('Button text on accent', _ratio(p.onAccent, p.accent), 3.0),
    ];
    final bad = checks.where((c) => c.$2 < c.$3).toList();
    final t = context.qsr;
    return QsrCard(
      color: bad.isEmpty ? t.blush : t.chili.withValues(alpha: 0.15),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(bad.isEmpty ? 'Readable: every pair passes WCAG AA.' : 'Hard to read: ${bad.map((b) => b.$1.toLowerCase()).join(', ')}.', style: ts(13, w: w6, c: t.ink)),
        const SizedBox(height: 4),
        Text(checks.map((c) => '${c.$1} ${c.$2.toStringAsFixed(1)}:1').join(' · '), style: Theme.of(context).textTheme.bodySmall),
      ]),
    );
  }
}

class _Preview extends StatelessWidget {
  const _Preview({required this.p, required this.display, required this.body, required this.radius, required this.logo, required this.name, required this.dot});
  final Palette p;
  final String display, body, logo, name;
  final double radius;
  final bool dot;
  @override
  Widget build(BuildContext context) {
    TextStyle f(String fam, double size, FontWeight w, Color c) => brandFont(fam, TextStyle(fontSize: size, fontWeight: w, color: c));
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: p.bg, borderRadius: BorderRadius.circular(20), border: Border.all(color: p.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          AssetThumb(logo, size: 40, contain: true, dark: p.dark),
          const SizedBox(width: 10),
          Expanded(child: Text(name, style: f(body, 12, FontWeight.w500, p.dim), maxLines: 1, overflow: TextOverflow.ellipsis)),
        ]),
        const SizedBox(height: 12),
        Text.rich(TextSpan(text: 'Tonight', style: f(display, 26, FontWeight.w700, p.ink), children: [if (dot) TextSpan(text: '.', style: TextStyle(color: p.accent))])),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(radius.clamp(0, 32)), border: Border.all(color: p.border)),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Prime29 Steakhouse', style: f(body, 15, FontWeight.w600, p.ink)),
                Text('Tomorrow · 7:30 PM · 4 guests', style: f(body, 12, FontWeight.w400, p.dim)),
              ]),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(999)),
              child: Text('BOOK', style: f(body, 12, FontWeight.w700, p.onAccent)),
            ),
          ]),
        ),
        const SizedBox(height: 10),
        Row(children: [
          for (final c in [p.nav, p.raised, p.mute, p.faint, p.gold, p.success])
            Container(width: 22, height: 22, margin: const EdgeInsets.only(right: 6), decoration: BoxDecoration(color: c, shape: BoxShape.circle, border: Border.all(color: p.border))),
        ]),
      ]),
    );
  }
}
