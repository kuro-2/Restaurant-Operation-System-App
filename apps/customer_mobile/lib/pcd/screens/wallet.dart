// Wallet (Wallet.dc.html): the flip-over member card with the member ID, gift cards and
// what your points are worth. Paying at the table is with your server as usual: the design's
// Scan Receipt to Pay flow (camera, check, tip, pay) has no Toast check behind it yet, so it only
// runs in a demo build (--dart-define=PCD_DEMO_PAY=true) and never tells a real guest they paid.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../live.dart';
import '../state.dart';
import '../ui.dart';

/// The 21×21 code drawn in the design (three finder squares plus a fixed pattern).
class QrCode extends StatelessWidget {
  const QrCode({super.key, this.size = 160, this.color = C.bg, this.label = 'Member code'});
  final double size;
  final Color color;
  final String label;
  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    image: true,
    child: CustomPaint(size: Size.square(size), painter: _QrPainter(color)),
  );
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.color);
  final Color color;
  static bool? _finder(int r, int c, int rr, int cc) {
    final y = r - rr, x = c - cc;
    if (y < 0 || x < 0 || y > 6 || x > 6) return null;
    return y == 0 || y == 6 || x == 0 || x == 6 || (y >= 2 && y <= 4 && x >= 2 && x <= 4);
  }

  @override
  void paint(Canvas canvas, Size size) {
    const n = 21;
    final cell = size.width / n;
    final p = Paint()..color = color;
    for (var r = 0; r < n; r++) {
      for (var c = 0; c < n; c++) {
        var on = _finder(r, c, 0, 0) ?? _finder(r, c, 0, 14) ?? _finder(r, c, 14, 0);
        if (on == null) {
          final gap = (r < 8 && c < 8) || (r < 8 && c > 12) || (r > 12 && c < 8);
          on = !gap && (r * 7 + c * 13 + r * c) % 5 < 2;
        }
        if (on) canvas.drawRect(Rect.fromLTWH(c * cell, r * cell, cell + 0.3, cell + 0.3), p);
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter o) => o.color != color;
}

/// The demo-only Scan & Pay flow (fixed check, sample cards). Off in every real build.
const demoPay = bool.fromEnvironment('PCD_DEMO_PAY');

int _cents(Object? v, int or) => v is num ? v.toInt() : int.tryParse('$v') ?? or;

class PayMethod {
  const PayMethod(this.id, this.chip, this.chipBg, this.chipFg, this.label, this.sub);
  final String id, chip, label, sub;
  final Color chipBg, chipFg;
}

List<PayMethod> payMethods(PcdState s) {
  // the sample gift cards exist only in the demo build
  final mine = demoPay ? s.list('giftCards').where((g) => (g['to'] ?? '') == '').toList() : const <Map<String, dynamic>>[];
  return [
    const PayMethod('apple', 'Pay', C.ink, Colors.black, 'Apple Pay', 'Face ID'),
    const PayMethod('visa', 'VISA', Color(0xFF1A1F71), C.white, 'Visa ···· 4821', 'Expires 08/28'),
    const PayMethod('amex', 'AMEX', Color(0xFF2E77BC), C.white, 'Amex ···· 1009', 'Expires 03/29'),
    if (s.demo['extraCard'] == true) const PayMethod('mc', 'MC', Color(0xFFEB001B), C.white, 'Mastercard ···· 7714', 'Expires 11/30'),
    for (final (k, g) in mine.indexed) PayMethod('gc$k', 'PCD', C.black, C.ink, 'PCD Gift Card ···· ${g['last4']}', '${g['amt']}.00 balance'),
  ];
}

/// "Pay With" list; the choice is saved as the default for Scan & Pay.
class PayWith extends ConsumerWidget {
  const PayWith({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(pcdProvider);
    final pms = payMethods(s);
    final sel = pms.firstWhere((m) => m.id == s.demo['payWith'], orElse: () => pms[1]);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: C.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: C.border),
      ),
      child: Column(
        children: [
          for (final (k, m) in pms.indexed)
            Semantics(
              checked: m.id == sel.id,
              child: Tap(
                onTap: () => ref.read(pcdProvider.notifier).edit((d) => d['payWith'] = m.id),
                label: m.label,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 58),
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: k < pms.length - 1 || s.demo['extraCard'] != true ? C.line : Colors.transparent)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 44,
                        height: 30,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: m.chipBg, borderRadius: BorderRadius.circular(6)),
                        child: Tx(m.chip, size: 9, w: w7, ls: 0.5, c: m.chipFg),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Tx(m.label, size: 15, w: w6),
                            Tx(m.sub, size: 12, c: C.dim),
                          ],
                        ),
                      ),
                      Container(
                        width: 22,
                        height: 22,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: m.id == sel.id ? C.ink : C.faint, width: 2),
                        ),
                        child: m.id == sel.id
                            ? Container(
                                width: 10,
                                height: 10,
                                decoration: const BoxDecoration(shape: BoxShape.circle, color: C.ink),
                              )
                            : null,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (s.demo['extraCard'] != true)
            Tap(
              onTap: () => ref.read(pcdProvider.notifier).edit((d) {
                d['extraCard'] = true;
                d['payWith'] = 'mc';
              }),
              label: 'Add a card',
              child: SizedBox(
                height: 52,
                child: Row(
                  children: [
                    Panel(
                      dashed: true,
                      border: C.faint,
                      r: 6,
                      pad: EdgeInsets.zero,
                      child: SizedBox(width: 44, height: 30, child: Center(child: Tx('+', size: 16))),
                    ),
                    const SizedBox(width: 12),
                    Tx('Add a card', size: 14, w: w6),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class WalletScreen extends ConsumerStatefulWidget {
  const WalletScreen({super.key});
  @override
  ConsumerState<WalletScreen> createState() => _WalletState();
}

class _WalletState extends ConsumerState<WalletScreen> {
  bool back = false;
  Map<String, dynamic>? card; // gift card opened
  String? scan; // cam / bill / paid
  bool reading = false, split = false;
  int tip = 20;
  Map<String, String>? paid;
  Timer? _t;

  // demo check, in integer cents
  static const bill = [('2 × White Tiger Roll', 3800), ('1 × Chicken Katsu', 2600), ('2 × Spring Hand Roll', 1800)];

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(pcdProvider);
    // Gift cards shown to a real guest come from their account only (profile.gift_cards); the
    // design's sample cards live in the demo build.
    final gcs = demoPay ? s.list('giftCards') : const <Map<String, dynamic>>[];
    final mine = gcs.where((g) => (g['to'] ?? '') == '').toList();
    final sent = gcs.where((g) => (g['to'] ?? '') != '').toList();
    final l = ref.watch(liveProvider);
    final dining = demoPay ? s.dining : null;
    final crBal = _cents(s.demo['creditBalCents'], 25000);
    final crApplied = s.demo['creditApplied'] == true && crBal > 0;
    final pms = payMethods(s);
    final pmSel = pms.firstWhere((m) => m.id == s.demo['payWith'], orElse: () => pms[1]);

    final bSub = bill.fold(0, (n, b) => n + b.$2);
    final bDisc = (bSub * 10 / 100).round(), bTax = ((bSub - bDisc) * 6 / 100).round(), bTip = (bSub * tip / 100).round();
    final bGross = bSub - bDisc + bTax + bTip;
    final bCredit = crApplied ? math.min(crBal, bGross) : 0;
    final bTotal = bGross - bCredit;
    final realCards = [for (final g in (l.profile?['gift_cards'] as List? ?? const [])) Map<String, dynamic>.from(g as Map)];
    final birthday = l.profile?['birthday'];

    Widget overlay;
    if (card != null) {
      overlay = _giftCard(context, card!);
    } else if (!demoPay) {
      overlay = const SizedBox.shrink();
    } else if (scan == 'cam') {
      overlay = _camera(context);
    } else if (scan == 'bill') {
      overlay = _bill(context, dining, bSub, bDisc, bTax, bTip, bCredit, bTotal, pmSel);
    } else if (scan == 'paid') {
      overlay = _paid(context, s);
    } else {
      overlay = const SizedBox.shrink();
    }

    final main = PcdPage(
      pad: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      children: [
        const Header('Wallet', sub: 'Your check, credits and cards. Member perks apply automatically.'),
        if (dining != null)
          Tap(
            onTap: () => setState(() {
              scan = 'bill';
              split = false;
            }),
            label: 'Your check is ready. Review and pay',
            child: Stack(
              children: [
                Positioned.fill(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: const ColoredBox(color: C.black, child: Stripes(alpha: 0.04)),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: C.ink),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Tx('Your Check Is Ready', size: 10, w: w7, ls: 2, c: C.red, upper: true),
                          ),
                          Tx('Table ${dining['table']}', size: 12, c: C.mute),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Tx(dining['name'] as String, size: 17, w: w7),
                                Tx('Diamond member 10% already applied', size: 12, c: C.mute),
                              ],
                            ),
                          ),
                          Tx(cents(bGross - bCredit), size: 22, w: w7),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Container(
                        height: 46,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: C.ink, borderRadius: BorderRadius.circular(999)),
                        child: Tx('Review & Pay', size: 13, w: w7, ls: 1, c: C.bg, upper: true),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          )
        else
          Panel(
            dashed: true,
            color: Colors.transparent,
            pad: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                const Ic(Ic.receipt, color: C.dim),
                const SizedBox(width: 12),
                Expanded(
                  child: Tx(
                    l.signedIn
                        ? 'At the table, show your member card to your server. Your points and perks go on your check, and you pay your server as usual.'
                        : 'Join The Cut and your member card lives here. Show it at the table to earn points on every visit.',
                    size: 13,
                    c: C.mute,
                    h: 1.45,
                  ),
                ),
              ],
            ),
          ),
        Column(
          children: [
            Tap(
              onTap: () => setState(() => back = !back),
              label: back ? 'Show card front' : 'Show member code',
              // 350 wide in the design; shrink on phones narrower than 390.
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(end: back ? math.pi : 0),
                  // Reduce Motion: the card turns over at once, no 3D flip
                  duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 700),
                  curve: const Cubic(.2, .7, .2, 1),
                  builder: (_, a, _) => Transform(
                    alignment: Alignment.center,
                    transform: Matrix4.identity()
                      ..setEntry(3, 2, 1 / 1200)
                      ..rotateY(a),
                    child: a < math.pi / 2 ? const _CardFront() : Transform(alignment: Alignment.center, transform: Matrix4.rotationY(math.pi), child: const _CardBack()),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Tx(back ? 'Tap to flip back' : 'Tap the card to show your member ID', size: 12, c: C.dim),
            for (final g in realCards)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Panel(
                  r: 14,
                  pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Tx('PCD Gift Card ···· ${g['last4'] ?? ''}', size: 15, w: w6),
                        Tx('${g['status'] ?? 'Active'}'.toLowerCase() == 'active' ? 'Give the card number to your server to use it' : '${g['status']}', size: 12, c: C.dim),
                      ]),
                    ),
                    Tx(cents(_cents(g['balance_cents'], 0)), size: 15, w: w7),
                  ]),
                ),
              ),
            if (mine.isNotEmpty) ...[
              const SizedBox(height: 6),
              for (final g in mine)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Tap(
                    onTap: () => setState(() => card = g),
                    label: 'Open PCD gift card ending ${g['last4']}',
                    child: Container(
                      height: 72,
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        color: C.black,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: C.border),
                        boxShadow: const [BoxShadow(color: Color(0x73000000), blurRadius: 20, offset: Offset(0, 8))],
                      ),
                      child: Stack(
                        children: [
                          Positioned(left: 0, top: 0, right: 0, height: 221, child: Pic(A.giftCard, align: Alignment.topCenter)),
                          const Positioned.fill(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(colors: [Color(0x8C000000), Color(0x40000000), Color(0x0D000000)], stops: [0, 0.55, 1]),
                              ),
                            ),
                          ),
                          Positioned(
                            left: 16,
                            top: 14,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Tx('PCD Gift Card', size: 10, w: w7, ls: 2, upper: true),
                                Tx('···· ${g['last4']}', size: 12, c: const Color(0xD9F3F3F2)),
                              ],
                            ),
                          ),
                          Positioned(right: 16, top: 14, child: Tx('${g['amt']}.00', size: 18, w: w7)),
                        ],
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 8),
              Tx('Tap a gift card to use it', size: 12, c: C.dim),
            ],
          ],
        ),
        if (demoPay)
        Column(
          children: [
            Pill(
              'Scan Receipt to Pay',
              icon: const Ic(Ic.scan, size: 20, color: C.bg),
              onTap: () => setState(() {
                scan = 'cam';
                reading = false;
              }),
            ),
            const SizedBox(height: 8),
            Tx('Scan the code on your check and pay from your phone.', size: 12, c: C.dim, align: TextAlign.center),
          ],
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Kicker('Credits'),
            const SizedBox(height: 10),
            Panel(
              r: 14,
              pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (demoPay) ...[
                          Tx(crBal > 0 ? '${cents(crBal).replaceAll('.00', '')} points credit' : 'Points credit', size: 15, w: w6),
                          Tx(
                            crBal <= 0
                                ? 'Your next credit unlocks at 2,500 points'
                                : crApplied
                                ? (dining != null ? 'Sent to your server for tonight\'s check' : 'Applies to your next check')
                                : (crBal < 25000 ? 'Remaining balance · tap to apply' : '2,500 points earned · tap to apply'),
                            size: 12,
                            c: C.dim,
                          ),
                        ] else ...[
                          Tx(l.signedIn ? '${pts(l.points)} ${l.pointsLabel}' : 'Points', size: 15, w: w6),
                          Tx(
                            !l.signedIn
                                ? 'Join The Cut to earn ${l.earnRate} point for every \$1'
                                : (l.pointsValueCents > 0 ? 'Worth ${cents(l.pointsValueCents)} on orders, or redeem a reward on The Cut' : 'Earn ${l.earnRate} point for every \$1 you spend'),
                            size: 12,
                            c: C.dim,
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (demoPay && !crApplied && crBal > 0) Pill('Apply', h: 44, size: 12, w: w7, ls: 1, expand: false, pad: 16, onTap: () => ref.read(pcdProvider.notifier).edit((d) => d['creditApplied'] = true)),
                  if (demoPay && crApplied) Tx('Sent ✓', size: 12, w: w6),
                  if (!demoPay) Pill(l.signedIn ? 'Rewards' : 'Join', h: 44, size: 12, w: w7, ls: 1, expand: false, pad: 16, onTap: () => context.go('/cut')),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Panel(
              r: 14,
              pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Tx('Birthday treat', size: 15, w: w6),
                        Tx(birthday != null ? 'Unlocks in your birthday month' : 'Add your birthday to your profile to get it', size: 12, c: C.dim),
                      ],
                    ),
                  ),
                  if (birthday != null || !l.signedIn) Tx('Locked', size: 12, c: C.dim) else Tap(onTap: () => context.push('/family'), label: 'Add your birthday', child: SizedBox(height: 44, child: Center(widthFactor: 1, child: Tx('Add ›', size: 13, w: w6)))),
                ],
              ),
            ),
            if (mine.isEmpty && realCards.isEmpty && giftCardUrl() != null) ...[
              const SizedBox(height: 10),
              Tap(
                onTap: () => context.go('/order'),
                label: 'Buy a PCD gift card',
                child: Panel(
                  r: 14,
                  pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(
                    children: [
                      Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(5),
                          boxShadow: const [BoxShadow(color: Color(0x80000000), blurRadius: 6, offset: Offset(0, 2))],
                        ),
                        child: Pic(A.giftCard2, w: 64, h: 41, r: 5),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Tx('PCD Gift Card', size: 15, w: w6),
                            Tx('Buy one in Order › Gift Card', size: 12, c: C.dim),
                          ],
                        ),
                      ),
                      Tx('Buy ›', size: 13, w: w6),
                    ],
                  ),
                ),
              ),
            ],
            for (final g in sent)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 14, 4, 0),
                child: Row(
                  children: [
                    Expanded(child: Tx('Gift sent to ${g['to']}', size: 12, c: C.dim)),
                    Tx(g['amt'] as String, size: 12, c: C.dim),
                  ],
                ),
              ),
          ],
        ),
        if (demoPay)
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(child: Kicker('Pay With')),
                Tx('Your default for Scan & Pay', size: 12, c: C.dim),
              ],
            ),
            const SizedBox(height: 10),
            const PayWith(),
          ],
        ),
        if (demoPay) const AppleWalletButton(),
      ],
    );

    return PopScope(
      canPop: card == null && scan == null,
      onPopInvokedWithResult: (did, _) {
        if (!did) {
          setState(() {
            card = null;
            scan = null;
          });
        }
      },
      child: Stack(
        children: [
          main,
          Positioned.fill(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: KeyedSubtree(key: ValueKey('${card?['last4']}$scan'), child: overlay),
            ),
          ),
        ],
      ),
    );
  }

  Widget _giftCard(BuildContext context, Map<String, dynamic> g) {
    final at = g['at'] as int?;
    String date = '';
    if (at != null) {
      final d = DateTime.fromMillisecondsSinceEpoch(at);
      const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
      date = '${m[d.month - 1]} ${d.day}, ${d.year}';
    }
    return PcdPage(
      gap: 18,
      pad: const EdgeInsets.fromLTRB(20, 0, 20, 30),
      children: [
        Row(
          children: [
            BackBtn(onTap: () => setState(() => card = null)),
            const SizedBox(width: 12),
            const DotTitle('PCD Gift Card', size: 22),
          ],
        ),
        Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            boxShadow: const [BoxShadow(color: Color(0x80000000), blurRadius: 30, offset: Offset(0, 10))],
          ),
          child: Pic(A.giftCard, h: 200, w: double.infinity, r: 16),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Tx('Balance', size: 12, c: C.dim),
                  Tx('${g['amt']}.00', size: 32, w: w7, h: 1.1),
                ],
              ),
            ),
            Tx('Card ···· ${g['last4']}', size: 13, c: C.mute),
          ],
        ),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(color: C.ink, borderRadius: BorderRadius.circular(18)),
          child: Column(
            children: [
              const QrCode(size: 160, label: 'Gift card code'),
              const SizedBox(height: 10),
              Tx('Scan at any PCD restaurant', size: 13, w: w6, c: C.bg),
              const SizedBox(height: 4),
              Tx('Good for dining, carry out and delivery', size: 12, c: const Color(0xFF5E5E5C)),
            ],
          ),
        ),
        Row(
          children: [
            if (demoPay) ...[
              Expanded(child: Pill('Add to Apple Wallet', h: 46, size: 12, ls: 0, dark: true, onTap: () => toast(context, 'Added to Apple Wallet.'))),
              const SizedBox(width: 8),
            ],
            Expanded(child: Pill('Reload', h: 46, size: 12, ls: 0, outline: true, onTap: () => context.go('/order'))),
          ],
        ),
        Tx('Purchased $date', size: 12, c: C.dim, align: TextAlign.center),
      ],
    );
  }

  Widget _camera(BuildContext context) {
    Widget corner(Alignment a) {
      const side = BorderSide(color: C.ink, width: 3);
      final top = a.y < 0, left = a.x < 0;
      return Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          border: Border(top: top ? side : BorderSide.none, bottom: top ? BorderSide.none : side, left: left ? side : BorderSide.none, right: left ? BorderSide.none : side),
          borderRadius: BorderRadius.only(
            topLeft: Radius.circular(top && left ? 10 : 0),
            topRight: Radius.circular(top && !left ? 10 : 0),
            bottomLeft: Radius.circular(!top && left ? 10 : 0),
            bottomRight: Radius.circular(!top && !left ? 10 : 0),
          ),
        ),
      );
    }

    TextStyle mono({FontWeight w = FontWeight.w400, double size = 8}) => TextStyle(fontSize: size, fontWeight: w, letterSpacing: 1, color: const Color(0xFF2B2B2B), fontFamily: 'monospace');
    Widget line(String a, String b, {bool bold = false}) => Row(
      children: [
        Expanded(
          child: Text(a, style: mono(w: bold ? FontWeight.w700 : FontWeight.w400)),
        ),
        Text(b, style: mono(w: bold ? FontWeight.w700 : FontWeight.w400)),
      ],
    );

    return Container(
      color: const Color(0xFF050505),
      padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 34),
      child: Column(
        children: [
          Row(
            children: [
              RoundBtn(text: '×', size: 40, border: C.border, label: 'Close', onTap: () => setState(() => scan = null)),
              Expanded(
                child: Tx('Scan Receipt', size: 13, w: w6, ls: 2, upper: true, align: TextAlign.center),
              ),
              const SizedBox(width: 40),
            ],
          ),
          const SizedBox(height: 18),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  gradient: RadialGradient(center: Alignment(0, -0.1), colors: [Color(0xFF2A2A2A), Color(0xFF101010)], stops: [0, 0.7]),
                ),
                child: Stack(
                  children: [
                    Center(
                      child: Transform.rotate(
                        angle: -3 * math.pi / 180,
                        child: Container(
                          width: 190,
                          height: 300,
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
                          decoration: BoxDecoration(
                            color: const Color(0xFFEDEAE3),
                            borderRadius: BorderRadius.circular(4),
                            boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 40, offset: Offset(0, 20))],
                          ),
                          child: Column(
                            children: [
                              Text('NARA', style: mono(w: FontWeight.w700, size: 11).copyWith(letterSpacing: 3)),
                              const SizedBox(height: 8),
                              Text('TABLE 12 · SERVER 04', style: mono()),
                              const SizedBox(height: 8),
                              const Divider(height: 1, color: Color(0xFFBDB9B0)),
                              const SizedBox(height: 8),
                              line('2 WHITE TIGER ROLL', '38.00'),
                              const SizedBox(height: 8),
                              line('1 CHICKEN KATSU', '26.00'),
                              const SizedBox(height: 8),
                              line('2 SPRING HAND ROLL', '18.00'),
                              const SizedBox(height: 8),
                              const Divider(height: 1, color: Color(0xFFBDB9B0)),
                              const SizedBox(height: 8),
                              line('SUBTOTAL', '82.00', bold: true),
                              const Spacer(),
                              const Opacity(
                                opacity: 0.85,
                                child: QrCode(size: 64, color: Color(0xFF2B2B2B), label: 'Check code'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Positioned(left: 36, top: 40, child: corner(Alignment.topLeft)),
                    Positioned(right: 36, top: 40, child: corner(Alignment.topRight)),
                    Positioned(left: 36, bottom: 40, child: corner(Alignment.bottomLeft)),
                    Positioned(right: 36, bottom: 40, child: corner(Alignment.bottomRight)),
                    if (reading)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 60,
                        child: Center(
                          child: Container(
                            height: 32,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(color: const Color(0xCC171717), borderRadius: BorderRadius.circular(999)),
                            child: Tx('Reading your check…', size: 12, w: w6),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 18),
          Tx('Fit the receipt inside the frame.', size: 13, c: C.mute),
          const SizedBox(height: 18),
          Tap(
            onTap: () {
              if (reading) return;
              setState(() => reading = true);
              _t = Timer(const Duration(milliseconds: 1100), () {
                if (mounted) {
                  setState(() {
                    scan = 'bill';
                    reading = false;
                  });
                }
              });
            },
            label: 'Capture receipt',
            child: Container(
              width: 74,
              height: 74,
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: C.ink, width: 4),
              ),
              child: Container(
                decoration: const BoxDecoration(shape: BoxShape.circle, color: C.ink),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bill(BuildContext context, Map<String, dynamic>? dining, int bSub, int bDisc, int bTax, int bTip, int bCredit, int bTotal, PayMethod pmSel) {
    final rows = [
      for (final (k, v) in bill) (k, cents(v), C.ink, w4),
      ('Member 10%', '−${cents(bDisc)}', C.mute, w4),
      ('Tax', cents(bTax), C.mute, w4),
      ('Tip · $tip%', cents(bTip), C.mute, w4),
      if (bCredit > 0) ('Points credit', '−${cents(bCredit)}', C.mute, w4),
      ('Total', cents(bTotal), C.ink, w7),
    ];
    return ColoredBox(
      color: C.bg,
      child: Column(
        children: [
          Expanded(
            child: ListView(
              padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 16),
              children: [
                Row(
                  children: [
                    BackBtn(onTap: () => setState(() => scan = 'cam')),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const DotTitle('Your Check', size: 22),
                          Tx('${dining?['name'] ?? 'Nara Sushi & Hibachi'} · Table ${dining?['table'] ?? 12}', size: 13, c: C.dim),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Panel(
                  pad: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  child: Column(
                    children: [
                      for (final (i, (k, v, c, w)) in rows.indexed)
                        Container(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          decoration: BoxDecoration(
                            border: Border(bottom: BorderSide(color: i < rows.length - 1 ? C.line : Colors.transparent)),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Tx(k, size: 14, c: c, w: w),
                              ),
                              Tx(v, size: 14, c: c, w: w),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                const Kicker('Add a Tip'),
                const SizedBox(height: 8),
                Row(
                  children: [
                    for (final (i, t) in const [18, 20, 22, 25].indexed) ...[
                      if (i > 0) const SizedBox(width: 8),
                      Expanded(
                        child: Tap(
                          onTap: () => setState(() => tip = t),
                          label: '$t% tip',
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            height: 46,
                            decoration: BoxDecoration(
                              color: t == tip ? C.ink : Colors.transparent,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: t == tip ? C.ink : C.border),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Tx('$t%', size: 14, w: w6, c: t == tip ? C.bg : C.ink),
                                Opacity(opacity: 0.75, child: Tx(cents((bSub * t / 100).round()), size: 10, c: t == tip ? C.bg : C.ink)),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 16),
                const Kicker('Pay With'),
                const SizedBox(height: 8),
                const PayWith(),
              ],
            ),
          ),
          Container(
            padding: EdgeInsets.fromLTRB(20, 12, 20, math.max(30, MediaQuery.viewPaddingOf(context).bottom + 12)),
            decoration: const BoxDecoration(
              color: C.bg,
              border: Border(top: BorderSide(color: C.line)),
            ),
            child: Column(
              children: [
                if (split) ...[Tx('Your server is bringing the check to split. Your perks are already applied.', size: 13, c: C.soft, align: TextAlign.center), const SizedBox(height: 8)],
                Pill(
                  bTotal > 0 ? 'Pay ${cents(bTotal)} · ${pmSel.label.split(' ···· ').first}' : 'Close Out · Covered by Credit',
                  onTap: () {
                    final pts = (bSub - bDisc) ~/ 100;
                    final spot = (dining?['name'] ?? 'Nara Sushi & Hibachi') as String;
                    final crBal = _cents(ref.read(pcdProvider).demo['creditBalCents'], 25000);
                    ref.read(pcdProvider.notifier).edit((d) {
                      d['payments'] = [
                        {'spot': spot, 'total': cents(bTotal), 'with': pmSel.label, 'at': DateTime.now().millisecondsSinceEpoch},
                        ...((d['payments'] as List?) ?? []),
                      ];
                      final din = d['dining'] as Map?;
                      if (din != null) {
                        d['dined'] = [
                          {'name': din['name'], 'img': din['img'], 'line': din['line'], 'at': DateTime.now().millisecondsSinceEpoch},
                          ...((d['dined'] as List?) ?? []),
                        ];
                        d.remove('dining');
                      }
                      if (d['creditApplied'] == true) {
                        d.remove('creditApplied');
                        d['creditBalCents'] = math.max(0, crBal - bCredit);
                      }
                    });
                    setState(() {
                      scan = 'paid';
                      paid = {
                        'Restaurant': spot,
                        'Total paid': cents(bTotal),
                        'Paid with': bTotal > 0 ? pmSel.label : 'Points credit',
                        if (bCredit > 0) 'Points credit used': cents(bCredit),
                        'Points earned': '+$pts pts',
                      };
                    });
                  },
                ),
                Tap(
                  onTap: () => setState(() => split = true),
                  child: SizedBox(
                    height: 40,
                    child: Center(
                      child: Tx('Split the check with my server instead', size: 13, c: C.mute, deco: TextDecoration.underline),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _paid(BuildContext context, PcdState s) {
    final rows = (paid ?? {}).entries.toList();
    return Container(
      color: C.bg,
      padding: EdgeInsets.fromLTRB(24, topPad(context), 24, 34),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 72,
              height: 72,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: C.ink, width: 2),
              ),
              child: const Ic(Ic.check, size: 32, stroke: 2.2),
            ),
          ),
          const SizedBox(height: 18),
          const DotTitle('Paid', size: 26, align: TextAlign.center),
          const SizedBox(height: 6),
          Tx('Demo only: no card was charged and no one was notified.', size: 14, c: C.mute, h: 1.5, align: TextAlign.center),
          const SizedBox(height: 18),
          Panel(
            pad: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Column(
              children: [for (final (i, e) in rows.indexed) KV(e.key, e.value, kColor: C.dim, pad: 10, last: i == rows.length - 1)],
            ),
          ),
          const SizedBox(height: 18),
          Pill('Done', onTap: () => setState(() => scan = null)),
        ],
      ),
    );
  }
}

class AppleWalletButton extends StatelessWidget {
  const AppleWalletButton({super.key});
  @override
  Widget build(BuildContext context) => Tap(
    onTap: () => toast(context, 'Added to Apple Wallet.'),
    label: 'Add to Apple Wallet',
    child: Container(
      height: 50,
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: C.border),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Ic(Ic.wallet, size: 20),
          const SizedBox(width: 10),
          Tx('Add to Apple Wallet', size: 14, w: w6),
        ],
      ),
    ),
  );
}

class _CardFront extends ConsumerWidget {
  const _CardFront();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = ref.watch(liveProvider);
    final name = l.fullName;
    final since = DateTime.tryParse('${l.profile?['member_since'] ?? ''}')?.year;
    return Semantics(
    label: 'Member card',
    child: Container(
      width: 350,
      height: 221,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: C.border),
        boxShadow: const [BoxShadow(color: Color(0x8C000000), blurRadius: 40, offset: Offset(0, 18))],
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF2E2E2E), Color(0xFF121212), Color(0xFF0A0A0A), Color(0xFF262626)],
          stops: [0, 0.42, 0.6, 1],
        ),
      ),
      child: Stack(
        children: [
          const Positioned.fill(child: Stripes(alpha: 0.025, gap: 4)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Pic(A.cutLogo, h: 44, fit: BoxFit.contain),
                    const Spacer(),
                    Tx(l.signedIn ? l.tierName : 'The Cut', size: 10, w: w7, ls: 3, c: const Color(0xFFD6D6D3), upper: true),
                  ],
                ),
                SvgPicture.string(
                  '<svg viewBox="0 0 44 34" xmlns="http://www.w3.org/2000/svg"><rect x="0.5" y="0.5" width="43" height="33" rx="6" fill="#B9B6AE" stroke="#8C8A84"/><path d="M0 12h14M0 22h14M30 12h14M30 22h14M14 0v34M30 0v34M14 17h16" stroke="#8C8A84" stroke-width="1" fill="none"/></svg>',
                  width: 44,
                  height: 34,
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Tx(name, size: 15, w: w6, ls: 2, upper: true, max: 1),
                          const SizedBox(height: 2),
                          if (since != null) Tx('Member since $since', size: 10, ls: 2, c: C.dim, upper: true),
                        ],
                      ),
                    ),
                    Opacity(opacity: 0.85, child: Pic(A.logo, h: 16, fit: BoxFit.contain)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
  }
}

class _CardBack extends ConsumerWidget {
  const _CardBack();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = ref.watch(liveProvider);
    final name = l.fullName;
    final id = l.memberId.replaceAllMapped(RegExp(r'(.{4})(?=.)'), (m) => '${m[1]} ');
    return Container(
    width: 350,
    height: 221,
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: C.border),
      boxShadow: const [BoxShadow(color: Color(0x8C000000), blurRadius: 40, offset: Offset(0, 18))],
      gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF1E1E1E), C.black, Color(0xFF1A1A1A)], stops: [0, 0.55, 1]),
    ),
    child: Row(
      children: [
        Container(
          width: 160,
          height: 160,
          padding: const EdgeInsets.all(12),
          alignment: Alignment.center,
          decoration: BoxDecoration(color: C.ink, borderRadius: BorderRadius.circular(12)),
          child: demoPay
              ? const QrCode(size: 136)
              : Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Tx('Member ID', size: 10, w: w7, ls: 2, c: C.bg, upper: true),
                  const SizedBox(height: 8),
                  Semantics(label: 'Member ID ${l.memberId}', child: Tx(id.isEmpty ? 'Sign in to see it' : id, size: id.isEmpty ? 12 : 17, w: w7, ls: 1.5, c: C.bg, align: TextAlign.center, h: 1.35)),
                ]),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Tx(demoPay ? 'Scan at\nyour table' : 'Show at\nyour table', size: 10, w: w7, ls: 3, c: C.dim, upper: true, h: 1.6),
              const SizedBox(height: 6),
              Tx(name, size: 15, w: w6, h: 1.3, max: 1),
              const SizedBox(height: 6),
              Tx(l.perks.isNotEmpty ? 'Earns points &\n${l.perks.first}' : 'Earns points on\nevery visit', size: 12, c: C.mute, h: 1.4, max: 3),
            ],
          ),
        ),
      ],
    ),
  );
  }
}
