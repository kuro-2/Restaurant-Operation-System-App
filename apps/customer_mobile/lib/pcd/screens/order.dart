// Order: carry out, delivery (incl. Prime Order across restaurants) and gift cards,
// then checkout, live status and the gift-card confirmation. Mirrors CarryOut.dc.html.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../data.dart';
import '../state.dart';
import '../ui.dart';

class OrderScreen extends ConsumerStatefulWidget {
  const OrderScreen({super.key, this.start});
  final String? start; // 'track' opens the live status of the latest order
  @override
  ConsumerState<OrderScreen> createState() => _OrderState();
}

class _OrderState extends ConsumerState<OrderScreen> {
  String mode = 'Carry Out', spot0 = 'Nara Sushi & Hibachi', screen = 'menu';
  String? ai, aiQ;
  Map<String, int> cart = {};
  String speed = 'Standard', drop = 'Hand it to me', amt = '\$100', gfor = 'For Me';
  String? tip, giftTo;
  int lvl = 1;
  final aiIn = TextEditingController(), giftName = TextEditingController();
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      final o = ref.read(pcdProvider).orders;
      if (mounted && o.isNotEmpty && ((o.first['lvl'] as int?) ?? 1) < 3) setState(() {});
    });
    if (widget.start == 'track') {
      WidgetsBinding.instance.addPostFrameCallback((_) => _trackActive());
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    aiIn.dispose();
    giftName.dispose();
    super.dispose();
  }

  bool get isDel => mode == 'Delivery';
  String get spot => (spot0 == 'Prime Order' && !isDel) ? 'Nara Sushi & Hibachi' : spot0;
  bool get isPrime => spot == 'Prime Order';
  String get tipPick => tip ?? (isDel ? '20%' : 'None');
  Iterable<Dish> get shown => dishes.where((d) => isPrime || !d.prime);
  int q(String id) => cart[id] ?? 0;
  void setQ(String id, int n) => setState(() => cart = {...cart, id: math.max(0, n)});

  double get sub => shown.fold(0.0, (n, d) => n + d.price * q(d.id));
  double get disc => sub * 0.1;
  double get fee => isDel ? (speed == 'Priority' ? 8.98 : 5.99) : 0;
  double get tax => (sub - disc) * 0.06;
  double get tipAmt => sub * const {'None': 0.0, '15%': 0.15, '20%': 0.2, '25%': 0.25}[tipPick]!;
  double get total => sub - disc + fee + tax + tipAmt;
  int get count => shown.fold(0, (n, d) => n + q(d.id));
  String get eta => isDel ? (speed == 'Priority' ? '7:30 PM' : '7:40 PM') : '7:25 PM';

  String lineName(Dish d) => isPrime
      ? '${d.name} · ${d.from.replaceAll(' Sushi & Hibachi', '').replaceAll(' Steakhouse', '').replaceAll(' Italiana', '').replaceAll(' Tavern', '')}'
      : d.name;
  List<Dish> get lineDishes => shown.where((d) => q(d.id) > 0).toList();

  ({String text, Map<String, int> cart}) craving(String query) {
    final t = query.toLowerCase();
    final m = RegExp(r'for (\d+)').firstMatch(t);
    if (m != null) {
      final k = int.parse(m.group(1)!);
      final h = (k / 2).ceil();
      return (text: 'For $k, I\'d go with $h Chicken Katsu, $h White Tiger Rolls and $k Spring Hand Rolls. Everyone gets a little of everything.', cart: {'ck': h, 'wt': h, 'sh': k});
    }
    if (RegExp(r'light|low.?carb|healthy|small|snack|fresh').hasMatch(t)) {
      return (text: 'Light and full of flavor: the Spring Hand Roll and the White Tiger Roll. Fresh, bright and perfect tonight.', cart: {'sh': 1, 'wt': 1});
    }
    if (RegExp(r'sushi|roll|fish|seafood|raw').hasMatch(t)) {
      return (text: 'Our sushi team\'s favorites: the White Tiger Roll and a Spring Hand Roll. Beautiful pick.', cart: {'wt': 1, 'sh': 1});
    }
    if (RegExp(r'chicken|crispy|fried|crunch|katsu|comfort|hungry|filling|starving').hasMatch(t)) {
      return (text: 'The Chicken Katsu is exactly that: golden, crispy and satisfying. I added a White Tiger Roll to share.', cart: {'ck': 1, 'wt': 1});
    }
    if (RegExp(r'spicy|heat|kick').hasMatch(t)) {
      return (text: 'For a little heat, the White Tiger Roll is a crowd favorite, with the Chicken Katsu alongside. Great combo.', cart: {'wt': 1, 'ck': 1});
    }
    return (text: 'Great choice. I put together tonight\'s favorites from $spot: the Chicken Katsu and a White Tiger Roll.', cart: {'ck': 1, 'wt': 1});
  }

  void _placeOrder() {
    final lines = lineDishes;
    ref.read(pcdProvider.notifier).edit((d) {
      d['orders'] = [
        {
          'placedAt': DateTime.now().millisecondsSinceEpoch,
          'lvl': 1,
          'eta': eta,
          'spot': spot,
          'isDel': isDel,
          'cart': {for (final e in cart.entries) if (e.value > 0) e.key: e.value},
          'total': money(sub - disc),
          'summary': lines.map((l) => '${q(l.id)} × ${lineName(l)}').join(', '),
          'img': lines.isEmpty ? '' : lines.first.img,
          'line': '${isDel ? 'Arriving $eta' : 'Ready 7:25 PM'} · $count ${count == 1 ? 'item' : 'items'}',
        },
        ...((d['orders'] as List?) ?? []),
      ];
    });
    setState(() {
      screen = 'placed';
      lvl = 1;
    });
  }

  void _trackActive() {
    final o = ref.read(pcdProvider).orders;
    if (o.isEmpty) return;
    final a = o.first;
    setState(() {
      screen = 'placed';
      lvl = (a['lvl'] as int?) ?? 1;
      mode = a['isDel'] == true ? 'Delivery' : 'Carry Out';
      spot0 = a['spot'] as String;
      cart = Map<String, int>.from((a['cart'] as Map?) ?? {});
    });
  }

  void _cancelActive() {
    ref.read(pcdProvider.notifier).edit((d) => d['orders'] = ((d['orders'] as List?) ?? []).skip(1).toList());
    setState(() {
      screen = 'menu';
      cart = {};
    });
  }

  void _advance() {
    final nl = math.min(3, lvl + 1);
    ref.read(pcdProvider.notifier).edit((d) {
      final os = (d['orders'] as List?) ?? [];
      if (os.isNotEmpty) os[0] = {...(os[0] as Map), 'lvl': nl};
    });
    setState(() => lvl = nl);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(pcdProvider);
    final act = s.orders.isEmpty ? null : s.orders.first;
    final actLvl = act == null ? 3 : ((act['lvl'] as int?) ?? 1);
    final placedAt = act?['placedAt'] as int?;
    final leftMs = act == null ? 0 : 300000 - (DateTime.now().millisecondsSinceEpoch - (placedAt ?? DateTime.now().millisecondsSinceEpoch));
    final canCancel = act != null && actLvl < 3 && leftMs > 0;
    final windowClosed = act != null && actLvl < 3 && !canCancel;
    final left = math.max(0, leftMs);
    final cancelLabel = 'Cancel Order · ${left ~/ 60000}:${((left % 60000) ~/ 1000).toString().padLeft(2, '0')} left';

    return PopScope(
      canPop: screen == 'menu',
      onPopInvokedWithResult: (did, _) {
        if (!did) setState(() => screen = 'menu');
      },
      child: ColoredBox(
        color: C.bg,
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          child: switch (screen) {
            'checkout' => _checkout(context, s, key: const ValueKey('co')),
            'placed' => _placed(context, canCancel, windowClosed, cancelLabel, key: const ValueKey('pl')),
            'gift' => _giftDone(context, key: const ValueKey('gd')),
            _ => _menu(context, s, act, actLvl, canCancel, windowClosed, cancelLabel, key: const ValueKey('mn')),
          },
        ),
      ),
    );
  }

  Widget _concierge(BuildContext context) => Tap(
        onTap: () => context.push('/concierge'),
        label: 'Concierge',
        child: Container(
          height: 44,
          padding: const EdgeInsets.fromLTRB(5, 0, 16, 0),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Container(
              decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: const Color(0x59FFFFFF))),
              child: ClipOval(child: Pic(A.prima, w: 32, h: 32)),
            ),
            const SizedBox(width: 8),
            Tx('Concierge', size: 12, w: w6, ls: 1, upper: true),
          ]),
        ),
      );

  Widget _menu(BuildContext context, PcdState s, Map<String, dynamic>? act, int actLvl, bool canCancel, bool windowClosed, String cancelLabel, {Key? key}) {
    final nut = (s.profile['nutrition'] as String?) ?? 'Hide';
    final names = [if (isDel) 'Prime Order', 'Nara Sushi & Hibachi', 'Prime29 Steakhouse', 'Sexy Steak', 'Aurora Italiana', 'Stoli’s Tavern'];
    final custom = aiQ == null ? null : craving(aiQ!);
    const replies = {
      'usual': null,
      'carb': 'Light and full of flavor: the Spring Hand Roll (32g carbs) and White Tiger Roll (64g). Want me to add them?',
      'four': 'For 4, I\'d do two Chicken Katsu, two White Tiger Rolls and four Spring Hand Rolls. I\'ve put it together for you.',
      'allergy': 'Tell me what to avoid and I\'ll flag it on the order for the kitchen.',
    };
    final name = s.guest ? 'Jordan' : 'Rachel';
    final aiReply = custom?.text ??
        (ai == 'usual'
            ? 'Tonight\'s favorites from $spot: Chicken Katsu and a White Tiger Roll. Diamond 10% off applied. Ready when you are.'
            : replies[ai] ?? 'Hi $name. Want the chef\'s picks, or should I build something for you?');
    final aiReady = custom != null || ai == 'usual' || ai == 'four';

    final past = s.orders.where((o) => (o['cart'] as Map?)?.values.any((v) => (v as int) > 0) == true).toList();
    final tally = <String, int>{};
    for (final o in past) {
      (o['cart'] as Map).forEach((k, v) => tally[k as String] = (tally[k] ?? 0) + (v as int));
    }
    const rank = ['wt', 'ck', 'tt', 'lc', 'sh', 'mb', 'fm', 'ts'];
    final top = shown.toList()..sort((a, b) => ((tally[b.id] ?? 0) - (tally[a.id] ?? 0)) != 0 ? (tally[b.id] ?? 0) - (tally[a.id] ?? 0) : rank.indexOf(a.id) - rank.indexOf(b.id));
    final primeRestos = isPrime ? shown.where((d) => q(d.id) > 0).map((d) => d.from).toSet().length : 0;

    List<(String, Color, Color)> tags(Dish d) {
      final nutTags = <(String, Color, Color)>[];
      if (nut != 'Hide' && d.c != null) {
        if (nut == 'Insulin') {
          nutTags.add(('Carbs ${d.c}', C.mute, C.border));
        } else if (isPrime) {
          nutTags.addAll([('${d.cal} cal', C.mute, C.border), ('Carbs ${d.c}', C.mute, C.border)]);
        } else {
          nutTags.addAll([('${d.cal} cal', C.mute, C.border), ('Protein ${d.p}', C.mute, C.border), ('Fat ${d.f}', C.mute, C.border), ('Carbs ${d.c}', C.mute, C.border)]);
        }
      }
      return [if (isPrime) (d.from, C.ink, C.red), ...nutTags];
    }

    Widget addBtn(Dish d, double size) {
      final n = q(d.id);
      return Tap(
        onTap: () => setQ(d.id, n + 1),
        label: 'Add ${d.name}',
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(shape: BoxShape.circle, color: n > 0 ? C.ink : (size < 40 ? const Color(0xB8171717) : Colors.transparent), border: Border.all(color: n > 0 ? C.ink : C.border)),
          child: Tx(n > 0 ? '$n' : '+', size: n > 0 ? 15 : 20, w: w6, c: n > 0 ? C.bg : C.ink),
        ),
      );
    }

    return ListView(
      key: key,
      padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 16),
      children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Expanded(child: Header('Order', sub: 'Pick up, get it delivered, or send a gift card.')),
          _concierge(context),
        ]),
        const SizedBox(height: 12),
        if (act != null && actLvl < 3) ...[
          Panel(
            pad: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Tx('Your Order', size: 11, w: w7, ls: 2, c: C.red, upper: true),
              Tx(act['spot'] as String, size: 15, w: w6),
              Tx('${(act['isDel'] == true ? ['Order placed', 'Preparing', 'On the way', 'Delivered'] : ['Order placed', 'Preparing', 'Ready for pickup', 'Picked up'])[actLvl]} · ${act['isDel'] == true ? 'Arriving ' : 'Ready '}${act['eta'] ?? '7:40 PM'}', size: 12, c: C.dim),
              const SizedBox(height: 10),
              Pill('Track', h: 40, size: 12, w: w7, ls: 1, onTap: _trackActive),
              if (canCancel) ...[const SizedBox(height: 8), Pill(cancelLabel, h: 40, size: 12, ls: 1, outline: true, onTap: _cancelActive)],
              if (windowClosed) ...[const SizedBox(height: 8), Tx('Orders can be cancelled within 5 minutes of placing them.', size: 12, c: C.dim, align: TextAlign.center)],
            ]),
          ),
          const SizedBox(height: 12),
        ],
        _seg(['Carry Out', 'Delivery', 'Gift Card'], mode, (m) => setState(() => mode = m)),
        const SizedBox(height: 12),
        if (mode != 'Gift Card') ...[
          Kicker(isDel ? 'Deliver From' : 'Pick Up From'),
          const SizedBox(height: 8),
          SizedBox(
            height: 38,
            child: ListView(scrollDirection: Axis.horizontal, clipBehavior: Clip.none, children: [
              for (final n in names) Padding(padding: const EdgeInsets.only(right: 8), child: Chip2(n, on: n == spot, h: 38, size: 13, pad: 14, onTap: () => setState(() => spot0 = n))),
            ]),
          ),
          const SizedBox(height: 12),
          Panel(
            r: 14,
            pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Tx(isDel ? 'Deliver to [Your address]' : 'Pickup at $spot', size: 12, c: C.dim),
                  Tx(isDel ? 'ASAP · [00]–[00] min' : 'ASAP', size: 15, w: w6),
                  if (isDel) Padding(padding: const EdgeInsets.only(top: 2), child: Tx('Delivered by DoorDash drivers', size: 12, c: C.mute)),
                ]),
              ),
              Tap(onTap: () => toast(context, 'Scheduling opens in the next release.'), child: Tx('Schedule', size: 13, w: w6, deco: TextDecoration.underline)),
            ]),
          ),
          const SizedBox(height: 12),
          if (isPrime) ...[
            Stack(children: [
              Positioned.fill(child: ClipRRect(borderRadius: BorderRadius.circular(16), child: const ColoredBox(color: C.black, child: Stripes(alpha: 0.04)))),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), border: Border.all(color: C.border)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Tx('Prime Order', size: 11, w: w7, ls: 2, c: C.red, upper: true),
                  const SizedBox(height: 6),
                  Tx('Build your perfect PCD dinner.', size: 17, w: w7),
                  const SizedBox(height: 6),
                  Tx('A roll from Nara, a starter from Aurora, dessert from Prime29. Mix any restaurants and it all arrives together in one delivery.', size: 13, c: C.mute, h: 1.5),
                  const SizedBox(height: 8),
                  Tx(primeRestos > 0 ? 'Your order: $primeRestos ${primeRestos == 1 ? 'restaurant' : 'restaurants'} · one delivery' : 'Add dishes from any restaurant to start.', size: 12, w: w6, c: C.soft),
                ]),
              ),
            ]),
            const SizedBox(height: 12),
          ],
          Panel(
            pad: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Container(
                  width: 34,
                  height: 34,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: C.black, border: Border.all(color: C.border)),
                  child: Pic(A.logo, w: 22, fit: BoxFit.contain),
                ),
                const SizedBox(width: 10),
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const DotTitle('Concierge', size: 14, h: 1.4),
                  Tx('I can build your order for you.', size: 12, c: C.dim),
                ]),
              ]),
              const SizedBox(height: 10),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final (k, label) in const [('usual', 'Chef\'s picks'), ('carb', 'Low-carb picks'), ('four', 'Dinner for 4'), ('allergy', 'Note an allergy')])
                  Chip2(label, on: ai == k, h: 34, size: 12, pad: 12, w: w4, onTap: () => setState(() {
                        ai = k;
                        aiQ = null;
                      })),
              ]),
              const SizedBox(height: 10),
              if (aiQ != null) ...[
                Align(alignment: Alignment.centerRight, child: _bubble(aiQ!, mine: true)),
                const SizedBox(height: 10),
              ],
              Align(alignment: Alignment.centerLeft, child: _bubble(aiReply)),
              if (aiReady) ...[
                const SizedBox(height: 10),
                Pill('Add to Order & Review', h: 42, size: 12, w: w7, ls: 1, onTap: () => setState(() {
                      cart = custom?.cart ?? (ai == 'four' ? {'ck': 2, 'wt': 2, 'sh': 4} : {'ck': 1, 'wt': 1});
                      screen = 'checkout';
                    })),
              ],
              const SizedBox(height: 10),
              _askField(),
            ]),
          ),
          if (past.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Kicker('Order Again'),
            const SizedBox(height: 10),
            SizedBox(
              height: 170,
              child: ListView(scrollDirection: Axis.horizontal, clipBehavior: Clip.none, children: [
                for (final o in past.take(5))
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: SizedBox(
                      width: 250,
                      child: Panel(
                        pad: const EdgeInsets.all(12),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Row(children: [
                            if ((o['img'] as String?)?.isNotEmpty == true) Pic(o['img'] as String, w: 48, h: 48, r: 10) else const SizedBox(width: 48, height: 48),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Tx(o['spot'] as String, size: 14, w: w6, max: 1),
                                Tx('${_when(o['placedAt'] as int?)} · ${o['total'] ?? ''}', size: 12, c: C.dim),
                              ]),
                            ),
                          ]),
                          const SizedBox(height: 10),
                          Expanded(child: Tx((o['summary'] ?? o['line'] ?? '') as String, size: 12, c: C.mute, h: 1.45, max: 2)),
                          Pill('Reorder', h: 40, size: 12, w: w7, ls: 1, onTap: () => setState(() {
                                spot0 = o['spot'] as String;
                                cart = Map<String, int>.from(o['cart'] as Map);
                                screen = 'checkout';
                              })),
                        ]),
                      ),
                    ),
                  ),
              ]),
            ),
          ],
          const SizedBox(height: 12),
          const Kicker('Popular Items'),
          const SizedBox(height: 10),
          SizedBox(
            height: 186,
            child: ListView(scrollDirection: Axis.horizontal, clipBehavior: Clip.none, children: [
              for (final (i, d) in top.take(4).indexed)
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: Container(
                    width: 150,
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(16), border: Border.all(color: C.border)),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Stack(children: [
                        Pic(d.img, w: 150, h: 120),
                        Positioned(
                          left: 8,
                          top: 8,
                          child: Container(
                            height: 22,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(color: C.ink, borderRadius: BorderRadius.circular(999)),
                            child: Tx('#${i + 1}', size: 10, w: w7, ls: 1, c: C.bg),
                          ),
                        ),
                        Positioned(right: 8, bottom: 8, child: addBtn(d, 36)),
                      ]),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Tx(d.name, size: 13, w: w6, h: 1.3, max: 1),
                          Tx('\$${d.price}', size: 12, c: C.dim),
                        ]),
                      ),
                    ]),
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 12),
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Expanded(child: Kicker(isPrime ? 'Mix & Match Across PCD' : 'Nara Menu')),
            if (nut != 'Hide') Tx(nut == 'Insulin' ? 'Carbs per serving, estimated' : 'Nutrition per serving, estimated', size: 11, c: const Color(0xFF8A8A87)),
          ]),
          for (final d in shown)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 11),
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
              child: Row(children: [
                Pic(d.img, w: 76, h: 76, r: 12),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(child: Tx(d.name, size: 15, w: w6)),
                      Tx('\$${d.price}', size: 15, w: w6),
                    ]),
                    const SizedBox(height: 5),
                    Wrap(spacing: 4, runSpacing: 4, children: [
                      for (final (t, c, b) in tags(d))
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                          decoration: BoxDecoration(borderRadius: BorderRadius.circular(999), border: Border.all(color: b)),
                          child: Tx(t, size: 11, c: c),
                        ),
                    ]),
                  ]),
                ),
                const SizedBox(width: 12),
                Column(children: [
                  addBtn(d, 44),
                  if (q(d.id) > 0) ...[
                    const SizedBox(height: 4),
                    Tap(onTap: () => setQ(d.id, 0), child: Tx('Remove', size: 11, c: C.dim, deco: TextDecoration.underline)),
                  ],
                ]),
              ]),
            ),
          const SizedBox(height: 16),
          Tap(
            onTap: count == 0 ? null : () => setState(() => screen = 'checkout'),
            label: 'View order',
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              height: 52,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: count > 0 ? C.ink : const Color(0xFF2A2A2A), borderRadius: BorderRadius.circular(999)),
              child: Tx(count > 0 ? 'View Order · $count ${count == 1 ? 'item' : 'items'} · ${money(sub - disc)}' : 'Add items to start', size: 13, w: w7, ls: 2, upper: true, c: count > 0 ? C.bg : const Color(0xFF8A8A87)),
            ),
          ),
        ] else
          ..._gift(context),
      ],
    );
  }

  String _when(int? t) {
    if (t == null) return 'Recently';
    final d = DateTime.fromMillisecondsSinceEpoch(t);
    final n = DateTime.now();
    if (d.year == n.year && d.month == n.month && d.day == n.day) return 'Today';
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${m[d.month - 1]} ${d.day}';
  }

  Widget _seg(List<String> items, String value, ValueChanged<String> pick) => Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
        child: Row(children: [
          for (final it in items)
            Expanded(
              child: Tap(
                onTap: () => pick(it),
                label: it,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: it == value ? C.ink : Colors.transparent, borderRadius: BorderRadius.circular(999)),
                  child: Tx(it, size: 13, w: w6, c: it == value ? C.bg : C.ink),
                ),
              ),
            ),
        ]),
      );

  Widget _bubble(String text, {bool mine = false}) => ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * (mine ? 0.62 : 0.68)),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: mine ? C.ink : C.bg,
            border: mine ? null : Border.all(color: C.border),
            borderRadius: mine
                ? const BorderRadius.only(topLeft: Radius.circular(16), topRight: Radius.circular(16), bottomLeft: Radius.circular(16), bottomRight: Radius.circular(6))
                : const BorderRadius.only(topLeft: Radius.circular(16), topRight: Radius.circular(16), bottomRight: Radius.circular(16), bottomLeft: Radius.circular(6)),
          ),
          child: Tx(text, size: 13, h: 1.45, c: mine ? C.bg : C.ink),
        ),
      );

  Widget _askField() {
    void ask() {
      final v = aiIn.text.trim();
      if (v.isEmpty) return;
      aiIn.clear();
      setState(() {
        aiQ = v;
        ai = null;
      });
    }

    return Container(
      height: 42,
      padding: const EdgeInsets.fromLTRB(14, 0, 5, 0),
      decoration: BoxDecoration(color: C.bg, borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
      child: Row(children: [
        Expanded(
          child: TextField(
            controller: aiIn,
            onSubmitted: (_) => ask(),
            cursorColor: C.ink,
            style: ts(13),
            decoration: InputDecoration(border: InputBorder.none, isDense: true, hintText: 'Tell me what you\'re craving…', hintStyle: ts(13, c: C.faint)),
          ),
        ),
        Tap(
          onTap: ask,
          label: 'Send',
          child: Container(width: 32, height: 32, alignment: Alignment.center, decoration: const BoxDecoration(shape: BoxShape.circle, color: C.ink), child: const Ic(Ic.arrowUp, size: 15, color: C.bg, stroke: 2.2)),
        ),
      ]),
    );
  }

  List<Widget> _gift(BuildContext context) {
    final mine = gfor == 'For Me';
    final n = int.parse(amt.replaceAll(RegExp(r'[^0-9]'), ''));
    return [
      Pic(A.giftCard, h: 190, w: double.infinity, r: 16),
      const SizedBox(height: 12),
      Tx('Good at every Prime Concepts Detroit restaurant. Keep it in your Wallet or send it as a gift.', size: 13, c: C.mute, h: 1.45),
      const SizedBox(height: 12),
      _seg(['For Me', 'Send as a Gift'], gfor, (g) => setState(() => gfor = g)),
      const SizedBox(height: 12),
      Row(children: [
        for (final (i, a) in const ['\$50', '\$100', '\$150', '\$250'].indexed) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
            child: Tap(
              onTap: () => setState(() => amt = a),
              label: a,
              child: Container(
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: a == amt ? C.ink : Colors.transparent, borderRadius: BorderRadius.circular(12), border: Border.all(color: a == amt ? C.ink : C.border)),
                child: Tx(a, size: 14, w: w6, c: a == amt ? C.bg : C.ink),
              ),
            ),
          ),
        ],
      ]),
      if (!mine) ...[
        const SizedBox(height: 12),
        Tx('Recipient\'s name', size: 12, c: C.dim),
        const SizedBox(height: 4),
        Field(controller: giftName, hint: 'Full name', h: 44),
        const SizedBox(height: 12),
        Tx('Phone or email', size: 12, c: C.dim),
        const SizedBox(height: 4),
        const Field(hint: 'Where should we send it?', h: 44),
      ],
      const SizedBox(height: 12),
      Panel(
        r: 14,
        pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        child: Column(children: [
          KV('Gift card value', '$amt.00', kColor: C.dim),
          KV('Diamond member 10%', '−\$${(n * 0.1).toStringAsFixed(2)}', kColor: C.dim),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 9),
            child: Row(children: [Expanded(child: Tx('You pay', size: 15, w: w6)), Tx('\$${(n * 0.9).toStringAsFixed(2)}', size: 15, w: w7)]),
          ),
        ]),
      ),
      const SizedBox(height: 12),
      Tx(mine ? 'Lands in your Wallet right away. Your receipt goes to your inbox.' : 'Your recipient gets the full $amt and redeems it in the PCD app. Your receipt goes to your inbox.', size: 12, c: C.dim, h: 1.5),
      const SizedBox(height: 12),
      Pill('${mine ? 'Buy ' : 'Send '}$amt Gift Card', h: 52, size: 13, w: w7, onTap: () {
        final to = mine ? '' : (giftName.text.trim().isEmpty ? 'your recipient' : giftName.text.trim());
        ref.read(pcdProvider.notifier).edit((d) {
          d['giftCards'] = [
            {'amt': amt, 'to': to, 'last4': '${1000 + math.Random().nextInt(9000)}', 'at': DateTime.now().millisecondsSinceEpoch},
            ...((d['giftCards'] as List?) ?? []),
          ];
        });
        setState(() {
          screen = 'gift';
          giftTo = to;
        });
      }),
    ];
  }

  Widget _giftDone(BuildContext context, {Key? key}) {
    final sent = giftTo?.isNotEmpty == true;
    return ListView(key: key, padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 24), children: [
      const SizedBox(height: 24),
      Center(child: Container(width: 64, height: 64, alignment: Alignment.center, decoration: const BoxDecoration(shape: BoxShape.circle, color: C.ink), child: const Ic(Ic.check, size: 28, color: C.bg, stroke: 2.4))),
      const SizedBox(height: 10),
      DotTitle(sent ? 'Gift card sent' : 'Added to your Wallet', size: 26, align: TextAlign.center),
      const SizedBox(height: 10),
      Tx(
          sent
              ? '$amt PCD gift card sent to $giftTo. They\'ll get a link to download the PCD app and redeem the full amount. Your receipt is in your inbox.'
              : 'Your $amt PCD gift card is ready to use at every Prime Concepts Detroit restaurant.',
          size: 14,
          c: C.mute,
          h: 1.5,
          align: TextAlign.center),
      const SizedBox(height: 24),
      Pic(A.giftCard, h: 190, w: double.infinity, r: 16),
      const SizedBox(height: 18),
      if (!sent) ...[Pill('View in Wallet', onTap: () => context.push('/wallet')), const SizedBox(height: 18)],
      Pill('Done', outline: true, onTap: () => setState(() {
            screen = 'menu';
            giftTo = null;
          })),
    ]);
  }

  Widget _orderLines() => Column(children: [
        for (final d in lineDishes)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
            child: Row(children: [
              Pic(d.img, w: 52, h: 52, r: 10),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx(lineName(d), size: 15, w: w6), Tx('Qty ${q(d.id)}', size: 12, c: C.dim)])),
              Tx(money(d.price * q(d.id)), size: 15, w: w6),
            ]),
          ),
      ]);

  List<Widget> _totals() => [
        KV('Subtotal', money(sub), kColor: C.dim),
        KV('Diamond member 10%', '−${money(disc)}', kColor: C.dim),
        if (isDel) KV('DoorDash delivery fee', money(fee), kColor: C.dim),
        KV('Tax', money(tax), kColor: C.dim),
        KV('Tip', money(tipAmt), kColor: C.dim),
        Padding(padding: const EdgeInsets.only(top: 12), child: Row(children: [Expanded(child: Tx('Total', size: 17, w: w7)), Tx(money(total), size: 17, w: w7)])),
      ];

  Widget _checkout(BuildContext context, PcdState s, {Key? key}) {
    final primeRestos = isPrime ? shown.where((d) => q(d.id) > 0).map((d) => d.from).toSet().length : 0;
    Widget optRow(List<String> items, String value, ValueChanged<String> pick) => Row(children: [
          for (final (i, it) in items.indexed) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(child: Chip2(it, on: it == value, h: 42, size: 13, pad: 4, w: w6, onTap: () => pick(it))),
          ],
        ]);
    return ListView(key: key, padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 24), children: [
      Header('Checkout', back: true, onBack: () => setState(() => screen = 'menu'),
          sub: isPrime ? 'Prime Order · $primeRestos ${primeRestos == 1 ? 'restaurant' : 'restaurants'}, one delivery' : '${isDel ? 'Delivery from ' : 'Carry out from '}$spot'),
      const SizedBox(height: 18),
      Panel(
        r: 14,
        pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Tx(isDel ? 'Deliver to' : 'Pick up at', size: 12, c: C.dim),
          const SizedBox(height: 4),
          Tx(isDel ? '[Your address]' : spot, size: 15, w: w6),
          const SizedBox(height: 4),
          Tx(isDel ? '${speed == 'Priority' ? 'Priority · 20–30 min' : speed == 'Schedule' ? 'Scheduled · [Time]' : 'Standard · 30–40 min'} · Delivered by DoorDash drivers' : 'ASAP · ready in about 20 min', size: 12, c: C.mute),
        ]),
      ),
      const SizedBox(height: 18),
      const Kicker('Your Order'),
      _orderLines(),
      if (isDel) ...[
        const SizedBox(height: 18),
        const Kicker('Delivery Options'),
        const SizedBox(height: 8),
        for (final (label, sub2) in const [('Standard', '30–40 min · \$5.99'), ('Priority', '20–30 min · straight to you · +\$2.99'), ('Schedule', 'Pick a time that works')])
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Tap(
              onTap: () => setState(() => speed = label),
              label: label,
              child: Container(
                constraints: const BoxConstraints(minHeight: 56),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(14), border: Border.all(color: speed == label ? C.ink : C.border)),
                child: Row(children: [
                  Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [Tx(label, size: 14, w: w6), Tx(sub2, size: 12, c: C.dim)])),
                  Container(width: 18, height: 18, decoration: BoxDecoration(shape: BoxShape.circle, color: speed == label ? C.ink : Colors.transparent, border: Border.all(color: speed == label ? C.ink : C.border, width: 2))),
                ]),
              ),
            ),
          ),
        const SizedBox(height: 10),
        const Kicker('Drop-off'),
        const SizedBox(height: 8),
        optRow(const ['Hand it to me', 'Leave at door'], drop, (v) => setState(() => drop = v)),
      ],
      const SizedBox(height: 18),
      const Kicker('Tip'),
      const SizedBox(height: 8),
      optRow(const ['None', '15%', '20%', '25%'], tipPick, (v) => setState(() => tip = v)),
      const SizedBox(height: 18),
      const Kicker('Notes'),
      const SizedBox(height: 8),
      Field(hint: isDel ? 'Gate code, leave at door…' : 'Anything the kitchen should know?', h: 46),
      const SizedBox(height: 18),
      ..._totals(),
      const SizedBox(height: 18),
      Container(
        constraints: const BoxConstraints(minHeight: 50),
        decoration: const BoxDecoration(border: Border.symmetric(horizontal: BorderSide(color: C.line))),
        child: Row(children: [Expanded(child: Tx('Visa •••• [0000]', size: 14)), Tx('Change ›', size: 14, c: C.dim)]),
      ),
      const SizedBox(height: 18),
      Pill('Place Order · ${money(total)}', onTap: count == 0 ? null : _placeOrder),
    ]);
  }

  Widget _placed(BuildContext context, bool canCancel, bool windowClosed, String cancelLabel, {Key? key}) {
    final titles = isDel ? ['Order placed', 'Preparing', 'On the Way', 'Delivered'] : ['Order placed', 'Preparing', 'Ready', 'Picked Up'];
    final who = ref.read(pcdProvider).guest ? 'Jordan' : 'Rachel';
    final steps = isDel
        ? [('Order placed', '7:02 PM'), ('Preparing at $spot', '7:05 PM'), ('Picked up by your driver', '[Driver name] · DoorDash'), ('Delivered', 'Estimated 7:40 PM')]
        : [('Order placed', '7:02 PM'), ('Preparing at $spot', '7:05 PM'), ('Ready for pickup', 'Estimated 7:25 PM'), ('Picked up', 'Enjoy, $who')];
    final mapTag = ['Order placed', 'Driver waiting at ${spot.split(' ').first}', '${speed == 'Priority' ? 'Priority · ' : ''}8 min away', 'Delivered · $drop'][lvl];
    return ListView(key: key, padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 24), children: [
      Header(titles[lvl], back: true, onBack: () => setState(() => screen = 'menu'), sub: '$spot · Order #[0000]'),
      const SizedBox(height: 18),
      if (isDel) ...[
        Container(
          height: 210,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(color: const Color(0xFF1E1E1E), borderRadius: BorderRadius.circular(18), border: Border.all(color: C.border)),
          child: Stack(children: [
            Positioned.fill(child: Semantics(label: 'Map showing your driver on the way', child: CustomPaint(painter: _MapPainter(lvl)))),
            Positioned(
              left: 12,
              top: 12,
              child: Container(
                height: 30,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                alignment: Alignment.center,
                decoration: BoxDecoration(color: const Color(0xD9111111), borderRadius: BorderRadius.circular(999)),
                child: Tx(mapTag, size: 12, w: w6),
              ),
            ),
          ]),
        ),
        const SizedBox(height: 18),
        Panel(
          pad: const EdgeInsets.all(12),
          child: Row(children: [
            Container(width: 46, height: 46, alignment: Alignment.center, decoration: const BoxDecoration(shape: BoxShape.circle, color: C.border), child: Tx('DR', size: 14, w: w6)),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx('[Driver name]', size: 15, w: w6), Tx('[Car] · [Plate] · DoorDash', size: 12, c: C.dim)])),
            RoundBtn(icon: Ic.phone, size: 42, border: C.border, label: 'Call driver', onTap: () => toast(context, 'Calling your driver…')),
            const SizedBox(width: 8),
            RoundBtn(icon: Ic.chat, size: 42, border: C.border, label: 'Message driver', onTap: () => toast(context, 'Opening messages…')),
          ]),
        ),
        const SizedBox(height: 18),
      ],
      Stack(children: [
        Positioned.fill(child: ClipRRect(borderRadius: BorderRadius.circular(18), child: const ColoredBox(color: C.black, child: Stripes(alpha: 0.04)))),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(18), border: Border.all(color: C.border)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Tx(lvl == 3 ? 'Completed' : (isDel ? 'Arriving' : 'Ready'), size: 11, w: w7, ls: 2, c: C.dim, upper: true),
            const SizedBox(height: 6),
            Tx(eta, size: 34, w: w7, h: 1.1),
            const SizedBox(height: 12),
            Bar(const [0.15, 0.40, 0.72, 1.0][lvl]),
          ]),
        ),
      ]),
      const SizedBox(height: 18),
      for (final (k, (t, s2)) in steps.indexed)
        Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 12,
              height: 12,
              margin: const EdgeInsets.only(top: 5),
              decoration: BoxDecoration(shape: BoxShape.circle, color: k < lvl ? C.ink : (k == lvl ? C.red : Colors.transparent), border: Border.all(color: k < lvl ? C.ink : (k == lvl ? C.red : C.border), width: 2)),
            ),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx(t, size: 15, w: w6, c: k <= lvl ? C.ink : const Color(0xFF8A8A87)), Tx(s2, size: 12, c: C.dim)])),
          ]),
        ),
      Tap(
        onTap: _advance,
        label: 'Demo: next status',
        child: CustomPaint(
          painter: _DashBorder(),
          child: SizedBox(height: 44, child: Center(child: Tx('Demo: next status ›', size: 12, c: C.dim))),
        ),
      ),
      const SizedBox(height: 18),
      Row(children: [
        Expanded(child: Pill(isDel ? 'Message driver' : 'Call ${spot.split(' ').first}', h: 46, size: 13, ls: 0, outline: true, onTap: () => toast(context, isDel ? 'Opening messages…' : 'Calling ${spot.split(' ').first}…'))),
        const SizedBox(width: 8),
        Expanded(child: Pill('Get help', h: 46, size: 13, ls: 0, outline: true, onTap: () => context.push('/concierge'))),
      ]),
      if (canCancel) ...[const SizedBox(height: 18), Pill(cancelLabel, h: 44, size: 13, ls: 0, outline: true, onTap: _cancelActive)],
      if (windowClosed) ...[const SizedBox(height: 18), Tx('Past the 5-minute window to cancel. Need a change? Tap Get help.', size: 12, c: C.dim, align: TextAlign.center)],
      const SizedBox(height: 18),
      const Kicker('Order Details'),
      _orderLines(),
      KV(isDel ? 'Deliver to' : 'Pick up at', isDel ? '[Your address]' : spot, kColor: C.dim),
      ..._totals(),
    ]);
  }
}

class _DashBorder extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = C.border..style = PaintingStyle.stroke;
    final path = Path()..addRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(999)));
    for (final m in path.computeMetrics()) {
      for (double d = 0; d < m.length; d += 6) {
        canvas.drawPath(m.extractPath(d, d + 3), p);
      }
    }
  }

  @override
  bool shouldRepaint(_DashBorder o) => false;
}

/// The delivery map: streets, a park, the route and the driver dot.
class _MapPainter extends CustomPainter {
  _MapPainter(this.lvl);
  final int lvl;
  static const route = [Offset(60, 40), Offset(140, 40), Offset(140, 150), Offset(205, 150), Offset(285, 185)];
  static const driver = [Offset(60, 40), Offset(60, 40), Offset(170, 150), Offset(285, 185)];

  @override
  void paint(Canvas canvas, Size size) {
    final s = math.max(size.width / 350, size.height / 210);
    canvas.save();
    canvas.translate((size.width - 350 * s) / 2, (size.height - 210 * s) / 2);
    canvas.scale(s);
    final big = Paint()..color = const Color(0xFF2C2C2C)..strokeWidth = 10;
    final small = Paint()..color = const Color(0xFF262626)..strokeWidth = 4;
    for (final y in [40.0, 150.0, 185.0]) {
      canvas.drawLine(Offset(0, y), Offset(350, y), big);
    }
    for (final x in [60.0, 140.0, 285.0]) {
      canvas.drawLine(Offset(x, 0), Offset(x, 210), big);
    }
    for (final y in [95.0, 120.0]) {
      canvas.drawLine(Offset(0, y), Offset(350, y), small);
    }
    for (final x in [100.0, 230.0, 320.0]) {
      canvas.drawLine(Offset(x, 0), Offset(x, 210), small);
    }
    canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(190, 52, 80, 55), const Radius.circular(6)), Paint()..color = const Color(0xFF1A2A1E));
    final path = Path()..moveTo(route.first.dx, route.first.dy);
    for (final p in route.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(path, Paint()..color = const Color(0xFF555555)..style = PaintingStyle.stroke..strokeWidth = 4..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round);
    final done = const [0.0, 0.0, 0.55, 1.0][lvl];
    if (done > 0) {
      final m = path.computeMetrics().first;
      canvas.drawPath(m.extractPath(0, m.length * done), Paint()..color = C.red..style = PaintingStyle.stroke..strokeWidth = 4..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round);
    }
    canvas.drawCircle(const Offset(60, 40), 9, Paint()..color = C.bg);
    canvas.drawCircle(const Offset(60, 40), 9, Paint()..color = C.ink..style = PaintingStyle.stroke..strokeWidth = 2);
    canvas.drawCircle(const Offset(285, 185), 10, Paint()..color = C.ink);
    final d = driver[lvl];
    canvas.drawCircle(d, 13, Paint()..color = C.red);
    canvas.drawCircle(d, 13, Paint()..color = C.white..style = PaintingStyle.stroke..strokeWidth = 3);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MapPainter o) => o.lvl != lvl;
}
