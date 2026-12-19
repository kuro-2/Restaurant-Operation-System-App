// Holiday themes: switch a theme on by hand or let the dates decide, and set each theme's
// dates, colours, falling effect and home-screen banner. Store managers can change these.
import 'package:api_contracts/api_contracts.dart';
import 'package:brand_kit/brand_kit.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:material_ui/material_ui.dart';

import '../../pcd.dart';
import '../../widgets.dart';
import 'kit.dart';

class HolidayStudio extends StatelessWidget {
  const HolidayStudio({super.key});

  @override
  Widget build(BuildContext context) => SectionPage(
        section: 'holidays',
        title: 'Holiday themes',
        sub: 'Seasonal colours, effects and banners',
        minRole: 'STORE_MANAGER',
        prepare: (j) {
          j.putIfAbsent('auto', () => true);
          j['themes'] = asJson(j['themes']);
          j.putIfAbsent('apply_to', () => ['customer', 'restaurant']);
          return j;
        },
        builder: (context, d, touch) => [_HolidayBody(d: d, touch: touch)],
      );
}

class _HolidayBody extends StatefulWidget {
  const _HolidayBody({required this.d, required this.touch});
  final Json d;
  final VoidCallback touch;
  @override
  State<_HolidayBody> createState() => _HolidayBodyState();
}

class _HolidayBodyState extends State<_HolidayBody> {
  void _t() {
    widget.touch();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.d;
    final themes = sub(d, 'themes');
    d['themes'] = themes;
    final applyTo = [for (final x in (d['apply_to'] as List? ?? const [])) '$x'];
    final now = activeHolidayFrom(d, DateTime.now());
    final keys = themes.keys.toList()
      ..sort((a, b) => '${asJson(themes[a])['start']}'.compareTo('${asJson(themes[b])['start']}'));
    final t = context.qsr;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      QsrCard(
        color: t.blush,
        child: Row(children: [
          Text(now?.emoji ?? '—', style: const TextStyle(fontSize: 26)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(now == null ? 'No holiday theme is showing today.' : '${now.name} is showing today (${now.reason == 'manual' ? 'switched on by hand' : 'by its dates'}).',
                style: ts(14, w: w6, c: t.ink)),
          ),
        ]),
      ),
      const SizedBox(height: 8),
      Toggle(label: 'Switch themes on by their dates', sub: 'Each enabled theme shows between its start and end dates.', value: d['auto'] != false, onChanged: (v) {
        d['auto'] = v;
        _t();
      }),
      Pick<String>(
        label: 'Show this theme now (overrides the dates)',
        value: '${d['active'] ?? ''}',
        items: {'': 'None, follow the dates', for (final k in keys) k: '${asJson(themes[k])['emoji'] ?? ''} ${asJson(themes[k])['name'] ?? k}'},
        onChanged: (v) {
          d['active'] = v.isEmpty ? null : v;
          _t();
        },
      ),
      Wrap(spacing: 8, children: [
        for (final (k, label) in const [('customer', 'Customer app'), ('restaurant', 'Restaurant app')])
          FilterChip(
            label: Text(label),
            selected: applyTo.contains(k),
            onSelected: (on) {
              d['apply_to'] = on ? [...applyTo, k] : applyTo.where((x) => x != k).toList();
              _t();
            },
          ),
      ]),
      SectionTitle('Themes', action: 'New theme', onAction: () async {
        final name = TextEditingController();
        final ok = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('New holiday theme'),
            content: TextField(controller: name, autofocus: true, decoration: const InputDecoration(labelText: 'Name (e.g. Restaurant Week)')),
            actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Add'))],
          ),
        );
        final n = name.text.trim();
        if (ok != true || n.isEmpty) return;
        var key = n.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_').replaceAll(RegExp(r'^_|_$'), '');
        while (themes.containsKey(key)) {
          key = '${key}_2';
        }
        final today = DateTime.now();
        String md(DateTime x) => '${x.month.toString().padLeft(2, '0')}-${x.day.toString().padLeft(2, '0')}';
        themes[key] = {
          'name': n,
          'emoji': '✨',
          'start': md(today),
          'end': md(today.add(const Duration(days: 7))),
          'effect': 'sparkles',
          'enabled': true,
          'recolor': true,
          'custom': true,
          'colors': {'accent': '#F70206', 'accent2': '#E8B007'},
          'banner': {'title': n, 'subtitle': '', 'cta_label': 'Reserve', 'cta_route': '/reserve'},
        };
        _t();
      }),
      for (final k in keys) _ThemeCard(key: ValueKey(k), id: k, j: sub(themes, k), touch: _t, onRemove: () {
        themes.remove(k);
        if (d['active'] == k) d['active'] = null;
        _t();
      }),
    ]);
  }
}

class _ThemeCard extends StatelessWidget {
  const _ThemeCard({super.key, required this.id, required this.j, required this.touch, required this.onRemove});
  final String id;
  final Json j;
  final VoidCallback touch, onRemove;

  @override
  Widget build(BuildContext context) {
    final colors = sub(j, 'colors');
    final banner = sub(j, 'banner');
    final theme = HolidayTheme.fromJson(id, j);
    final t = context.qsr;
    String? md(String v) => RegExp(r'^(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$').hasMatch(v) ? v : null;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ExpansionTile(
        shape: const Border(),
        leading: Text('${j['emoji'] ?? ''}', style: const TextStyle(fontSize: 24)),
        title: Text('${j['name'] ?? id}', style: ts(14, w: w6, c: j['enabled'] == false ? t.muted : t.ink)),
        subtitle: Text('${j['start'] ?? '?'} → ${j['end'] ?? '?'} · ${holidayEffects[j['effect']] ?? 'No effect'}${j['enabled'] == false ? ' · off' : ''}'),
        trailing: Switch(value: j['enabled'] != false, onChanged: (v) {
          j['enabled'] = v;
          touch();
        }),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        children: [
          HolidayBanner(theme: theme, textStyle: ts(14, w: w6, c: Colors.white)),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: Field(label: 'Name', value: '${j['name'] ?? ''}', onChanged: (v) {
              j['name'] = v;
              touch();
            })),
            const SizedBox(width: 10),
            SizedBox(width: 90, child: Field(label: 'Emoji', value: '${j['emoji'] ?? ''}', onChanged: (v) {
              j['emoji'] = v;
              touch();
            })),
          ]),
          Row(children: [
            Expanded(child: Field(label: 'Starts (MM-DD)', value: '${j['start'] ?? ''}', hint: '12-01', onChanged: (v) {
              if (md(v) != null) {
                j['start'] = v;
                touch();
              }
            })),
            const SizedBox(width: 10),
            Expanded(child: Field(label: 'Ends (MM-DD)', value: '${j['end'] ?? ''}', hint: '12-26', onChanged: (v) {
              if (md(v) != null) {
                j['end'] = v;
                touch();
              }
            })),
          ]),
          Text('Dates repeat every year. Holidays that move (Easter, Diwali, Lunar New Year) need this year\'s dates.', style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 12),
          Pick<String>(label: 'Falling effect', value: '${j['effect'] ?? 'none'}', items: holidayEffects, onChanged: (v) {
            j['effect'] = v;
            touch();
          }),
          Toggle(label: 'Use the theme colours for buttons and accents', value: j['recolor'] != false, onChanged: (v) {
            j['recolor'] = v;
            touch();
          }),
          ColorField(label: 'Main colour', value: '${colors['accent'] ?? '#F70206'}', onChanged: (v) {
            colors['accent'] = v;
            touch();
          }),
          ColorField(label: 'Second colour', value: '${colors['accent2'] ?? colors['accent'] ?? '#F70206'}', onChanged: (v) {
            colors['accent2'] = v;
            touch();
          }),
          const SizedBox(height: 4),
          const Kicker('Home banner'),
          const SizedBox(height: 8),
          Field(label: 'Title', value: '${banner['title'] ?? ''}', onChanged: (v) {
            banner['title'] = v;
            touch();
          }),
          Field(label: 'Message', value: '${banner['subtitle'] ?? ''}', lines: 3, onChanged: (v) {
            banner['subtitle'] = v;
            touch();
          }),
          Row(children: [
            Expanded(child: Field(label: 'Button', value: '${banner['cta_label'] ?? ''}', onChanged: (v) {
              banner['cta_label'] = v;
              touch();
            })),
            const SizedBox(width: 10),
            Expanded(
              child: Pick<String>(
                label: 'Opens',
                value: '${banner['cta_route'] ?? ''}',
                items: const {'': 'Nothing', '/reserve': 'Reserve', '/order': 'Order', '/events': 'Private events', '/cut': 'The Cut', '/wallet': 'Wallet (gift cards)', '/edit': 'The Edit', '/concierge': 'Concierge'},
                onChanged: (v) {
                  banner['cta_route'] = v;
                  touch();
                },
              ),
            ),
          ]),
          AssetField(label: 'Banner picture (optional)', value: '${banner['image_url'] ?? ''}', onChanged: (v) {
            banner['image_url'] = v;
            touch();
          }),
          if (j['custom'] == true)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(onPressed: onRemove, style: TextButton.styleFrom(foregroundColor: t.chili), icon: const Icon(Icons.delete_outline), label: const Text('Delete theme')),
            ),
        ],
      ),
    );
  }
}
