import 'dart:async';
import 'dart:convert';

import 'package:api_contracts/api_contracts.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;
import 'package:payment_port/payment_port.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:toast_modifier_engine/toast_modifier_engine.dart';
import 'package:uuid/uuid.dart';

/// Overridden in main() with the loaded instance.
final prefsProvider = Provider<SharedPreferences>((ref) => throw UnimplementedError('prefs not loaded'));
final apiProvider = Provider<CustomerApi>((ref) => CustomerApi());
final paymentsProvider = Provider<MockPaymentAdapter>((ref) => MockPaymentAdapter());
const _uuid = Uuid();

// ---------------------------------------------------------------- auth
final authUserProvider = StreamProvider<User?>((ref) async* {
  final api = ref.watch(apiProvider);
  yield api.currentUser;
  await for (final s in api.authChanges) {
    yield s.session?.user;
  }
});

String? currentUserId(Ref ref) => ref.watch(authUserProvider).value?.id ?? ref.read(apiProvider).currentUser?.id;

// ---------------------------------------------------------------- session (persisted)
class SessionState {
  const SessionState({
    this.guestToken,
    this.guestName,
    this.guestPhone,
    this.storeId,
    this.mode = 'PICKUP',
    this.themeMode = ThemeMode.system,
    this.guestAllergens = const {},
    this.guestFavorites = const {},
    this.seenWelcome = false,
  });

  final String? guestToken, guestName, guestPhone, storeId;
  final String mode;
  final ThemeMode themeMode;
  final Set<String> guestAllergens, guestFavorites;
  final bool seenWelcome;

  bool get isGuest => guestToken != null;

  SessionState copyWith({
    String? guestToken,
    String? guestName,
    String? guestPhone,
    bool clearGuest = false,
    String? storeId,
    String? mode,
    ThemeMode? themeMode,
    Set<String>? guestAllergens,
    Set<String>? guestFavorites,
    bool? seenWelcome,
  }) =>
      SessionState(
        guestToken: clearGuest ? null : (guestToken ?? this.guestToken),
        guestName: clearGuest ? null : (guestName ?? this.guestName),
        guestPhone: clearGuest ? null : (guestPhone ?? this.guestPhone),
        storeId: storeId ?? this.storeId,
        mode: mode ?? this.mode,
        themeMode: themeMode ?? this.themeMode,
        guestAllergens: guestAllergens ?? this.guestAllergens,
        guestFavorites: guestFavorites ?? this.guestFavorites,
        seenWelcome: seenWelcome ?? this.seenWelcome,
      );

  Map<String, dynamic> toJson() => {
        'guestToken': guestToken,
        'guestName': guestName,
        'guestPhone': guestPhone,
        'storeId': storeId,
        'mode': mode,
        'themeMode': themeMode.name,
        'guestAllergens': guestAllergens.toList(),
        'guestFavorites': guestFavorites.toList(),
        'seenWelcome': seenWelcome,
      };

  factory SessionState.fromJson(Map<String, dynamic> j) => SessionState(
        guestToken: j['guestToken'] as String?,
        guestName: j['guestName'] as String?,
        guestPhone: j['guestPhone'] as String?,
        storeId: j['storeId'] as String?,
        mode: j['mode'] as String? ?? 'PICKUP',
        themeMode: ThemeMode.values.where((m) => m.name == j['themeMode']).firstOrNull ?? ThemeMode.system,
        guestAllergens: {...asStrings(j['guestAllergens'])},
        guestFavorites: {...asStrings(j['guestFavorites'])},
        seenWelcome: j['seenWelcome'] == true,
      );
}

class SessionController extends Notifier<SessionState> {
  static const _key = 'qsr.session.v1';

  @override
  SessionState build() {
    final raw = ref.read(prefsProvider).getString(_key);
    if (raw == null) return const SessionState();
    try {
      return SessionState.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return const SessionState();
    }
  }

  void _save(SessionState s) {
    state = s;
    ref.read(prefsProvider).setString(_key, jsonEncode(s.toJson()));
  }

  Future<void> startGuest({required String name, required String phone, String? email}) async {
    final res = await ref.read(apiProvider).createGuestSession(
          name: name,
          phone: phone,
          email: email,
          deviceFingerprint: _deviceId(),
        );
    _save(state.copyWith(guestToken: res['token'] as String, guestName: name, guestPhone: phone, seenWelcome: true));
  }

  String _deviceId() {
    final prefs = ref.read(prefsProvider);
    return prefs.getString('qsr.device') ?? (() {
      final id = _uuid.v4();
      prefs.setString('qsr.device', id);
      return id;
    })();
  }

  /// After a member signs in: create/refresh the profile and claim guest Shadow Points.
  Future<Json?> afterSignIn() async {
    final api = ref.read(apiProvider);
    final profile = await api.ensureProfile(guestToken: state.guestToken);
    _save(state.copyWith(clearGuest: true, seenWelcome: true));
    return profile;
  }

  /// Signing out (or leaving guest mode) empties the bag and group, so the next person on a shared phone
  /// never sees, or checks out with, someone else's items, rewards or group code.
  void _clearPersonal() {
    ref.read(cartProvider.notifier).clear();
    ref.read(groupProvider.notifier).set(null);
  }

  Future<void> signOut() async {
    try {
      await ref.read(apiProvider).signOut();
    } finally {
      // clear locally even if the server call fails (e.g. the account was just deleted)
      _clearPersonal();
      _save(state.copyWith(clearGuest: true));
    }
  }

  void forgetGuest() {
    _clearPersonal();
    _save(state.copyWith(clearGuest: true));
  }
  void setStore(String id) => _save(state.copyWith(storeId: id));
  void setMode(String mode) => _save(state.copyWith(mode: mode));
  void setThemeMode(ThemeMode m) => _save(state.copyWith(themeMode: m));
  void setGuestAllergens(Set<String> a) => _save(state.copyWith(guestAllergens: a));
  void toggleGuestFavorite(String id) {
    final f = {...state.guestFavorites};
    f.contains(id) ? f.remove(id) : f.add(id);
    _save(state.copyWith(guestFavorites: f));
  }
}

final sessionProvider = NotifierProvider<SessionController, SessionState>(SessionController.new);

final hasIdentityProvider = Provider<bool>((ref) => currentUserId(ref) != null || ref.watch(sessionProvider).isGuest);

// ---------------------------------------------------------------- boot (menu, stores, theme, me)
final bootProvider = FutureProvider<BootData>((ref) async {
  ref.watch(authUserProvider.select((u) => u.value?.id));
  final storeId = ref.watch(sessionProvider.select((s) => s.storeId));
  final api = ref.read(apiProvider);
  final boot = await api.boot(storeId: storeId);
  if (boot.me == null && api.currentUser != null) {
    // First launch after sign-up confirmation: make sure the profile exists.
    await api.ensureProfile();
    return api.boot(storeId: storeId);
  }
  return boot;
});

final profileProvider = FutureProvider<Json?>((ref) async {
  ref.watch(authUserProvider.select((u) => u.value?.id));
  final api = ref.read(apiProvider);
  if (api.currentUser == null) return null;
  return api.myProfile();
});

final loyaltyProvider = Provider<LoyaltyInfo?>((ref) {
  final p = ref.watch(profileProvider).value;
  final l = p?['loyalty'];
  return l == null ? null : LoyaltyInfo.fromJson(asJson(l));
});

final allergenAvoidProvider = Provider<Set<String>>((ref) {
  final p = ref.watch(profileProvider).value;
  if (p != null) return {for (final a in asStrings(p['allergens'])) a.toLowerCase()};
  return {for (final a in ref.watch(sessionProvider).guestAllergens) a.toLowerCase()};
});

final favoritesProvider = Provider<Set<String>>((ref) {
  final p = ref.watch(profileProvider).value;
  if (p != null) return {...asStrings(p['favorites'])};
  return ref.watch(sessionProvider).guestFavorites;
});

// ---------------------------------------------------------------- cart (persisted)
class CartLine {
  CartLine({required this.id, required this.itemId, required this.quantity, required this.selections, required this.summary, required this.unitCents, this.note});

  final String id, itemId;
  final int quantity;
  final List<Selection> selections;
  final String summary;
  final int unitCents; // base + modifiers, client estimate (server re-prices)
  final String? note;

  CartLine copyWith({int? quantity}) =>
      CartLine(id: id, itemId: itemId, quantity: quantity ?? this.quantity, selections: selections, summary: summary, unitCents: unitCents, note: note);

  Json toPayload() => {
        'catalog_item_id': itemId,
        'quantity': quantity,
        'selections': [for (final s in selections) s.toJson()],
        if (note != null && note!.isNotEmpty) 'special_instructions': note,
      };

  Json toJson() => {...toPayload(), 'id': id, 'summary': summary, 'unit_cents': unitCents};
  factory CartLine.fromJson(Json j) => CartLine(
        id: j['id'] as String? ?? _uuid.v4(),
        itemId: j['catalog_item_id'] as String,
        quantity: asInt(j['quantity'], 1),
        selections: [for (final s in (j['selections'] as List? ?? const [])) Selection.fromJson(asJson(s))],
        summary: j['summary'] as String? ?? '',
        unitCents: asInt(j['unit_cents']),
        note: j['special_instructions'] as String?,
      );
}

class CartState {
  const CartState({
    this.lines = const [],
    this.promoCode,
    this.rewardId,
    this.tipPercent = 15,
    this.scheduledFor,
    this.scheduledLabel,
    this.vehicle,
    this.groupOrderId,
    this.idempotencyKey,
  });

  final List<CartLine> lines;
  final String? promoCode, rewardId, scheduledLabel, vehicle, groupOrderId, idempotencyKey;
  final int tipPercent;
  final DateTime? scheduledFor;

  int get count => lines.fold(0, (a, l) => a + l.quantity);
  int get estimateCents => lines.fold(0, (a, l) => a + l.unitCents * l.quantity);
  bool get isEmpty => lines.isEmpty;

  CartState copyWith({
    List<CartLine>? lines,
    String? promoCode,
    bool clearPromo = false,
    String? rewardId,
    bool clearReward = false,
    int? tipPercent,
    DateTime? scheduledFor,
    String? scheduledLabel,
    bool asap = false,
    String? vehicle,
    String? groupOrderId,
    bool clearGroup = false,
    String? idempotencyKey,
    bool newKey = false,
  }) =>
      CartState(
        lines: lines ?? this.lines,
        promoCode: clearPromo ? null : (promoCode ?? this.promoCode),
        rewardId: clearReward ? null : (rewardId ?? this.rewardId),
        tipPercent: tipPercent ?? this.tipPercent,
        scheduledFor: asap ? null : (scheduledFor ?? this.scheduledFor),
        scheduledLabel: asap ? null : (scheduledLabel ?? this.scheduledLabel),
        vehicle: vehicle ?? this.vehicle,
        groupOrderId: clearGroup ? null : (groupOrderId ?? this.groupOrderId),
        idempotencyKey: newKey ? null : (idempotencyKey ?? this.idempotencyKey),
      );

  Json toJson() => {
        'lines': [for (final l in lines) l.toJson()],
        'promoCode': promoCode,
        'rewardId': rewardId,
        'tipPercent': tipPercent,
        'vehicle': vehicle,
        'groupOrderId': groupOrderId,
      };

  factory CartState.fromJson(Json j) => CartState(
        lines: [for (final l in asJsonList(j['lines'])) CartLine.fromJson(l)],
        promoCode: j['promoCode'] as String?,
        rewardId: j['rewardId'] as String?,
        tipPercent: asInt(j['tipPercent'], 15),
        vehicle: j['vehicle'] as String?,
        groupOrderId: j['groupOrderId'] as String?,
      );
}

class CartController extends Notifier<CartState> {
  static const _key = 'qsr.cart.v1';

  @override
  CartState build() {
    final raw = ref.read(prefsProvider).getString(_key);
    if (raw == null) return const CartState();
    try {
      return CartState.fromJson(jsonDecode(raw) as Json);
    } catch (_) {
      return const CartState();
    }
  }

  void _set(CartState s, {bool resetKey = true}) {
    // Any change to what is being bought invalidates the in-flight idempotency key.
    state = resetKey ? s.copyWith(newKey: true) : s;
    ref.read(prefsProvider).setString(_key, jsonEncode(state.toJson()));
  }

  void add(MenuItem item, {required int quantity, required List<Selection> selections, required String summary, required int unitCents, String? note}) {
    final key = jsonEncode([item.id, [for (final s in selections) s.toJson()], note ?? '']);
    final existing = state.lines.where((l) => jsonEncode([l.itemId, [for (final s in l.selections) s.toJson()], l.note ?? '']) == key).firstOrNull;
    if (existing != null) {
      setQuantity(existing.id, (existing.quantity + quantity).clamp(1, 50));
      return;
    }
    _set(state.copyWith(lines: [
      ...state.lines,
      CartLine(id: _uuid.v4(), itemId: item.id, quantity: quantity, selections: selections, summary: summary, unitCents: unitCents, note: note),
    ]));
  }

  /// Adds an item with its default choices (offers carousel, upsell, reorder).
  bool quickAdd(BootData boot, String itemId, {int quantity = 1, List<Selection>? selections}) {
    final item = boot.item(itemId);
    if (item == null || item.soldOut) return false;
    final sel = selections ?? boot.engine.defaultsFor(item.modifierGroupIds);
    final r = boot.engine.evaluate(item.modifierGroupIds, sel);
    if (!r.isValid) return false;
    add(item, quantity: quantity, selections: sel, summary: r.summary, unitCents: item.priceCents + r.totalCents);
    return true;
  }

  void setQuantity(String lineId, int q) => _set(state.copyWith(
      lines: q <= 0 ? state.lines.where((l) => l.id != lineId).toList() : [for (final l in state.lines) l.id == lineId ? l.copyWith(quantity: q) : l]));
  void setPromo(String? code) => _set(code == null || code.trim().isEmpty ? state.copyWith(clearPromo: true) : state.copyWith(promoCode: code.trim().toUpperCase()));
  void setReward(String? id) => _set(id == null ? state.copyWith(clearReward: true) : state.copyWith(rewardId: id));
  void setTip(int pct) => _set(state.copyWith(tipPercent: pct));
  void setSchedule(DateTime? at, String? label) => _set(at == null ? state.copyWith(asap: true) : state.copyWith(scheduledFor: at, scheduledLabel: label));
  void setVehicle(String v) => _set(state.copyWith(vehicle: v), resetKey: false);
  void setGroup(String? id) => _set(id == null ? state.copyWith(clearGroup: true) : state.copyWith(groupOrderId: id));
  void replaceLines(List<CartLine> lines) => _set(state.copyWith(lines: lines));
  void clear() => _set(const CartState());

  /// Stable key for this exact checkout attempt (double-tap / retry safe).
  String checkoutKey() {
    if (state.idempotencyKey != null) return state.idempotencyKey!;
    final k = _uuid.v4();
    state = state.copyWith(idempotencyKey: k);
    return k;
  }
}

final cartProvider = NotifierProvider<CartController, CartState>(CartController.new);

/// Server-authoritative quote for the current bag (re-runs when the bag changes).
final quoteProvider = FutureProvider.autoDispose<Json?>((ref) async {
  final cart = ref.watch(cartProvider);
  final session = ref.watch(sessionProvider);
  final boot = await ref.watch(bootProvider.future);
  if (cart.isEmpty) return null;
  // Small debounce so steppers don't fire a quote per tap.
  var disposed = false;
  ref.onDispose(() => disposed = true);
  await Future<void>.delayed(const Duration(milliseconds: 250));
  if (disposed) return null;
  return ref.read(apiProvider).quote(buildOrderPayload(cart, session, boot));
});

Json buildOrderPayload(CartState cart, SessionState session, BootData boot) {
  final store = boot.store(session.storeId ?? boot.storeId);
  final mode = store != null && store.modes.contains(session.mode) ? session.mode : (store?.modes.firstOrNull ?? 'PICKUP');
  return {
    'store_id': store?.id,
    'fulfillment_mode': mode,
    'items': [for (final l in cart.lines) l.toPayload()],
    if (cart.promoCode != null) 'promo_code': cart.promoCode,
    if (cart.rewardId != null) 'reward_id': cart.rewardId,
    'tip_percent': cart.tipPercent,
    if (cart.scheduledFor != null) 'scheduled_for': cart.scheduledFor!.toUtc().toIso8601String(),
    if (session.guestToken != null) 'guest_token': session.guestToken,
    if (cart.vehicle != null && cart.vehicle!.isNotEmpty) 'vehicle': cart.vehicle,
    if (cart.groupOrderId != null) 'group_order_id': cart.groupOrderId,
  };
}

// ---------------------------------------------------------------- orders
final myOrdersProvider = FutureProvider.autoDispose<List<Json>>((ref) async {
  ref.watch(authUserProvider.select((u) => u.value?.id));
  final token = ref.watch(sessionProvider.select((s) => s.guestToken));
  return ref.read(apiProvider).myOrders(guestToken: token);
});

/// Group order participation (persisted so a refresh doesn't drop you out of the group).
class GroupSession {
  const GroupSession({required this.code, required this.token, required this.groupId, required this.isHost});
  final String code, token, groupId;
  final bool isHost;
  Json toJson() => {'code': code, 'token': token, 'groupId': groupId, 'isHost': isHost};
}

class GroupController extends Notifier<GroupSession?> {
  static const _key = 'qsr.group.v1';
  @override
  GroupSession? build() {
    final raw = ref.read(prefsProvider).getString(_key);
    if (raw == null) return null;
    final j = jsonDecode(raw) as Json;
    return GroupSession(code: j['code'] as String, token: j['token'] as String, groupId: j['groupId'] as String, isHost: j['isHost'] == true);
  }

  void set(GroupSession? g) {
    state = g;
    final prefs = ref.read(prefsProvider);
    g == null ? prefs.remove(_key) : prefs.setString(_key, jsonEncode(g.toJson()));
  }
}

final groupProvider = NotifierProvider<GroupController, GroupSession?>(GroupController.new);
