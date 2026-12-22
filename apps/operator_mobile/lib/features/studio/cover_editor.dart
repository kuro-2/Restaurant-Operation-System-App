// Connection editors that need more than a plain field:
//  * OpenTable cover rule (app.reservation_cover): store deposit per guest, from which party
//    size, its label, the free-cancellation window, date / weekday / time cover rules and ticketed
//    events. Money is typed in dollars and stored as integer cents.
//  * Toast menu filters (app.toast_menu_config): which Toast menus reach the app, brand-wide and
//    per restaurant.
// Both edit the connection's settings map in place; op_save_integration saves the whole map.
import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../pcd.dart';
import '../../widgets.dart';
import 'kit.dart';

/// Settings keys these editors own (JsonFields leaves them alone).
const coverKeys = {'deposit_cents_per_guest', 'deposit_min_party', 'deposit_label', 'refund_window_hours', 'cover_rules', 'events'};
const menuFilterKeys = {'menu_include', 'menu_exclude', 'menu_filters'};

/// The server's per-guest ceiling ($1,000) and refund-window ceiling (30 days).
const maxCentsPerGuest = 100000;
const maxRefundWindowHours = 720;

const weekdayNames = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];

final _clock = RegExp(r'^([01]?\d|2[0-3]):[0-5]\d$');
final _date = RegExp(r'^\d{4}-\d{2}-\d{2}$');

bool _isDate(String s) {
  if (!_date.hasMatch(s)) return false;
  final d = DateTime.tryParse(s);
  return d != null && '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}' == s;
}

bool _intIn(Object? v, int lo, int hi) => v is int && v >= lo && v <= hi;

/// Everything wrong with the OpenTable cover settings (empty = ready to save).
List<String> coverSettingsErrors(Json s) {
  final e = <String>[];
  if (s.containsKey('deposit_cents_per_guest') && !_intIn(s['deposit_cents_per_guest'], 0, maxCentsPerGuest)) {
    e.add('Deposit per guest must be an amount from \$0 to \$1,000.');
  }
  if (s.containsKey('deposit_min_party') && !_intIn(s['deposit_min_party'], 1, 50)) e.add('The deposit starts at a party size from 1 to 50.');
  if (s.containsKey('refund_window_hours') && !_intIn(s['refund_window_hours'], 0, maxRefundWindowHours)) {
    e.add('Free cancellation must be 0 to 720 hours before the table.');
  }
  void times(Json x, String what) {
    for (final k in const ['from', 'to']) {
      final v = '${x[k] ?? ''}'.trim();
      if (v.isNotEmpty && !_clock.hasMatch(v)) e.add('$what: "$v" is not a time. Use 24-hour time like 17:00.');
    }
    if (x.containsKey('refund_window_hours') && !_intIn(x['refund_window_hours'], 0, maxRefundWindowHours)) {
      e.add('$what: free cancellation must be 0 to 720 hours.');
    }
  }

  final rules = s['cover_rules'] is List ? s['cover_rules'] as List : const [];
  for (var i = 0; i < rules.length; i++) {
    final r = asJson(rules[i]);
    final what = 'Cover rule ${i + 1}${'${r['label'] ?? ''}'.trim().isEmpty ? '' : ' (${r['label']})'}';
    if ('${r['label'] ?? ''}'.trim().isEmpty) e.add('$what: give it a name guests will see.');
    if (!_intIn(r['cents_per_guest'], 1, maxCentsPerGuest)) e.add('$what: price per guest must be \$0.01 to \$1,000.');
    if (r.containsKey('min_party') && !_intIn(r['min_party'], 1, 50)) e.add('$what: party size from 1 to 50.');
    for (final d in r['dates'] is List ? r['dates'] as List : const []) {
      if (!_isDate('$d')) e.add('$what: "$d" is not a date. Use YYYY-MM-DD.');
    }
    for (final w in r['weekdays'] is List ? r['weekdays'] as List : const []) {
      if (!_intIn(w, 0, 6)) e.add('$what: unknown weekday.');
    }
    times(r, what);
  }

  final events = s['events'] is List ? s['events'] as List : const [];
  final ids = <String>{};
  for (var i = 0; i < events.length; i++) {
    final ev = asJson(events[i]);
    final what = 'Event ${i + 1}${'${ev['title'] ?? ''}'.trim().isEmpty ? '' : ' (${ev['title']})'}';
    if ('${ev['title'] ?? ''}'.trim().isEmpty) e.add('$what: give it a name.');
    if (!_isDate('${ev['date'] ?? ''}')) e.add('$what: pick the date as YYYY-MM-DD.');
    if (!_intIn(ev['cents_per_guest'], 0, maxCentsPerGuest)) e.add('$what: price per guest must be \$0 to \$1,000.');
    if (ev.containsKey('capacity') && !_intIn(ev['capacity'], 0, 5000)) e.add('$what: capacity is a number of guests (0 = no limit).');
    final id = '${ev['id'] ?? ''}'.trim();
    if (id.isEmpty || !ids.add(id)) e.add('$what: needs its own id.');
    times(ev, what);
  }
  return e;
}

/// Splits "Dinner, Brunch" (or one per line) into trimmed, de-duplicated names.
List<String> splitNames(String text) {
  final out = <String>[];
  for (final p in text.split(RegExp(r'[,\n]'))) {
    final t = p.trim();
    if (t.isNotEmpty && !out.any((o) => o.toLowerCase() == t.toLowerCase())) out.add(t);
  }
  return out;
}

/// Sets a name list, or removes the key when empty (so the server's default applies).
void setNames(Json m, String key, String text) {
  final names = splitNames(text);
  if (names.isEmpty) {
    m.remove(key);
  } else {
    m[key] = names;
  }
}

/// Everything wrong with the Toast menu filters (empty = ready to save).
List<String> menuFilterErrors(Json s) {
  final e = <String>[];
  void check(Object? v, String where) {
    if (v == null) return;
    if (v is! List) return e.add('$where must be a list of names.');
    if (v.length > 40) e.add('$where: 40 names at most.');
    if (v.any((x) => '$x'.length > 60)) e.add('$where: a name is over 60 characters.');
  }

  check(s['menu_include'], 'Only menus named');
  check(s['menu_exclude'], 'Leave out menus named');
  final per = s['menu_filters'];
  if (per != null && per is! Map) e.add('Per-restaurant menu filters are not readable.');
  if (per is Map) {
    for (final v in per.values) {
      check(asJson(v)['menu_include'], 'Only menus named (restaurant)');
      check(asJson(v)['menu_exclude'], 'Leave out menus named (restaurant)');
    }
  }
  return e;
}

String _dollars(Object? cents) => cents is int ? (cents % 100 == 0 ? '${cents ~/ 100}' : (cents / 100).toStringAsFixed(2)) : '${cents ?? ''}';

/// A dollars box that stores integer cents in [m][key] (text that is not money is kept as typed
/// so the error list can name it).
class MoneyField extends StatelessWidget {
  const MoneyField({super.key, required this.label, required this.m, required this.k, required this.touch, this.helper, this.emptyRemoves = false});
  final String label, k;
  final String? helper;
  final Json m;
  final VoidCallback touch;
  final bool emptyRemoves;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextFormField(
          key: ValueKey('money-$label'),
          initialValue: m[k] == null ? '' : _dollars(m[k]),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
          decoration: InputDecoration(labelText: label, prefixText: '\$', helperText: helper, helperMaxLines: 3),
          onChanged: (v) {
            final t = v.trim();
            if (t.isEmpty) {
              emptyRemoves ? m.remove(k) : m[k] = 0;
            } else {
              m[k] = parseCents(t) ?? t;
            }
            touch();
          },
        ),
      );
}

/// A whole-number box for [m][key]; empty removes the key (the server default applies).
class WholeField extends StatelessWidget {
  const WholeField({super.key, required this.label, required this.m, required this.k, required this.touch, this.helper});
  final String label, k;
  final String? helper;
  final Json m;
  final VoidCallback touch;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextFormField(
          key: ValueKey('int-$label'),
          initialValue: m[k] == null ? '' : '${m[k]}',
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(labelText: label, helperText: helper, helperMaxLines: 3),
          onChanged: (v) {
            final n = int.tryParse(v.trim());
            n == null ? m.remove(k) : m[k] = n;
            touch();
          },
        ),
      );
}

class _Text extends StatelessWidget {
  const _Text({required this.label, required this.m, required this.k, required this.touch, this.hint});
  final String label, k;
  final String? hint;
  final Json m;
  final VoidCallback touch;
  @override
  Widget build(BuildContext context) => Field(
        label: label,
        hint: hint,
        value: '${m[k] ?? ''}',
        onChanged: (v) {
          v.trim().isEmpty ? m.remove(k) : m[k] = v.trim();
          touch();
        },
      );
}

/// OpenTable cover settings: store deposit, cover rules and ticketed events.
class CoverSettingsEditor extends StatefulWidget {
  const CoverSettingsEditor({super.key, required this.settings, required this.touch});
  final Json settings;
  final VoidCallback touch;
  @override
  State<CoverSettingsEditor> createState() => _CoverSettingsEditorState();
}

class _CoverSettingsEditorState extends State<CoverSettingsEditor> {
  int rev = 0;
  Json get s => widget.settings;

  List<dynamic> _list(String k) {
    final v = s[k];
    if (v is List) return v;
    final l = <dynamic>[];
    s[k] = l;
    return l;
  }

  void _touch() {
    widget.touch();
    setState(() {});
  }

  void _changed() {
    rev++;
    _touch();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final rules = _list('cover_rules');
    final events = _list('events');
    final errors = coverSettingsErrors(s);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Kicker('Cover charge'),
      const SizedBox(height: 6),
      Text('Bookings with a cover pay on Toast first; OpenTable is booked once paid. No cover = straight to OpenTable.', style: tt.bodySmall),
      const SizedBox(height: 10),
      MoneyField(label: 'Deposit per guest', m: s, k: 'deposit_cents_per_guest', touch: _touch, helper: '0 = no deposit on ordinary nights'),
      WholeField(label: 'Deposit from party size', m: s, k: 'deposit_min_party', touch: _touch, helper: 'Smaller parties book without a deposit. Empty = every party.'),
      _Text(label: 'Deposit name guests see', m: s, k: 'deposit_label', touch: _touch, hint: 'Table deposit'),
      WholeField(label: 'Free cancellation until (hours before)', m: s, k: 'refund_window_hours', touch: _touch, helper: 'Empty = 24 hours. Cancel later and a manager may keep the deposit.'),
      SectionTitle('Cover rules (special nights)', action: 'Add rule', onAction: () {
        rules.add(<String, dynamic>{'label': '', 'cents_per_guest': 0, 'weekdays': <int>[], 'refundable': true, 'active': true});
        _changed();
      }),
      Text('The highest matching price per guest wins. Days follow the 4 AM cut-off: a 1 AM table belongs to the night before.', style: tt.bodySmall),
      const SizedBox(height: 8),
      for (var i = 0; i < rules.length; i++) _ruleCard(context, itemAt(rules, i), () {
        rules.removeAt(i);
        _changed();
      }, key: ValueKey('rule-$rev-$i')),
      SectionTitle('Ticketed events', action: 'Add event', onAction: () {
        events.add(<String, dynamic>{
          'id': 'ev-${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}',
          'title': '',
          'date': '',
          'cents_per_guest': 0,
          'capacity': 0,
          'refundable': false,
          'active': true,
        });
        _changed();
      }),
      Text('Booked with the event picked; the ticket price is paid on Toast per guest.', style: tt.bodySmall),
      const SizedBox(height: 8),
      for (var i = 0; i < events.length; i++) _eventCard(context, itemAt(events, i), () {
        events.removeAt(i);
        _changed();
      }, key: ValueKey('event-$rev-$i')),
      if (errors.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final e in errors) Text(e, style: tt.bodySmall?.copyWith(color: t.chili)),
          ]),
        ),
    ]);
  }

  Widget _ruleCard(BuildContext context, Json r, VoidCallback remove, {required Key key}) {
    final days = [for (final d in (r['weekdays'] is List ? r['weekdays'] as List : const [])) asInt(d)];
    return Card(
      key: key,
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _Text(label: 'Rule name guests see', m: r, k: 'label', touch: _touch, hint: 'New Year\'s Eve'),
          MoneyField(label: 'Price per guest', m: r, k: 'cents_per_guest', touch: _touch),
          Text('Weekdays (none = any day)', style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 4),
          Wrap(spacing: 4, runSpacing: 4, children: [
            for (var d = 0; d < 7; d++)
              FilterChip(
                label: Text(weekdayNames[d]),
                selected: days.contains(d),
                onSelected: (on) {
                  final next = {...days}..removeWhere((x) => x == d);
                  if (on) next.add(d);
                  final sorted = next.toList()..sort();
                  sorted.isEmpty ? r.remove('weekdays') : r['weekdays'] = sorted;
                  _touch();
                },
              ),
          ]),
          const SizedBox(height: 12),
          Field(
            label: 'Dates (YYYY-MM-DD, comma separated)',
            helper: 'Empty = every matching weekday',
            value: (r['dates'] is List ? r['dates'] as List : const []).join(', '),
            onChanged: (v) {
              setNames(r, 'dates', v);
              _touch();
            },
          ),
          Row(children: [
            Expanded(child: _Text(label: 'From', m: r, k: 'from', touch: _touch, hint: '17:00')),
            const SizedBox(width: 8),
            Expanded(child: _Text(label: 'To', m: r, k: 'to', touch: _touch, hint: '02:00')),
          ]),
          WholeField(label: 'From party size', m: r, k: 'min_party', touch: _touch, helper: 'Empty = every party'),
          Toggle(label: 'Refundable', value: r['refundable'] != false, onChanged: (v) {
            r['refundable'] = v;
            _touch();
          }),
          if (r['refundable'] != false) WholeField(label: 'Free cancellation until (hours before)', m: r, k: 'refund_window_hours', touch: _touch, helper: 'Empty = the store setting'),
          Toggle(label: 'On', value: r['active'] != false, onChanged: (v) {
            r['active'] = v;
            _touch();
          }),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: context.qsr.chili),
              onPressed: remove,
              icon: const Icon(Icons.delete_outline, size: 18),
              label: const Text('Remove rule'),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _eventCard(BuildContext context, Json ev, VoidCallback remove, {required Key key}) => Card(
        key: key,
        margin: const EdgeInsets.only(bottom: 8),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _Text(label: 'Event name', m: ev, k: 'title', touch: _touch, hint: 'NYE Gala'),
            _Text(label: 'Date (YYYY-MM-DD)', m: ev, k: 'date', touch: _touch, hint: '2026-12-31'),
            MoneyField(label: 'Price per guest', m: ev, k: 'cents_per_guest', touch: _touch),
            WholeField(label: 'Capacity (guests)', m: ev, k: 'capacity', touch: _touch, helper: 'Empty or 0 = no limit'),
            Row(children: [
              Expanded(child: _Text(label: 'From', m: ev, k: 'from', touch: _touch, hint: '19:00')),
              const SizedBox(width: 8),
              Expanded(child: _Text(label: 'To', m: ev, k: 'to', touch: _touch, hint: '02:00')),
            ]),
            Toggle(label: 'Refundable', value: ev['refundable'] != false, onChanged: (v) {
              ev['refundable'] = v;
              _touch();
            }),
            Toggle(label: 'Taking bookings', value: ev['active'] != false, onChanged: (v) {
              ev['active'] = v;
              _touch();
            }),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: context.qsr.chili),
                onPressed: remove,
                icon: const Icon(Icons.delete_outline, size: 18),
                label: const Text('Remove event'),
              ),
            ),
          ]),
        ),
      );
}

/// Toast menu filters: which of the restaurant's Toast menus reach the app.
class MenuFilterEditor extends StatefulWidget {
  const MenuFilterEditor({super.key, required this.settings, required this.touch, this.stores = const []});
  final Json settings;
  final VoidCallback touch;

  /// On the brand-wide card: each restaurant can have its own filters (menu_filters).
  final List<Json> stores;
  @override
  State<MenuFilterEditor> createState() => _MenuFilterEditorState();
}

class _MenuFilterEditorState extends State<MenuFilterEditor> {
  int rev = 0;

  void _touch() {
    widget.touch();
    setState(() {});
  }

  /// The two lists for [m] (the connection, or one restaurant's entry in menu_filters). [write]
  /// gives the map to change at the moment of typing, so a restaurant entry is created only
  /// when something is typed and dropped again when both lists are empty.
  List<Widget> _pair(Json m, String prefix, {Json Function()? write, VoidCallback? clean}) => [
        for (final (k, label, help) in const [
          ('menu_include', 'Only menus named', 'Comma separated. Empty = every menu (except the ones left out below).'),
          ('menu_exclude', 'Leave out menus named', 'Used when the list above is empty. Empty = the standard list (banquet, deposit, misc, do not remove, appfront, pharma).'),
        ])
          Field(
            label: '$prefix$label',
            helper: help,
            value: (m[k] is List ? m[k] as List : const []).join(', '),
            onChanged: (v) {
              setNames(write?.call() ?? m, k, v);
              clean?.call();
              _touch();
            },
          ),
      ];

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    final errors = menuFilterErrors(s);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Kicker('Menus in the app'),
      const SizedBox(height: 6),
      Text('Names match part of the Toast menu name, ignoring case ("dinner" matches "Dinner Menu").', style: Theme.of(context).textTheme.bodySmall),
      const SizedBox(height: 10),
      ..._pair(s, ''),
      if (widget.stores.isNotEmpty)
        for (final st in widget.stores)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text('${st['name']}: own menu filters'),
            subtitle: Text(asJson(asJson(s['menu_filters'])['${st['id']}']).isEmpty ? 'Uses the lists above' : 'Has its own lists'),
            children: [
              KeyedSubtree(
                key: ValueKey('filters-${st['id']}-$rev'),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _pair(
                  asJson(asJson(s['menu_filters'])['${st['id']}']),
                  '${st['name']}: ',
                  write: () => sub(sub(s, 'menu_filters'), '${st['id']}'),
                  clean: () {
                    final f = sub(s, 'menu_filters');
                    if (asJson(f['${st['id']}']).isEmpty) f.remove('${st['id']}');
                    if (f.isEmpty) s.remove('menu_filters');
                  },
                )),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () {
                    final f = sub(s, 'menu_filters')..remove('${st['id']}');
                    if (f.isEmpty) s.remove('menu_filters');
                    rev++;
                    _touch();
                  },
                  child: const Text('Use the lists above'),
                ),
              ),
            ],
          ),
      if (errors.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final e in errors) Text(e, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: context.qsr.chili)),
          ]),
        ),
    ]);
  }
}
