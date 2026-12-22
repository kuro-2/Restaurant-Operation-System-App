// App state for the PCD app. It mirrors the design prototype: one "demo" record that every
// screen reads and writes (bookings, RSVP, orders, dining, profile, family, credits), saved on
// the device, plus who is signed in (a member of The Cut). Guests without an account have a
// guest session in LiveStore instead (lib/pcd/live.dart).
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

enum Who { out, member, guest }

class PcdState {
  const PcdState({required this.who, required this.demo, this.stay = false, this.splashSeen = false, this.notifSeen = false});
  final Who who;
  final Map<String, dynamic> demo;
  final bool stay, splashSeen, notifSeen;

  bool get authed => who == Who.member;
  bool get guest => who == Who.guest;

  List<Map<String, dynamic>> list(String k) => ((demo[k] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  Map<String, dynamic>? obj(String k) => demo[k] == null ? null : Map<String, dynamic>.from(demo[k] as Map);
  Map<String, dynamic> get profile => obj('profile') ?? {};
  List<Map<String, dynamic>> get bookings => list('bookings');
  List<Map<String, dynamic>> get orders => list('orders');
  List<Map<String, dynamic>> get family => list('family');
  List<Map<String, dynamic>> get dined => list('dined');
  Map<String, dynamic>? get rsvp => obj('rsvp');
  Map<String, dynamic>? get dining => obj('dining');
  bool get tableCard => demo['tableCard'] == true;

  /// Profile details counted toward "N of 16 details added".
  int get profileFilled {
    const skip = {'nutrition', 'inviteOpenings', 'inviteTastings', 'diet'};
    return profile.entries.where((e) => !skip.contains(e.key) && _filled(e.value)).length;
  }

  static bool _filled(Object? v) => v != null && v != '' && v != false && !(v is List && v.isEmpty);

  PcdState copy({Who? who, Map<String, dynamic>? demo, bool? stay, bool? splashSeen, bool? notifSeen}) =>
      PcdState(who: who ?? this.who, demo: demo ?? this.demo, stay: stay ?? this.stay, splashSeen: splashSeen ?? this.splashSeen, notifSeen: notifSeen ?? this.notifSeen);
}

class PcdStore extends Notifier<PcdState> {
  static const _kDemo = 'pcdDemo', _kWho = 'pcdWho', _kChat = 'pcdChatHistory';
  SharedPreferences? _prefs;

  @override
  PcdState build() {
    _load();
    return const PcdState(who: Who.out, demo: {});
  }

  Future<void> _load() async {
    final p = _prefs = await SharedPreferences.getInstance();
    Map<String, dynamic> demo = {};
    try {
      demo = Map<String, dynamic>.from(jsonDecode(p.getString(_kDemo) ?? '{}') as Map);
    } catch (_) {}
    // who is signed in follows the real account (LiveStore), not a saved flag
    state = state.copy(demo: demo);
  }

  void _save() => _prefs?.setString(_kDemo, jsonEncode(state.demo));

  /// Change the demo record. The callback gets a mutable copy.
  void edit(void Function(Map<String, dynamic> d) f) {
    final d = jsonDecode(jsonEncode(state.demo)) as Map<String, dynamic>;
    f(d);
    state = state.copy(demo: d);
    _save();
  }

  void resetDemo() {
    state = state.copy(demo: {});
    _save();
  }

  void signIn(Who who, {required bool stay}) {
    state = state.copy(who: who, stay: stay);
    if (stay) {
      _prefs?.setString(_kWho, who.name);
    } else {
      _prefs?.remove(_kWho);
    }
  }

  void signOut() {
    state = state.copy(who: Who.out, stay: false);
    _prefs?.remove(_kWho);
  }

  void seenSplash() => state = state.copy(splashSeen: true);
  void seenNotif() => state = state.copy(notifSeen: true);

  // Concierge chat history (kept apart from the demo record, like the prototype).
  List<Map<String, dynamic>> chats() {
    try {
      return (jsonDecode(_prefs?.getString(_kChat) ?? '[]') as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {
      return [];
    }
  }

  void saveChats(List<Map<String, dynamic>> c) => _prefs?.setString(_kChat, jsonEncode(c.take(20).toList()));
  void clearChats() => _prefs?.remove(_kChat);
}

final pcdProvider = NotifierProvider<PcdStore, PcdState>(PcdStore.new);

// ---------------------------------------------------------------------------------------------
// The order bag. One bag per restaurant, saved on the device, so it survives a tab switch, a
// sign-in and an app restart. Prices here are the app's estimate (same rules as the server's
// modifier pricing); the backend's quote is what the guest pays.
// ---------------------------------------------------------------------------------------------

/// One line in the bag: an item with its chosen options.
class BagLine {
  const BagLine({required this.itemId, required this.name, required this.qty, required this.unit, this.img = '', this.selections = const [], this.summary = ''});

  factory BagLine.fromJson(Map<String, dynamic> j) => BagLine(
        itemId: '${j['item_id']}',
        name: '${j['name'] ?? ''}',
        img: '${j['img'] ?? ''}',
        qty: (j['qty'] as num?)?.toInt() ?? 1,
        unit: (j['unit'] as num?)?.toInt() ?? 0,
        selections: [for (final s in (j['selections'] as List? ?? const [])) Map<String, dynamic>.from(s as Map)],
        summary: '${j['summary'] ?? ''}',
      );

  final String itemId, name, img, summary;
  final int qty;

  /// Price of one, in cents (item price plus options).
  final int unit;
  final List<Map<String, dynamic>> selections;

  /// Two lines with the same item and the same options are the same line.
  String get key => '$itemId|${jsonEncode(selections)}';
  int get total => unit * qty;

  BagLine withQty(int q) => BagLine(itemId: itemId, name: name, img: img, qty: q, unit: unit, selections: selections, summary: summary);
  Map<String, dynamic> toJson() => {'item_id': itemId, 'name': name, 'img': img, 'qty': qty, 'unit': unit, 'selections': selections, 'summary': summary};
  Map<String, dynamic> toPayload() => {'catalog_item_id': itemId, 'quantity': qty, 'selections': selections};
}

class BagState {
  const BagState({
    this.storeId,
    this.mode = 'Carry Out',
    this.bags = const {},
    this.promo,
    this.tipPct,
    this.usePoints = false,
    this.rewardId,
    required this.checkoutKey,
    this.scheduledFor,
    this.scheduledLabel,
    this.pending,
    this.loaded = false,
  });

  final String? storeId;
  final String mode;
  final Map<String, List<BagLine>> bags;

  /// The promo code the guest asked for (the quote says whether it applies).
  final String? promo;
  final int? tipPct;
  final bool usePoints;
  final String? rewardId;

  /// Idempotency key for the next place_order. It stays the same until that order is settled,
  /// so a retry after a dropped connection returns the same order instead of a second one.
  final String checkoutKey;

  /// A later pickup/delivery time (ISO) and how to show it; null = as soon as possible.
  final String? scheduledFor, scheduledLabel;

  /// An order waiting for Toast to confirm its payment: {order_id, store_id, key, checkout}.
  /// Kept until Toast says paid or not paid, so the guest is never asked to pay twice.
  final Map<String, dynamic>? pending;
  final bool loaded;

  List<BagLine> lines(String? store) => bags[store] ?? const [];
  int count(String? store) => lines(store).fold(0, (n, l) => n + l.qty);
  int subtotal(String? store) => lines(store).fold(0, (n, l) => n + l.total);

  /// The bag that has something in it (the current store's first).
  String? get anyStore => count(storeId) > 0 ? storeId : bags.entries.where((e) => e.value.isNotEmpty).firstOrNull?.key;

  BagState copy({
    Object? storeId = _same,
    String? mode,
    Map<String, List<BagLine>>? bags,
    Object? promo = _same,
    Object? tipPct = _same,
    bool? usePoints,
    Object? rewardId = _same,
    String? checkoutKey,
    Object? scheduledFor = _same,
    Object? scheduledLabel = _same,
    Object? pending = _same,
    bool? loaded,
  }) =>
      BagState(
        storeId: storeId == _same ? this.storeId : storeId as String?,
        mode: mode ?? this.mode,
        bags: bags ?? this.bags,
        promo: promo == _same ? this.promo : promo as String?,
        tipPct: tipPct == _same ? this.tipPct : tipPct as int?,
        usePoints: usePoints ?? this.usePoints,
        rewardId: rewardId == _same ? this.rewardId : rewardId as String?,
        checkoutKey: checkoutKey ?? this.checkoutKey,
        scheduledFor: scheduledFor == _same ? this.scheduledFor : scheduledFor as String?,
        scheduledLabel: scheduledLabel == _same ? this.scheduledLabel : scheduledLabel as String?,
        pending: pending == _same ? this.pending : pending as Map<String, dynamic>?,
        loaded: loaded ?? this.loaded,
      );

  Map<String, dynamic> toJson() => {
        'store_id': storeId,
        'mode': mode,
        'bags': {for (final e in bags.entries) if (e.value.isNotEmpty) e.key: [for (final l in e.value) l.toJson()]},
        'promo': promo,
        'tip_pct': tipPct,
        'use_points': usePoints,
        'reward_id': rewardId,
        'key': checkoutKey,
        'scheduled_for': scheduledFor,
        'scheduled_label': scheduledLabel,
        'pending': pending,
      };

  factory BagState.fromJson(Map<String, dynamic> j, String freshKey) => BagState(
        storeId: j['store_id'] as String?,
        mode: (j['mode'] as String?) ?? 'Carry Out',
        bags: {
          for (final e in ((j['bags'] as Map?) ?? const {}).entries)
            '${e.key}': [for (final l in (e.value as List? ?? const [])) BagLine.fromJson(Map<String, dynamic>.from(l as Map))],
        },
        promo: j['promo'] as String?,
        tipPct: (j['tip_pct'] as num?)?.toInt(),
        usePoints: j['use_points'] == true,
        rewardId: j['reward_id'] as String?,
        checkoutKey: (j['key'] as String?) ?? freshKey,
        // a saved later time that has passed is dropped (the guest picks again)
        scheduledFor: _future(j['scheduled_for']) ? j['scheduled_for'] as String : null,
        scheduledLabel: _future(j['scheduled_for']) ? j['scheduled_label'] as String? : null,
        pending: j['pending'] == null ? null : Map<String, dynamic>.from(j['pending'] as Map),
        loaded: true,
      );

  static bool _future(Object? iso) => DateTime.tryParse('${iso ?? ''}')?.isAfter(DateTime.now()) ?? false;
}

const _same = Object();

class BagStore extends Notifier<BagState> {
  static const _k = 'pcdBag';
  static String newKey() => const Uuid().v4();

  final _ready = Completer<void>();

  /// Completes once the saved bag has been read from the device.
  Future<void> get ready => _ready.future;

  @override
  BagState build() {
    _load();
    return BagState(checkoutKey: newKey());
  }

  Future<void> _load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_k);
      if (raw != null) {
        final saved = BagState.fromJson(Map<String, dynamic>.from(jsonDecode(raw) as Map), newKey());
        // anything the guest did before the saved bag arrived is kept on top of it
        final now = state;
        state = saved.copy(storeId: now.storeId ?? saved.storeId, bags: {...saved.bags, ...now.bags});
      } else {
        state = state.copy(loaded: true);
      }
    } catch (_) {
      state = state.copy(loaded: true);
    }
    if (!_ready.isCompleted) _ready.complete();
  }

  void _set(BagState s) {
    state = s;
    SharedPreferences.getInstance().then((p) => p.setString(_k, jsonEncode(s.toJson()))).ignore();
  }

  /// Ordering from another restaurant. Each restaurant keeps its own bag; offers, rewards, the
  /// chosen time and the order key belong to one restaurant, so they start fresh.
  void setStore(String id) {
    if (id == state.storeId) return;
    _set(state.copy(storeId: id, promo: null, rewardId: null, usePoints: false, scheduledFor: null, scheduledLabel: null, checkoutKey: newKey()));
  }

  void setMode(String m) => _set(state.copy(mode: m));

  void add(String store, BagLine line) {
    final list = [...state.lines(store)];
    final i = list.indexWhere((x) => x.key == line.key);
    if (i >= 0) {
      list[i] = list[i].withQty(list[i].qty + line.qty);
    } else {
      list.add(line);
    }
    _set(state.copy(bags: {...state.bags, store: list}));
  }

  void setQty(String store, String key, int q) {
    final list = [
      for (final l in state.lines(store))
        if (l.key != key) l else if (q > 0) l.withQty(q),
    ];
    _set(state.copy(bags: {...state.bags, store: list}));
  }

  /// Every bag, offer and pending payment on this phone goes (signing out).
  void clearAll() => _set(BagState(checkoutKey: newKey(), loaded: true));

  void clear(String store) => _set(state.copy(bags: {...state.bags}..remove(store)));
  void setPromo(String? code) => _set(state.copy(promo: code == null || code.trim().isEmpty ? null : code.trim().toUpperCase()));
  void setTip(int pct) => _set(state.copy(tipPct: pct));
  void setUsePoints(bool on) => _set(state.copy(usePoints: on));
  void setReward(String? id) => _set(state.copy(rewardId: id));
  void setSchedule(String? at, String? label) => _set(state.copy(scheduledFor: at, scheduledLabel: at == null ? null : label));
  void renewKey() => _set(state.copy(checkoutKey: newKey()));
  void setPending(Map<String, dynamic>? p) => _set(state.copy(pending: p));

  /// The order went through: empty that restaurant's bag and start the next order fresh.
  void ordered(String store) => _set(state.copy(
        bags: {...state.bags}..remove(store),
        promo: null,
        rewardId: null,
        usePoints: false,
        scheduledFor: null,
        scheduledLabel: null,
        pending: null,
        checkoutKey: newKey(),
      ));
}

final bagProvider = NotifierProvider<BagStore, BagState>(BagStore.new);
