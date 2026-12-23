// Guest screens: what someone who is not a member of The Cut sees (Guest.dc.html, GuestWallet.dc.html,
// GuestProfile.dc.html). Non-members cannot open The Cut: its tab shows the sign-in ("Invited?
// Activate it") and "Discover The Cut" (below). Everything shown here is real: the details a guest
// gave for a booking or an order on this phone, and their reservations. Nothing is made up (no
// sample names, points or progress).
import 'package:api_contracts/api_contracts.dart' show Json, QsrApiException;
import 'package:brand_kit/brand_kit.dart' show LiveColor;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../data.dart' show pastTag, reservationStatusLabel;
import '../live.dart';
import '../ui.dart';
import 'wallet.dart';

Widget _striped({required Widget child, double r = 16, EdgeInsets pad = const EdgeInsets.all(16)}) => Stack(children: [
      Positioned.fill(child: ClipRRect(borderRadius: BorderRadius.circular(r), child: const ColoredBox(color: C.black, child: Stripes(alpha: 0.04)))),
      Container(
        width: double.infinity,
        padding: pad,
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(r), border: Border.all(color: C.border)),
        child: child,
      ),
    ]);

// ---------- Discover The Cut (from the members-only sign-in) ----------

/// What The Cut is and how invitations work. Shown from The Cut's sign-in to non-members.
/// Levels, perks and the earn rate are the restaurant's own program (PCD Kitchen → Rewards,
/// customer_boot loyalty); nothing here is a fixed number.
class CutDiscover extends ConsumerWidget {
  const CutDiscover({super.key, required this.onBack, required this.onLogIn, required this.onActivate, this.signedIn = false});
  final VoidCallback onBack, onLogIn, onActivate;

  /// Signed in without a membership: no Log In, just the invitation code.
  final bool signedIn;

  Widget _level(String name, List<(String, String)> rows, {bool diamond = false}) => Panel(
        pad: const EdgeInsets.fromLTRB(16, 14, 16, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [Tx(name, size: 16, w: w7), if (diamond) ...[const SizedBox(width: 6), const Diamond(size: 12)]]),
          const SizedBox(height: 4),
          for (final (i, (k, v)) in rows.indexed) KV(k, v, last: i == rows.length - 1),
        ]),
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = ref.watch(liveProvider);
    final club = brandStore.config.text('membership_name', 'The Cut');
    final label = l.pointsLabel;
    final unit = l.earnRate == 1 ? (label == 'points' ? 'point' : label) : label;
    final tiers = [for (final t in (l.program['tiers'] as List? ?? const [])) if (t is Map) Map<String, dynamic>.from(t)]
      ..sort((a, b) => ((a['threshold'] as num?) ?? 0).compareTo((b['threshold'] as num?) ?? 0));
    final base = tiers.where((t) => ((t['threshold'] as num?) ?? 0) <= 0).firstOrNull;
    final levels = tiers.where((t) => t != base).toList();
    List<String> perks(Map<String, dynamic> t) => [for (final p in (t['perks'] as List? ?? const [])) '$p'.trim()].where((p) => p.isNotEmpty).toList();
    List<(String, String)> rows(Map<String, dynamic> t) {
      final m = (t['multiplier'] as num?) ?? 1;
      final at = (t['threshold'] as num?) ?? 0;
      return [
        if (at > 0) ('Reached at', '${pts(at)} $label'),
        if (m != 1) ('Points', '${m == m.roundToDouble() ? m.toInt() : m}x on every \$1'),
        for (final p in perks(t)) (p, '✓'),
      ];
    }

    final window = (l.program['tier_window_days'] as num?)?.toInt() ?? 0;
    final steps = [
      'Every \$1 at a PCD restaurant earns ${l.earnRate} $unit.',
      if (window > 0) 'Your level counts what you earned in the last $window days.',
      'Invitations come from the restaurant, by email. Watch your inbox.',
    ];
    return PcdPage(gap: 18, pad: const EdgeInsets.fromLTRB(20, 0, 20, 28), children: [
      Align(alignment: Alignment.centerLeft, child: BackBtn(onTap: onBack)),
      _striped(
        r: 18,
        pad: const EdgeInsets.fromLTRB(16, 18, 16, 16),
        child: Column(children: [
          Pic(A.cutLogo, h: 56, fit: BoxFit.contain),
          const SizedBox(height: 8),
          Kicker('Exclusive · Members Only', c: C.mute, size: 12),
          const SizedBox(height: 8),
          Tx('PCD\'s private dining club, by invitation only.', size: 13, c: C.dim),
        ]),
      ),
      Tx(
        '${l.program['name'] as String? ?? club} rewards the guests who dine with us most. Members earn ${l.earnRate} $unit for every \$1 at every Prime Concepts Detroit restaurant${l.redeemPerDollar > 0 ? ' and use them at checkout (${pts(l.redeemPerDollar)} $label = \$1)' : ''}.',
        size: 15,
        c: C.soft,
        h: 1.55,
      ),
      if (levels.isNotEmpty)
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Kicker(levels.length == 1 ? 'One Level Up' : '${levels.length} Levels'),
          const SizedBox(height: 10),
          for (final (i, t) in levels.indexed) ...[
            if (i > 0) const SizedBox(height: 10),
            _level('${t['name'] ?? t['key'] ?? ''}', rows(t), diamond: i == levels.length - 1),
          ],
        ]),
      if (base != null && perks(base).isNotEmpty)
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Kicker('Every Member Gets'),
          const SizedBox(height: 6),
          Tx(perks(base).join(' · '), size: 14, c: C.soft, h: 1.6),
        ]),
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Kicker('How to Be Invited'),
        for (final (i, t) in steps.indexed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 9),
            child: Row(children: [SizedBox(width: 22, child: Tx((i + 1).toString().padLeft(2, '0'), size: 13, w: w7, c: C.red)), const SizedBox(width: 14), Expanded(child: Tx(t, size: 14))]),
          ),
      ]),
      if (signedIn) Pill('Activate with your invitation code', onTap: onActivate) else ...[
        Pill('Log In', onTap: onLogIn),
        InvitedLink(onTap: onActivate, size: 15),
      ],
    ]);
  }
}

/// "Invited? Activate it": the way into The Cut for someone who was invited.
class InvitedLink extends StatelessWidget {
  const InvitedLink({super.key, required this.onTap, this.size = 17});
  final VoidCallback onTap;
  final double size;
  @override
  Widget build(BuildContext context) => Center(
        child: Tap(
          onTap: onTap,
          label: 'Invited? Activate it',
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Text.rich(TextSpan(children: [
                TextSpan(text: 'Invited? ', style: ts(size, c: C.mute)),
                TextSpan(text: 'Activate it', style: ts(size, w: w6, c: C.red)),
              ])),
            ),
          ),
        ),
      );
}

// ---------- Scan & Pay ----------

class GuestWalletScreen extends ConsumerWidget {
  const GuestWalletScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = ref.watch(liveProvider);
    final name = (l.signedIn ? l.fullName : '${l.guest?['name'] ?? ''}').trim();
    return PcdPage(pad: const EdgeInsets.fromLTRB(20, 0, 20, 16), children: [
      const Header('Scan & Pay', sub: 'Members show their code at the table. Your server scans it.'),
      Tap(
        onTap: () => context.go('/cut'),
        label: l.signedIn ? 'Activate The Cut to show your code' : 'Sign in to The Cut to show your code',
        child: Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(color: C.ink, borderRadius: BorderRadius.circular(20)),
          child: Column(children: [
            // no membership, no code: the pattern is shown faded, never as something to scan
            const Opacity(opacity: 0.12, child: ExcludeSemantics(child: QrCode(size: 176, label: 'No code yet'))),
            const SizedBox(height: 12),
            Tx(name.isEmpty ? 'Your rewards code' : name, size: 15, w: w6, c: C.bg),
            Tx(l.signedIn ? 'Activate The Cut to show your code' : 'Sign in to The Cut to show your code', size: 12, c: const LiveColor('bg', mix: ('ink', 0.4))),
          ]),
        ),
      ),
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Kicker('Your Rewards'),
        const SizedBox(height: 10),
        Tap(
          onTap: () => context.go('/cut'),
          label: 'The Cut, by invitation',
          child: Panel(
            r: 14,
            pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [Expanded(child: Tx('The Cut', size: 15, w: w6)), Tx('By invitation', size: 12, c: C.mute)]),
              const SizedBox(height: 6),
              Tx('Every \$1 at a PCD restaurant counts toward an invitation. Invited? Activate it on The Cut.', size: 12, c: C.mute, h: 1.45),
            ]),
          ),
        ),
        // only where a gift card can really be bought (the Order tab's Gift Card page)
        if (giftCardUrl() != null) ...[
        const SizedBox(height: 10),
        Tap(
          onTap: () => context.go('/order'),
          label: 'Buy a PCD gift card',
          child: Panel(
            r: 14,
            pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(children: [
              Container(
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(5), boxShadow: const [BoxShadow(color: Color(0x80000000), blurRadius: 6, offset: Offset(0, 2))]),
                child: Pic(A.giftCard2, w: 64, h: 41, r: 5),
              ),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx('PCD Gift Card', size: 15, w: w6), Tx('Buy one in Order › Gift Card', size: 12, c: C.dim)])),
              Tx('Buy ›', size: 13, w: w6),
            ]),
          ),
        ),
        ],
      ]),
      if (demoPay) const AppleWalletButton(),
    ]);
  }
}

// ---------- PCD profile ----------

/// A guest's PCD profile: the details they gave for bookings and orders on this phone, their
/// reservations, and the way into The Cut.
class GuestProfileScreen extends ConsumerStatefulWidget {
  const GuestProfileScreen({super.key});
  @override
  ConsumerState<GuestProfileScreen> createState() => _GuestProfileState();
}

class _GuestProfileState extends ConsumerState<GuestProfileScreen> {
  bool editing = false, saving = false;
  String? err, savedNote;
  final name = TextEditingController(), phone = TextEditingController(), email = TextEditingController();

  @override
  void dispose() {
    for (final c in [name, phone, email]) {
      c.dispose();
    }
    super.dispose();
  }

  /// The details shown: the account's (signed in without a membership) or the guest session's.
  (String, String, String) _details(Live l) => l.signedIn
      ? (l.fullName, '${l.profile?['phone'] ?? ''}'.trim(), (l.email ?? '').trim())
      : ('${l.guest?['name'] ?? ''}'.trim(), '${l.guest?['phone'] ?? ''}'.trim(), '${l.guest?['email'] ?? ''}'.trim());

  void _edit(Live l) {
    final (n, p, e) = _details(l);
    name.text = n;
    phone.text = p;
    email.text = e;
    setState(() {
      editing = true;
      err = null;
      savedNote = null;
    });
  }

  /// Saves the details. A guest gets a new guest session with them (the same thing a booking or
  /// an order would start); bookings and orders already made keep the details they were made
  /// with. A signed-in account saves them to the account.
  Future<void> _save() async {
    final l = ref.read(liveProvider);
    final digits = phone.text.replaceAll(RegExp(r'\D'), '');
    if (name.text.trim().length < 2 || digits.length < 10) {
      setState(() => err = 'Enter your name and a 10-digit mobile number.');
      return;
    }
    final mail = email.text.trim();
    if (mail.isNotEmpty && !mail.contains('@')) {
      setState(() => err = 'Check the email address.');
      return;
    }
    final hadDetails = l.signedIn || l.guest != null;
    final hadBookings = l.reservations.isNotEmpty || l.orders.isNotEmpty;
    setState(() {
      saving = true;
      err = null;
    });
    try {
      final live = ref.read(liveProvider.notifier);
      if (l.signedIn) {
        final parts = name.text.trim().split(RegExp(r'\s+'));
        await live.updateProfile({'first_name': parts.first, 'last_name': parts.skip(1).join(' '), 'phone': phone.text.trim()});
      } else if (l.guest != null) {
        await live.changeGuestDetails(name: name.text.trim(), phone: phone.text.trim(), email: mail.isEmpty ? null : mail);
      } else {
        await live.continueAsGuest(name: name.text.trim(), phone: phone.text.trim(), email: mail.isEmpty ? null : mail);
      }
      await live.refresh(quiet: true);
      if (mounted) {
        setState(() {
          editing = false;
          savedNote = !hadDetails
              ? null
              : l.signedIn
                  ? 'Saved to your account. The restaurant uses these details from now on.'
                  : hadBookings
                      ? 'Saved. Bookings and orders from now on use these details. Ones you already made keep the details they were made with, so call the restaurant if one of those needs changing.'
                      : 'Saved. Your next booking or order uses these details.';
        });
      }
    } catch (e) {
      if (mounted) setState(() => err = QsrApiException.from(e).friendly);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = ref.watch(liveProvider);
    final g = l.guest;
    final (full, ph, em) = _details(l);
    final has = l.signedIn || g != null;
    final parts = full.split(RegExp(r'\s+')).where((x) => x.isNotEmpty).toList();
    final ini = parts.take(2).map((x) => x[0]).join().toUpperCase();
    final history = [...l.reservations]..sort((a, b) => '${b['start_at']}'.compareTo('${a['start_at']}'));
    final ahead = {for (final r in l.upcomingReservations) r['id']};

    Widget labelled(String label, TextEditingController c, {String hint = '', TextInputType? kb, Iterable<String>? af, bool enabled = true}) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Tx(label, size: 12, c: C.dim),
          const SizedBox(height: 4),
          IgnorePointer(ignoring: !enabled, child: Opacity(opacity: enabled ? 1 : 0.6, child: Field(controller: c, hint: hint, h: 46, fill: C.bg, keyboard: kb, autofill: af))),
        ]);

    Widget link(String label, VoidCallback onTap, {bool last = false, Color c = C.ink}) => Tap(
          onTap: onTap,
          label: label,
          child: Container(
            constraints: const BoxConstraints(minHeight: 46),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: last ? Colors.transparent : C.line))),
            child: Row(children: [Expanded(child: Tx(label, size: 15, c: c, w: c == C.red ? w6 : w4)), Tx('›', size: 15, c: c == C.red ? C.red : C.dim)]),
          ),
        );

    final rows = [
      ('Name', full),
      ('Phone number', ph),
      ('Email', em),
    ];

    return PcdPage(gap: 18, children: [
      Row(children: [
        Container(
          width: 56,
          height: 56,
          alignment: Alignment.center,
          decoration: BoxDecoration(shape: BoxShape.circle, color: C.raised, border: Border.all(color: C.border)),
          child: Tx(ini.isEmpty ? 'PCD' : ini, size: 18, w: w6),
        ),
        const SizedBox(width: 14),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx(full.isEmpty ? 'Your PCD Profile' : full, size: 22, w: w7), Tx('PCD Profile', size: 13, c: C.dim)])),
      ]),
      Panel(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Expanded(child: Kicker('PCD Profile')),
            if (!editing)
              Tap(
                onTap: () => _edit(l),
                label: has ? 'Edit your details' : 'Add your details',
                child: SizedBox(height: 44, child: Center(widthFactor: 1, child: Padding(padding: const EdgeInsets.only(left: 12), child: Tx(has ? 'Edit' : 'Add', size: 13, w: w6, deco: TextDecoration.underline)))),
              ),
          ]),
          const SizedBox(height: 4),
          Tx(
            !has
                ? 'Add your details once and use them for reservations and orders at every Prime Concepts Detroit restaurant.'
                : l.signedIn
                    ? 'The details on your account. The restaurant uses them for your reservations and orders.'
                    : 'The details your reservations and orders on this phone use. A mistake? Edit them: bookings and orders from now on use the new details.',
            size: 12,
            c: C.mute,
            h: 1.5,
          ),
          if (savedNote != null) Padding(padding: const EdgeInsets.only(top: 8), child: Semantics(liveRegion: true, child: Tx(savedNote!, size: 12, c: C.soft, h: 1.5))),
          const SizedBox(height: 10),
          if (!editing)
            for (final (label, v) in rows)
              Container(
                constraints: const BoxConstraints(minHeight: 44),
                decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
                child: Row(children: [
                  Tx(label, size: 13, c: C.dim),
                  const SizedBox(width: 12),
                  Expanded(child: Tx(v.isEmpty ? (has ? 'Not given' : 'Add') : v, size: 14, w: w5, c: v.isEmpty ? C.dim : C.ink, align: TextAlign.right)),
                ]),
              )
          else ...[
            labelled('Full name', name, af: const [AutofillHints.name]),
            const SizedBox(height: 10),
            labelled('Phone number', phone, hint: '(000) 000-0000', kb: TextInputType.phone, af: const [AutofillHints.telephoneNumber]),
            const SizedBox(height: 10),
            // an account's email is its sign-in: changed from the sign-in, not here
            labelled('Email', email, hint: 'you@email.com', kb: TextInputType.emailAddress, af: const [AutofillHints.email], enabled: !l.signedIn),
            if (err != null) Padding(padding: const EdgeInsets.only(top: 10), child: Semantics(liveRegion: true, child: Tx(err!, size: 13, c: C.red))),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: Pill('Cancel', h: 44, size: 12, ls: 1, outline: true, onTap: saving ? null : () => setState(() => editing = false))),
              const SizedBox(width: 8),
              Expanded(child: Pill(saving ? 'Saving…' : 'Save', h: 44, size: 12, w: w7, ls: 1, onTap: saving ? null : _save)),
            ]),
          ],
        ]),
      ),
      Tap(
        onTap: () => context.go('/cut'),
        label: 'The Cut: members only, by invitation',
        child: _striped(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [Pic(A.cutLogo, h: 30, fit: BoxFit.contain), const Spacer(), Tx('By Invitation', size: 10, w: w7, ls: 2, c: C.mute, upper: true)]),
            const SizedBox(height: 10),
            Tx(l.signedIn ? 'Invited? Activate it on The Cut with the code from your invitation.' : 'Every \$1 at a PCD restaurant counts toward an invitation. Invited? Activate it on The Cut.', size: 12, c: C.mute, h: 1.45),
          ]),
        ),
      ),
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Expanded(child: Kicker('Reservation History')),
          Tap(
            onTap: () => context.push('/reserve/mine'),
            label: 'See all reservations',
            child: SizedBox(height: 44, child: Center(widthFactor: 1, child: Padding(padding: const EdgeInsets.only(left: 12), child: Tx('See all', size: 13, c: C.mute)))),
          ),
        ]),
        const SizedBox(height: 4),
        if (history.isEmpty)
          Padding(padding: const EdgeInsets.symmetric(vertical: 10), child: Tx('Your reservations show here once you book.', size: 13, c: C.dim))
        else
          for (final Json r in history.take(3))
            Container(
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Tx('${r['store_name'] ?? ''}', size: 15, w: w5),
                    Tx('${r['local_time'] ?? ''} · ${r['party_size'] ?? ''} ${r['party_size'] == 1 ? 'guest' : 'guests'}', size: 12, c: C.dim),
                  ]),
                ),
                Tx(ahead.contains(r['id']) ? reservationStatusLabel(r) : pastTag(r), size: 11, w: w6, ls: 1, upper: true, c: ahead.contains(r['id']) ? C.ink : C.dim),
              ]),
            ),
      ]),
      Container(
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: C.line))),
        child: Column(children: [
          link('Rewards card & wallet', () => context.push('/wallet')),
          link('The Cut', () => context.go('/cut')),
          link('Payment method', () => toast(context, 'You pay on a secure payment page when you order or pay a deposit. Nothing is saved in the app.')),
          link(l.signedIn ? 'Sign Out' : 'Log Out', () async {
            // the account (if any), the details, bags and anything else personal on this phone go
            final live = ref.read(liveProvider.notifier);
            l.signedIn ? await live.signOut() : await live.forgetThisPhone();
            if (context.mounted) context.go('/home');
          }, last: true, c: C.red),
        ]),
      ),
    ]);
  }
}
