// The Cut (TheCut.dc.html). Signed out: the members-only splash, sign in, and invitation
// activation (code, password, terms, welcome). Signed in as a Diamond member: the card,
// points gauge, benefits, table card and profile progress.
//
// Demo sign-in: Rachel's email (prefilled) opens the Diamond member. Any other email signs
// in as Jordan, a PCD guest who is working toward an invitation (the Guest screens).
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../state.dart';
import '../ui.dart';

const rachelEmail = 'rachel@primeconceptsdetroit.com';

class CutScreen extends ConsumerWidget {
  const CutScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => ref.watch(pcdProvider.select((s) => s.authed)) ? const _Member() : const CutSignIn();
}

// ---------- Member view ----------

class _Member extends ConsumerWidget {
  const _Member();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(pcdProvider);
    final filled = s.profileFilled.clamp(0, 16);
    final tcOn = s.tableCard;
    Widget glass({required Widget child, EdgeInsets pad = const EdgeInsets.all(16)}) =>
        Glass(r: 18, blur: 16, tint: const Color(0x9E121212), border: const Color(0x24FFFFFF), pad: pad, child: child);

    return Stack(fit: StackFit.expand, children: [
      Pic(A.cutBg),
      const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x8C000000), Color(0x40000000), Color(0x73000000), Color(0xD10A0A0A)],
            stops: [0, 0.3, 0.6, 1],
          ),
        ),
      ),
      ListView(padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 24), children: [
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [const DotTitle('The Cut', size: 24, h: 1.2), const SizedBox(width: 8), const Diamond(size: 16)]),
              Tx('Exclusive · Members Only', size: 11, c: C.dim),
            ]),
          ),
          RoundBtn(icon: Ic.qr, label: 'Scan & Pay', border: const Color(0x4DFFFFFF), fill: const Color(0x73121212), onTap: () => context.push('/wallet')),
        ]),
        const SizedBox(height: 16),
        // Member card
        ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: Glass(
            r: 18,
            blur: 16,
            tint: const Color(0xB30B0B0B),
            border: const Color(0x2EFFFFFF),
            pad: EdgeInsets.zero,
            child: SizedBox(
              height: 150,
              child: Stack(children: [
                const Positioned.fill(child: Stripes(alpha: 0.05)),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
                  child: Column(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Semantics(label: 'The Prime Cut', image: true, child: Pic(A.cutLogo, h: 40, fit: BoxFit.contain)),
                      const Spacer(),
                      _badge('Diamond'),
                    ]),
                    Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Tx('Rachel Malvich', size: 18, w: w6),
                          Tx('Member since 2026 · Family of 3', size: 12, c: C.dim),
                        ]),
                      ),
                      Tx('1,850 pts', size: 12, c: C.mute),
                    ]),
                  ]),
                ),
              ]),
            ),
          ),
        ),
        const SizedBox(height: 16),
        glass(
          pad: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(children: [
            Kicker('Points to Your Next Credit', c: C.mute),
            Semantics(
              label: '1,850 of 2,500 points toward the next credit',
              child: SizedBox(
                width: 200,
                height: 150,
                child: Stack(children: [
                  const Positioned.fill(child: CustomPaint(painter: _Gauge(1850 / 2500))),
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 46,
                    child: Column(children: [Tx('1,850', size: 30, w: w7, h: 1.1), Tx('of 2,500 pts', size: 12, c: C.dim)]),
                  ),
                  Positioned(left: 14, bottom: 2, child: Tx('0', size: 11, c: C.dim)),
                  Positioned(right: 4, bottom: 2, child: Tx('2,500', size: 11, c: C.dim)),
                ]),
              ),
            ),
            Text.rich(
              TextSpan(children: [
                TextSpan(text: '650 more points earns your next ', style: ts(14, w: w5)),
                TextSpan(text: '\$250', style: ts(14, w: w7)),
                TextSpan(text: ' credit', style: ts(14, w: w5)),
              ]),
              textAlign: TextAlign.center,
            ),
          ]),
        ),
        const SizedBox(height: 16),
        glass(
          pad: const EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Kicker('Your Diamond Benefits', c: C.mute),
            const SizedBox(height: 4),
            for (final (i, (k, v)) in const [
              ('Food discount', '10% off, automatic'),
              ('Points credit', '\$250 every 2,500 pts'),
              ('Birthday credit', '\$75 · birth month'),
              ('First in line', 'Priority seating'),
            ].indexed)
              KV(k, v, pad: 7, last: i == 3, line: const Color(0x1FFFFFFF)),
          ]),
        ),
        const SizedBox(height: 16),
        glass(
          child: Column(children: [
            Row(children: [
              const _TableCardArt(),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Kicker('Your Table Card', c: C.mute),
                  const SizedBox(height: 3),
                  Tx(
                    tcOn
                        ? 'Reserved for The Cut · Diamond Member Rachel Malvich. It will be waiting at your table on your next visit.'
                        : 'Reserved for The Cut · Diamond Member Rachel Malvich. Turn it on for any visit.',
                    size: 14,
                    c: C.soft,
                    h: 1.45,
                  ),
                ]),
              ),
            ]),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.only(top: 6),
              decoration: const BoxDecoration(border: Border(top: BorderSide(color: Color(0x1FFFFFFF)))),
              child: SwitchRow(
                label: 'Set it at my table on my next visit',
                on: tcOn,
                onTap: () => ref.read(pcdProvider.notifier).edit((d) => tcOn ? d.remove('tableCard') : d['tableCard'] = true),
              ),
            ),
          ]),
        ),
        const SizedBox(height: 16),
        Tap(
          onTap: () => context.push('/family'),
          label: 'Your member profile',
          child: glass(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [const Expanded(child: Kicker('Your Member Profile')), Tx('$filled of 16', size: 12, w: w6)]),
              const SizedBox(height: 10),
              Bar(filled / 16),
              const SizedBox(height: 10),
              Tx(
                filled >= 16
                    ? 'Your profile is complete. Our teams will have everything ready before you arrive.'
                    : 'Add your favorites, allergies and celebrations so every PCD team knows you before you arrive.${s.family.isEmpty ? ' You can add family to your membership too.' : ''}',
                size: 14,
                c: C.soft,
                h: 1.45,
              ),
              const SizedBox(height: 10),
              Pill(filled >= 16 ? 'View Profile' : 'Complete Your Profile', h: 44, size: 12, w: w7, ls: 1, onTap: () => context.push('/family')),
            ]),
          ),
        ),
      ]),
    ]);
  }
}

Widget _badge(String t) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: C.ink, borderRadius: BorderRadius.circular(999)),
      child: Tx(t, size: 10, w: w7, ls: 2, c: C.bg, upper: true),
    );

class _TableCardArt extends StatelessWidget {
  const _TableCardArt();
  @override
  Widget build(BuildContext context) => SizedBox(
        width: 74,
        height: 64,
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Transform(
            alignment: Alignment.bottomCenter,
            transform: Matrix4.identity()
              ..setEntry(3, 2, 1 / 120)
              ..rotateX(14 * math.pi / 180),
            child: Container(
              width: 62,
              height: 58,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(color: C.black, borderRadius: BorderRadius.circular(4), border: Border.all(color: const Color(0x47FFFFFF))),
              child: Stack(children: [
                const Positioned.fill(child: Stripes(alpha: 0.06, gap: 7)),
                Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Pic(A.cutLogo, w: 40, fit: BoxFit.contain),
                    const SizedBox(height: 4),
                    Tx('Diamond', size: 6, w: w7, ls: 1.5, upper: true),
                  ]),
                ),
              ]),
            ),
          ),
        ),
      );
}

/// 240° arc gauge, as drawn in the design (start at 150°).
class _Gauge extends CustomPainter {
  const _Gauge(this.v);
  final double v;
  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, 79);
    const r = 68.0;
    final rect = Rect.fromCircle(center: c, radius: r);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 12
      ..strokeCap = StrokeCap.round;
    const start = 150 * math.pi / 180, sweep = 240 * math.pi / 180;
    canvas.drawArc(rect, start, sweep, false, p..color = C.track);
    canvas.drawArc(rect, start, sweep * v, false, p..color = C.red);
  }

  @override
  bool shouldRepaint(_Gauge o) => o.v != v;
}

// ---------- Signed out ----------

class CutSignIn extends ConsumerStatefulWidget {
  const CutSignIn({super.key});
  @override
  ConsumerState<CutSignIn> createState() => _CutSignInState();
}

class _CutSignInState extends ConsumerState<CutSignIn> {
  String step = 'splash';
  bool stay = false, agree = false, agreeErr = false;
  final email = TextEditingController(text: rachelEmail);
  final pass = TextEditingController(text: 'demo-member');
  final actEmail = TextEditingController(text: rachelEmail);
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
    email.dispose();
    pass.dispose();
    actEmail.dispose();
    super.dispose();
  }

  void _signIn() {
    final e = email.text.trim().toLowerCase();
    final who = (step == 'form' && e.isNotEmpty && e != rachelEmail) ? Who.guest : Who.member;
    ref.read(pcdProvider.notifier).signIn(who, stay: stay);
    setState(() => step = 'splash');
  }

  Widget _input(TextEditingController? c, String hint, {bool obscure = false, double? ls, TextInputType? kb, Iterable<String>? af}) => Field(
        controller: c,
        hint: hint,
        obscure: obscure,
        fill: const Color(0xB8171717),
        ls: ls,
        keyboard: kb,
        autofill: af,
      );

  Widget _stayToggle() => Semantics(
        toggled: stay,
        child: Tap(
          onTap: () => setState(() => stay = !stay),
          label: 'Stay logged in',
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Toggle(on: stay, w: 42, h: 24, offTrack: const Color(0xB8171717)),
            const SizedBox(width: 10),
            Tx('Stay logged in', size: 14),
          ]),
        ),
      );

  Widget _back(VoidCallback onTap) => Align(
        alignment: Alignment.centerLeft,
        child: BackBtn(size: 40, onTap: onTap),
      );

  @override
  Widget build(BuildContext context) {
    final top = topPad(context) + 4;
    Widget page;
    switch (step) {
      case 'form':
        page = Padding(
          key: const ValueKey('form'),
          padding: EdgeInsets.fromLTRB(22, top, 22, 34),
          child: AutofillGroup(
            child: Column(children: [
              _back(() => setState(() => step = 'splash')),
              Expanded(
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Semantics(label: 'The Prime Cut', image: true, child: Pic(A.cutLogo, w: 200, fit: BoxFit.contain)),
                  const SizedBox(height: 10),
                  Tx('Welcome back.', size: 22, w: w6),
                ]),
              ),
              _input(email, 'Email', kb: TextInputType.emailAddress, af: const [AutofillHints.email]),
              const SizedBox(height: 14),
              _input(pass, 'Password', obscure: true, af: const [AutofillHints.password]),
              const SizedBox(height: 14),
              Row(children: [
                _stayToggle(),
                const Spacer(),
                Tap(onTap: () => toast(context, 'We\'ll email you a reset link.'), child: Tx('Forgot password?', size: 13, c: C.mute)),
              ]),
              const SizedBox(height: 14),
              Pill('Sign In', onTap: _signIn),
              const SizedBox(height: 14),
              Pill('Use Face ID', outline: true, onTap: _signIn),
            ]),
          ),
        );
      case 'act':
        page = Padding(
          key: const ValueKey('act'),
          padding: EdgeInsets.fromLTRB(22, top, 22, 34),
          child: Column(children: [
            _back(() => setState(() => step = 'splash')),
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Pic(A.cutLogo, w: 180, fit: BoxFit.contain),
                const SizedBox(height: 10),
                Tx('Activate your membership.', size: 22, w: w6, align: TextAlign.center),
                const SizedBox(height: 10),
                Tx('Enter the email your invitation was sent to and the activation code inside it.', size: 14, c: C.mute, h: 1.5, align: TextAlign.center),
              ]),
            ),
            _input(actEmail, 'Email', kb: TextInputType.emailAddress),
            const SizedBox(height: 14),
            _input(null, 'Activation code', ls: 3, af: const [AutofillHints.oneTimeCode]),
            const SizedBox(height: 14),
            Pill('Continue', onTap: () => setState(() => step = 'pass')),
            const SizedBox(height: 14),
            Tap(
              onTap: () => toast(context, 'Invitation sent again.'),
              child: Text.rich(TextSpan(children: [
                TextSpan(text: 'Can\'t find the email? ', style: ts(13, c: C.mute)),
                TextSpan(text: 'Resend it', style: ts(13, w: w6, deco: TextDecoration.underline)),
              ])),
            ),
          ]),
        );
      case 'pass':
        page = Padding(
          key: const ValueKey('pass'),
          padding: EdgeInsets.fromLTRB(22, top, 22, 34),
          child: Column(children: [
            _back(() => setState(() => step = 'act')),
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Pic(A.cutLogo, w: 180, fit: BoxFit.contain),
                const SizedBox(height: 10),
                Tx('Welcome, Rachel.', size: 22, w: w6),
                const SizedBox(height: 10),
                Tx('Your invitation is confirmed. Create a password to finish activating your membership.', size: 14, c: C.mute, h: 1.5, align: TextAlign.center),
              ]),
            ),
            _input(null, 'Create a password', obscure: true, af: const [AutofillHints.newPassword]),
            const SizedBox(height: 14),
            _input(null, 'Confirm password', obscure: true),
            const SizedBox(height: 14),
            Align(alignment: Alignment.centerLeft, child: _stayToggle()),
            const SizedBox(height: 14),
            Semantics(
              checked: agree,
              child: Tap(
                onTap: () => setState(() {
                  agree = !agree;
                  agreeErr = false;
                }),
                label: 'I agree to The Cut Membership Terms',
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Container(
                    width: 20,
                    height: 20,
                    margin: const EdgeInsets.only(top: 1),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: agree ? C.ink : Colors.transparent, borderRadius: BorderRadius.circular(5), border: Border.all(color: agree ? C.ink : C.faint, width: 1.5)),
                    child: agree ? Tx('✓', size: 13, w: w7, c: C.bg, h: 1) : null,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text.rich(TextSpan(style: ts(12, c: C.soft, h: 1.5), children: [
                      const TextSpan(text: 'I agree to The Cut '),
                      TextSpan(text: 'Membership Terms', style: ts(12, c: C.soft, h: 1.5, deco: TextDecoration.underline)),
                      const TextSpan(text: '. Prime Concepts Detroit may change or end the program at any time, with no penalty.'),
                    ])),
                  ),
                ]),
              ),
            ),
            if (agreeErr) ...[const SizedBox(height: 14), Align(alignment: Alignment.centerLeft, child: Tx('Please agree to the Membership Terms to activate.', size: 12, c: C.red))],
            const SizedBox(height: 14),
            Pill('Activate Membership', onTap: () => setState(() {
                  if (!agree) {
                    agreeErr = true;
                  } else {
                    step = 'welcome';
                  }
                })),
          ]),
        );
      case 'welcome':
        page = Padding(
          key: const ValueKey('welcome'),
          padding: EdgeInsets.fromLTRB(22, top + 10, 22, 34),
          child: Column(children: [
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Tx('You Made', size: 34, w: w7, ls: 6, upper: true, h: 1),
                const SizedBox(height: 12),
                Semantics(label: 'The Cut.', image: true, child: Pic(A.cutLogo, w: 270, fit: BoxFit.contain)),
                const SizedBox(height: 14),
                Container(
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(color: C.ink, borderRadius: BorderRadius.circular(999)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Diamond(size: 11, color: C.bg),
                    const SizedBox(width: 6),
                    Tx('Diamond Member', size: 11, w: w7, ls: 2, c: C.bg, upper: true),
                  ]),
                ),
                const SizedBox(height: 20),
                Tx('Welcome, Rachel.', size: 20, w: w6),
                const SizedBox(height: 14),
                Tx('Your membership is active at every Prime Concepts Detroit restaurant, starting tonight.', size: 14, c: C.soft, h: 1.5, align: TextAlign.center),
                const SizedBox(height: 18),
                const Kicker('Finish Setting Up'),
                const SizedBox(height: 6),
                Tx('✓ Membership activated', size: 14),
                const SizedBox(height: 6),
                Tx('2 · Add your family', size: 14),
                const SizedBox(height: 6),
                Tx('3 · Add your gift cards', size: 14),
              ]),
            ),
            Pill('Complete Your Profile', onTap: () {
              ref.read(pcdProvider.notifier).signIn(Who.member, stay: stay);
              context.push('/family');
            }),
            const SizedBox(height: 14),
            Pill('Explore The Cut', outline: true, onTap: () => ref.read(pcdProvider.notifier).signIn(Who.member, stay: stay)),
          ]),
        );
      default:
        page = Padding(
          key: const ValueKey('splash'),
          padding: const EdgeInsets.fromLTRB(22, 0, 22, 34),
          child: Column(children: [
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Semantics(label: 'The Prime Cut', image: true, child: Pic(A.cutLogo, w: 270, fit: BoxFit.contain)),
                const SizedBox(height: 14),
                Tx('Members only', size: 22),
              ]),
            ),
            Pill('Sign In', onTap: () {
              ref.read(pcdProvider.notifier).resetDemo();
              setState(() => step = 'form');
            }),
            const SizedBox(height: 18),
            Tap(
              onTap: () {
                ref.read(pcdProvider.notifier).resetDemo();
                setState(() => step = 'act');
              },
              label: 'Invited? Activate it',
              child: Text.rich(TextSpan(children: [
                TextSpan(text: 'Invited? ', style: ts(17, c: C.mute)),
                TextSpan(text: 'Activate it', style: ts(17, w: w6, c: C.red)),
              ])),
            ),
          ]),
        );
    }

    return PopScope(
      canPop: step == 'splash',
      onPopInvokedWithResult: (did, _) {
        if (!did) setState(() => step = step == 'pass' ? 'act' : 'splash');
      },
      child: ColoredBox(
        color: C.black,
        child: Stack(fit: StackFit.expand, children: [
          Pic(A.steakPoster),
          if (vc != null)
            FittedBox(fit: BoxFit.cover, clipBehavior: Clip.hardEdge, child: SizedBox(width: vc!.value.size.width, height: vc!.value.size.height, child: VideoPlayer(vc!))),
          const ClipRect(child: Frosted()),
          AnimatedSwitcher(duration: const Duration(milliseconds: 240), child: page),
        ]),
      ),
    );
  }
}

/// Blur plus vertical glass ribbing and a bottom fade, over the video.
/// Ribbed frosted glass over the video, shared by The Cut sign-in and the guest page.
class Frosted extends StatelessWidget {
  const Frosted({super.key});
  @override
  Widget build(BuildContext context) => Glass(
        r: 0,
        blur: 5,
        tint: Colors.transparent,
        border: Colors.transparent,
        pad: EdgeInsets.zero,
        child: Stack(fit: StackFit.expand, children: [
          CustomPaint(painter: _Ribs()),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x40000000), Color(0x59000000), Color(0xBF000000)], stops: [0, 0.6, 1]),
            ),
          ),
        ]),
      );
}

class _Ribs extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    for (double x = 0; x < size.width; x += 13) {
      final shader = const LinearGradient(
        colors: [Color(0x1AFFFFFF), Color(0x4D000000), Color(0x0FFFFFFF), Color(0x4D000000)],
        stops: [0, 5 / 13, 9 / 13, 1],
      ).createShader(Rect.fromLTWH(x, 0, 13, size.height));
      canvas.drawRect(Rect.fromLTWH(x, 0, 13, size.height), Paint()..shader = shader);
    }
  }

  @override
  bool shouldRepaint(_Ribs o) => false;
}
