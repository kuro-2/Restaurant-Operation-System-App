// Member profile (Family.dc.html): membership, family on the membership, the 16-detail
// member profile, nutrition on menus, dietary needs, invitations and account links.
// Dietary needs, allergies and the birthday are saved to the account (update_my_profile), so
// menus, the kitchen and OpenTable see them; the other details stay on this phone for now.
import 'package:api_contracts/api_contracts.dart' show QsrApiException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app.dart' show themeChoice;
import '../live.dart';
import '../state.dart';
import '../ui.dart';

const diets = ['Gluten Free', 'Celiac', 'Diabetic · Show Carbs', 'Nut Allergy', 'Shellfish Allergy', 'Vegetarian'];

/// What each dietary chip saves on the account (the allergen words the menus use).
const dietCodes = {
  'Gluten Free': ['gluten'],
  'Celiac': ['gluten', 'celiac'],
  'Diabetic · Show Carbs': ['diabetic'],
  'Nut Allergy': ['peanut', 'tree nut'],
  'Shellfish Allergy': ['shellfish'],
  'Vegetarian': ['vegetarian'],
};

/// The chips that are on for a saved allergen list.
List<String> dietsFrom(List codes) {
  final have = {for (final c in codes) '$c'.toLowerCase()};
  return [
    for (final d in diets)
      if (dietCodes[d]!.every(have.contains) && (d != 'Gluten Free' || !have.contains('celiac'))) d,
  ];
}

/// The allergen list for a set of chips (keeps any other words already on the account).
List<String> codesFor(List<String> on, List existing) {
  final known = {for (final v in dietCodes.values) ...v};
  return {
    for (final c in existing)
      if (!known.contains('$c'.toLowerCase())) '$c',
    for (final d in on) ...dietCodes[d]!,
  }.toList();
}

/// Reads a birthday typed as 3/14/1990, 1990-03-14 or March 14, 1990. Null when it has no year
/// or is not a real date.
DateTime? parseBirthday(String s) {
  final t = s.trim();
  final iso = DateTime.tryParse(t);
  if (iso != null) return iso;
  const months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
  int? y, m, d;
  final num = RegExp(r'^(\d{1,2})[/.-](\d{1,2})[/.-](\d{4})$').firstMatch(t);
  final word = RegExp(r'^([A-Za-z]+)\.?\s+(\d{1,2}),?\s+(\d{4})$').firstMatch(t);
  if (num != null) {
    m = int.parse(num[1]!);
    d = int.parse(num[2]!);
    y = int.parse(num[3]!);
  } else if (word != null && word[1]!.length >= 3) {
    final i = months.indexOf(word[1]!.substring(0, 3).toLowerCase());
    if (i >= 0) {
      m = i + 1;
      d = int.parse(word[2]!);
      y = int.parse(word[3]!);
    }
  }
  if (y == null || m == null || d == null || m < 1 || m > 12 || d < 1) return null;
  final out = DateTime(y, m, d);
  return out.month == m && out.day == d ? out : null;
}

String _ymd(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String _prettyDay(String ymd) {
  final d = DateTime.tryParse(ymd);
  if (d == null) return ymd;
  const m = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
  return '${m[d.month - 1]} ${d.day}';
}

const profileGroups = [
  ('About You', [('name', 'Preferred name & pronunciation', 'How we should greet you'), ('bday', 'Birthday', 'Month, day and year, e.g. 3/14/1990'), ('work', 'Work', 'Company, title, industry')]),
  ('At the Table', [
    ('allergy', 'Allergies & dietary needs', 'Shared with the kitchen'),
    ('steak', 'Steak', 'Cut, temperature, sauce, sides'),
    ('dishes', 'Favorite dishes', 'By restaurant'),
    ('seat', 'Seating', 'Table, booth or bar'),
  ]),
  ('Drinks', [('cocktail', 'Cocktail', 'Spirit, brand, preparation, garnish'), ('wine', 'Wine', 'Varietals, regions, price range'), ('water', 'Water & coffee', 'Still or sparkling, coffee order')]),
  ('Service & Style', [('service', 'Service style', 'Pace, discreet or social'), ('server', 'Preferred server', 'By restaurant'), ('interests', 'Music & interests', 'Atmosphere, golf, travel, art')]),
  ('Celebrations & Contact', [('celebrate', 'Celebrations', 'Anniversary, milestones'), ('contact', 'How we reach you', 'Text, email or call'), ('invites', 'Event invitations', 'Socials, wine dinners, business dining')]),
];

String initials(String n) {
  final parts = n.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).take(2);
  final s = parts.map((w) => w[0].toUpperCase()).join();
  return s.isEmpty ? '?' : s;
}

class FamilyScreen extends ConsumerStatefulWidget {
  const FamilyScreen({super.key});
  @override
  ConsumerState<FamilyScreen> createState() => _FamilyState();
}

class _FamilyState extends ConsumerState<FamilyScreen> {
  bool famForm = false, tierOpen = false;
  String rel = 'Spouse';
  List<String> famDiet = [];
  String? editKey, saveErr;
  bool saving = false;
  final famName = TextEditingController(), famBday = TextEditingController(), editCtl = TextEditingController();

  @override
  void dispose() {
    famName.dispose();
    famBday.dispose();
    editCtl.dispose();
    super.dispose();
  }

  void _prof(void Function(Map<String, dynamic> p) f) => ref.read(pcdProvider.notifier).edit((d) {
        final p = Map<String, dynamic>.from((d['profile'] as Map?) ?? {});
        f(p);
        d['profile'] = p;
      });

  /// Saves to the account; shows a plain message if it doesn't go through. Returns true when saved.
  Future<bool> _save(Map<String, dynamic> patch) async {
    setState(() {
      saving = true;
      saveErr = null;
    });
    try {
      await ref.read(liveProvider.notifier).updateProfile(patch);
      return true;
    } catch (e) {
      if (mounted) setState(() => saveErr = QsrApiException.from(e).friendly);
      return false;
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _toggleDiet(String d) async {
    final l = ref.read(liveProvider);
    if (!l.signedIn) {
      return _prof((p) {
        final cur = ((p['diet'] as List?) ?? []).cast<String>().toList();
        cur.contains(d) ? cur.remove(d) : cur.add(d);
        cur.isEmpty ? p.remove('diet') : p['diet'] = cur;
      });
    }
    final existing = (l.profile?['allergens'] as List?) ?? const [];
    final on = dietsFrom(existing);
    on.contains(d) ? on.remove(d) : on.add(d);
    await _save({'allergens': codesFor(on, existing)});
  }

  /// The account, this phone's saved details, family, chat and every bag go together.
  void _signOut() {
    ref.read(liveProvider.notifier).signOut();
    context.go('/home');
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(pcdProvider);
    final l = ref.watch(liveProvider);
    final cfg = brandStore.config;
    final me = l.fullName.isEmpty ? 'Guest' : l.fullName;
    final since = DateTime.tryParse('${l.profile?['member_since'] ?? ''}');
    final prof = {
      ...s.profile,
      // the account's copy wins for what's saved there
      if (l.signedIn && '${l.profile?['dietary_notes'] ?? ''}'.isNotEmpty) 'allergy': '${l.profile!['dietary_notes']}',
      if (l.signedIn && l.profile?['birthday'] != null) 'bday': _prettyDay('${l.profile!['birthday']}'),
    };
    final nutPick = (prof['nutrition'] as String?) ?? 'Hide';
    final myDiet = l.signedIn ? dietsFrom((l.profile?['allergens'] as List?) ?? const []) : ((prof['diet'] as List?) ?? []).cast<String>();
    final total = profileGroups.fold(0, (n, g) => n + g.$2.length);
    final filled = profileGroups.fold(0, (n, g) => n + g.$2.where((r) => (prof[r.$1] ?? '') != '').length);

    Widget dietChips(List<String> on, ValueChanged<String> pick) => Wrap(spacing: 6, runSpacing: 6, children: [
          for (final d in diets) Semantics(selected: on.contains(d), child: Chip2(d, on: on.contains(d), h: 44, size: 12, pad: 12, onTap: () => pick(d))),
        ]);
    Widget smallBtn(String label, VoidCallback onTap, {bool solid = false}) => Expanded(child: Pill(label, h: 44, size: 12, w: solid ? w7 : w6, ls: 1, outline: !solid, onTap: onTap));

    return PcdPage(gap: 22, children: [
      Row(children: [
        Container(
          width: 56,
          height: 56,
          alignment: Alignment.center,
          decoration: BoxDecoration(shape: BoxShape.circle, color: const Color(0xFF2A2A2A), border: Border.all(color: C.border)),
          child: Tx(initials(me), size: 18, w: w6),
        ),
        const SizedBox(width: 14),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx(me, size: 22, w: w7), Tx(l.signedIn ? '${cfg.text('membership_name', 'The Cut')} · ${l.tierName} member' : 'Guest', size: 13, c: C.dim)])),
      ]),
      Panel(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Kicker('Membership'),
          const SizedBox(height: 4),
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Expanded(child: Tx(l.signedIn ? l.tierName : 'Not a member yet', size: 18, w: w6)),
            if (l.signedIn) Text.rich(TextSpan(children: [TextSpan(text: pts(l.points), style: ts(18, w: w7)), TextSpan(text: ' ${l.pointsLabel}', style: ts(13, c: C.dim))])),
          ]),
          const SizedBox(height: 4),
          Tx(
            l.signedIn
                ? [
                    if (l.memberId.isNotEmpty) 'Member ${l.memberId}',
                    if (since != null) 'since ${since.year}',
                    if (l.nextTier != null) '${pts(l.toNextTier)} to ${l.nextTier!['name']}',
                  ].join(' · ')
                : 'Join ${cfg.text('membership_name', 'The Cut')} to earn ${l.earnRate} point for every \$1.',
            size: 13,
            c: C.mute,
            h: 1.45,
          ),
        ]),
      ),
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Kicker('Family on Your Membership'),
        const SizedBox(height: 6),
        _famRow(me, l.signedIn ? 'Member' : 'Guest', initials(me)),
        for (final (i, f) in s.family.indexed)
          _famRow(
            f['name'] as String,
            '${f['rel']}${(f['bday'] ?? '') != '' ? ' · Birthday ${f['bday']}' : ''}${((f['diet'] as List?) ?? []).isNotEmpty ? ' · ${(f['diet'] as List).join(', ')}' : ''}',
            initials(f['name'] as String),
            onRemove: () => ref.read(pcdProvider.notifier).edit((d) => d['family'] = ((d['family'] as List?) ?? []).toList()..removeAt(i)),
          ),
        const SizedBox(height: 12),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          alignment: Alignment.topCenter,
          child: !famForm
              ? Align(alignment: Alignment.centerLeft, child: Tap(onTap: () => setState(() => famForm = true), label: 'Add a family member', child: SizedBox(height: 44, child: Center(widthFactor: 1, child: Tx('+ Add a family member', size: 14, w: w6, deco: TextDecoration.underline)))))
              : Panel(
                  pad: const EdgeInsets.all(14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Tx('Add a family member', size: 15, w: w6),
                    const SizedBox(height: 10),
                    Field(controller: famName, hint: 'Full name', h: 46, fill: C.bg),
                    const SizedBox(height: 10),
                    Row(children: [
                      for (final (i, r) in const ['Spouse', 'Partner', 'Child', 'Parent'].indexed) ...[
                        if (i > 0) const SizedBox(width: 6),
                        Expanded(child: Chip2(r, on: r == rel, h: 44, size: 12, pad: 2, w: w6, onTap: () => setState(() => rel = r))),
                      ],
                    ]),
                    const SizedBox(height: 10),
                    Field(controller: famBday, hint: 'Birthday (optional), e.g. March 4', h: 46, fill: C.bg),
                    const SizedBox(height: 10),
                    Tx('Dietary needs (optional)', size: 12, c: C.dim),
                    const SizedBox(height: 6),
                    dietChips(famDiet, (d) => setState(() => famDiet = famDiet.contains(d) ? (famDiet.toList()..remove(d)) : [...famDiet, d])),
                    const SizedBox(height: 10),
                    Row(children: [
                      smallBtn('Cancel', () => setState(() => famForm = false)),
                      const SizedBox(width: 8),
                      smallBtn('Save', () {
                        final name = famName.text.trim();
                        if (name.isEmpty) return;
                        ref.read(pcdProvider.notifier).edit((d) => d['family'] = [
                              ...((d['family'] as List?) ?? []),
                              {'name': name, 'rel': rel, 'bday': famBday.text.trim(), 'diet': famDiet},
                            ]);
                        famName.clear();
                        famBday.clear();
                        setState(() {
                          famForm = false;
                          famDiet = [];
                        });
                      }, solid: true),
                    ]),
                  ]),
                ),
        ),
      ]),
      Container(
        padding: const EdgeInsets.only(top: 6),
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: C.line))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SizedBox(height: 12),
          Tx('Member Profile', size: 20, w: w7),
          const SizedBox(height: 8),
          Tx(
            l.signedIn
                ? 'Share what you like. Allergies, dietary needs and your birthday are saved to your account for our kitchens. Everything else stays on this phone for now.'
                : 'Share what you like. Sign in to The Cut to save allergies and your birthday to your account; for now this stays on this phone.',
            size: 13,
            c: C.mute,
            h: 1.5,
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: Tx('$filled of $total details added', size: 12, w: w6)),
            Tx(filled == total ? 'Profile complete' : '${total - filled} to go', size: 12, c: C.dim),
          ]),
          const SizedBox(height: 8),
          Bar(filled / total),
        ]),
      ),
      Panel(
        r: 14,
        pad: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Tx('Nutrition on menus', size: 15, w: w6),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(color: C.bg, borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
            child: Row(children: [
              for (final n in const ['Macros', 'Insulin', 'Hide'])
                Expanded(
                  child: Tap(
                    onTap: () => _prof((p) => p['nutrition'] = n),
                    label: n,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      height: 44,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(color: n == nutPick ? C.ink : Colors.transparent, borderRadius: BorderRadius.circular(999)),
                      child: Tx(n, size: 12, w: w6, c: n == nutPick ? C.bg : C.ink),
                    ),
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 8),
          Tx(
            const {
              'Macros': 'Calories, protein, fat and carbs shown on every dish.',
              'Insulin': 'Total and net carbs per dish, to help with insulin dosing.',
              'Hide': 'Nutrition is hidden on menus. Choose Macros or Insulin to show it when you order.',
            }[nutPick]!,
            size: 12,
            c: C.mute,
            h: 1.5,
          ),
          const SizedBox(height: 14),
          Tx('Dietary needs', size: 13, w: w6),
          const SizedBox(height: 8),
          dietChips(myDiet, (d) => saving ? null : _toggleDiet(d)),
          const SizedBox(height: 8),
          if (saveErr != null && editKey == null) Semantics(liveRegion: true, child: Tx(saveErr!, size: 12, c: C.red, h: 1.45)),
          Tx(
            l.signedIn
                ? 'Saved to your account: menus flag dishes to avoid, and your bookings tell the restaurant.'
                : 'Kept on this phone. Sign in to share them with the kitchen.',
            size: 12,
            c: C.dim,
            h: 1.45,
          ),
        ]),
      ),
      Panel(
        r: 14,
        pad: const EdgeInsets.fromLTRB(14, 6, 14, 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(padding: const EdgeInsets.only(top: 8), child: Tx('Invite me to', size: 15, w: w6)),
          for (final (i, (k, label, sub)) in const [('inviteOpenings', 'New openings', 'First looks and opening nights'), ('inviteTastings', 'Tastings', 'Chef’s tastings and new menu previews')].indexed)
            Container(
              constraints: const BoxConstraints(minHeight: 60),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: i == 0 ? C.line : Colors.transparent))),
              child: SwitchRow(label: label, sub: sub, on: prof[k] == true, onTap: () => _prof((p) => prof[k] == true ? p.remove(k) : p[k] = true)),
            ),
        ]),
      ),
      for (final (title, rows) in profileGroups)
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Kicker(title),
          const SizedBox(height: 6),
          for (final (k, label, hint) in rows) _profileRow(k, label, hint, (prof[k] ?? '') as String),
        ]),
      Container(
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: C.line))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _link('Payment method', () => context.push('/wallet')),
          _link('Points history', () => context.go('/cut')),
          // the app has no push notifications: say how the restaurant actually reaches the guest
          _link('Notifications', () => toast(context, 'The app doesn\'t send notifications yet. We text or email you about your reservations and orders.')),
          if (cfg.allowToggle('customer'))
            ValueListenableBuilder<String?>(
              valueListenable: themeChoice,
              builder: (_, v, _) {
                final cur = v ?? cfg.defaultMode('customer');
                return Container(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
                  child: Row(children: [
                    Expanded(child: Tx('Appearance', size: 15, w: w6)),
                    for (final (k, label) in const [('dark', 'Dark'), ('light', 'Light'), ('system', 'Auto')]) ...[
                      const SizedBox(width: 6),
                      Chip2(label, on: cur == k, h: 44, size: 12, pad: 12, onTap: () async {
                        themeChoice.value = k;
                        (await SharedPreferences.getInstance()).setString('pcdThemeMode', k);
                      }),
                    ],
                  ]),
                );
              },
            ),
          _link('Change membership', () => setState(() => tierOpen = !tierOpen)),
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            child: !tierOpen
                ? const SizedBox(width: double.infinity)
                : Container(
                    padding: const EdgeInsets.fromLTRB(0, 12, 0, 14),
                    decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Tx('Memberships are changed with our member team, so they can walk you through it personally.', size: 13, c: C.soft, h: 1.5),
                      const SizedBox(height: 10),
                      Row(children: [
                        if (cfg.text('member_phone', '').isNotEmpty) ...[
                          Expanded(child: Pill('Call Us', h: 44, size: 12, w: w7, ls: 1, onTap: () => launchTel(cfg.text('member_phone', '')))),
                          const SizedBox(width: 8),
                        ],
                        Expanded(child: Pill('Ask the Concierge', h: 44, size: 12, w: w6, ls: 1, outline: true, onTap: () => context.push('/concierge'))),
                      ]),
                    ]),
                  ),
          ),
          Tap(
            onTap: _signOut,
            label: 'Log out',
            child: SizedBox(height: 46, child: Row(children: [Expanded(child: Tx('Log Out', size: 15, w: w6, c: C.red)), Tx('›', size: 15, w: w6, c: C.red)])),
          ),
        ]),
      ),
    ]);
  }

  Widget _link(String label, VoidCallback onTap) => Tap(
        onTap: onTap,
        label: label,
        child: Container(
          constraints: const BoxConstraints(minHeight: 46),
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
          child: Row(children: [Expanded(child: Tx(label, size: 15)), Tx('›', size: 15, c: C.dim)]),
        ),
      );

  Widget _famRow(String name, String sub, String ini, {VoidCallback? onRemove}) => Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
        child: Row(children: [
          Container(width: 40, height: 40, alignment: Alignment.center, decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0xFF2A2A2A)), child: Tx(ini, size: 13, w: w6)),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx(name, size: 15, w: w5), Tx(sub, size: 12, c: C.dim)])),
          if (onRemove != null) Tap(onTap: onRemove, label: 'Remove $name', child: SizedBox(height: 44, child: Center(widthFactor: 1, child: Padding(padding: const EdgeInsets.only(left: 12), child: Tx('Remove', size: 12, c: C.dim, deco: TextDecoration.underline))))),
        ]),
      );

  Future<void> _saveRow(String k) async {
    final v = editCtl.text.trim();
    final l = ref.read(liveProvider);
    if (l.signedIn && k == 'allergy') {
      if (!await _save({'dietary_notes': v})) return;
    } else if (l.signedIn && k == 'bday' && v.isNotEmpty) {
      final saved = l.profile?['birthday'];
      final d = parseBirthday(v);
      if (saved != null) {
        if (d == null || _ymd(d) != '$saved') {
          setState(() => saveErr = 'Your birthday is already saved. Ask your server or our team to change it.');
          return;
        }
      } else {
        if (d == null) {
          setState(() => saveErr = 'Add the month, day and year, like 3/14/1990.');
          return;
        }
        if (d.isAfter(DateTime.now())) {
          setState(() => saveErr = 'That date hasn\'t happened yet.');
          return;
        }
        if (!await _save({'birthday': _ymd(d)})) return;
      }
    } else {
      _prof((p) => v.isEmpty ? p.remove(k) : p[k] = v);
    }
    if (mounted) setState(() => editKey = null);
  }

  Widget _profileRow(String k, String label, String hint, String val) {
    final editing = editKey == k;
    return Container(
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
      child: AnimatedSize(
        duration: const Duration(milliseconds: 180),
        alignment: Alignment.topCenter,
        child: editing
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Tx(label, size: 13, w: w6),
                  const SizedBox(height: 6),
                  Field(controller: editCtl, hint: hint, h: 46, fill: C.bg, keyboard: k == 'bday' ? TextInputType.datetime : null),
                  if (k == 'bday' && ref.read(liveProvider).signedIn) ...[
                    const SizedBox(height: 6),
                    Tx('Once saved, your birthday can only be changed by our team.', size: 12, c: C.dim),
                  ],
                  if (saveErr != null) ...[
                    const SizedBox(height: 6),
                    Semantics(liveRegion: true, child: Tx(saveErr!, size: 12, c: C.red, h: 1.45)),
                  ],
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(child: Pill('Cancel', h: 44, size: 12, ls: 1, outline: true, onTap: () => setState(() {
                      editKey = null;
                      saveErr = null;
                    }))),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Pill(saving ? 'Saving…' : 'Save', h: 44, size: 12, w: w7, ls: 1, onTap: saving ? null : () => _saveRow(k)),
                    ),
                  ]),
                ]),
              )
            : Tap(
                onTap: () => setState(() {
                  editKey = k;
                  saveErr = null;
                  final saved = ref.read(liveProvider).profile?['birthday'];
                  editCtl.text = k == 'bday' && saved != null ? '$saved' : val;
                }),
                label: label,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 56),
                  child: Row(children: [
                    Expanded(
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Tx(label, size: 15),
                        Tx(val.isEmpty ? hint : val, size: 12, c: val.isEmpty ? C.dim : C.soft),
                      ]),
                    ),
                    const SizedBox(width: 12),
                    Tx(val.isEmpty ? 'Add ›' : 'Edit ›', size: 13, w: w6, c: val.isEmpty ? C.ink : C.dim),
                  ]),
                ),
              ),
      ),
    );
  }
}
