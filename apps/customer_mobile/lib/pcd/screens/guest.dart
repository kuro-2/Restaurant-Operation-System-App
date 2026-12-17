// Guest persona screens: Jordan Ellis is a PCD guest (not yet a member of The Cut).
// Guest.dc.html (The Cut tab: members-only splash and "Discover The Cut"),
// GuestWallet.dc.html (Scan & Pay) and GuestProfile.dc.html (PCD profile).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../state.dart';
import '../ui.dart';
import 'cut.dart' show Frosted;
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

Widget _progress(String left, String right, String note, {Color noteColor = C.dim, double lsize = 13}) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [Expanded(child: Tx(left, size: lsize, w: w6)), Tx(right, size: 12, c: C.mute)]),
      const SizedBox(height: 8),
      const Bar(0.63, h: 6),
      const SizedBox(height: 8),
      Tx(note, size: 12, c: noteColor),
    ]);

// ---------- The Cut tab for a guest ----------

class GuestCutScreen extends ConsumerStatefulWidget {
  const GuestCutScreen({super.key});
  @override
  ConsumerState<GuestCutScreen> createState() => _GuestCutState();
}

class _GuestCutState extends ConsumerState<GuestCutScreen> {
  bool info = false;
  VideoPlayerController? vc;

  @override
  void initState() {
    super.initState();
    _video();
  }

  Future<void> _video() async {
    final c = VideoPlayerController.asset(pa(A.steakVideo), videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true));
    try {
      await c.initialize();
      await c.setVolume(0);
      await c.setLooping(true);
      await c.play();
    } catch (_) {
      return;
    }
    if (!mounted) {
      c.dispose();
      return;
    }
    setState(() => vc = c);
  }

  @override
  void dispose() {
    vc?.dispose();
    super.dispose();
  }

  void _logIn() {
    // "Log In" is for members: leave the guest profile and open The Cut sign-in.
    ref.read(pcdProvider.notifier).signOut();
    context.go('/cut');
  }

  Widget _level(String name, List<(String, String)> rows, {bool diamond = false}) => Panel(
        pad: const EdgeInsets.fromLTRB(16, 14, 16, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [Tx(name, size: 16, w: w7), if (diamond) ...[const SizedBox(width: 6), const Diamond(size: 12)]]),
          const SizedBox(height: 4),
          for (final (i, (k, v)) in rows.indexed) KV(k, v, last: i == rows.length - 1),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final splash = Stack(fit: StackFit.expand, children: [
      Pic(A.steakPoster),
      if (vc != null) FittedBox(fit: BoxFit.cover, clipBehavior: Clip.hardEdge, child: SizedBox(width: vc!.value.size.width, height: vc!.value.size.height, child: VideoPlayer(vc!))),
      const ClipRect(child: Frosted()),
      Padding(
        padding: const EdgeInsets.fromLTRB(22, 0, 22, 34),
        child: Column(children: [
          Expanded(
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Semantics(label: 'The Prime Cut', image: true, child: Pic(A.cutLogo, w: 270, fit: BoxFit.contain)),
              const SizedBox(height: 14),
              Tx('Members only', size: 22),
            ]),
          ),
          Pill('Log In', onTap: _logIn),
          const SizedBox(height: 12),
          Pill('Discover The Cut', outline: true, onTap: () => setState(() => info = true)),
        ]),
      ),
    ]);

    final infoPage = PcdPage(gap: 18, pad: const EdgeInsets.fromLTRB(20, 0, 20, 28), children: [
      Align(alignment: Alignment.centerLeft, child: BackBtn(size: 40, onTap: () => setState(() => info = false))),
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
      Tx('The Prime Cut rewards the guests who dine with us most. Members save on every meal across every Prime Concepts Detroit restaurant, earn money back, and get first access to members-only nights.',
          size: 15, c: C.soft, h: 1.55),
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Kicker('Two Levels'),
        const SizedBox(height: 10),
        _level('The Cut', const [('Food discount', '5% off'), ('Points credit', '\$125 every 2,500 pts'), ('Birthday credit', '\$50')]),
        const SizedBox(height: 10),
        _level('Diamond', const [('Food discount', '10% off'), ('Points credit', '\$250 every 2,500 pts'), ('Birthday credit', '\$75'), ('First in line', 'Priority seating')], diamond: true),
      ]),
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Kicker('Every Member Gets'),
        const SizedBox(height: 6),
        Tx('Members-only events like The Cut. Socials · Your member discount applied to the bill automatically · Savings at every PCD restaurant, for carry out and delivery too · Once you\'re in, you\'re in. No yearly spend minimum',
            size: 14, c: C.soft, h: 1.6),
      ]),
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Kicker('How to Be Invited'),
        for (final (n, t) in const [('01', 'Every \$1 at a PCD restaurant earns a point.'), ('02', 'Status counts from Jan 1 to Dec 31.'), ('03', 'Reach \$5,000 & watch your inbox.')])
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 9),
            child: Row(children: [SizedBox(width: 22, child: Tx(n, size: 13, w: w7, c: C.red)), const SizedBox(width: 14), Expanded(child: Tx(t, size: 14))]),
          ),
      ]),
      Tap(
        onTap: () => context.push('/wallet'),
        label: 'Your 2027 progress',
        child: Panel(pad: const EdgeInsets.symmetric(horizontal: 16, vertical: 14), child: _progress('Your 2027 progress', '\$3,150 of \$5,000', '\$1,850 more this year to be considered.')),
      ),
      Pill('Log In', onTap: _logIn),
    ]);

    return PopScope(
      canPop: !info,
      onPopInvokedWithResult: (did, _) {
        if (!did) setState(() => info = false);
      },
      child: ColoredBox(
        color: C.black,
        child: AnimatedSwitcher(duration: const Duration(milliseconds: 220), child: info ? KeyedSubtree(key: const ValueKey('i'), child: infoPage) : KeyedSubtree(key: const ValueKey('s'), child: splash)),
      ),
    );
  }
}

// ---------- Scan & Pay ----------

class GuestWalletScreen extends StatelessWidget {
  const GuestWalletScreen({super.key});
  @override
  Widget build(BuildContext context) => PcdPage(pad: const EdgeInsets.fromLTRB(20, 0, 20, 16), children: [
        const Header('Scan & Pay', sub: 'Show this at your table. Your server scans it.'),
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(color: C.ink, borderRadius: BorderRadius.circular(20)),
          child: Column(children: [
            const QrCode(size: 176, label: 'Your rewards code'),
            const SizedBox(height: 12),
            Tx('Jordan Ellis · 3,150 points', size: 15, w: w6, c: C.bg),
            Tx('Earns 1 point for every \$1', size: 12, c: const Color(0xFF5E5E5C)),
          ]),
        ),
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Kicker('Your Rewards'),
          const SizedBox(height: 10),
          Tap(
            onTap: () => context.go('/cut'),
            label: '2027 status',
            child: Panel(
              r: 14,
              pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: _progress('2027 status', '\$3,150 of \$5,000', '\$1,850 more this year to be considered for The Cut', noteColor: C.mute, lsize: 15),
            ),
          ),
          const SizedBox(height: 10),
          Panel(
            r: 14,
            pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(children: [
              Container(
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(5), boxShadow: const [BoxShadow(color: Color(0x80000000), blurRadius: 6, offset: Offset(0, 2))]),
                child: Pic(A.giftCard2, w: 64, h: 41, r: 5),
              ),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx('PCD Gift Card', size: 15, w: w6), Tx('Balance [\$0.00]', size: 12, c: C.dim)])),
              Tap(onTap: () => context.go('/order'), child: Tx('Add', size: 13, w: w6)),
            ]),
          ),
        ]),
        const AppleWalletButton(),
      ]);
}

// ---------- PCD profile ----------

class GuestProfileScreen extends ConsumerStatefulWidget {
  const GuestProfileScreen({super.key});
  @override
  ConsumerState<GuestProfileScreen> createState() => _GuestProfileState();
}

class _GuestProfileState extends ConsumerState<GuestProfileScreen> {
  bool editing = false;
  final first = TextEditingController(), last = TextEditingController(), phone = TextEditingController(), email = TextEditingController();

  @override
  void dispose() {
    for (final c in [first, last, phone, email]) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, dynamic> _g(PcdState s) => s.obj('guest') ?? {'first': 'Jordan', 'last': 'Ellis', 'phone': '', 'email': ''};

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(pcdProvider);
    final g = _g(s);
    String v(String k) => (g[k] ?? '') as String;
    final full = [v('first'), v('last')].where((x) => x.isNotEmpty).join(' ');
    final ini = '${v('first').isEmpty ? '' : v('first')[0]}${v('last').isEmpty ? '' : v('last')[0]}'.toUpperCase();

    Widget labelled(String label, TextEditingController c, {String hint = '', TextInputType? kb, Iterable<String>? af}) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Tx(label, size: 12, c: C.dim),
          const SizedBox(height: 4),
          Field(controller: c, hint: hint, h: 46, fill: C.bg, keyboard: kb, autofill: af),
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

    return PcdPage(gap: 18, children: [
      Row(children: [
        Container(
          width: 56,
          height: 56,
          alignment: Alignment.center,
          decoration: BoxDecoration(shape: BoxShape.circle, color: const Color(0xFF2A2A2A), border: Border.all(color: C.border)),
          child: Tx(ini.isEmpty ? 'PCD' : ini, size: 18, w: w6),
        ),
        const SizedBox(width: 14),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx(full.isEmpty ? 'Your PCD Profile' : full, size: 22, w: w7), Tx('PCD Profile · 3,150 points', size: 13, c: C.dim)])),
      ]),
      Panel(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Expanded(child: Kicker('PCD Profile')),
            if (!editing)
              Tap(
                onTap: () => setState(() {
                  editing = true;
                  first.text = v('first');
                  last.text = v('last');
                  phone.text = v('phone');
                  email.text = v('email');
                }),
                child: Tx('Edit', size: 13, w: w6, deco: TextDecoration.underline),
              ),
          ]),
          const SizedBox(height: 10),
          Tx('Your details across every Prime Concepts Detroit restaurant, for reservations, orders and rewards.', size: 12, c: C.mute, h: 1.5),
          const SizedBox(height: 10),
          if (!editing)
            for (final (label, k) in const [('First name', 'first'), ('Last name', 'last'), ('Phone number', 'phone'), ('Email', 'email')])
              Container(
                constraints: const BoxConstraints(minHeight: 44),
                decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
                child: Row(children: [
                  Tx(label, size: 13, c: C.dim),
                  const SizedBox(width: 12),
                  Expanded(child: Tx(v(k).isEmpty ? 'Add' : v(k), size: 14, w: w5, c: v(k).isEmpty ? C.dim : C.ink, align: TextAlign.right)),
                ]),
              )
          else ...[
            Row(children: [
              Expanded(child: labelled('First name', first, af: const [AutofillHints.givenName])),
              const SizedBox(width: 8),
              Expanded(child: labelled('Last name', last, af: const [AutofillHints.familyName])),
            ]),
            const SizedBox(height: 10),
            labelled('Phone number', phone, hint: '(000) 000-0000', kb: TextInputType.phone, af: const [AutofillHints.telephoneNumber]),
            const SizedBox(height: 10),
            labelled('Email', email, hint: 'you@email.com', kb: TextInputType.emailAddress, af: const [AutofillHints.email]),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: Pill('Cancel', h: 42, size: 12, ls: 1, outline: true, onTap: () => setState(() => editing = false))),
              const SizedBox(width: 8),
              Expanded(
                child: Pill('Save', h: 42, size: 12, w: w7, ls: 1, onTap: () {
                  ref.read(pcdProvider.notifier).edit((d) => d['guest'] = {'first': first.text.trim(), 'last': last.text.trim(), 'phone': phone.text.trim(), 'email': email.text.trim()});
                  setState(() => editing = false);
                }),
              ),
            ]),
          ],
        ]),
      ),
      Tap(
        onTap: () => context.go('/cut'),
        label: 'The Cut: on your way',
        child: _striped(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [Pic(A.cutLogo, h: 30, fit: BoxFit.contain), const Spacer(), Tx('On Your Way', size: 10, w: w7, ls: 2, c: C.mute, upper: true)]),
            const SizedBox(height: 10),
            const Bar(0.63, h: 6),
            const SizedBox(height: 10),
            Row(children: [Expanded(child: Tx('\$3,150 of \$5,000 in 2027', size: 12, c: C.mute)), Tx('\$1,850 to go', size: 12, c: C.mute)]),
          ]),
        ),
      ),
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [const Expanded(child: Kicker('Reservation History')), Tap(onTap: () => context.push('/reserve/mine'), child: Tx('See all', size: 13, c: C.mute))]),
        const SizedBox(height: 4),
        for (final (name, line, tag) in const [
          ('Nara Sushi & Hibachi', '[Date] · [Time] · [#] guests', 'Upcoming'),
          ('Prime29 Steakhouse', '[Date] · [#] guests · +[000] pts', 'Dined'),
          ('Sexy Steak', '[Date] · [#] guests · +[000] pts', 'Dined'),
        ])
          Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
            child: Row(children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx(name, size: 15, w: w5), Tx(line, size: 12, c: C.dim)])),
              Tx(tag, size: 11, w: w6, ls: 1, upper: true, c: tag == 'Upcoming' ? C.ink : C.dim),
            ]),
          ),
      ]),
      Container(
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: C.line))),
        child: Column(children: [
          link('Rewards card & wallet', () => context.push('/wallet')),
          link('Points history', () => context.go('/cut')),
          link('Payment method', () => toast(context, 'Payment methods are managed at checkout.')),
          link('Notifications', () => toast(context, 'Notifications are on for reservations and orders.')),
          link('Log Out', () {
            ref.read(pcdProvider.notifier).signOut();
            context.go('/home');
          }, last: true, c: C.red),
        ]),
      ),
    ]);
  }
}
