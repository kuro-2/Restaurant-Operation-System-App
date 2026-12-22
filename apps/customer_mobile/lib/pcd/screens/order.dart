// Order: carry out and delivery (and a link to the restaurant's own gift card page). The menu,
// prices and options are the restaurant's own (read from Toast); the bag is priced by the backend
// (offers, points, rewards, tax, tip); payment goes through Toast hosted checkout, and once Toast
// confirms it the order is punched into Toast and the live status follows the kitchen.
//
// The bag lives in bagProvider (one bag per restaurant, saved on the device), so switching tabs,
// signing in or restarting the app never loses it. An order whose payment Toast has not confirmed
// yet is remembered too, so the guest is never asked to pay for the same food twice.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:api_contracts/api_contracts.dart' show BootData, Json, QsrApiException, StoreInfo, asInt, asJson, asJsonList;
import 'package:concierge_engine/concierge_engine.dart' show tokens;
import 'package:design_tokens_kit/design_tokens_kit.dart' show DietMark;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart' show DateFormat;
import 'package:material_ui/material_ui.dart';
import 'package:toast_modifier_engine/toast_modifier_engine.dart' show ModifierEngine, ModifierGroup, Selection;
import 'package:url_launcher/url_launcher.dart';

import '../checkout.dart';
import '../data.dart' show storeDirectoryProvider;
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
        diet = [for (final d in (j['diet'] as List? ?? const [])) '$d'],
        allergens = [for (final a in (j['allergens'] as List? ?? const [])) '$a'],
        soldOut = j['stock_status'] == 'OUT_OF_STOCK',
        availableNow = j['available_now'] != false,
        availableLabel = '${j['available_label'] ?? ''}'.trim(),
        priceIsFrom = j['price_is_from'] == true;
  final Json j;
  final String id, name, img, desc;
  final int price;
  final int? cal;
  final String? groupId;
  final List<String> mods, diet, allergens;
  final bool soldOut;

  /// Served right now (the restaurant's serving hours for this dish, e.g. lunch only).
  final bool availableNow;

  /// "Served 11 AM–3 PM" (empty = whenever the restaurant is open).
  final String availableLabel;

  /// The price is the smallest size: shown as "from $27".
  final bool priceIsFrom;

  String priceText(String Function(num) money) => priceIsFrom ? 'from ${money(price)}' : money(price);

  /// "Lunch Box is served 11 AM–3 PM." (the server says the same if it is ordered outside them).
  String get servedLine {
    final l = availableLabel.trim();
    if (l.isEmpty) return '$name isn\'t served right now.';
    return '$name is ${l[0].toLowerCase()}${l.substring(1)}${l.endsWith('.') ? '' : '.'}';
  }
}

/// The store's checkout state from customer_boot (stores[].state): checkout_mode is OFF,
/// SIMULATED, SANDBOX or PRODUCTION; pay_at_counter is true only when checkout is OFF and the store
/// does pickup.
Json storeCheckoutState(BootData? b, String storeId) {
  if (b == null) return const {};
  final st = asJsonList(b.raw['stores']).where((x) => x['id'] == storeId).firstOrNull;
  return st == null ? const {} : asJson(st['state']);
}

/// Pickup can be paid at the counter, known before the guest tries to pay.
bool payAtCounterUpFront(BootData? b, String storeId) => storeCheckoutState(b, storeId)['pay_at_counter'] == true;

/// What place_order / get_order say about the money (payment_state).
String paymentStateLine(Json o) => switch ('${o['payment_state'] ?? ''}') {
      'PAID' => 'Paid through Toast.',
      'PAY_AT_COUNTER' => 'You pay at the counter when you pick it up.',
      'AWAITING_PAYMENT' => 'Waiting for Toast to confirm your payment.',
      'REFUNDED' => 'Refunded to your card.',
      'NOT_PAID' => 'Not paid. Nothing was charged.',
      'NOTHING_DUE' => 'Nothing to pay on this order.',
      _ => 'Paid through Toast.',
    };

/// The first pickup time a closed restaurant offers ("Tomorrow · 11:00 AM"), or null.
final nextOpenProvider = FutureProvider.autoDispose.family<String?, String>((ref, storeId) async {
  for (var d = 0; d < 3; d++) {
    try {
      final j = await api.pickupSlots(storeId, dayOffset: d);
      final s = asJsonList(j['slots']).where((s) => s['full'] != true).firstOrNull;
      if (s != null) return '${dayName(d)} · ${s['label']}';
    } catch (_) {
      return null;
    }
  }
  return null;
});

/// Today, Tomorrow, then "Fri 26".
String dayName(int d) => switch (d) {
      0 => 'Today',
      1 => 'Tomorrow',
      _ => DateFormat('EEE d').format(DateTime.now().add(Duration(days: d))),
    };

class OrderScreen extends ConsumerStatefulWidget {
  const OrderScreen({super.key, this.start, this.storeId});
  final String? start; // 'track' opens the live status of the latest order
  final String? storeId;
  @override
  ConsumerState<OrderScreen> createState() => _OrderState();
}

class _OrderState extends ConsumerState<OrderScreen> {
  String screen = 'menu';
  String? ai, aiQ, err, promoMsg;
  bool busy = false;

  /// The restaurant told us its online payment (Toast checkout) is off, so pickup orders can be
  /// paid at the counter. Only ever offered when the server says so, and never for delivery:
  /// up front from customer_boot (store state checkout_mode 'OFF' / pay_at_counter), or from a
  /// place_order answer.
  String? counterStore;
  bool get counterOk => !isDel && (counterStore == sid || payAtCounterUpFront(ref.read(bootProvider(sid)).value, sid));

  /// What the server said about a payment that is still being checked (still_open on cancel).
  String? pendingNote;
  final aiIn = TextEditingController(), notes = TextEditingController(), promoIn = TextEditingController();
  final addr = TextEditingController(), city = TextEditingController(text: 'West Bloomfield'), zip = TextEditingController();
  Json? delivery; // {line1, city, state, zip, lat, lng}
  Json? placed; // the order being tracked
  StreamSubscription<Json>? _watch;
  Timer? _tick;
  Future<Json>? _quote;
  String _quoteKey = '';

  BagState get bag => ref.read(bagProvider);
  BagStore get bagN => ref.read(bagProvider.notifier);

  @override
  void initState() {
    super.initState();
    final n = ref.read(bagProvider.notifier);
    n.ready.then((_) {
      if (!mounted) return;
      if (widget.storeId != null) n.setStore(widget.storeId!);
      promoIn.text = ref.read(bagProvider).promo ?? '';
      if (widget.start == 'track') {
        final a = ref.read(liveProvider).activeOrder;
        if (a != null) _track(a);
      }
      _checkPending(reopen: false);
    });
  }

  @override
  void dispose() {
    _watch?.cancel();
    _tick?.cancel();
    for (final c in [aiIn, notes, promoIn, addr, city, zip]) {
      c.dispose();
    }
    super.dispose();
  }

  List<Venue> get orderable => venues().where((v) => v.storeId != null && !v.soon).toList();
  String get sid {
    final id = bag.storeId;
    return orderable.any((v) => v.storeId == id) ? id! : orderable.first.storeId!;
  }

  Venue get venue => orderable.firstWhere((v) => v.storeId == sid, orElse: () => orderable.first);
  String get giftUrl => giftCardUrl() ?? '';
  List<String> get modes {
    final cfg = brandStore.config;
    return [
      if (cfg.feature('pickup')) 'Carry Out',
      if (cfg.feature('delivery')) 'Delivery',
      // Gift cards are sold on the restaurant's own (Toast) gift card page; the app never pretends to sell one.
      if (giftCardUrl() != null) 'Gift Card',
    ];
  }

  String get mode => modes.contains(bag.mode) ? bag.mode : (modes.firstOrNull ?? 'Carry Out');
  bool get isDel => mode == 'Delivery';
  List<BagLine> get lines => bag.lines(sid);
  int get count => bag.count(sid);
  int get sub => bag.subtotal(sid);
  int qtyOf(String itemId) => lines.where((l) => l.itemId == itemId).fold(0, (n, l) => n + l.qty);
  String? get guestToken {
    final l = ref.read(liveProvider);
    return l.signedIn ? null : l.guestToken;
  }

  Duration _anim(int ms) => MediaQuery.disableAnimationsOf(context) ? Duration.zero : Duration(milliseconds: ms);

  void _pickStore(String id) {
    if (id == sid) return;
    final had = count > 0 ? venue.name : null;
    bagN.setStore(id);
    promoIn.clear();
    setState(() {
      err = null;
      delivery = null;
      promoMsg = null;
      _quote = null;
    });
    if (had != null) toast(context, 'Your $had bag is saved for later.');
  }

  // ---------------------------------------------------------------- bag

  void _addLine(_Item it, List<Json> sel, String summary, int unit, {int qty = 1}) {
    bagN.add(sid, BagLine(itemId: it.id, name: it.name, img: it.img, qty: qty, unit: unit, selections: sel, summary: summary));
    setState(() => _quote = null);
  }

  void _setQty(BagLine l, int q) {
    bagN.setQty(sid, l.key, q);
    setState(() => _quote = null);
  }

  /// Adds an item, asking for its options first when it has any.
  Future<void> _add(_Item it, BootData boot) async {
    if (it.soldOut) {
      toast(context, '${it.name} is sold out right now.');
      return;
    }
    // outside its serving hours it can only go on an order for a later time (the server checks it)
    if (!it.availableNow && bag.scheduledFor == null) {
      toast(context, '${it.servedLine} Pick a later time to order it ahead.');
      return;
    }
    final engine = boot.engine;
    if (!it.mods.any((g) => engine.group(g) != null)) {
      _addLine(it, const [], '', it.price);
      return;
    }
    await pcdSheet<void>(
      context,
      (c) => _ItemSheet(
        item: it,
        engine: engine,
        onAdd: (sel, summary, unit) {
          _addLine(it, [for (final s in sel) s.toJson()], summary, unit);
          Navigator.pop(c);
        },
      ),
      root: true,
    );
  }

  // ---------------------------------------------------------------- concierge picks

  /// Picks dishes from this restaurant's real menu for what the guest asked for.
  ({String text, List<_Item> items}) _craving(String query, List<_Item> menu) {
    final avail = menu.where((i) => !i.soldOut && i.availableNow).toList();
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
    final b = bag;
    final cfg = brandStore.config;
    final note = notes.text.trim();
    return {
      'store_id': sid,
      'fulfillment_mode': isDel ? 'DELIVERY' : 'PICKUP',
      'items': [for (final x in b.lines(sid)) x.toPayload()],
      // no tip when the restaurant has tips switched off (the guest never saw a tip choice)
      'tip_percent': cfg.feature('tips') ? (b.tipPct ?? cfg.featureValue<num>('default_tip', 18).toInt()) : 0,
      if (b.promo != null) 'promo_code': b.promo,
      if (b.rewardId != null && l.isMember) 'reward_id': b.rewardId,
      if (b.usePoints && l.isMember) 'redeem_points': l.points,
      if (b.scheduledFor != null) 'scheduled_for': b.scheduledFor,
      if (isDel && delivery != null) 'delivery': {...delivery!, if (note.isNotEmpty) 'notes': note},
      if (!l.signedIn && l.guestToken != null) 'guest_token': l.guestToken,
      if (note.isNotEmpty) 'special_instructions': note,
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

  /// A US mobile number as 10 digits, or null.
  static String? phone10(String raw) {
    var d = raw.replaceAll(RegExp(r'\D'), '');
    if (d.length == 11 && d.startsWith('1')) d = d.substring(1);
    return d.length == 10 ? d : null;
  }

  Future<bool> _ensureGuest() async {
    if (ref.read(liveProvider).canTransact) return true;
    if (!brandStore.config.feature('guest_checkout')) {
      final go = await pcdSheet<bool>(
        context,
        (c) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const DotTitle('Sign in to order', size: 22, h: 1.25),
          const SizedBox(height: 6),
          Tx('Ordering needs a ${brandStore.config.text('membership_name', 'The Cut')} account. Your bag stays right here while you sign in.', size: 13, c: C.dim, h: 1.45),
          const SizedBox(height: 14),
          Pill('Sign in', onTap: () => Navigator.pop(c, true)),
        ]),
        root: true,
      );
      if (go == true && mounted) context.go('/cut');
      return false;
    }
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
          if (e != null) Padding(padding: const EdgeInsets.only(top: 10), child: Semantics(liveRegion: true, child: Tx(e!, size: 13, c: C.red))),
          const SizedBox(height: 14),
          Pill('Continue', onTap: () async {
            final p = phone10(phone.text);
            if (name.text.trim().length < 2 || p == null) {
              set(() => e = 'Enter a name and a 10-digit mobile number.');
              return;
            }
            try {
              await ref.read(liveProvider.notifier).continueAsGuest(name: name.text.trim(), phone: p, email: email.text.trim().isEmpty ? null : email.text.trim());
              if (c.mounted) Navigator.pop(c, true);
            } catch (x) {
              if (c.mounted) set(() => e = QsrApiException.from(x).friendly);
            }
          }),
          const SizedBox(height: 10),
          Pill('Sign in instead', outline: true, onTap: () {
            Navigator.pop(c, false);
            context.go('/cut'); // the bag is saved, so it is here when they come back
          }),
        ]),
      ),
      root: true,
    );
    return ok == true;
  }

  Json? _checkoutOf(Json o) {
    if (o['checkout'] is Map) return asJson(o['checkout']);
    final p = bag.pending;
    if (p != null && p['order_id'] == o['id'] && p['checkout'] is Map) return asJson(p['checkout']);
    return null;
  }

  Future<void> _place(Json q, {bool counter = false}) async {
    if (busy) return; // a double tap places one order
    setState(() {
      busy = true;
      err = null;
    });
    try {
      if (!await _ensureGuest()) return;
      if (!mounted) return;
      final store = sid;
      final title = '${venue.name} · ${count == 1 ? '1 item' : '$count items'}';
      final base = {
        ..._payload(),
        'expected_total_cents': q['total_cents'],
        'payment': counter ? {'method': 'PAY_AT_COUNTER', 'method_label': 'Pay at the counter'} : {'method_label': 'Toast checkout'},
      };
      var o = await api.placeOrder({...base, 'idempotency_key': bag.checkoutKey});
      var checkout = _checkoutOf(o);
      if (checkout == null && o['idempotent_replay'] == true && const {'PENDING_PAYMENT', 'CANCELLED', 'EXPIRED'}.contains(o['status'])) {
        // An earlier try reached the restaurant, but its payment page never reached this phone
        // (or it has timed out). Nobody could pay on it, so start a fresh one.
        bagN.renewKey();
        o = await api.placeOrder({...base, 'idempotency_key': bag.checkoutKey});
        checkout = _checkoutOf(o);
      }
      if (!mounted) return;
      if (o['status'] == 'PENDING_PAYMENT') {
        if (checkout == null) {
          bagN.renewKey();
          throw const QsrApiException('We couldn\'t open the payment page. Nothing was charged. Please try again.');
        }
        bagN.setPending({'order_id': o['id'], 'store_id': store, 'title': title, 'checkout': checkout, 'order': ({...o}..remove('checkout'))});
        final cs = await runToastCheckout(context, checkout, title: title);
        if (!mounted) return; // the saved pending order is checked when the screen opens again
        _settle(o, cs, store);
        return;
      }
      if (const {'CANCELLED', 'REFUNDED'}.contains(o['status'])) {
        bagN.renewKey();
        throw const QsrApiException('That order didn\'t go through. Nothing was charged. Please try again.');
      }
      _done(o, store); // nothing left to pay (points or a reward covered it)
    } catch (e) {
      final x = QsrApiException.from(e);
      if (mounted) {
        setState(() {
          err = x.friendly;
          _quote = null; // a changed price shows the new total
          // the server's word that online payment is off here: pickup can be paid at the counter
          if (x.friendly.toLowerCase().contains('pay at the counter')) counterStore = sid;
          if (x.friendly.toLowerCase().contains('takes payment online')) counterStore = null;
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// Acts on what Toast said about an order's payment.
  void _settle(Json o, Json? cs, String store) {
    switch (payOutcome(cs)) {
      case PayOutcome.paid:
        _done({...o, 'status': 'RECEIVED', ...asJson(cs?['order'])}..remove('checkout'), store);
      case PayOutcome.notPaid:
        bagN.setPending(null);
        bagN.renewKey();
        // a payment that arrived late, or didn't match, is refunded: the server explains it
        final refunded = cs?['late_payment'] != null || cs?['refund'] != null;
        setState(() {
          pendingNote = null;
          err = refunded && '${cs?['message'] ?? ''}'.isNotEmpty
              ? '${cs!['message']} Your bag is still here.'
              : switch (cs?['status']) {
                  'CANCELLED' => 'Payment cancelled. Your bag is still here.',
                  'EXPIRED' => 'The payment page timed out. Nothing was charged. Your bag is still here.',
                  _ => _notSent('${cs?['message'] ?? ''}'),
                };
        });
      case PayOutcome.unsure:
        // Toast hasn't answered yet: keep the same order (and key) and never ask to pay twice.
        setState(() {
          err = null;
          pendingNote = cs?['still_open'] == true && cs?['message'] != null ? '${cs!['message']}' : null;
        });
    }
  }

  static String _notSent(String said) {
    final why = said.trim().isEmpty ? 'The payment didn\'t go through, so the order wasn\'t sent.' : said.trim();
    return why.contains('Nothing was charged') ? why : '$why Nothing was charged.';
  }

  void _done(Json o, String store) {
    pendingNote = null;
    bagN.ordered(store);
    promoIn.clear();
    notes.clear();
    HapticFeedback.mediumImpact();
    unawaited(ref.read(liveProvider.notifier).refresh(quiet: true));
    _track(o);
  }

  /// Checks an order whose payment Toast had not confirmed. With [reopen] the payment sheet comes
  /// back (to finish paying, or to see Toast's answer).
  Future<void> _checkPending({bool reopen = true}) async {
    final p = bag.pending;
    if (p == null || busy) return;
    setState(() {
      busy = true;
      err = null;
    });
    try {
      final checkout = asJson(p['checkout']);
      var cs = await recheckCheckout(checkout);
      if (!mounted) return;
      if (payOutcome(cs) == PayOutcome.unsure && reopen) {
        cs = await runToastCheckout(context, cs, title: '${p['title'] ?? 'Your order'}') ?? cs;
        if (!mounted) return;
      }
      final o = p['order'] is Map ? asJson(p['order']) : <String, dynamic>{'id': p['order_id']};
      _settle(o, cs, '${p['store_id']}');
    } catch (e) {
      if (mounted && reopen) setState(() => err = QsrApiException.from(e).friendly);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void _track(Json o) {
    _watch?.cancel();
    _tick?.cancel();
    final del = o['fulfillment_mode'] == 'DELIVERY';
    bagN.setMode(del ? 'Delivery' : 'Carry Out');
    setState(() {
      placed = o;
      screen = 'placed';
    });
    // keeps "ready in about N min" current
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && screen == 'placed') setState(() {});
    });
    _watch = api.watchOrder(o['id'] as String, guestToken: ref.read(liveProvider).guestTokenFor(o['id'] as String?)).listen((j) {
      if (!mounted) return;
      final before = placed?['status'];
      setState(() => placed = {...?placed, ...j});
      if (before != 'READY' && j['status'] == 'READY') {
        HapticFeedback.heavyImpact();
        toast(context, del ? 'Your order is on the way.' : 'Your order is ready for pickup.');
      }
    }, onError: (_) {});
  }

  void _stopTracking() {
    _watch?.cancel();
    _tick?.cancel();
    setState(() {
      placed = null;
      screen = 'menu';
    });
  }

  int get lvl => switch (placed?['status']) {
        'PREPARING' => 1,
        'READY' => 2,
        'COMPLETED' => 3,
        _ => 0,
      };

  // ---------------------------------------------------------------- order again

  /// Puts a past order back in the bag (at the restaurant it came from), at today's prices.
  Future<void> _reorder(Json o) async {
    if (busy) return;
    setState(() {
      busy = true;
      err = null;
    });
    try {
      final full = await api.order('${o['id']}', guestToken: ref.read(liveProvider).guestTokenFor('${o['id']}'));
      if (!mounted) return;
      final st = asJson(full['store'])['id'] as String?;
      final target = orderable.any((v) => v.storeId == st) ? st! : sid;
      final b = await ref.read(bootProvider(target).future);
      if (!mounted) return;
      final menu = {for (final i in asJsonList(b.raw['items'])) '${i['id']}': _Item(i)};
      final fromOrder = [
        for (final i in asJsonList(full['items']))
          if (i['is_reward'] != true && i['is_promo_free_item'] != true) i,
      ];
      final wanted = fromOrder.isNotEmpty ? fromOrder : asJsonList(o['reorder_items']);
      bagN.setStore(target);
      var added = 0;
      final missing = <String>[];
      for (final ri in wanted) {
        final it = menu['${ri['catalog_item_id']}'];
        final name = '${ri['name'] ?? it?.name ?? 'An item'}';
        // the same rule as adding by hand: a dish outside its serving hours only for a later time
        if (it == null || it.soldOut || (!it.availableNow && bag.scheduledFor == null)) {
          missing.add(name);
          continue;
        }
        final sel = [for (final s in (ri['selections'] as List? ?? const [])) Selection.fromJson(asJson(s))];
        final r = b.engine.evaluate(it.mods, sel);
        if (!r.isValid) {
          missing.add(name);
          continue;
        }
        bagN.add(target, BagLine(itemId: it.id, name: it.name, img: it.img, qty: math.max(1, asInt(ri['quantity'], 1)), unit: it.price + r.totalCents, selections: [for (final s in sel) s.toJson()], summary: r.summary));
        added++;
      }
      if (!mounted) return;
      if (added == 0) {
        toast(context, 'Those dishes aren\'t on the menu right now.');
        return;
      }
      toast(context, missing.isEmpty ? 'Added to your bag.' : 'Added to your bag. ${missing.join(', ')} ${missing.length == 1 ? 'isn\'t' : 'aren\'t'} available right now.');
      setState(() {
        _quote = null;
        screen = 'checkout';
      });
    } catch (e) {
      if (mounted) toast(context, QsrApiException.from(e).friendly);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  static String _when(Object? iso) {
    final t = DateTime.tryParse('${iso ?? ''}')?.toLocal();
    return t == null ? '' : DateFormat('MMM d').format(t);
  }

  Future<void> _history() async {
    final l = ref.read(liveProvider);
    final pick = await pcdSheet<(String, Json)>(
      context,
      (c) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const DotTitle('Your orders', size: 22, h: 1.25),
        const SizedBox(height: 8),
        if (l.orders.isEmpty) Tx('Your orders will show up here.', size: 14, c: C.mute),
        for (final o in l.orders)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Tx('${o['summary'] ?? 'Order #${o['order_number'] ?? ''}'}', size: 14, w: w6, max: 2),
                  Tx([_when(o['placed_at']), cents((o['total_cents'] as num?) ?? 0), _statusText('${o['status']}', o['fulfillment_mode'] == 'DELIVERY')].where((e) => e.isNotEmpty).join(' · '), size: 12, c: C.dim),
                ]),
              ),
              const SizedBox(width: 10),
              if (identical(o, l.activeOrder))
                Pill('Track', h: 44, size: 11, w: w7, ls: 1, expand: false, pad: 14, onTap: () => Navigator.pop(c, ('track', o)))
              else if (asJsonList(o['reorder_items']).isNotEmpty && o['status'] != 'PENDING_PAYMENT')
                Pill('Reorder', h: 44, size: 11, w: w7, ls: 1, expand: false, pad: 14, outline: true, onTap: () => Navigator.pop(c, ('reorder', o))),
            ]),
          ),
      ]),
      root: true,
    );
    if (pick == null || !mounted) return;
    if (pick.$1 == 'track') {
      _track(pick.$2);
    } else {
      await _reorder(pick.$2);
    }
  }

  // ---------------------------------------------------------------- pickup time

  /// Pick ASAP or a later time from the restaurant's open slots.
  Future<void> _pickTime(StoreInfo? store) async {
    final days = math.min(store?.maxScheduleDays ?? 7, 6);
    var day = 0;
    var slots = api.pickupSlots(sid, dayOffset: 0);
    final pick = await pcdSheet<Json>(
      context,
      (c) => StatefulBuilder(
        builder: (c, set) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          DotTitle(isDel ? 'Delivery time' : 'Pickup time', size: 22, h: 1.25),
          const SizedBox(height: 6),
          Tx('Choose a time and we\'ll have it ready.', size: 13, c: C.dim, h: 1.45),
          const SizedBox(height: 14),
          SizedBox(
            height: 44,
            child: ListView(scrollDirection: Axis.horizontal, clipBehavior: Clip.none, children: [
              for (var d = 0; d <= days; d++)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Chip2(dayName(d), on: d == day, h: 44, size: 13, pad: 14, onTap: () => set(() {
                        day = d;
                        slots = api.pickupSlots(sid, dayOffset: d);
                      })),
                ),
            ]),
          ),
          const SizedBox(height: 14),
          FutureBuilder<Json>(
            future: slots,
            builder: (c, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator(strokeWidth: 2, color: C.ink)));
              }
              if (snap.hasError) return Tx(QsrApiException.from(snap.error!).friendly, size: 13, c: C.red);
              final j = snap.data!;
              final list = asJsonList(j['slots']);
              final asap = j['asap'];
              if (list.isEmpty && (day != 0 || asap == null)) return Tx('No times left on this day. Try another day.', size: 14, c: C.mute);
              return Wrap(spacing: 8, runSpacing: 8, children: [
                if (day == 0 && asap != null) Chip2('ASAP · about $asap min', on: bag.scheduledFor == null, h: 44, size: 13, pad: 14, onTap: () => Navigator.pop(c, {'asap': true})),
                for (final s in list)
                  Opacity(
                    opacity: s['full'] == true ? 0.45 : 1,
                    child: Chip2(
                      s['full'] == true ? '${s['label']} · Full' : '${s['label']}',
                      on: bag.scheduledFor == s['starts_at'],
                      h: 44,
                      size: 13,
                      pad: 14,
                      onTap: s['full'] == true ? null : () => Navigator.pop(c, {'at': s['starts_at'], 'label': '${dayName(day)} · ${s['label']}'}),
                    ),
                  ),
              ]);
            },
          ),
        ]),
      ),
      root: true,
    );
    if (pick == null || !mounted) return;
    if (pick['asap'] == true) {
      bagN.setSchedule(null, null);
    } else {
      bagN.setSchedule('${pick['at']}', '${pick['label']}');
    }
    setState(() => _quote = null);
  }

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
      if (!mounted) return;
      setState(() {
        delivery = {
          'line1': addr.text.trim(),
          'city': city.text.trim(),
          'state': 'MI',
          'zip': zip.text.trim(),
          'lat': double.parse('${h['lat']}'),
          'lng': double.parse('${h['lon']}'),
        };
        _quote = null;
      });
    } catch (e) {
      if (mounted) setState(() => err = e is QsrApiException ? e.friendly : 'We couldn\'t look up that address right now.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(pcdProvider);
    final l = ref.watch(liveProvider);
    ref.watch(bagProvider);
    if (orderable.isEmpty) return const ColoredBox(color: C.bg);
    final act = placed == null ? l.activeOrder : null;
    return PopScope(
      canPop: screen == 'menu',
      onPopInvokedWithResult: (did, _) {
        if (did) return;
        if (screen == 'placed') {
          _stopTracking();
        } else {
          setState(() => screen = 'menu');
        }
      },
      child: ColoredBox(
        color: C.bg,
        child: AnimatedSwitcher(
          duration: _anim(220),
          child: switch (screen) {
            'checkout' => _checkout(context, l, key: const ValueKey('co')),
            'placed' => _placed(context, key: const ValueKey('pl')),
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
    final ms = modes;
    final nut = (s.profile['nutrition'] as String?) ?? 'Hide';
    final boot = ref.watch(bootProvider(sid));
    return ListView(
      key: key,
      padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 16),
      children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Header('Order', sub: ms.contains('Gift Card') ? 'Pick up, get it delivered, or send a gift card.' : (ms.contains('Delivery') ? 'Pick up or get it delivered.' : 'Order ahead for pickup.'))),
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
              Pill('Track', h: 44, size: 12, w: w7, ls: 1, onTap: () => _track(act)),
            ]),
          ),
          const SizedBox(height: 12),
        ],
        if (ms.length > 1) ...[_seg(ms, mode, (m) => bagN.setMode(m)), const SizedBox(height: 12)],
        if (mode != 'Gift Card') ...[
          Kicker(isDel ? 'Deliver From' : 'Pick Up From'),
          const SizedBox(height: 8),
          SizedBox(
            height: 44,
            child: ListView(scrollDirection: Axis.horizontal, clipBehavior: Clip.none, children: [
              for (final v in orderable) Padding(padding: const EdgeInsets.only(right: 8), child: Chip2(v.name, on: v.storeId == sid, h: 44, size: 13, pad: 14, onTap: () => _pickStore(v.storeId!))),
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
                  Pill('Try again', h: 44, size: 12, outline: true, onTap: () => ref.invalidate(bootProvider(sid))),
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

  /// Whether the restaurant takes orders now, and when it next does.
  Widget _storePanel(StoreInfo? store, bool open) {
    final b = bag;
    final eta = store?.state.etaMinutes;
    final next = open ? null : ref.watch(nextOpenProvider(sid)).value;
    final line = b.scheduledLabel != null
        ? (isDel ? 'Delivery ${b.scheduledLabel}' : 'Ready ${b.scheduledLabel}')
        : (open ? (eta != null ? 'ASAP · about $eta min' : 'ASAP') : 'Not taking orders right now');
    return Panel(
      r: 14,
      pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Tx(isDel ? 'Delivery from ${venue.name}' : 'Pickup at ${venue.name}', size: 12, c: C.dim),
            Semantics(liveRegion: !open, child: Tx(line, size: 15, w: w6, c: open || b.scheduledLabel != null ? C.ink : C.red)),
            if (!open && b.scheduledLabel == null) ...[
              if ((store?.state.reason ?? '').isNotEmpty && store!.state.reason != 'Closed now.') Tx(store.state.reason!, size: 12, c: C.mute),
              Tx(next != null ? 'Next pickup: $next' : 'Check back soon.', size: 12, c: C.mute),
            ],
            if (store != null) Padding(padding: const EdgeInsets.only(top: 2), child: Tx(store.address, size: 12, c: C.mute)),
          ]),
        ),
        const SizedBox(width: 10),
        Tap(
          onTap: () => _pickTime(store),
          label: b.scheduledLabel != null ? 'Change the time' : 'Order for later',
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
            child: Center(widthFactor: 1, heightFactor: 1, child: Tx(b.scheduledLabel != null ? 'Change' : 'Later', size: 13, w: w6, deco: TextDecoration.underline)),
          ),
        ),
      ]),
    );
  }

  List<Widget> _orderAgain(Live l) {
    final past = [
      for (final o in l.orders)
        if (!const {'PENDING_PAYMENT', 'CANCELLED'}.contains(o['status']) && asJsonList(o['reorder_items']).isNotEmpty) o,
    ];
    if (past.isEmpty) return const [];
    return [
      const SizedBox(height: 12),
      Row(children: [
        const Expanded(child: Kicker('Order Again')),
        Tap(
          onTap: _history,
          label: 'All your orders',
          child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 44), child: Center(widthFactor: 1, heightFactor: 1, child: Tx('All orders', size: 12, c: C.dim, deco: TextDecoration.underline))),
        ),
      ]),
      for (final o in past.take(2))
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Panel(
            r: 14,
            pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Tx('${o['summary'] ?? ''}', size: 14, w: w6, max: 2),
                  Tx([_when(o['placed_at']), cents((o['total_cents'] as num?) ?? 0)].where((e) => e.isNotEmpty).join(' · '), size: 12, c: C.dim),
                ]),
              ),
              const SizedBox(width: 10),
              Pill('Reorder', h: 44, size: 11, w: w7, ls: 1, expand: false, pad: 14, outline: true, onTap: busy ? null : () => _reorder(o)),
            ]),
          ),
        ),
    ];
  }

  List<Widget> _menuBody(BuildContext context, BootData b, Live l, String nut) {
    final items = [for (final i in asJsonList(b.raw['items'])) _Item(i)];
    final groups = asJsonList(b.raw['groups']);
    final store = b.stores.where((x) => x.id == sid).firstOrNull;
    final open = store?.state.accepting ?? true;
    final avoid = {for (final a in (l.profile?['allergens'] as List? ?? const [])) '$a'.toLowerCase()};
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
    final canGo = open || bag.scheduledFor != null;
    return [
      _storePanel(store, open),
      ..._orderAgain(l),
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
                          bagN.setPromo('${o['code']}');
                          setState(() {
                            promoIn.text = '${o['code']}'.toUpperCase();
                            promoMsg = null;
                            _quote = null;
                          });
                          toast(context, '${o['code']} will be checked at checkout.');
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
                Chip2(label, on: ai == k, h: 44, size: 12, pad: 12, w: w4, onTap: () => setState(() {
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
              Pill('Add to Order & Review', h: 44, size: 12, w: w7, ls: 1, onTap: () async {
                for (final it in pickItems) {
                  if (!mounted) return;
                  await _add(it, b);
                }
                if (mounted && lines.isNotEmpty) setState(() => screen = 'checkout');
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
        for (final d in items.where((i) => i.groupId == g['id'])) _menuRow(d, b, nut, avoid),
      ],
      const SizedBox(height: 16),
      Tap(
        onTap: count == 0
            ? null
            : canGo
                ? () => setState(() => screen = 'checkout')
                : () => _pickTime(store),
        label: count == 0 ? 'Add items to start' : (canGo ? 'View order' : 'Pick a time to order ahead'),
        child: AnimatedContainer(
          duration: _anim(180),
          height: 52,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: count > 0 ? C.ink : C.raised, borderRadius: BorderRadius.circular(999)),
          child: Tx(
            count == 0 ? 'Add items to start' : (canGo ? 'View Order · $count ${count == 1 ? 'item' : 'items'} · ${cents(sub)}' : 'Order ahead · pick a time'),
            size: 13,
            w: w7,
            ls: 2,
            upper: true,
            c: count > 0 ? C.bg : C.faint,
          ),
        ),
      ),
    ];
  }

  Widget _menuRow(_Item d, BootData b, String nut, Set<String> avoid) {
    final hits = [for (final a in d.allergens) if (avoid.contains(a.toLowerCase())) a.toLowerCase()];
    Widget badge(String text, {bool alert = false}) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(999), border: Border.all(color: alert ? C.red : C.border)),
          child: Tx(text, size: 11, c: alert ? C.red : C.mute),
        );
    final q = qtyOf(d.id);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 11),
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
      child: Tap(
        onTap: () => _add(d, b),
        label: '${d.soldOut ? '${d.name}, sold out' : (!d.availableNow ? '${d.servedLine} Add for a later time' : 'Add ${d.name}')}${q > 0 ? ', $q in your bag' : ''}',
        child: Opacity(
          opacity: d.availableNow || d.soldOut ? 1 : 0.45,
          child: Row(children: [
          if (d.img.isNotEmpty) ...[Pic(d.img, w: 76, h: 76, r: 12), const SizedBox(width: 12)],
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Tx(d.name, size: 15, w: w6)),
                Tx(d.priceText(cents), size: 15, w: w6),
              ]),
              if (d.desc.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 3), child: Tx(d.desc, size: 12, c: C.dim, h: 1.4, max: 2)),
              if (d.soldOut || d.availableLabel.isNotEmpty || (nut != 'Hide' && d.cal != null) || d.diet.isNotEmpty || hits.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    for (final k in d.diet)
                      if (DietMark.labels.containsKey(k)) DietMark(k, size: 16),
                    if (d.soldOut) badge('Sold out', alert: true),
                    if (!d.soldOut && d.availableLabel.isNotEmpty) badge(d.availableLabel),
                    if (!d.soldOut && nut != 'Hide' && d.cal != null) badge('${d.cal} cal'),
                    if (hits.isNotEmpty) badge('Contains ${hits.join(', ')}', alert: true),
                  ]),
                ),
            ]),
          ),
          const SizedBox(width: 12),
          AnimatedContainer(
            duration: _anim(150),
            width: 44,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(shape: BoxShape.circle, color: q > 0 ? C.ink : Colors.transparent, border: Border.all(color: q > 0 ? C.ink : C.border)),
            child: Tx(q > 0 ? '$q' : '+', size: q > 0 ? 15 : 20, w: w6, c: q > 0 ? C.bg : C.ink),
          ),
        ]),
        ),
      ),
    );
  }

  static String _statusText(String s, bool del) => switch (s) {
        'PENDING_PAYMENT' => 'Waiting for payment',
        'RECEIVED' => 'Order placed',
        'FAILED_POS_HANDOFF' => 'The restaurant is entering your order',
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
                  duration: _anim(160),
                  height: 44,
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
      height: 44,
      padding: const EdgeInsets.fromLTRB(14, 0, 4, 0),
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
          child: Container(width: 36, height: 36, alignment: Alignment.center, decoration: const BoxDecoration(shape: BoxShape.circle, color: C.ink), child: const Ic(Ic.arrowUp, size: 15, color: C.bg, stroke: 2.2)),
        ),
      ]),
    );
  }

  /// Gift cards are bought on the restaurant's own gift card page (Toast's), which takes the
  /// payment and sends the card. The app only links to it.
  List<Widget> _gift(BuildContext context) => [
        Pic(A.giftCard, h: 190, w: double.infinity, r: 16),
        const SizedBox(height: 12),
        Tx('Good at every Prime Concepts Detroit restaurant. Buy one for yourself or send it as a gift.', size: 13, c: C.mute, h: 1.45),
        const SizedBox(height: 12),
        Tx('You\'ll choose the amount and pay on our secure gift card page. Your receipt and the card come by email.', size: 12, c: C.dim, h: 1.5),
        const SizedBox(height: 12),
        Pill('Buy a Gift Card', h: 52, size: 13, w: w7, onTap: () => launchUrl(Uri.parse(giftUrl), mode: LaunchMode.externalApplication)),
      ];

  Widget _orderLines() => Column(children: [
        for (final x in lines)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
            child: Row(children: [
              if (x.img.isNotEmpty) ...[Pic(x.img, w: 52, h: 52, r: 10), const SizedBox(width: 12)],
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Tx(x.name, size: 15, w: w6),
                  if (x.summary.isNotEmpty) Tx(x.summary, size: 12, c: C.dim, max: 2),
                  Row(children: [
                    _step('−', 'One less ${x.name}', () => _setQty(x, x.qty - 1)),
                    Semantics(label: '${x.qty} ${x.name}', child: ExcludeSemantics(child: Tx('${x.qty}', size: 14, w: w6))),
                    _step('+', 'One more ${x.name}', () => _setQty(x, x.qty + 1)),
                  ]),
                ]),
              ),
              Tx(cents(x.total), size: 15, w: w6),
            ]),
          ),
      ]);

  /// A small round − / + with a full 44 × 44 touch area.
  Widget _step(String sign, String label, VoidCallback onTap) => Tap(
        onTap: onTap,
        label: label,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: Container(width: 28, height: 28, alignment: Alignment.center, decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: C.border)), child: Tx(sign, size: 15)),
          ),
        ),
      );

  List<Widget> _totals(Json q) {
    final dc = (q['discount_cents'] as num?) ?? 0;
    final pc = (q['points_discount_cents'] as num?) ?? 0;
    final tip = (q['tip_cents'] as num?) ?? 0;
    return [
      KV('Subtotal', cents((q['subtotal_cents'] as num?) ?? sub), kColor: C.dim),
      if (dc - pc > 0) KV('${q['discount_label'] ?? 'Discount'}', '−${cents(dc - pc)}', kColor: C.dim),
      if (pc > 0) KV('${pts((q['points_redeemed'] as num?) ?? 0)} points', '−${cents(pc)}', kColor: C.dim),
      if (isDel) KV('Delivery', ((q['delivery_fee_cents'] as num?) ?? 0) == 0 ? 'Free' : cents((q['delivery_fee_cents'] as num?) ?? 0), kColor: C.dim),
      KV('Tax', cents((q['tax_cents'] as num?) ?? 0), kColor: C.dim),
      if (tip > 0 || brandStore.config.feature('tips')) KV('Tip', cents(tip), kColor: C.dim),
      Padding(padding: const EdgeInsets.only(top: 12), child: Row(children: [Expanded(child: Tx('Total', size: 17, w: w7)), Tx(cents((q['total_cents'] as num?) ?? 0), size: 17, w: w7)])),
    ];
  }

  void _applyPromo() {
    if (bag.promo == null) {
      final code = promoIn.text.trim();
      if (code.isEmpty) {
        setState(() => promoMsg = 'Enter a code first.');
        return;
      }
      bagN.setPromo(code);
    } else {
      bagN.setPromo(null);
      promoIn.clear();
    }
    setState(() {
      promoMsg = null;
      _quote = null;
    });
  }

  Widget _checkout(BuildContext context, Live l, {Key? key}) {
    final cfg = brandStore.config;
    final b = bag;
    final tips = [for (final t in cfg.featureValue<List>('tip_presets', const [15, 18, 20, 25])) (t as num).toInt()];
    final tipNow = b.tipPct ?? cfg.featureValue<num>('default_tip', 18).toInt();
    final boot = ref.watch(bootProvider(sid)).value;
    final store = boot?.stores.where((x) => x.id == sid).firstOrNull;
    final pending = b.pending != null && b.pending!['store_id'] == sid;
    final freeItems = [
      for (final r in l.rewards)
        if (r['reward_type'] == 'FREE_ITEM' && ((r['points_cost'] as num?) ?? 0) <= l.points) r,
    ];
    if (lines.isEmpty && !pending) {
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
      if (pending) ...[
        Panel(
          pad: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Tx('Checking your payment', size: 11, w: w7, ls: 2, c: C.red, upper: true),
            const SizedBox(height: 4),
            Semantics(
              liveRegion: true,
              child: Tx(pendingNote ?? 'You started paying for this order on Toast. We\'re waiting for Toast to confirm it, so you won\'t be charged twice.', size: 13, c: C.mute, h: 1.45),
            ),
            const SizedBox(height: 10),
            Pill(busy ? 'Checking…' : 'Check payment', h: 44, size: 12, w: w7, ls: 1, onTap: busy ? null : () => _checkPending()),
          ]),
        ),
        const SizedBox(height: 18),
      ],
      if (isDel) ...[
        const Kicker('Deliver To'),
        const SizedBox(height: 8),
        if (delivery != null)
          Panel(
            r: 14,
            pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(children: [
              Expanded(child: Tx('${delivery!['line1']}, ${delivery!['city']} ${delivery!['zip']}', size: 14, w: w6)),
              Tap(
                onTap: () => setState(() {
                  delivery = null;
                  _quote = null;
                }),
                label: 'Change address',
                child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 44, minWidth: 44), child: Center(widthFactor: 1, heightFactor: 1, child: Tx('Change', size: 13, w: w6, deco: TextDecoration.underline))),
              ),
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
          Pill(busy ? 'Checking…' : 'Use this address', h: 44, size: 12, outline: true, onTap: busy ? null : _locate),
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
      Kicker(isDel ? 'Delivery Time' : 'Pickup Time'),
      const SizedBox(height: 8),
      Panel(
        r: 14,
        pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        child: Row(children: [
          Expanded(child: Tx(b.scheduledLabel ?? (store?.state.accepting == false ? 'Pick a time' : 'As soon as possible${store != null ? ' · about ${store.state.etaMinutes} min' : ''}'), size: 14, w: w6)),
          Tap(
            onTap: () => _pickTime(store),
            label: 'Change the time',
            child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 44, minWidth: 44), child: Center(widthFactor: 1, heightFactor: 1, child: Tx('Change', size: 13, w: w6, deco: TextDecoration.underline))),
          ),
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
            Expanded(child: Chip2(t == 0 ? 'None' : '$t%', on: t == tipNow, h: 44, size: 13, pad: 4, w: w6, onTap: () => bagN.setTip(t))),
          ],
        ]),
      ],
      if (l.isMember && cfg.feature('rewards')) ...[
        const SizedBox(height: 18),
        const Kicker('The Cut'),
        const SizedBox(height: 4),
        if (cfg.feature('pay_with_points') && l.points >= l.minRedeem && l.points > 0)
          SwitchRow(
            label: 'Pay with points (${pts(l.points)} = ${cents(l.points * 100 ~/ math.max(1, l.redeemPerDollar))})',
            on: b.usePoints,
            onTap: () => bagN.setUsePoints(!b.usePoints),
          ),
        for (final r in freeItems)
          SwitchRow(
            label: '${r['name']} · ${pts((r['points_cost'] as num?) ?? 0)} pts',
            on: b.rewardId == r['id'],
            onTap: () => bagN.setReward(b.rewardId == r['id'] ? null : r['id'] as String),
          ),
      ],
      const SizedBox(height: 18),
      const Kicker('Promo Code'),
      const SizedBox(height: 8),
      Row(children: [
        Expanded(child: Field(controller: promoIn, hint: 'Code', h: 44, ls: 1)),
        const SizedBox(width: 8),
        Pill(b.promo == null ? 'Apply' : 'Remove', h: 44, size: 12, expand: false, pad: 16, outline: true, onTap: _applyPromo),
      ]),
      if (promoMsg != null) Padding(padding: const EdgeInsets.only(top: 6), child: Semantics(liveRegion: true, child: Tx(promoMsg!, size: 12, c: C.gold))),
      const SizedBox(height: 18),
      const Kicker('Notes'),
      const SizedBox(height: 8),
      Field(controller: notes, hint: isDel ? 'Gate code, leave at door…' : 'Anything the kitchen should know?', h: 46),
      const SizedBox(height: 18),
      if (lines.isNotEmpty)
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
                Pill('Try again', h: 44, size: 12, outline: true, onTap: () => setState(() => _quote = null)),
              ]);
            }
            return _quoteView(snap.data!, l, boot);
          },
        ),
    ]);
  }

  Widget _quoteView(Json q, Live l, BootData? boot) {
    final cfg = brandStore.config;
    final code = bag.promo;
    final applied = code != null && asJsonList(q['applied_offers']).any((a) => '${a['code'] ?? ''}'.toUpperCase() == code);
    var warnings = [for (final e in (q['warnings'] as List? ?? const [])) '$e'];
    if (code != null && !applied) {
      // The code didn't apply: say why next to the field and take it off (so the button says Apply).
      final why = warnings.where((w) => w.toUpperCase().contains(code) || w.contains('code')).firstOrNull ?? 'That code didn\'t work on this order.';
      warnings = warnings.where((w) => w != why).toList();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || bag.promo != code) return;
        bagN.setPromo(null);
        setState(() {
          promoMsg = why;
          _quote = null;
        });
      });
    }
    final errors = [for (final e in (q['errors'] as List? ?? const [])) '$e'];
    final earn = (q['earn_points_estimate'] as num?) ?? 0;
    final pending = bag.pending != null && bag.pending!['store_id'] == sid;
    final blocked = errors.isNotEmpty || (isDel && delivery == null) || pending;
    final th = q['threshold'] is Map ? asJson(q['threshold']) : null;
    final up = q['upsell'] is Map ? asJson(q['upsell']) : null;
    final upItem = up == null || boot == null ? null : [for (final i in asJsonList(boot.raw['items'])) if (i['id'] == up['item_id']) _Item(i)].firstOrNull;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (applied) Padding(padding: const EdgeInsets.only(bottom: 6), child: Tx('$code applied.', size: 12, c: C.soft)),
      if (th != null && (th['remaining_cents'] as num? ?? 0) > 0 && th['reward_name'] != null)
        Padding(padding: const EdgeInsets.only(bottom: 6), child: Tx('Add ${cents(th['remaining_cents'] as num)} more for a free ${th['reward_name']}.', size: 12, c: C.mute)),
      if (th != null && th['unlocked'] == true && th['reward_name'] != null)
        Padding(padding: const EdgeInsets.only(bottom: 6), child: Tx('Free ${th['reward_name']} added.', size: 12, c: C.soft)),
      if (upItem != null && !upItem.soldOut)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Panel(
            r: 14,
            pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(children: [
              Expanded(child: Tx('${up!['message'] ?? 'Add ${upItem.name}?'}', size: 13, c: C.soft, h: 1.4)),
              const SizedBox(width: 10),
              Pill('Add · ${cents(upItem.price)}', h: 44, size: 11, w: w7, ls: 1, expand: false, pad: 14, outline: true, onTap: () => _add(upItem, boot!)),
            ]),
          ),
        ),
      for (final w in warnings) Padding(padding: const EdgeInsets.only(bottom: 6), child: Tx(w, size: 12, c: C.gold)),
      for (final e in errors) Padding(padding: const EdgeInsets.only(bottom: 6), child: Semantics(liveRegion: true, child: Tx(e, size: 13, c: C.red))),
      ..._totals(q),
      if (earn > 0) Padding(padding: const EdgeInsets.only(top: 8), child: Tx(l.isMember ? 'You\'ll earn ${pts(earn)} ${l.pointsLabel} on this order.' : 'Members earn ${pts(earn)} ${l.pointsLabel} on this order.', size: 12, c: C.mute)),
      const SizedBox(height: 14),
      Tx(
        counterOk
            ? 'Online payment isn\'t on at ${venue.name} right now. Your order goes to the kitchen now and you pay at the counter when you pick it up.'
            : cfg.text('checkout_note', 'Payment is handled by Toast. Your order goes to the kitchen once Toast confirms it.'),
        size: 12,
        c: C.dim,
        h: 1.45,
      ),
      if (err != null) Padding(padding: const EdgeInsets.only(top: 12), child: Semantics(liveRegion: true, child: Tx(err!, size: 13, c: C.red, align: TextAlign.center))),
      const SizedBox(height: 14),
      if (counterOk)
        Pill(busy ? 'Working…' : 'Place Order · Pay ${cents((q['total_cents'] as num?) ?? 0)} at the Counter', onTap: busy || blocked ? null : () => _place(q, counter: true))
      else
        Pill(busy ? 'Working…' : 'Pay ${cents((q['total_cents'] as num?) ?? 0)} with Toast', onTap: busy || blocked ? null : () => _place(q)),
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
    final mins = promised == null ? null : (promised.difference(DateTime.now()).inSeconds / 60).ceil();
    final scheduled = o['is_scheduled'] == true;
    final etaLine = cancelled || lvl >= 2 || mins == null || mins <= 0
        ? null
        : (scheduled && mins > 60 ? 'Scheduled for ${hm(promised)}' : '${del ? 'Arriving' : 'Ready'} in about $mins min');
    final items = asJsonList(o['items']);
    final pos = '${o['pos_status']}';
    return ListView(key: key, padding: EdgeInsets.fromLTRB(20, topPad(context), 20, 24), children: [
      Header(cancelled ? 'Cancelled' : titles[lvl], back: true, onBack: _stopTracking, sub: '$where · Order #${o['order_number'] ?? ''}'),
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
            if (etaLine != null) Padding(padding: const EdgeInsets.only(top: 2), child: Semantics(liveRegion: true, child: Tx(etaLine, size: 13, c: C.soft))),
            const SizedBox(height: 12),
            Bar(const [0.15, 0.40, 0.72, 1.0][lvl]),
            const SizedBox(height: 10),
            Tx(
              switch (pos) {
                'ACCEPTED' || 'SENT' => 'Sent to the kitchen through Toast.${o['payment_state'] == 'PAY_AT_COUNTER' ? ' You pay at the counter.' : ''}',
                'QUEUED_OFFLINE' || 'FAILED' => 'The restaurant has your order and is entering it now.',
                _ => o['status'] == 'FAILED_POS_HANDOFF' ? 'The restaurant has your order and is entering it now.' : paymentStateLine(o),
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
          // the order's store phone, else the restaurant directory's; no number, no call button
          child: Builder(builder: (_) {
            final dir = ref.watch(storeDirectoryProvider).value ?? const {};
            final p = '${store['phone'] ?? dir['${store['id'] ?? sid}']?['phone'] ?? ''}'.trim();
            return Pill(
              p.isEmpty ? 'No phone on file' : 'Call ${where.split(' ').first}',
              h: 46,
              size: 13,
              ls: 0,
              outline: true,
              onTap: p.isEmpty ? null : () => launchTel(p),
            );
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

/// Choosing an item's options. Prices and rules come from the Toast modifier engine (the same rules
/// the server prices with), so the "Add" price matches the total at checkout.
class _ItemSheet extends StatefulWidget {
  const _ItemSheet({required this.item, required this.engine, required this.onAdd});
  final _Item item;
  final ModifierEngine engine;
  final void Function(List<Selection> sel, String summary, int unit) onAdd;
  @override
  State<_ItemSheet> createState() => _ItemSheetState();
}

class _ItemSheetState extends State<_ItemSheet> {
  // only the restaurant's own defaults are pre-picked; a required choice (how the steak is
  // cooked) is left for the guest to make
  late List<Selection> sel = _defaults(widget.item.mods, 1);
  String? limit; // "Choose up to 2 sauces."

  ModifierEngine get engine => widget.engine;

  List<Selection> _defaults(List<String> groupIds, int depth) => [
        if (depth <= ModifierEngine.maxDepth)
          for (final gid in groupIds)
            for (final o in (engine.group(gid)?.options ?? const []).where((o) => o.isDefault).take(engine.group(gid)!.max))
              Selection(
                groupId: gid,
                optionId: o.id,
                size: engine.group(gid)!.strategy.usesSize ? o.name : null,
                nested: o.nestedGroupId == null ? const [] : _defaults([o.nestedGroupId!], depth + 1),
              ),
      ];

  /// The first required choice still missing, in plain words.
  String? _missing(List<String> groupIds, List<Selection> cur) {
    for (final gid in groupIds) {
      final g = engine.group(gid);
      if (g == null) continue;
      final mine = cur.where((s) => s.groupId == gid).toList();
      if (mine.length < g.min) {
        return RegExp(r'^(choose|pick|select)', caseSensitive: false).hasMatch(g.name) ? g.name : 'Choose ${g.min == 1 ? 'a' : '${g.min}'} ${g.name.toLowerCase()}';
      }
      for (final s in mine) {
        final o = g.options.where((o) => o.id == s.optionId).firstOrNull;
        if (o?.nestedGroupId != null) {
          final m = _missing([o!.nestedGroupId!], s.nested);
          if (m != null) return m;
        }
      }
    }
    return null;
  }

  int _naive(List<Selection> cur) {
    var t = 0;
    for (final s in cur) {
      final o = engine.group(s.groupId)?.options.where((o) => o.id == s.optionId).firstOrNull;
      t += (o?.priceCents ?? 0) + _naive(s.nested);
    }
    return t;
  }

  List<Selection> _toggle(ModifierGroup g, String optionId, List<Selection> cur) {
    final o = g.options.firstWhere((o) => o.id == optionId);
    final mine = cur.where((s) => s.groupId == g.id).toList();
    if (mine.any((s) => s.optionId == optionId)) return [for (final s in cur) if (!(s.groupId == g.id && s.optionId == optionId)) s];
    final fresh = Selection(
      groupId: g.id,
      optionId: o.id,
      size: g.strategy.usesSize ? o.name : null,
      nested: o.nestedGroupId == null ? const [] : _defaults([o.nestedGroupId!], 2),
    );
    if (g.max == 1) return [for (final s in cur) if (s.groupId != g.id) s, fresh];
    if (mine.length >= g.max) {
      limit = 'Choose up to ${g.max} ${g.name.toLowerCase()}.';
      return cur;
    }
    return [...cur, fresh];
  }

  List<Widget> _group(String gid, List<Selection> cur, void Function(List<Selection>) put, int depth) {
    final g = engine.group(gid);
    if (g == null || depth > ModifierEngine.maxDepth) return const [];
    final perOption = !g.strategy.usesSequence;
    return [
      SizedBox(height: depth == 1 ? 16 : 8),
      Row(children: [
        Expanded(child: Kicker(g.name)),
        Tx('${g.min > 0 ? 'Required' : 'Optional'}${g.max > 1 ? ' · up to ${g.max}' : ''}', size: 11, c: g.min > 0 ? C.red : C.dim),
      ]),
      const SizedBox(height: 6),
      for (final o in g.options) ...[
        Builder(builder: (_) {
          final s = cur.where((s) => s.groupId == g.id && s.optionId == o.id).firstOrNull;
          final on = s != null;
          return Tap(
            onTap: () => setState(() {
              limit = null;
              put(_toggle(g, o.id, cur));
            }),
            label: '${o.name}${on ? ', selected' : ''}',
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
              child: Row(children: [
                Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    shape: g.max == 1 ? BoxShape.circle : BoxShape.rectangle,
                    borderRadius: g.max == 1 ? null : BorderRadius.circular(5),
                    color: on ? C.ink : Colors.transparent,
                    border: Border.all(color: on ? C.ink : C.border, width: 2),
                  ),
                  child: on && g.max != 1 ? Center(child: Tx('✓', size: 12, w: w7, c: C.bg, h: 1)) : null,
                ),
                const SizedBox(width: 12),
                Expanded(child: Tx(o.name, size: 14)),
                if (perOption && o.priceCents != 0) Tx('+${cents(o.priceCents)}', size: 13, c: C.dim),
              ]),
            ),
          );
        }),
        // a chosen option can open its own choices ("Add a side" → "Which side?")
        if (o.nestedGroupId != null)
          for (final s in cur.where((s) => s.groupId == g.id && s.optionId == o.id))
            Padding(
              padding: const EdgeInsets.only(left: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _group(o.nestedGroupId!, s.nested, (n) => put([for (final x in cur) identical(x, s) ? x.copyWith(nested: n) : x]), depth + 1),
              ),
            ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    final r = engine.evaluate(it.mods, sel);
    final missing = _missing(it.mods, sel) ?? (r.isValid ? null : r.error);
    final unit = it.price + (r.isValid ? r.totalCents : _naive(sel));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (it.img.isNotEmpty) ...[Pic(it.img, h: 150, w: double.infinity, r: 16), const SizedBox(height: 14)],
      DotTitle(it.name, size: 22, h: 1.25),
      if (it.desc.isNotEmpty) ...[const SizedBox(height: 6), Tx(it.desc, size: 13, c: C.mute, h: 1.45)],
      if (it.diet.isNotEmpty || it.allergens.isNotEmpty) ...[
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
          for (final k in it.diet)
            if (DietMark.labels.containsKey(k)) ...[DietMark(k, size: 16), Tx(DietMark.labels[k]!, size: 12, c: C.dim)],
          if (it.allergens.isNotEmpty) Tx('Contains: ${it.allergens.join(', ')}', size: 12, c: C.dim),
        ]),
      ],
      for (final gid in it.mods) ..._group(gid, sel, (n) => sel = n, 1),
      const SizedBox(height: 18),
      if (limit != null) Padding(padding: const EdgeInsets.only(bottom: 10), child: Semantics(liveRegion: true, child: Tx(limit!, size: 12, c: C.gold, align: TextAlign.center))),
      if (missing != null) Padding(padding: const EdgeInsets.only(bottom: 10), child: Tx(missing, size: 12, c: C.dim, align: TextAlign.center)),
      Pill('Add · ${cents(unit)}', onTap: missing != null ? null : () => widget.onAdd(sel, r.summary, unit)),
    ]);
  }
}
