// Order: carry out, delivery and gift cards. The menu, prices and options are the restaurant's own
// (read from Toast); the bag is priced by the backend (offers, points, rewards, tax, tip); payment
// goes through Toast hosted checkout, and once Toast confirms it the order is punched into Toast
// and the live status follows the kitchen.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:api_contracts/api_contracts.dart' show BootData, Json, QsrApiException, asJson, asJsonList;
import 'package:concierge_engine/concierge_engine.dart' show tokens;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../checkout.dart';
import '../live.dart';
import '../state.dart';
import '../ui.dart';

String money(num n) => '\$${n.toStringAsFixed(2)}';

/// A menu item, as the app shows it.
class _Item {
  _Item(this.j)
      : id = j['id'] as String,
        name = j['name'] as String,
        price = (j['price_cents'] as num?)?.toInt() ?? 0,
        img = (j['image_url'] as String?) ?? '',
        desc = (j['description'] as String?) ?? '',
        cal = (j['calories'] as num?)?.toInt(),
        groupId = j['group_id'] as String?,
        mods = [for (final m in (j['modifier_group_ids'] as List? ?? const [])) '$m'],
        soldOut = j['stock_status'] == 'OUT_OF_STOCK';
  final Json j;
  final String id, name, img, desc;
  final int price;
  final int? cal;
  final String? groupId;
  final List<String> mods;
  final bool soldOut;
}

/// One line in the bag: an item with its chosen options.
class _Line {
  _Line({required this.item, required this.qty, required this.selections, required this.summary, required this.unit});
  final _Item item;
  int qty;
  final List<Json> selections;
  final String summary;
  final int unit;
  String get key => '${item.id}|${jsonEncode(selections)}';
  Json toPayload() => {'catalog_item_id': item.id, 'quantity': qty, 'selections': selections};
}

class OrderScreen extends ConsumerStatefulWidget {
  const OrderScreen({super.key, this.start, this.storeId});
  final String? start; // 'track' opens the live status of the latest order
  final String? storeId;
  @override
  ConsumerState<OrderScreen> createState() => _OrderState();
}

class _OrderState extends ConsumerState<OrderScreen> {
  String mode = 'Carry Out', screen = 'menu', amt = '\$100', gfor = 'For Me';
  String? storeId, ai, aiQ, giftTo, err, promo;
  final lines = <_Line>[];
  int? tipPct;
  bool usePoints = false, busy = false;
  String? rewardId;
  String checkoutKey = const Uuid().v4();
  final aiIn = TextEditingController(), giftName = TextEditingController(), notes = TextEditingController(), promoIn = TextEditingController();
  final addr = TextEditingController(), city = TextEditingController(text: 'West Bloomfield'), zip = TextEditingController();
  Json? delivery; // {line1, city, state, zip, lat, lng}
  Json? placed; // the order being tracked
  StreamSubscription<Json>? _watch;
  Future<Json>? _quote;
  String _quoteKey = '';

  @override
  void initState() {
    super.initState();
    storeId = widget.storeId;
    if (widget.start == 'track') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final a = ref.read(liveProvider).activeOrder;
        if (a != null) _track(a);
      });
    }
  }

  @override
  void dispose() {
    _watch?.cancel();
    for (final c in [aiIn, giftName, notes, promoIn, addr, city, zip]) {
      c.dispose();
    }
    super.dispose();
  }

  List<Venue> get orderable => venues().where((v) => v.storeId != null && !v.soon).toList();
  Venue get venue => orderable.firstWhere((v) => v.storeId == storeId, orElse: () => orderable.first);
  String get sid => storeId ?? venue.storeId!;
  bool get isDel => mode == 'Delivery';
  int get count => lines.fold(0, (n, l) => n + l.qty);
  int get sub => lines.fold(0, (n, l) => n + l.unit * l.qty);
  int qtyOf(String itemId) => lines.where((l) => l.item.id == itemId).fold(0, (n, l) => n + l.qty);

  void _pickStore(String id) {
    if (id == storeId) return;
    if (lines.isNotEmpty) {
      toast(context, 'Your bag was for ${venue.name}. It\'s been cleared.');
      lines.clear();
    }
    setState(() {
      storeId = id;
      _quote = null;
    });
  }

  // ---------------------------------------------------------------- bag

  void _addLine(_Item it, List<Json> sel, String summary, int unit, {int qty = 1}) {
    final l = _Line(item: it, qty: qty, selections: sel, summary: summary, unit: unit);
    final same = lines.where((x) => x.key == l.key).firstOrNull;
    setState(() {
      if (same != null) {
        same.qty += qty;
      } else {
        lines.add(l);
      }
      _quote = null;
    });
  }

  void _setQty(_Line l, int q) => setState(() {
        if (q <= 0) {
          lines.remove(l);
        } else {
          l.qty = q;
        }
        _quote = null;
      });

  /// Adds an item, asking for its options first when it has any.
  Future<void> _add(_Item it, BootData boot) async {
    if (it.soldOut) {
      toast(context, '${it.name} is sold out right now.');
      return;
    }
    final groups = [
      for (final g in boot.raw['modifier_groups'] as List? ?? const [])
        if (it.mods.contains((g as Map)['id'])) asJson(g),
    ]..sort((a, b) => it.mods.indexOf(a['id'] as String).compareTo(it.mods.indexOf(b['id'] as String)));
    if (groups.isEmpty) {
      _addLine(it, const [], '', it.price);
      return;
    }
    final picked = <String, Set<String>>{
      for (final g in groups) g['id'] as String: {for (final o in (g['options'] as List? ?? const [])) if ((o as Map)['is_default'] == true) o['id'] as String},
    };
    await pcdSheet<void>(
      context,
      (c) => StatefulBuilder(builder: (c, set) {
        int unit = it.price;
        final names = <String>[];
        for (final g in groups) {
          for (final o in (g['options'] as List? ?? const [])) {
            final oj = asJson(o);
            if (picked[g['id']]!.contains(oj['id'])) {
              unit += (oj['price_cents'] as num?)?.toInt() ?? 0;
              names.add(oj['name'] as String);
            }
          }
        }
        String? missing;
        for (final g in groups) {
          final n = picked[g['id']]!.length;
          final mn = (g['min'] as num?)?.toInt() ?? 0;
          if (n < mn) missing ??= RegExp(r'^(choose|pick|select)', caseSensitive: false).hasMatch('${g['name']}') ? '${g['name']}' : 'Choose ${mn == 1 ? 'a' : '$mn'} ${(g['name'] as String).toLowerCase()}';
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (it.img.isNotEmpty) ...[Pic(it.img, h: 150, w: double.infinity, r: 16), const SizedBox(height: 14)],
          DotTitle(it.name, size: 22, h: 1.25),
          if (it.desc.isNotEmpty) ...[const SizedBox(height: 6), Tx(it.desc, size: 13, c: C.mute, h: 1.45)],
          for (final g in groups) ...[
            const SizedBox(height: 16),
            Row(children: [
              Expanded(child: Kicker('${g['name']}')),
              Tx(((g['min'] as num?) ?? 0) > 0 ? 'Required' : 'Optional', size: 11, c: ((g['min'] as num?) ?? 0) > 0 ? C.red : C.dim),
            ]),
            const SizedBox(height: 6),
            for (final o in (g['options'] as List? ?? const []))
              Builder(builder: (_) {
                final oj = asJson(o);
                final on = picked[g['id']]!.contains(oj['id']);
                final mx = (g['max'] as num?)?.toInt() ?? 1;
                final price = (oj['price_cents'] as num?)?.toInt() ?? 0;
                return Tap(
                  onTap: () => set(() {
                    final s = picked[g['id']]!;
                    if (on) {
                      s.remove(oj['id']);
                    } else {
                      if (mx == 1) s.clear();
                      if (mx == 0 || s.length < mx || mx == 1) s.add(oj['id'] as String);
                    }
                  }),
                  label: '${oj['name']}',
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 46),
                    decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
                    child: Row(children: [
                      Container(
                        width: 20,
                        height: 20,
                        decoration: BoxDecoration(
                          shape: mx == 1 ? BoxShape.circle : BoxShape.rectangle,
                          borderRadius: mx == 1 ? null : BorderRadius.circular(5),
                          color: on ? C.ink : Colors.transparent,
                          border: Border.all(color: on ? C.ink : C.border, width: 2),
                        ),
                        child: on && mx != 1 ? Center(child: Tx('✓', size: 12, w: w7, c: C.bg, h: 1)) : null,
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: Tx('${oj['name']}', size: 14)),
                      if (price != 0) Tx('+${cents(price)}', size: 13, c: C.dim),
                    ]),
                  ),
                );
              }),
          ],
          const SizedBox(height: 18),
          if (missing != null) Padding(padding: const EdgeInsets.only(bottom: 10), child: Tx(missing, size: 12, c: C.dim, align: TextAlign.center)),
          Pill('Add · ${cents(unit)}', onTap: missing != null
              ? null
              : () {
                  final sel = [
                    for (final g in groups)
                      for (final o in picked[g['id']]!) {'group_id': g['id'], 'option_id': o},
                  ];
                  _addLine(it, sel, names.join(', '), unit);
                  Navigator.pop(c);
                }),
        ]);
      }),
    );
  }

  // ---------------------------------------------------------------- concierge picks

  /// Picks dishes from this restaurant's real menu for what the guest asked for.
  ({String text, List<_Item> items}) _craving(String query, List<_Item> menu) {
    final avail = menu.where((i) => !i.soldOut).toList();
    if (avail.isEmpty) return (text: 'The menu is still loading.', items: const []);
    final t = query.toLowerCase();
    final m = RegExp(r'for (\d+)').firstMatch(t);
    final q = tokens(query).toSet();
    int score(_Item i) {
      final hay = tokens('${i.name} ${i.desc}').toSet();
      return q.intersection(hay).length * 3 + (hay.any((h) => q.any((w) => w.length > 3 && h.startsWith(w.substring(0, 4)))) ? 1 : 0);
    }

    if (RegExp(r'light|low.?carb|healthy|small|snack|fresh').hasMatch(t)) {
      final light = [...avail.where((i) => i.cal != null)]..sort((a, b) => a.cal!.compareTo(b.cal!));
      final pick = (light.isEmpty ? avail : light).take(2).toList();
      return (text: 'Lighter picks from ${venue.name}: ${pick.map((e) => e.name).join(' and ')}.', items: pick);
    }
    final ranked = [...avail]..sort((a, b) => score(b).compareTo(score(a)));
    final hits = ranked.where((i) => score(i) > 0).take(3).toList();
    final pick = hits.isNotEmpty ? hits : avail.take(2).toList();
    if (m != null) {
      final k = int.parse(m.group(1)!).clamp(1, 20);
      return (
        text: 'For $k, I\'d share ${pick.map((e) => e.name).join(', ')}. I\'ve sized it so everyone gets some.',
        items: [for (var i = 0; i < k; i++) pick[i % pick.length]],
      );
    }
    return (
      text: hits.isNotEmpty
          ? 'From ${venue.name}: ${pick.map((e) => e.name).join(', ')}. Want me to add ${pick.length == 1 ? 'it' : 'them'}?'
          : 'I couldn\'t match that exactly, so here are tonight\'s favorites from ${venue.name}: ${pick.map((e) => e.name).join(' and ')}.',
      items: pick,
    );
  }

  // ---------------------------------------------------------------- quote & place

  Json _payload() {
    final l = ref.read(liveProvider);
    return {
      'store_id': sid,
      'fulfillment_mode': isDel ? 'DELIVERY' : 'PICKUP',
      'items': [for (final x in lines) x.toPayload()],
      'tip_percent': tipPct ?? (brandStore.config.featureValue<num>('default_tip', 18)).toInt(),
      if (promo != null && promo!.isNotEmpty) 'promo_code': promo,
      if (rewardId != null) 'reward_id': rewardId,
      if (usePoints && l.signedIn) 'redeem_points': l.points,
      if (isDel && delivery != null) 'delivery': delivery,
      if (!l.signedIn && l.guestToken != null) 'guest_token': l.guestToken,
      if (notes.text.trim().isNotEmpty) 'special_instructions': notes.text.trim(),
    };
  }

  Future<Json> _quoteNow() {
    final p = _payload();
    final k = jsonEncode(p);
    if (k != _quoteKey || _quote == null) {
      _quoteKey = k;
      _quote = api.quote(p);
    }
    return _quote!;
  }

  Future<bool> _ensureGuest() async {
    if (ref.read(liveProvider).canTransact) return true;
    final name = TextEditingController(), phone = TextEditingController(), email = TextEditingController();
    String? e;
    final ok = await pcdSheet<bool>(
      context,
      (c) => StatefulBuilder(
        builder: (c, set) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const DotTitle('Who\'s it for', size: 22, h: 1.25),
          const SizedBox(height: 6),
          Tx('We text you when it\'s ready. Members can sign in on The Cut to earn points.', size: 13, c: C.dim, h: 1.45),
          const SizedBox(height: 14),
          Field(controller: name, hint: 'Name for the order', h: 48, autofill: const [AutofillHints.name]),
          const SizedBox(height: 10),
          Field(controller: phone, hint: 'Mobile number', h: 48, keyboard: TextInputType.phone, autofill: const [AutofillHints.telephoneNumberNational]),
          const SizedBox(height: 10),
          Field(controller: email, hint: 'Email for the receipt (optional)', h: 48, keyboard: TextInputType.emailAddress, autofill: const [AutofillHints.email]),
          if (e != null) Padding(padding: const EdgeInsets.only(top: 10), child: Tx(e!, size: 13, c: C.red)),
          const SizedBox(height: 14),
          Pill('Continue', onTap: () async {
            if (name.text.trim().length < 2 || phone.text.replaceAll(RegExp(r'\D'), '').length < 10) {
              set(() => e = 'Enter a name and a 10-digit mobile number.');
              return;
            }
            try {
              await ref.read(liveProvider.notifier).continueAsGuest(name: name.text.trim(), phone: phone.text.trim(), email: email.text.trim().isEmpty ? null : email.text.trim());
              if (c.mounted) Navigator.pop(c, true);
            } catch (x) {
              set(() => e = QsrApiException.from(x).friendly);
            }
          }),
          const SizedBox(height: 10),
          Pill('Sign in instead', outline: true, onTap: () {
            Navigator.pop(c, false);
            context.go('/cut');
          }),
        ]),
      ),
    );
    return ok == true;
  }

  Future<void> _place(Json q) async {
    if (!await _ensureGuest()) return;
    setState(() {
      busy = true;
      err = null;
      _quote = null;
    });
    try {
      final payload = {..._payload(), 'idempotency_key': checkoutKey, 'expected_total_cents': q['total_cents'], 'payment': {'method_label': 'Toast checkout'}};
      final o = await api.placeOrder(payload);
      Json? order = o;
      if (o['checkout'] is Map && mounted) {
        final cs = await runToastCheckout(context, asJson(o['checkout']), title: '${venue.name} · ${count == 1 ? '1 item' : '$count items'}');
        if (cs?['status'] != 'PAID') {
          setState(() {
            err = switch (cs?['status']) {
              'CANCELLED' || null => 'Payment cancelled. Your bag is still here.',
              'PENDING' || 'OPEN' || 'CREATED' => 'The payment wasn\'t finished, so the order wasn\'t sent. Your bag is still here.',
              _ => 'The payment didn\'t go through, so the order wasn\'t sent. Nothing was charged.',
            };
            checkoutKey = const Uuid().v4();
          });
          return;
        }
        order = await api.order(o['id'] as String, guestToken: ref.read(liveProvider).signedIn ? null : ref.read(liveProvider).guestToken);
      }
      lines.clear();
      checkoutKey = const Uuid().v4();
      unawaited(ref.read(liveProvider.notifier).refresh(quiet: true));
      _track(order);
    } catch (e) {
      final x = QsrApiException.from(e);
      setState(() => err = x.friendly);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void _track(Json o) {
    _watch?.cancel();
    setState(() {
      placed = o;
      screen = 'placed';
      mode = o['fulfillment_mode'] == 'DELIVERY' ? 'Delivery' : 'Carry Out';
    });
    final l = ref.read(liveProvider);
    _watch = api.watchOrder(o['id'] as String, guestToken: l.signedIn ? null : l.guestToken).listen((j) {
      if (mounted) setState(() => placed = {...?placed, ...j});
    }, onError: (_) {});
  }

  int get lvl => switch (placed?['status']) {
        'PREPARING' => 1,
        'READY' => 2,
        'COMPLETED' => 3,
        _ => 0,
      };

  /// Turns a typed address into a map pin (needed to check the delivery area).
  Future<void> _locate() async {
    final q = '${addr.text.trim()}, ${city.text.trim()}, MI ${zip.text.trim()}';
    if (addr.text.trim().isEmpty) {
      setState(() => err = 'Enter your street address.');
      return;
    }
    setState(() {
      busy = true;
      err = null;
    });
    try {
      final base = brandStore.config.text('geocoder_url', 'https://nominatim.openstreetmap.org/search');
      final r = await http.get(Uri.parse('$base?format=json&limit=1&countrycodes=us&q=${Uri.encodeComponent(q)}')).timeout(const Duration(seconds: 12));
      final hits = jsonDecode(r.body) as List;
      if (hits.isEmpty) throw const QsrApiException('We couldn\'t find that address. Check the street and ZIP.');
      final h = asJson(hits.first);
      setState(() {
        delivery = {
          'line1': addr.text.trim(),
          'city': city.text.trim(),
          'state': 'MI',
          'zip': zip.text.trim(),
          'lat': double.parse('${h['lat']}'),
          'lng': double.parse('${h['lon']}'),
          if (notes.text.trim().isNotEmpty) 'notes': notes.text.trim(),
        };
        _quote = null;
      });
    } catch (e) {
      setState(() => err = e is QsrApiException ? e.friendly : 'We couldn\'t look up that address right now.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(pcdProvider);
    final l = ref.watch(liveProvider);
    if (orderable.isEmpty) return const ColoredBox(color: C.bg);
    final act = placed == null ? l.activeOrder : null;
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
            'checkout' => _checkout(context, l, key: const ValueKey('co')),
            'placed' => _placed(context, key: const ValueKey('pl')),
            'gift' => _giftDone(context, key: const ValueKey('gd')),
            _ => _menu(context, s, l, act, key: const ValueKey('mn')),
          },
        ),
      ),
    );
  }

  Widget _conciergeBtn(BuildContext context) => Tap(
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

  Widget _menu(BuildContext context, PcdState s, Live l, Json? act, {Key? key}) {
    final cfg = brandStore.config;
    final modes = [
      if (cfg.feature('pickup')) 'Carry Out',
      if (cfg.feature('delivery')) 'Delivery',
      if (cfg.feature('gift_cards')) 'Gift Card',
    ];
    if (modes.isNotEmpty && !modes.contains(mode)) mode = modes.first;
    final nut = (s.profile['nutrition'] as String?) ?? 'Hide';
    final boot = ref.watch(bootProvider(sid));
    return ListView(
      key: key,
      padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 16),
      children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Expanded(child: Header('Order', sub: 'Pick up, get it delivered, or send a gift card.')),
          if (cfg.feature('concierge')) _conciergeBtn(context),
        ]),
        const SizedBox(height: 12),
        if (act != null) ...[
          Panel(
            pad: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Tx('Your Order', size: 11, w: w7, ls: 2, c: C.red, upper: true),
              Tx('${asJson(act['store'])['name'] ?? act['store_name'] ?? 'Your order'}', size: 15, w: w6),
              Tx('Order #${act['order_number'] ?? ''} · ${_statusText('${act['status']}', act['fulfillment_mode'] == 'DELIVERY')}', size: 12, c: C.dim),
              const SizedBox(height: 10),
              Pill('Track', h: 40, size: 12, w: w7, ls: 1, onTap: () => _track(act)),
            ]),
          ),
          const SizedBox(height: 12),
        ],
        if (modes.length > 1) ...[_seg(modes, mode, (m) => setState(() => mode = m)), const SizedBox(height: 12)],
        if (mode != 'Gift Card') ...[
          Kicker(isDel ? 'Deliver From' : 'Pick Up From'),
          const SizedBox(height: 8),
          SizedBox(
            height: 38,
            child: ListView(scrollDirection: Axis.horizontal, clipBehavior: Clip.none, children: [
              for (final v in orderable) Padding(padding: const EdgeInsets.only(right: 8), child: Chip2(v.name, on: v.storeId == sid, h: 38, size: 13, pad: 14, onTap: () => _pickStore(v.storeId!))),
            ]),
          ),
          const SizedBox(height: 12),
          ...boot.when(
            loading: () => [const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator(strokeWidth: 2, color: C.ink)))],
            error: (e, _) => [
              Panel(
                pad: const EdgeInsets.all(16),
                child: Column(children: [
                  Tx('The menu didn\'t load. ${QsrApiException.from(e).friendly}', size: 13, c: C.mute, align: TextAlign.center),
                  const SizedBox(height: 10),
                  Pill('Try again', h: 40, size: 12, outline: true, onTap: () => ref.invalidate(bootProvider(sid))),
                ]),
              ),
            ],
            data: (b) => _menuBody(context, b, l, nut),
          ),
        ] else
          ..._gift(context),
      ],
    );
  }

  List<Widget> _menuBody(BuildContext context, BootData b, Live l, String nut) {
    final items = [for (final i in asJsonList(b.raw['items'])) _Item(i)];
    final groups = asJsonList(b.raw['groups']);
    final store = b.stores.where((x) => x.id == sid).firstOrNull;
    final open = store?.state.accepting ?? true;
    final eta = store?.state.etaMinutes;
    final custom = aiQ == null ? null : _craving(aiQ!, items);
    final usual = _craving('favorite signature', items);
    final reply = custom?.text ??
        switch (ai) {
          'usual' => 'Tonight\'s picks from ${venue.name}: ${usual.items.map((e) => e.name).join(' and ')}.',
          'carb' => _craving('light', items).text,
          'four' => _craving('dinner for 4', items).text,
          'allergy' => 'Tell me what to avoid and I\'ll flag it for the kitchen. You can also add it in Notes at checkout.',
          _ => 'Hi ${l.first.isEmpty ? 'there' : l.first}. Want the chef\'s picks, or should I build something for you?',
        };
    final pickItems = custom?.items ?? switch (ai) { 'usual' => usual.items, 'carb' => _craving('light', items).items, 'four' => _craving('dinner for 4', items).items, _ => const <_Item>[] };
    final offers = [
      for (final o in asJsonList(b.raw['offers']))
        if (o['source'] != 'TOAST') o,
    ];
    return [
      Panel(
        r: 14,
        pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Tx(isDel ? 'Delivery from ${venue.name}' : 'Pickup at ${venue.name}', size: 12, c: C.dim),
              Tx(open ? (eta != null ? 'ASAP · about $eta min' : 'ASAP') : 'Not taking orders right now', size: 15, w: w6, c: open ? C.ink : C.red),
              if (store != null) Padding(padding: const EdgeInsets.only(top: 2), child: Tx(store.address, size: 12, c: C.mute)),
            ]),
          ),
        ]),
      ),
      if (offers.isNotEmpty && brandStore.config.feature('offers')) ...[
        const SizedBox(height: 12),
        SizedBox(
          height: 92,
          child: ListView(scrollDirection: Axis.horizontal, clipBehavior: Clip.none, children: [
            for (final o in offers)
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: Tap(
                  onTap: o['code'] == null
                      ? null
                      : () {
                          promo = '${o['code']}';
                          promoIn.text = promo!;
                          toast(context, '${o['code']} will be applied at checkout.');
                        },
                  label: '${o['title']}',
                  child: Container(
                    width: 250,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(14), border: Border.all(color: C.border)),
                    child: Row(children: [
                      if ((o['image_url'] as String?)?.startsWith('https://') == true) ...[Pic(o['image_url'] as String, w: 60, h: 60, r: 10), const SizedBox(width: 10)],
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                          if (o['badge'] != null) Tx('${o['badge']}', size: 10, w: w7, ls: 1.5, upper: true, c: C.red),
                          Tx('${o['title']}', size: 14, w: w6, max: 1),
                          Tx('${o['subtitle'] ?? ''}', size: 12, c: C.dim, max: 2),
                        ]),
                      ),
                    ]),
                  ),
                ),
              ),
          ]),
        ),
      ],
      const SizedBox(height: 12),
      if (brandStore.config.feature('concierge'))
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
              for (final (k, label) in const [('usual', 'Chef\'s picks'), ('carb', 'Lighter picks'), ('four', 'Dinner for 4'), ('allergy', 'Note an allergy')])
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
            Align(alignment: Alignment.centerLeft, child: _bubble(reply)),
            if (pickItems.isNotEmpty) ...[
              const SizedBox(height: 10),
              Pill('Add to Order & Review', h: 42, size: 12, w: w7, ls: 1, onTap: () async {
                for (final it in pickItems) {
                  if (it.mods.isEmpty) {
                    _addLine(it, const [], '', it.price);
                  } else {
                    await _add(it, b);
                  }
                }
                if (lines.isNotEmpty) setState(() => screen = 'checkout');
              }),
            ],
            const SizedBox(height: 10),
            _askField(),
          ]),
        ),
      const SizedBox(height: 12),
      Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(child: Kicker('${venue.name} Menu')),
        if (nut != 'Hide') Tx('Calories per serving', size: 11, c: const Color(0xFF8A8A87)),
      ]),
      for (final g in groups) ...[
        if (items.any((i) => i.groupId == g['id'])) ...[
          const SizedBox(height: 14),
          Tx('${g['name']}', size: 17, w: w7),
        ],
        for (final d in items.where((i) => i.groupId == g['id']))
          Container(
            padding: const EdgeInsets.symmetric(vertical: 11),
            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
            child: Tap(
              onTap: () => _add(d, b),
              label: 'Add ${d.name}',
              child: Row(children: [
                if (d.img.isNotEmpty) Pic(d.img, w: 76, h: 76, r: 12) else const SizedBox(width: 0),
                if (d.img.isNotEmpty) const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(child: Tx(d.name, size: 15, w: w6)),
                      Tx(cents(d.price), size: 15, w: w6),
                    ]),
                    if (d.desc.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 3), child: Tx(d.desc, size: 12, c: C.dim, h: 1.4, max: 2)),
                    if (d.soldOut || (nut != 'Hide' && d.cal != null))
                      Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                          decoration: BoxDecoration(borderRadius: BorderRadius.circular(999), border: Border.all(color: d.soldOut ? C.red : C.border)),
                          child: Tx(d.soldOut ? 'Sold out' : '${d.cal} cal', size: 11, c: d.soldOut ? C.red : C.mute),
                        ),
                      ),
                  ]),
                ),
                const SizedBox(width: 12),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: qtyOf(d.id) > 0 ? C.ink : Colors.transparent, border: Border.all(color: qtyOf(d.id) > 0 ? C.ink : C.border)),
                  child: Tx(qtyOf(d.id) > 0 ? '${qtyOf(d.id)}' : '+', size: qtyOf(d.id) > 0 ? 15 : 20, w: w6, c: qtyOf(d.id) > 0 ? C.bg : C.ink),
                ),
              ]),
            ),
          ),
      ],
      const SizedBox(height: 16),
      Tap(
        onTap: count == 0 ? null : () => setState(() => screen = 'checkout'),
        label: 'View order',
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          height: 52,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: count > 0 ? C.ink : C.raised, borderRadius: BorderRadius.circular(999)),
          child: Tx(count > 0 ? 'View Order · $count ${count == 1 ? 'item' : 'items'} · ${cents(sub)}' : 'Add items to start', size: 13, w: w7, ls: 2, upper: true, c: count > 0 ? C.bg : C.faint),
        ),
      ),
    ];
  }

  static String _statusText(String s, bool del) => switch (s) {
        'PENDING_PAYMENT' => 'Waiting for payment',
        'RECEIVED' || 'FAILED_POS_HANDOFF' => 'Order placed',
        'PREPARING' => 'Preparing',
        'READY' => del ? 'On the way' : 'Ready for pickup',
        'COMPLETED' => del ? 'Delivered' : 'Picked up',
        'CANCELLED' => 'Cancelled',
        'REFUNDED' => 'Refunded',
        _ => s,
      };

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
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 9),
            child: Row(children: [Expanded(child: Tx('You pay', size: 15, w: w6)), Tx('$amt.00', size: 15, w: w7)]),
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
        for (final x in lines)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
            child: Row(children: [
              if (x.item.img.isNotEmpty) ...[Pic(x.item.img, w: 52, h: 52, r: 10), const SizedBox(width: 12)],
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Tx(x.item.name, size: 15, w: w6),
                  if (x.summary.isNotEmpty) Tx(x.summary, size: 12, c: C.dim, max: 2),
                  const SizedBox(height: 4),
                  Row(children: [
                    Tap(onTap: () => _setQty(x, x.qty - 1), label: 'One less', child: Container(width: 28, height: 28, alignment: Alignment.center, decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: C.border)), child: Tx('−', size: 15))),
                    Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: Tx('${x.qty}', size: 14, w: w6)),
                    Tap(onTap: () => _setQty(x, x.qty + 1), label: 'One more', child: Container(width: 28, height: 28, alignment: Alignment.center, decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: C.border)), child: Tx('+', size: 15))),
                  ]),
                ]),
              ),
              Tx(cents(x.unit * x.qty), size: 15, w: w6),
            ]),
          ),
      ]);

  List<Widget> _totals(Json q) {
    final dc = (q['discount_cents'] as num?) ?? 0;
    final pc = (q['points_discount_cents'] as num?) ?? 0;
    return [
      KV('Subtotal', cents((q['subtotal_cents'] as num?) ?? sub), kColor: C.dim),
      if (dc > 0) KV('${q['discount_label'] ?? 'Discount'}', '−${cents(dc - pc)}', kColor: C.dim),
      if (pc > 0) KV('${pts((q['points_redeemed'] as num?) ?? 0)} points', '−${cents(pc)}', kColor: C.dim),
      if (isDel) KV('Delivery', ((q['delivery_fee_cents'] as num?) ?? 0) == 0 ? 'Free' : cents((q['delivery_fee_cents'] as num?) ?? 0), kColor: C.dim),
      KV('Tax', cents((q['tax_cents'] as num?) ?? 0), kColor: C.dim),
      KV('Tip', cents((q['tip_cents'] as num?) ?? 0), kColor: C.dim),
      Padding(padding: const EdgeInsets.only(top: 12), child: Row(children: [Expanded(child: Tx('Total', size: 17, w: w7)), Tx(cents((q['total_cents'] as num?) ?? 0), size: 17, w: w7)])),
    ];
  }

  Widget _checkout(BuildContext context, Live l, {Key? key}) {
    final cfg = brandStore.config;
    final tips = [for (final t in cfg.featureValue<List>('tip_presets', const [15, 18, 20, 25])) (t as num).toInt()];
    final tipNow = tipPct ?? cfg.featureValue<num>('default_tip', 18).toInt();
    final freeItems = [
      for (final r in l.rewards)
        if (r['reward_type'] == 'FREE_ITEM' && ((r['points_cost'] as num?) ?? 0) <= l.points) r,
    ];
    if (lines.isEmpty) {
      return ListView(key: key, padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 24), children: [
        Header('Checkout', back: true, onBack: () => setState(() => screen = 'menu')),
        const SizedBox(height: 40),
        Tx('Your bag is empty.', size: 15, c: C.mute, align: TextAlign.center),
        const SizedBox(height: 18),
        Pill('Back to the menu', onTap: () => setState(() => screen = 'menu')),
      ]);
    }
    return ListView(key: key, padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 24), children: [
      Header('Checkout', back: true, onBack: () => setState(() => screen = 'menu'), sub: '${isDel ? 'Delivery from ' : 'Carry out from '}${venue.name}'),
      const SizedBox(height: 18),
      if (isDel) ...[
        const Kicker('Deliver To'),
        const SizedBox(height: 8),
        if (delivery != null)
          Panel(
            r: 14,
            pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(children: [
              Expanded(child: Tx('${delivery!['line1']}, ${delivery!['city']} ${delivery!['zip']}', size: 14, w: w6)),
              Tap(onTap: () => setState(() => delivery = null), child: Tx('Change', size: 13, w: w6, deco: TextDecoration.underline)),
            ]),
          )
        else ...[
          Field(controller: addr, hint: 'Street address', h: 46, autofill: const [AutofillHints.streetAddressLine1]),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(flex: 3, child: Field(controller: city, hint: 'City', h: 46, autofill: const [AutofillHints.addressCity])),
            const SizedBox(width: 8),
            Expanded(flex: 2, child: Field(controller: zip, hint: 'ZIP', h: 46, keyboard: TextInputType.number, autofill: const [AutofillHints.postalCode])),
          ]),
          const SizedBox(height: 8),
          Pill(busy ? 'Checking…' : 'Use this address', h: 42, size: 12, outline: true, onTap: busy ? null : _locate),
        ],
      ] else
        Panel(
          r: 14,
          pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Tx('Pick up at', size: 12, c: C.dim),
            const SizedBox(height: 4),
            Tx(venue.name, size: 15, w: w6),
          ]),
        ),
      const SizedBox(height: 18),
      const Kicker('Your Order'),
      _orderLines(),
      if (cfg.feature('tips')) ...[
        const SizedBox(height: 18),
        const Kicker('Tip'),
        const SizedBox(height: 8),
        Row(children: [
          for (final (i, t) in [0, ...tips].indexed) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(child: Chip2(t == 0 ? 'None' : '$t%', on: t == tipNow, h: 42, size: 13, pad: 4, w: w6, onTap: () => setState(() => tipPct = t))),
          ],
        ]),
      ],
      if (l.signedIn && cfg.feature('rewards')) ...[
        const SizedBox(height: 18),
        const Kicker('The Cut'),
        const SizedBox(height: 4),
        if (cfg.feature('pay_with_points') && l.points >= l.minRedeem && l.points > 0)
          SwitchRow(
            label: 'Pay with points (${pts(l.points)} = ${cents(l.points * 100 ~/ math.max(1, l.redeemPerDollar))})',
            on: usePoints,
            onTap: () => setState(() {
              usePoints = !usePoints;
              _quote = null;
            }),
          ),
        for (final r in freeItems)
          SwitchRow(
            label: '${r['name']} · ${pts((r['points_cost'] as num?) ?? 0)} pts',
            on: rewardId == r['id'],
            onTap: () => setState(() {
              rewardId = rewardId == r['id'] ? null : r['id'] as String;
              _quote = null;
            }),
          ),
      ],
      const SizedBox(height: 18),
      const Kicker('Promo Code'),
      const SizedBox(height: 8),
      Row(children: [
        Expanded(child: Field(controller: promoIn, hint: 'Code', h: 44, ls: 1)),
        const SizedBox(width: 8),
        Pill(promo == null ? 'Apply' : 'Remove', h: 44, size: 12, expand: false, pad: 16, outline: true, onTap: () => setState(() {
              promo = promo == null ? promoIn.text.trim().toUpperCase() : null;
              if (promo == null) promoIn.clear();
              _quote = null;
            })),
      ]),
      const SizedBox(height: 18),
      const Kicker('Notes'),
      const SizedBox(height: 8),
      Field(controller: notes, hint: isDel ? 'Gate code, leave at door…' : 'Anything the kitchen should know?', h: 46),
      const SizedBox(height: 18),
      FutureBuilder<Json>(
        future: _quoteNow(),
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator(strokeWidth: 2, color: C.ink)));
          }
          if (snap.hasError) {
            return Column(children: [
              Tx(QsrApiException.from(snap.error!).friendly, size: 13, c: C.red, align: TextAlign.center),
              const SizedBox(height: 10),
              Pill('Try again', h: 42, size: 12, outline: true, onTap: () => setState(() => _quote = null)),
            ]);
          }
          final q = snap.data!;
          final errors = [for (final e in (q['errors'] as List? ?? const [])) '$e'];
          final warnings = [for (final e in (q['warnings'] as List? ?? const [])) '$e'];
          final earn = (q['earn_points_estimate'] as num?) ?? 0;
          final blocked = errors.isNotEmpty || (isDel && delivery == null);
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final w in warnings) Padding(padding: const EdgeInsets.only(bottom: 6), child: Tx(w, size: 12, c: C.gold)),
            for (final e in errors) Padding(padding: const EdgeInsets.only(bottom: 6), child: Tx(e, size: 13, c: C.red)),
            ..._totals(q),
            if (earn > 0) Padding(padding: const EdgeInsets.only(top: 8), child: Tx(l.signedIn ? 'You\'ll earn ${pts(earn)} ${l.pointsLabel} on this order.' : 'Members earn ${pts(earn)} ${l.pointsLabel} on this order.', size: 12, c: C.mute)),
            const SizedBox(height: 14),
            Tx(cfg.text('checkout_note', 'Payment is handled by Toast. Your order goes to the kitchen once Toast confirms it.'), size: 12, c: C.dim, h: 1.45),
            if (err != null) Padding(padding: const EdgeInsets.only(top: 12), child: Semantics(liveRegion: true, child: Tx(err!, size: 13, c: C.red, align: TextAlign.center))),
            const SizedBox(height: 14),
            Pill(busy ? 'Working…' : 'Pay ${cents((q['total_cents'] as num?) ?? 0)} with Toast', onTap: busy || blocked ? null : () => _place(q)),
          ]);
        },
      ),
    ]);
  }

  Widget _placed(BuildContext context, {Key? key}) {
    final o = placed ?? const {};
    final del = o['fulfillment_mode'] == 'DELIVERY';
    final store = asJson(o['store']);
    final where = '${store['name'] ?? venue.name}';
    final titles = del ? ['Order placed', 'Preparing', 'On the Way', 'Delivered'] : ['Order placed', 'Preparing', 'Ready', 'Picked Up'];
    final cancelled = const {'CANCELLED', 'REFUNDED'}.contains(o['status']);
    final promised = DateTime.tryParse('${o['promised_at']}')?.toLocal();
    String hm(DateTime? t) => t == null ? '' : '${t.hour % 12 == 0 ? 12 : t.hour % 12}:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
    final events = asJsonList(o['events']);
    DateTime? at(String to) => DateTime.tryParse('${events.where((e) => e['to'] == to).firstOrNull?['at']}')?.toLocal();
    final steps = [
      ('Order placed', hm(DateTime.tryParse('${o['placed_at']}')?.toLocal())),
      ('Preparing at $where', hm(at('PREPARING'))),
      (del ? 'On the way' : 'Ready for pickup', at('READY') != null ? hm(at('READY')) : 'Estimated ${hm(promised)}'),
      (del ? 'Delivered' : 'Picked up', hm(at('COMPLETED'))),
    ];
    final items = asJsonList(o['items']);
    final pos = '${o['pos_status']}';
    return ListView(key: key, padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 24), children: [
      Header(cancelled ? 'Cancelled' : titles[lvl], back: true, onBack: () => setState(() => screen = 'menu'), sub: '$where · Order #${o['order_number'] ?? ''}'),
      const SizedBox(height: 18),
      Stack(children: [
        Positioned.fill(child: ClipRRect(borderRadius: BorderRadius.circular(18), child: const ColoredBox(color: C.black, child: Stripes(alpha: 0.04)))),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(18), border: Border.all(color: C.border)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Tx(lvl == 3 ? 'Completed' : (del ? 'Arriving' : 'Ready'), size: 11, w: w7, ls: 2, c: C.dim, upper: true),
            const SizedBox(height: 6),
            Tx(lvl == 3 ? 'Enjoy' : (promised == null ? 'Soon' : hm(promised)), size: 34, w: w7, h: 1.1),
            const SizedBox(height: 12),
            Bar(const [0.15, 0.40, 0.72, 1.0][lvl]),
            const SizedBox(height: 10),
            Tx(
              switch (pos) {
                'ACCEPTED' || 'SENT' => 'Sent to the kitchen through Toast.',
                'QUEUED_OFFLINE' || 'FAILED' => 'The restaurant has your order and is entering it now.',
                _ => 'Paid through Toast.',
              },
              size: 12,
              c: C.dim,
            ),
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
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx(t, size: 15, w: w6, c: k <= lvl ? C.ink : C.faint), if (s2.isNotEmpty) Tx(s2, size: 12, c: C.dim)])),
          ]),
        ),
      Row(children: [
        Expanded(
          child: Pill('Call ${where.split(' ').first}', h: 46, size: 13, ls: 0, outline: true, onTap: () {
            final p = store['phone'] as String?;
            if (p != null) {
              launchTel(p);
            } else {
              toast(context, 'Calling $where…');
            }
          }),
        ),
        const SizedBox(width: 8),
        Expanded(child: Pill('Get help', h: 46, size: 13, ls: 0, outline: true, onTap: () => context.push('/concierge?q=${Uri.encodeComponent('I need help with my order')}'))),
      ]),
      const SizedBox(height: 18),
      const Kicker('Order Details'),
      for (final it in items)
        Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
          child: Row(children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx('${it['quantity']} × ${it['name']}', size: 14, w: w6), if ('${it['summary'] ?? ''}'.isNotEmpty) Tx('${it['summary']}', size: 12, c: C.dim)])),
            Tx(cents((it['line_total_cents'] as num?) ?? 0), size: 14, w: w6),
          ]),
        ),
      const SizedBox(height: 8),
      KV('Total', cents((o['total_cents'] as num?) ?? 0), kColor: C.dim),
      if (((o['loyalty_points_earned'] as num?) ?? 0) > 0) KV('Points earned', '+${pts((o['loyalty_points_earned'] as num?) ?? 0)}', kColor: C.dim, last: true),
    ]);
  }

}

