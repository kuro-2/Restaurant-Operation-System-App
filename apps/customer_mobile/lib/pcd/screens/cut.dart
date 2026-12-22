// The Cut (TheCut.dc.html): the membership, by invitation only. Non-members can't open it: they
// get the members-only splash with Sign In, Discover The Cut and "Invited? Activate it" (create the
// account with the invited email and the invitation code, confirm the email code, welcome). The
// server decides who is a member (activate_membership checks the code against the invitation for
// that email); a signed-in account without an active membership sees the guest view and
// "Activate with your invitation code". Members: the member card, points toward the next reward,
// the level's benefits, rewards to redeem, vouchers, the table card and profile progress. Points,
// levels and rewards are the restaurant's (PCD Kitchen → Rewards).
import 'dart:math' as math;

import 'package:api_contracts/api_contracts.dart' show QsrApiException;
import 'package:brand_kit/brand_kit.dart' show LiveColor, hexColor;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import '../live.dart';
import '../state.dart';
import '../ui.dart';
import 'guest.dart' show CutDiscover, InvitedLink;

/// True from joining until the new member leaves the welcome screen, so "You Made The Cut"
/// shows before the member view takes over.
final justJoined = ValueNotifier<bool>(false);

class CutScreen extends ConsumerWidget {
  const CutScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final member = ref.watch(liveProvider.select((s) => s.isMember));
    return ValueListenableBuilder<bool>(
      valueListenable: justJoined,
      builder: (_, joining, _) => member && !joining ? const _Member() : const CutSignIn(),
    );
  }
}

String _err(Object e) => QsrApiException.from(e).friendly;

/// A wash over The Cut's photo and video in the app's own background colour. In dark mode it is
/// the design's dark scrim; in light mode it is light enough that the dark text reads on it.
Color cutWash(double darkAlpha, {double light = 0.84}) => C.bg.withValues(alpha: LiveColor.palette.dark ? darkAlpha : math.max(darkAlpha, light));

/// Hairlines and glass edges on The Cut's photo surfaces (white on dark, dark on light).
Color cutEdge(double a) => C.ink.withValues(alpha: a);

/// What to say when an invitation code doesn't activate the membership.
String activationError(Object e, String? email) {
  final m = QsrApiException.from(e).friendly;
  final low = m.toLowerCase();
  final who = (email ?? '').isEmpty ? 'this account' : email!;
  if (low.contains('too many') || low.contains('try again in') || low.contains('rate')) return 'Too many tries. Please wait an hour, then try your code again.';
  if (low.contains('expired')) return 'That invitation has expired. Ask the restaurant to send you a new one.';
  if (low.contains('already been used') || low.contains('already used')) return 'That invitation has already been used. If it was you, sign in with the email it was sent to.';
  if (low.contains('invitation') || low.contains('code') || low.contains('match') || low.contains('not found') || low.contains('invalid')) {
    return 'That code doesn\'t match an invitation for $who. Check the code, and use the email your invitation was sent to.';
  }
  return m;
}

/// The restaurant's Membership Terms: its terms page (PCD Kitchen → Content, strings
/// membership_terms_url) or the terms text (membership_terms). Never invented here.
Future<void> openMembershipTerms(BuildContext context, String club) async {
  final cfg = brandStore.config;
  final url = cfg.text('membership_terms_url', '').trim();
  if (url.startsWith('https://')) {
    final ok = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication).catchError((_) => false);
    if (ok || !context.mounted) return;
  }
  final text = cfg.text('membership_terms', '').trim();
  if (!context.mounted) return;
  await pcdSheet<void>(
    context,
    (c) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      DotTitle('$club Membership Terms', size: 22, h: 1.25),
      const SizedBox(height: 10),
      Tx(text.isNotEmpty ? text : 'The full terms aren\'t in the app yet. Ask your server or the restaurant for a copy before you activate.', size: 14, c: C.soft, h: 1.55),
      const SizedBox(height: 18),
      Pill('Close', outline: true, onTap: () => Navigator.pop(c)),
    ]),
  );
}

// ---------- Member view ----------

class _Member extends ConsumerWidget {
  const _Member();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(pcdProvider);
    final l = ref.watch(liveProvider);
    final filled = s.profileFilled.clamp(0, 16);
    final tcOn = s.tableCard;
    final label = l.pointsLabel;
    Widget glass({required Widget child, EdgeInsets pad = const EdgeInsets.all(16)}) =>
        Glass(r: 18, blur: 16, tint: cutWash(0.62, light: 0.86), border: cutEdge(0.14), pad: pad, child: child);

    // the next reward to aim for: the cheapest one this member can't afford yet
    final rewards = [
      for (final r in l.rewards)
        if (_tierOk(l, r['required_tier'] as String?)) r,
    ]..sort((a, b) => asIntOr(a['points_cost']).compareTo(asIntOr(b['points_cost'])));
    final affordable = rewards.where((r) => asIntOr(r['points_cost']) <= l.points).toList();
    final next = rewards.where((r) => asIntOr(r['points_cost']) > l.points).firstOrNull;
    final goal = next != null ? asIntOr(next['points_cost']) : (rewards.isEmpty ? math.max(l.points, 1) : asIntOr(rewards.last['points_cost']));
    final since = (l.profile?['member_since'] as String?)?.substring(0, 4);
    final tierColor = hexColor(l.tierInfo['color']) ?? C.ink;

    return Stack(fit: StackFit.expand, children: [
      Pic(A.cutBg),
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [cutWash(0.55), cutWash(0.25, light: 0.6), cutWash(0.45, light: 0.7), cutWash(0.82, light: 0.9)],
            stops: const [0, 0.3, 0.6, 1],
          ),
        ),
      ),
      RefreshIndicator(
        onRefresh: () => ref.read(liveProvider.notifier).refresh(),
        child: ListView(padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 24), children: [
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [DotTitle(brandStore.config.text('membership_name', 'The Cut'), size: 24, h: 1.2), const SizedBox(width: 8), const Diamond(size: 16)]),
                Tx(l.program['name'] as String? ?? 'Members', size: 11, c: C.dim),
              ]),
            ),
            RoundBtn(icon: Ic.qr, label: 'Scan & Pay', border: cutEdge(0.3), fill: cutWash(0.45, light: 0.7), onTap: () => context.push('/wallet')),
          ]),
          const SizedBox(height: 16),
          // Member card
          ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: Glass(
              r: 18,
              blur: 16,
              tint: cutWash(0.7, light: 0.9),
              border: cutEdge(0.18),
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
                        _badge(l.tierName, color: tierColor),
                      ]),
                      Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Tx(l.fullName.isEmpty ? (l.email ?? 'Member') : l.fullName, size: 18, w: w6, max: 1),
                            Tx([if (since != null) 'Member since $since', if (l.memberId.isNotEmpty) l.memberId].join(' · '), size: 12, c: C.dim),
                          ]),
                        ),
                        Tx('${pts(l.points)} ${label == 'points' ? 'pts' : label}', size: 12, c: C.mute),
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
              Kicker(next != null ? 'Points to Your Next Reward' : 'Your Points', c: C.mute),
              Semantics(
                label: '${pts(l.points)} of ${pts(goal)} $label',
                child: SizedBox(
                  width: 200,
                  height: 150,
                  child: Stack(children: [
                    Positioned.fill(child: CustomPaint(painter: _Gauge((l.points / goal).clamp(0, 1).toDouble()))),
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 46,
                      child: Column(children: [Tx(pts(l.points), size: 30, w: w7, h: 1.1), Tx('of ${pts(goal)} $label', size: 12, c: C.dim)]),
                    ),
                    Positioned(left: 14, bottom: 2, child: Tx('0', size: 11, c: C.dim)),
                    Positioned(right: 4, bottom: 2, child: Tx(pts(goal), size: 11, c: C.dim)),
                  ]),
                ),
              ),
              Text.rich(
                TextSpan(children: [
                  if (next != null) ...[
                    TextSpan(text: '${pts(goal - l.points)} more $label earns ', style: ts(14, w: w5)),
                    TextSpan(text: '${next['name']}', style: ts(14, w: w7)),
                  ] else if (affordable.isNotEmpty)
                    TextSpan(text: 'You can redeem ${affordable.length == 1 ? 'a reward' : '${affordable.length} rewards'} now.', style: ts(14, w: w5))
                  else
                    TextSpan(text: 'Earn ${l.earnRate} ${l.earnRate == 1 ? 'point' : label} for every \$1.', style: ts(14, w: w5)),
                ]),
                textAlign: TextAlign.center,
              ),
              if (l.pointsValueCents > 0) ...[
                const SizedBox(height: 4),
                Tx('Worth ${cents(l.pointsValueCents)} at checkout (${l.redeemPerDollar} $label = \$1)', size: 12, c: C.dim, align: TextAlign.center),
              ],
            ]),
          ),
          const SizedBox(height: 16),
          glass(
            pad: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Kicker('Your ${l.tierName} Benefits', c: C.mute),
              const SizedBox(height: 4),
              for (final (i, p) in l.perks.indexed) KV(p, '✓', pad: 7, last: i == l.perks.length - 1 && l.nextTier == null, line: cutEdge(0.12)),
              if (l.nextTier != null)
                KV('Next: ${l.nextTier!['name']}', '${pts(l.toNextTier)} $label to go', pad: 7, last: true, line: cutEdge(0.12), vColor: C.mute),
            ]),
          ),
          if (rewards.isNotEmpty) ...[
            const SizedBox(height: 16),
            glass(
              pad: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Kicker('Rewards', c: C.mute),
                const SizedBox(height: 6),
                for (final r in rewards) _RewardRow(r, canAfford: asIntOr(r['points_cost']) <= l.points, label: label),
              ]),
            ),
          ],
          if (l.vouchers.any((v) => v['status'] == 'ISSUED')) ...[
            const SizedBox(height: 16),
            glass(
              pad: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Kicker('Your Vouchers', c: C.mute),
                const SizedBox(height: 4),
                Tx('Show the code to your server, or it applies in the app.', size: 12, c: C.dim),
                const SizedBox(height: 6),
                for (final v in l.vouchers.where((v) => v['status'] == 'ISSUED'))
                  Container(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    decoration: BoxDecoration(border: Border(top: BorderSide(color: cutEdge(0.12)))),
                    child: Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Tx('${v['reward'] ?? 'Reward'}', size: 14, w: w6),
                          if (v['expires_at'] != null) Tx('Use by ${'${v['expires_at']}'.substring(0, 10)}', size: 12, c: C.dim),
                        ]),
                      ),
                      Tx('${v['code']}', size: 15, w: w7, ls: 2),
                    ]),
                  ),
              ]),
            ),
          ],
          const SizedBox(height: 16),
          glass(
            child: Column(children: [
              Row(children: [
                _TableCardArt(tier: l.tierName),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Kicker('Your Table Card', c: C.mute),
                    const SizedBox(height: 3),
                    Tx(
                      tcOn
                          ? 'Reserved for The Cut · ${l.tierName} Member ${l.fullName}. It will be waiting at your table on your next visit.'
                          : 'Reserved for The Cut · ${l.tierName} Member ${l.fullName}. Turn it on for any visit.',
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
                decoration: BoxDecoration(border: Border(top: BorderSide(color: cutEdge(0.12)))),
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
          const SizedBox(height: 16),
          Center(
            child: Tap(
              // the account and everything personal on this phone (details, chat, bags) go together
              onTap: () => ref.read(liveProvider.notifier).signOut(),
              label: 'Sign out',
              child: SizedBox(height: 44, child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Center(widthFactor: 1, child: Tx('Sign out', size: 13, c: C.dim, deco: TextDecoration.underline)))),
            ),
          ),
        ]),
      ),
    ]);
  }
}

int asIntOr(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;

bool _tierOk(Live l, String? required) {
  if (required == null || required.isEmpty) return true;
  final keys = [for (final t in (l.program['tiers'] as List? ?? const [])) (t as Map)['key']];
  final need = keys.indexOf(required);
  return need <= 0 || l.tierRank >= need;
}

class _RewardRow extends ConsumerStatefulWidget {
  const _RewardRow(this.r, {required this.canAfford, required this.label});
  final Map<String, dynamic> r;
  final bool canAfford;
  final String label;
  @override
  ConsumerState<_RewardRow> createState() => _RewardRowState();
}

class _RewardRowState extends ConsumerState<_RewardRow> {
  bool busy = false;

  Future<void> _redeem() async {
    final r = widget.r;
    final ok = await pcdSheet<bool>(
      context,
      (c) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        DotTitle('Redeem ${r['name']}', size: 22, h: 1.25),
        const SizedBox(height: 8),
        Tx('${pts(asIntOr(r['points_cost']))} ${widget.label} come off your balance and you get a code to use on your next visit or order.', size: 14, c: C.mute, h: 1.5),
        if ((r['description'] as String?)?.isNotEmpty == true) ...[const SizedBox(height: 8), Tx(r['description'] as String, size: 13, c: C.dim, h: 1.45)],
        const SizedBox(height: 18),
        Pill('Redeem', onTap: () => Navigator.pop(c, true)),
        const SizedBox(height: 10),
        Pill('Not now', outline: true, onTap: () => Navigator.pop(c, false)),
      ]),
    );
    if (ok != true || !mounted) return;
    setState(() => busy = true);
    try {
      final v = await ref.read(liveProvider.notifier).redeem(r['id'] as String);
      if (mounted) toast(context, 'Done. Your code is ${v['code'] ?? 'in Your Vouchers'}.');
    } catch (e) {
      if (mounted) toast(context, _err(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.r;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 9),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: cutEdge(0.12)))),
      child: Row(children: [
        if ((r['image_url'] as String?)?.startsWith('https://') == true) ...[Pic(r['image_url'] as String, w: 44, h: 44, r: 10), const SizedBox(width: 10)],
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Tx('${r['name']}', size: 14, w: w6),
            Tx('${pts(asIntOr(r['points_cost']))} ${widget.label}', size: 12, c: C.dim),
          ]),
        ),
        Pill(busy ? '…' : 'Redeem', h: 44, size: 11, w: w7, ls: 1, expand: false, pad: 14, outline: !widget.canAfford, onTap: widget.canAfford && !busy ? _redeem : null),
      ]),
    );
  }
}

Widget _badge(String t, {Color? color}) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: color ?? C.ink, borderRadius: BorderRadius.circular(999)),
      child: Tx(t, size: 10, w: w7, ls: 2, c: (color ?? C.ink).computeLuminance() > 0.5 ? const Color(0xFF111111) : C.white, upper: true),
    );

class _TableCardArt extends StatelessWidget {
  const _TableCardArt({this.tier = 'Member'});
  final String tier;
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
              decoration: BoxDecoration(color: C.black, borderRadius: BorderRadius.circular(4), border: Border.all(color: cutEdge(0.28))),
              child: Stack(children: [
                const Positioned.fill(child: Stripes(alpha: 0.06, gap: 7)),
                Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Pic(A.cutLogo, w: 40, fit: BoxFit.contain),
                    const SizedBox(height: 4),
                    Tx(tier, size: 6, w: w7, ls: 1.5, upper: true),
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
  bool agree = false, busy = false;
  String? error;
  final email = TextEditingController(), pass = TextEditingController();
  final first = TextEditingController(), last = TextEditingController(), phone = TextEditingController();
  final newPass = TextEditingController(), newPass2 = TextEditingController(), code = TextEditingController();

  /// The invitation code (kept while the email code is checked).
  final invite = TextEditingController();
  VideoPlayerController? vc;
  bool _videoAsked = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reduce Motion: the poster stays, the steak video never plays
    final still = MediaQuery.disableAnimationsOf(context);
    if (still) {
      vc?.pause();
    } else if (!_videoAsked) {
      _videoAsked = true;
      _video();
    } else {
      vc?.play();
    }
  }

  Future<void> _video() async {
    final c = VideoPlayerController.asset(pa(A.steakVideo), videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true));
    try {
      await c.initialize();
      await c.setVolume(0);
      await c.setLooping(true);
      if (mounted && !MediaQuery.disableAnimationsOf(context)) await c.play();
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
    for (final c in [email, pass, first, last, phone, newPass, newPass2, code, invite]) {
      c.dispose();
    }
    super.dispose();
  }

  void _go(String s) => setState(() {
        step = s;
        error = null;
      });

  Future<void> _run(Future<void> Function() f, {VoidCallback? onError, String Function(Object e)? explain}) async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await f();
    } catch (e) {
      onError?.call();
      if (mounted) setState(() => error = explain != null ? explain(e) : _err(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void _signedIn() => ref.read(pcdProvider.notifier).signIn(Who.member, stay: true);

  Future<void> _signIn() => _run(() async {
        if (!email.text.contains('@') || pass.text.isEmpty) throw const QsrApiException('Enter your email and password.');
        await ref.read(liveProvider.notifier).signIn(email.text.trim(), pass.text);
        _signedIn();
        // a member goes straight to The Cut; an account without a membership is asked for its code
        if (mounted) _go(ref.read(liveProvider).isMember ? 'splash' : 'invite');
      });

  String _inviteCode() => invite.text.trim().toUpperCase().replaceAll(RegExp(r'\s'), '');

  /// Activates the membership with the invitation code. On success the welcome shows; otherwise
  /// the account stays as it is (signed in, no membership) on the code step with the reason.
  Future<void> _activate() async {
    final c = _inviteCode();
    if (c.length < 4) throw const QsrApiException('Enter the invitation code from your invitation.');
    justJoined.value = true;
    try {
      final ok = await ref.read(liveProvider.notifier).activateMembership(c);
      if (!ok) throw const QsrApiException('That code doesn\'t match an invitation.');
    } catch (_) {
      justJoined.value = false;
      if (mounted && step != 'invite') setState(() => step = 'invite');
      rethrow;
    }
    if (mounted) _go('welcome');
  }

  String _explainActivation(Object e) => activationError(e, ref.read(liveProvider).email ?? email.text.trim());

  Future<void> _join() => _run(() async {
        if (_inviteCode().length < 4) throw const QsrApiException('Enter the invitation code from your invitation.');
        if (first.text.trim().isEmpty) throw const QsrApiException('Enter your first name.');
        if (!email.text.contains('@')) throw const QsrApiException('Enter the email your invitation was sent to.');
        if (newPass.text.length < 8) throw const QsrApiException('Use at least 8 characters for your password.');
        if (newPass.text != newPass2.text) throw const QsrApiException('The passwords don\'t match.');
        if (!agree) throw const QsrApiException('Please agree to the Membership Terms to activate your membership.');
        final ready = await ref.read(liveProvider.notifier).signUp(
              email: email.text.trim(),
              password: newPass.text,
              first: first.text.trim(),
              last: last.text.trim(),
              phone: phone.text.trim(),
            );
        if (!mounted) return;
        if (!ready) {
          _go('code');
          return;
        }
        _signedIn();
        await _activate();
      }, explain: _explainActivationOrAccount);

  /// Account errors (email taken, weak password) read as they are; invitation errors get the
  /// invitation wording.
  String _explainActivationOrAccount(Object e) => ref.read(liveProvider).signedIn ? _explainActivation(e) : _err(e);

  Future<void> _verify() => _run(() async {
        await ref.read(liveProvider.notifier).verifyEmail(email.text.trim(), code.text.trim(), first: first.text.trim(), last: last.text.trim(), phone: phone.text.trim());
        _signedIn();
        await _activate();
      }, explain: _explainActivationOrAccount);

  /// A signed-in account without a membership activates it with the code.
  Future<void> _activateSignedIn() => _run(_activate, explain: _explainActivation);

  /// Emails a 6-digit reset code (works on phones: no link to open).
  Future<void> _forgot() => _run(() async {
        if (!email.text.contains('@')) throw const QsrApiException('Enter your email above first.');
        await api.sendPasswordReset(email.text.trim());
        code.clear();
        newPass.clear();
        newPass2.clear();
        if (mounted) _go('reset');
      });

  Future<void> _reset() => _run(() async {
        if (code.text.trim().length < 6) throw const QsrApiException('Enter the 6-digit code from the email.');
        if (newPass.text.length < 8) throw const QsrApiException('Use at least 8 characters for your password.');
        if (newPass.text != newPass2.text) throw const QsrApiException('The passwords don\'t match.');
        await api.resetPasswordWithCode(email.text.trim(), code.text.trim(), newPass.text);
        await ref.read(liveProvider.notifier).signIn(email.text.trim(), newPass.text);
        _signedIn();
        if (mounted) toast(context, 'Password updated. You\'re signed in.');
        if (mounted && !ref.read(liveProvider).isMember) _go('invite');
      });

  Widget _input(TextEditingController? c, String hint, {bool obscure = false, double? ls, TextInputType? kb, Iterable<String>? af}) => Field(
        controller: c,
        hint: hint,
        obscure: obscure,
        fill: C.card.withValues(alpha: 0.72),
        ls: ls,
        keyboard: kb,
        autofill: af,
      );

  Widget _back(VoidCallback onTap) => Align(alignment: Alignment.centerLeft, child: BackBtn(onTap: onTap));

  Widget _error() => error == null
      ? const SizedBox.shrink()
      : Padding(padding: const EdgeInsets.only(top: 12), child: Semantics(liveRegion: true, child: Tx(error!, size: 13, c: C.red, align: TextAlign.center, h: 1.45)));

  /// "Can't find it? Send it again" with a full-size target.
  Widget _resend(VoidCallback? onTap, String label) => Tap(
        onTap: onTap,
        label: label,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Text.rich(TextSpan(children: [
              TextSpan(text: 'Can\'t find it? ', style: ts(13, c: C.mute)),
              TextSpan(text: 'Send it again', style: ts(13, w: w6, deco: TextDecoration.underline)),
            ])),
          ),
        ),
      );

  Widget _codeField() => _input(invite, 'Invitation code', ls: 3, kb: TextInputType.visiblePassword);

  @override
  Widget build(BuildContext context) {
    final top = topPad(context) + 4;
    final cfg = brandStore.config;
    final club = cfg.text('membership_name', 'The Cut');
    final l = ref.watch(liveProvider);
    final still = MediaQuery.disableAnimationsOf(context);
    Widget page;
    switch (step) {
      case 'form':
        page = Padding(
          key: const ValueKey('form'),
          padding: EdgeInsets.fromLTRB(22, top, 22, 34),
          child: AutofillGroup(
            child: Column(children: [
              _back(() => _go('splash')),
              Expanded(
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Semantics(label: club, image: true, child: Pic(A.cutLogo, w: 200, fit: BoxFit.contain)),
                  const SizedBox(height: 10),
                  Tx('Welcome back.', size: 22, w: w6),
                ]),
              ),
              _input(email, 'Email', kb: TextInputType.emailAddress, af: const [AutofillHints.email]),
              const SizedBox(height: 14),
              _input(pass, 'Password', obscure: true, af: const [AutofillHints.password]),
              const SizedBox(height: 14),
              Row(children: [
                const Spacer(),
                Tap(onTap: busy ? null : _forgot, label: 'Forgot password?', child: SizedBox(height: 44, child: Center(widthFactor: 1, child: Tx('Forgot password?', size: 13, c: C.mute)))),
              ]),
              _error(),
              const SizedBox(height: 14),
              Pill(busy ? 'Signing in…' : 'Sign In', onTap: busy ? null : _signIn),
              const SizedBox(height: 14),
              InvitedLink(onTap: () => _go('join'), size: 14),
            ]),
          ),
        );
      case 'join':
        page = ListView(
          key: const ValueKey('join'),
          padding: EdgeInsets.fromLTRB(22, top, 22, 34),
          children: [
            _back(() => _go('splash')),
            const SizedBox(height: 10),
            Center(child: Pic(A.cutLogo, w: 160, fit: BoxFit.contain)),
            const SizedBox(height: 10),
            Tx('Activate your invitation.', size: 22, w: w6, align: TextAlign.center),
            const SizedBox(height: 8),
            Tx(
              'Enter the code from your invitation and use the email it was sent to. Members earn ${l.earnRate} ${l.earnRate == 1 ? 'point' : l.pointsLabel} for every \$1 at every Prime Concepts Detroit restaurant, and use them on orders, tables and rewards.',
              size: 14,
              c: C.mute,
              h: 1.5,
              align: TextAlign.center,
            ),
            const SizedBox(height: 18),
            _codeField(),
            const SizedBox(height: 12),
            AutofillGroup(
              child: Column(children: [
                Row(children: [
                  Expanded(child: _input(first, 'First name', af: const [AutofillHints.givenName])),
                  const SizedBox(width: 10),
                  Expanded(child: _input(last, 'Last name', af: const [AutofillHints.familyName])),
                ]),
                const SizedBox(height: 12),
                _input(email, 'Email your invitation came to', kb: TextInputType.emailAddress, af: const [AutofillHints.email]),
                const SizedBox(height: 12),
                _input(phone, 'Mobile (optional)', kb: TextInputType.phone, af: const [AutofillHints.telephoneNumberNational]),
                const SizedBox(height: 12),
                _input(newPass, 'Create a password (8+ characters)', obscure: true, af: const [AutofillHints.newPassword]),
                const SizedBox(height: 12),
                _input(newPass2, 'Confirm password', obscure: true),
              ]),
            ),
            const SizedBox(height: 14),
            Semantics(
              checked: agree,
              child: Tap(
                onTap: () => setState(() => agree = !agree),
                label: 'I agree to the $club Membership Terms',
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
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
                    Expanded(child: Tx('I agree to the $club Membership Terms. Prime Concepts Detroit may change or end the program at any time.', size: 12, c: C.soft, h: 1.5)),
                  ]),
                ),
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: Tap(
                onTap: () => openMembershipTerms(context, club),
                label: 'Read the $club Membership Terms',
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Padding(
                    padding: const EdgeInsets.only(left: 30),
                    child: Center(widthFactor: 1, heightFactor: 1, child: Tx('Read the Membership Terms', size: 12, w: w6, c: C.soft, deco: TextDecoration.underline)),
                  ),
                ),
              ),
            ),
            _error(),
            const SizedBox(height: 16),
            Pill(busy ? 'Activating…' : 'Activate', onTap: busy ? null : _join),
          ],
        );
      case 'invite':
        // signed in, not a member: the invitation code is the only way in
        page = ListView(
          key: const ValueKey('invite'),
          padding: EdgeInsets.fromLTRB(22, top, 22, 34),
          children: [
            _back(() => _go('splash')),
            const SizedBox(height: 10),
            Center(child: Pic(A.cutLogo, w: 160, fit: BoxFit.contain)),
            const SizedBox(height: 10),
            Tx('Activate your invitation.', size: 22, w: w6, align: TextAlign.center),
            const SizedBox(height: 8),
            Tx(
              '$club is by invitation only. Enter the code from your invitation. It must have been sent to ${l.email ?? 'the email you signed in with'}.',
              size: 14,
              c: C.mute,
              h: 1.5,
              align: TextAlign.center,
            ),
            const SizedBox(height: 18),
            _codeField(),
            _error(),
            const SizedBox(height: 16),
            Pill(busy ? 'Activating…' : 'Activate', onTap: busy ? null : _activateSignedIn),
            const SizedBox(height: 6),
            Center(
              child: Tap(
                onTap: () => openMembershipTerms(context, club),
                label: 'Read the $club Membership Terms',
                child: SizedBox(height: 44, child: Center(widthFactor: 1, child: Tx('Read the Membership Terms', size: 13, c: C.mute, deco: TextDecoration.underline))),
              ),
            ),
          ],
        );
      case 'code':
        page = Padding(
          key: const ValueKey('code'),
          padding: EdgeInsets.fromLTRB(22, top, 22, 34),
          child: Column(children: [
            _back(() => _go('join')),
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Pic(A.cutLogo, w: 180, fit: BoxFit.contain),
                const SizedBox(height: 10),
                Tx('Check your email.', size: 22, w: w6),
                const SizedBox(height: 10),
                Tx('We sent a 6-digit code to ${email.text.trim()}. Enter it to finish activating.', size: 14, c: C.mute, h: 1.5, align: TextAlign.center),
              ]),
            ),
            _input(code, '6-digit code', ls: 6, kb: TextInputType.number, af: const [AutofillHints.oneTimeCode]),
            _error(),
            const SizedBox(height: 14),
            Pill(busy ? 'Checking…' : 'Continue', onTap: busy ? null : _verify),
            const SizedBox(height: 14),
            _resend(
              () => _run(() async {
                await api.resendCode(email.text.trim());
                if (mounted) toast(this.context, 'Code sent again.');
              }),
              'Send the code again',
            ),
            const SizedBox(height: 10),
            Tap(
              onTap: () => _go('form'),
              label: 'Already a member? Sign in',
              child: SizedBox(height: 44, child: Center(child: Tx('Already a member? Sign in or reset your password', size: 13, c: C.mute, deco: TextDecoration.underline))),
            ),
          ]),
        );
      case 'reset':
        page = Padding(
          key: const ValueKey('reset'),
          padding: EdgeInsets.fromLTRB(22, top, 22, 34),
          child: AutofillGroup(
            child: Column(children: [
              _back(() => _go('form')),
              Expanded(
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Pic(A.cutLogo, w: 180, fit: BoxFit.contain),
                  const SizedBox(height: 10),
                  Tx('Check your email.', size: 22, w: w6),
                  const SizedBox(height: 10),
                  Tx('We emailed a 6-digit code to ${email.text.trim()}. Enter it and choose a new password.', size: 14, c: C.mute, h: 1.5, align: TextAlign.center),
                ]),
              ),
              _input(code, '6-digit code', ls: 6, kb: TextInputType.number, af: const [AutofillHints.oneTimeCode]),
              const SizedBox(height: 12),
              _input(newPass, 'New password (8+ characters)', obscure: true, af: const [AutofillHints.newPassword]),
              const SizedBox(height: 12),
              _input(newPass2, 'Confirm new password', obscure: true),
              _error(),
              const SizedBox(height: 14),
              Pill(busy ? 'Saving…' : 'Set New Password', onTap: busy ? null : _reset),
              const SizedBox(height: 14),
              _resend(busy ? null : _forgot, 'Send the code again'),
            ]),
          ),
        );
      case 'discover':
        page = ColoredBox(
          key: const ValueKey('discover'),
          color: C.black,
          child: CutDiscover(onBack: () => _go('splash'), onLogIn: () => _go(l.signedIn ? 'invite' : 'form'), onActivate: () => _go(l.signedIn ? 'invite' : 'join'), signedIn: l.signedIn),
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
                Semantics(label: '$club.', image: true, child: Pic(A.cutLogo, w: 270, fit: BoxFit.contain)),
                const SizedBox(height: 14),
                Container(
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(color: C.ink, borderRadius: BorderRadius.circular(999)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Diamond(size: 11, color: C.bg),
                    const SizedBox(width: 6),
                    Tx('${l.tierName} Member', size: 11, w: w7, ls: 2, c: C.bg, upper: true),
                  ]),
                ),
                const SizedBox(height: 20),
                Tx('Welcome, ${l.first.isEmpty ? first.text.trim() : l.first}.', size: 20, w: w6),
                const SizedBox(height: 14),
                Tx(
                  'Your membership is active at every Prime Concepts Detroit restaurant.${l.points > 0 ? ' You start with ${pts(l.points)} ${l.pointsLabel}.' : ''}',
                  size: 14,
                  c: C.soft,
                  h: 1.5,
                  align: TextAlign.center,
                ),
              ]),
            ),
            Pill('Complete Your Profile', onTap: () {
              justJoined.value = false;
              context.push('/family');
            }),
            const SizedBox(height: 14),
            Pill('Explore $club', outline: true, onTap: () {
              justJoined.value = false;
              _go('splash');
            }),
          ]),
        );
      default:
        page = Padding(
          key: const ValueKey('splash'),
          padding: const EdgeInsets.fromLTRB(22, 0, 22, 34),
          child: Column(children: [
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Semantics(label: club, image: true, child: Pic(A.cutLogo, w: 270, fit: BoxFit.contain)),
                const SizedBox(height: 14),
                Tx('Members only', size: 22),
                if (l.signedIn) ...[
                  const SizedBox(height: 10),
                  Tx('You\'re signed in${l.email == null ? '' : ' as ${l.email}'}. $club is by invitation only.', size: 14, c: C.mute, h: 1.5, align: TextAlign.center),
                ],
              ]),
            ),
            if (l.signedIn) ...[
              Pill('Activate with your invitation code', onTap: () => _go('invite')),
              const SizedBox(height: 12),
              Pill('Discover $club', outline: true, onTap: () => _go('discover')),
              const SizedBox(height: 4),
              Center(
                child: Tap(
                  onTap: () => ref.read(liveProvider.notifier).signOut(),
                  label: 'Sign out',
                  child: SizedBox(height: 44, child: Center(widthFactor: 1, child: Tx('Sign out', size: 13, c: C.mute, deco: TextDecoration.underline))),
                ),
              ),
            ] else ...[
              Pill('Sign In', onTap: () => _go('form')),
              const SizedBox(height: 12),
              Pill('Discover $club', outline: true, onTap: () => _go('discover')),
              const SizedBox(height: 12),
              InvitedLink(onTap: () => _go('join')),
            ],
          ]),
        );
    }

    return PopScope(
      canPop: step == 'splash',
      onPopInvokedWithResult: (did, _) {
        if (!did) _go(step == 'code' ? 'join' : step == 'reset' ? 'form' : 'splash');
      },
      child: ColoredBox(
        color: C.black,
        child: Stack(fit: StackFit.expand, children: [
          Pic(A.steakPoster),
          if (vc != null && !still)
            FittedBox(fit: BoxFit.cover, clipBehavior: Clip.hardEdge, child: SizedBox(width: vc!.value.size.width, height: vc!.value.size.height, child: VideoPlayer(vc!))),
          const ClipRect(child: Frosted()),
          AnimatedSwitcher(duration: still ? Duration.zero : const Duration(milliseconds: 240), child: page),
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
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [cutWash(0.25, light: 0.8), cutWash(0.35, light: 0.84), cutWash(0.75, light: 0.92)], stops: const [0, 0.6, 1]),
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
