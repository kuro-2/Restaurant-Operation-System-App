// The PCD app's connection to the restaurant's systems: the restaurant's app settings (branding,
// holiday themes, content, concierge, features), the guest's account and The Cut points, menus,
// orders paid through Toast hosted checkout, and OpenTable reservations.
import 'dart:async';
import 'dart:convert';

import 'package:api_contracts/api_contracts.dart';
import 'package:brand_kit/brand_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'state.dart';

const pcdBrandId = String.fromEnvironment('PCD_BRAND_ID', defaultValue: 'b0000000-0000-4000-8000-000000000003');
const pcdSlug = String.fromEnvironment('PCD_BRAND_SLUG', defaultValue: 'pcd');

bool _online = false;

/// Connects to the backend. The app still opens (with its built-in settings) when this fails.
Future<void> initBackend() async {
  try {
    await QsrConfig.init(brandId: pcdBrandId, webSessionKey: 'pcd-customer-auth');
    _online = true;
  } catch (_) {
    _online = false;
  }
}

CustomerApi get api => _apiCache ??= CustomerApi(brandId: pcdBrandId);
CustomerApi? _apiCache;

/// Tests only: answer every backend call with [fake] (null puts the real one back).
void debugUseApi(CustomerApi? fake) {
  _apiCache = fake;
  _online = fake != null;
}

/// The restaurant's app settings (PCD Kitchen → Branding / Holiday themes / Content / Concierge / Features).
final brandStore = BrandStore(
  slug: pcdSlug,
  defaults: pcdDefaultConfig(),
  fetch: () async {
    if (!_online) return const {};
    final r = await QsrConfig.client.rpc('app_config_by_slug', params: {'p_slug': pcdSlug});
    return r is Map ? Map<String, dynamic>.from(r) : const {};
  },
);

// ---------------------------------------------------------------------------------------------
// Account, points, reservations and orders
// ---------------------------------------------------------------------------------------------

class Live {
  const Live({
    this.userId,
    this.email,
    this.profile,
    this.reservations = const [],
    this.orders = const [],
    this.vouchers = const [],
    this.guest,
    this.loading = false,
    this.program = const {},
    this.rewards = const [],
    this.offers = const [],
  });
  final String? userId, email;
  final Json? profile;
  final List<Json> reservations, orders, vouchers;

  /// A guest session ({token, name, phone, email}) for people who book or order without an account.
  final Json? guest;
  final bool loading;
  final Json program;
  final List<Json> rewards, offers;

  bool get signedIn => userId != null;

  /// The Cut is by invitation: a signed-in account is a member only once my_profile says its
  /// membership is ACTIVE (activate_membership with an invitation code). Everyone else, signed in
  /// or not, gets the guest screens.
  Json get membership => asJson(profile?['membership']);
  bool get isMember => signedIn && membership['status'] == 'ACTIVE';
  String? get guestToken => guest?['token'] as String?;

  /// Guest sessions this phone used before the guest corrected their details.
  List<String> get previousGuestTokens => [for (final t in asJsonList(guest?['previous_tokens'])) if (t['token'] != null) '${t['token']}'];

  /// The guest token a reservation or order was made with (null for a signed-in account).
  String? guestTokenFor(String? id) {
    if (signedIn) return null;
    final r = [...reservations, ...orders].where((x) => x['id'] == id).firstOrNull;
    return (r?['_guest_token'] as String?) ?? guestToken;
  }
  bool get canTransact => signedIn || guestToken != null;
  Json get loyalty => asJson(profile?['loyalty']);
  String get first => (profile?['first_name'] as String?)?.trim().isNotEmpty == true ? profile!['first_name'] as String : ((guest?['name'] as String?)?.split(' ').first ?? '');
  String get last => (profile?['last_name'] as String?) ?? '';
  String get fullName => [first, last].where((e) => e.isNotEmpty).join(' ');
  int get points => asInt(loyalty['available']);
  String get tierKey => (loyalty['tier'] as String?) ?? 'MEMBER';
  Json get tierInfo => asJson(loyalty['tier_info']);
  String get tierName => (tierInfo['name'] as String?) ?? 'Member';
  Json? get nextTier => loyalty['next_tier'] == null ? null : asJson(loyalty['next_tier']);
  int get toNextTier => asInt(loyalty['to_next_tier']);
  int get pointsValueCents => asInt(loyalty['dollar_value_cents']);
  List<String> get perks => [for (final p in (tierInfo['perks'] as List? ?? const [])) '$p'];
  String get memberId => (loyalty['member_id'] as String?) ?? '';
  String get pointsLabel => (program['points_label'] as String?) ?? 'points';
  num get earnRate => (program['earn_points_per_dollar'] as num?) ?? 1;
  int get redeemPerDollar => asInt(program['redeem_points_per_dollar'], 10);
  int get minRedeem => asInt(program['min_redeem_points'], 0);
  int get tierRank => [for (final t in (program['tiers'] as List? ?? const [])) (t as Map)['key']].indexOf(tierKey);

  /// Statuses that are still ahead of the guest (the backend's reservations.status values).
  static const liveStatuses = {'PENDING_PAYMENT', 'REQUESTED', 'CONFIRMED', 'ARRIVED', 'LATE', 'SEATED'};

  /// The server's is_upcoming when it sends it (reservation_json), otherwise worked out here.
  List<Json> get upcomingReservations {
    final now = DateTime.now();
    return [
      for (final r in reservations)
        if (r['is_upcoming'] is bool
            ? r['is_upcoming'] as bool
            : liveStatuses.contains(r['status']) && (DateTime.tryParse('${r['start_at']}')?.isAfter(now.subtract(const Duration(hours: 3))) ?? false))
          r,
    ]..sort((a, b) => '${a['start_at']}'.compareTo('${b['start_at']}'));
  }

  /// The newest order that is still moving. An order whose pickup time is more than 12 hours
  /// gone (staff never tapped Complete) is not shown as live any more.
  Json? get activeOrder {
    final cutoff = DateTime.now().subtract(const Duration(hours: 12));
    for (final o in orders) {
      if (const {'COMPLETED', 'CANCELLED', 'REFUNDED', 'PENDING_PAYMENT'}.contains(o['status'])) continue;
      final at = DateTime.tryParse('${o['promised_at'] ?? o['placed_at'] ?? ''}');
      if (at != null && at.isBefore(cutoff)) continue;
      return o;
    }
    return null;
  }

  Live copy({
    Object? userId = _keep,
    Object? email = _keep,
    Object? profile = _keep,
    List<Json>? reservations,
    List<Json>? orders,
    List<Json>? vouchers,
    Object? guest = _keep,
    bool? loading,
    Json? program,
    List<Json>? rewards,
    List<Json>? offers,
  }) =>
      Live(
        userId: userId == _keep ? this.userId : userId as String?,
        email: email == _keep ? this.email : email as String?,
        profile: profile == _keep ? this.profile : profile as Json?,
        reservations: reservations ?? this.reservations,
        orders: orders ?? this.orders,
        vouchers: vouchers ?? this.vouchers,
        guest: guest == _keep ? this.guest : guest as Json?,
        loading: loading ?? this.loading,
        program: program ?? this.program,
        rewards: rewards ?? this.rewards,
        offers: offers ?? this.offers,
      );
}

const _keep = Object();

class LiveStore extends Notifier<Live> {
  static const _kGuest = 'pcdGuestSession';
  StreamSubscription<dynamic>? _auth;
  Timer? _poll;

  /// Keeps the screens' signed-in flag in step with the real account.
  void _syncWho() {
    final pcd = ref.read(pcdProvider.notifier);
    final who = ref.read(pcdProvider).who;
    if (state.signedIn && who != Who.member) pcd.signIn(Who.member, stay: true);
    if (!state.signedIn && who != Who.out) pcd.signOut();
  }

  @override
  set state(Live v) {
    final changed = v.userId != super.state.userId;
    super.state = v;
    if (changed) Future.microtask(_syncWho);
  }

  @override
  Live build() {
    ref.onDispose(() {
      _auth?.cancel();
      _poll?.cancel();
    });
    Future.microtask(_start);
    return const Live();
  }

  Future<void> _start() async {
    try {
      final p = await SharedPreferences.getInstance();
      final g = p.getString(_kGuest);
      if (g != null) state = state.copy(guest: Map<String, dynamic>.from(jsonDecode(g) as Map));
    } catch (_) {}
    if (!_online) {
      _syncWho();
      return;
    }
    final u = api.currentUser;
    if (u != null) state = state.copy(userId: u.id, email: u.email);
    _syncWho();
    _auth = api.authChanges.listen((e) {
      final user = e.session?.user;
      if (e.event == AuthChangeEvent.signedOut || user == null) {
        state = Live(guest: state.guest, program: state.program, rewards: state.rewards, offers: state.offers);
      } else if (user.id != state.userId) {
        state = state.copy(userId: user.id, email: user.email);
        refresh();
      }
    });
    await refresh();
    // keeps points, reservations and order status current (OpenTable sync runs every few minutes)
    _poll = Timer.periodic(const Duration(seconds: 45), (_) => refresh(quiet: true));
  }

  Future<void> refresh({bool quiet = false}) async {
    if (!_online) return;
    if (!quiet) state = state.copy(loading: true);
    try {
      final boot = await api.boot().timeout(const Duration(seconds: 20));
      state = state.copy(program: asJson(boot.raw['loyalty']), rewards: asJsonList(asJson(boot.raw['loyalty'])['rewards']), offers: asJsonList(boot.raw['offers']));
    } catch (_) {}
    try {
      if (state.signedIn) {
        Json? prof = await api.myProfile();
        prof ??= await api.ensureProfile(guestToken: state.guestToken);
        final res = await api.myReservations();
        final ord = await api.myOrders();
        final v = await api.myVouchers().catchError((_) => <Json>[]);
        state = state.copy(profile: prof, reservations: res, orders: ord, vouchers: v);
      } else if (state.guestToken != null) {
        final res = [...await api.myReservations(guestToken: state.guestToken)];
        final ord = [...await api.myOrders(guestToken: state.guestToken)];
        // bookings and orders made before the guest corrected their details stay listed (and
        // manageable) under the guest session they were made with
        final seen = {for (final r in res) r['id']}, seenO = {for (final o in ord) o['id']};
        for (final t in state.previousGuestTokens) {
          try {
            for (final r in await api.myReservations(guestToken: t)) {
              if (seen.add(r['id'])) res.add({...r, '_guest_token': t});
            }
            for (final o in await api.myOrders(guestToken: t)) {
              if (seenO.add(o['id'])) ord.add({...o, '_guest_token': t});
            }
          } catch (_) {}
        }
        state = state.copy(reservations: res, orders: ord);
      }
      await settleReplacements();
    } catch (_) {
      // offline or a sign-in that expired: keep what we have
    } finally {
      if (state.loading) state = state.copy(loading: false);
    }
  }

  Future<void> signIn(String email, String password) async {
    await api.signIn(email, password);
    final u = api.currentUser;
    state = state.copy(userId: u?.id, email: u?.email);
    await api.ensureProfile(guestToken: state.guestToken).catchError((_) => null);
    await refresh();
  }

  /// Returns true when the account is ready, false when the email needs its 6-digit code.
  Future<bool> signUp({required String email, required String password, required String first, String? last, String? phone}) async {
    final ready = await api.signUp(email: email, password: password, firstName: first, lastName: last, phone: phone);
    if (ready) await _afterSignUp(first, last, phone);
    return ready;
  }

  Future<void> verifyEmail(String email, String code, {required String first, String? last, String? phone}) async {
    await api.verifyEmailCode(email, code);
    await _afterSignUp(first, last, phone);
  }

  Future<void> _afterSignUp(String first, String? last, String? phone) async {
    final u = api.currentUser;
    state = state.copy(userId: u?.id, email: u?.email);
    await guard(() async {
      await QsrConfig.client.rpc('ensure_customer_profile', params: {
        'p_brand_id': pcdBrandId,
        'p_first_name': first,
        'p_last_name': last,
        'p_phone': phone,
        'p_guest_token': state.guestToken,
      });
    }).catchError((_) {});
    await refresh();
  }

  /// Signs out and leaves nothing personal on this phone: the account, the guest details, the
  /// saved demo record (profile, family, history), the concierge chat and every bag.
  Future<void> signOut() async {
    try {
      await api.signOut();
    } catch (_) {}
    await forgetThisPhone();
  }

  /// Clears everything personal kept on this phone without touching the account (also how a
  /// guest without an account "logs out").
  Future<void> forgetThisPhone() async {
    state = Live(program: state.program, rewards: state.rewards, offers: state.offers);
    final pcd = ref.read(pcdProvider.notifier);
    pcd.resetDemo();
    pcd.clearChats();
    pcd.signOut();
    ref.read(bagProvider.notifier).clearAll();
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(_kGuest);
      await p.remove(_kReplacing);
    } catch (_) {}
  }

  /// Continue without an account: a guest session the restaurant can reach you on.
  Future<void> continueAsGuest({required String name, required String phone, String? email}) async {
    final g = await api.createGuestSession(name: name, phone: phone, email: email);
    final j = {'token': g['token'] ?? g['guest_token'], 'name': name, 'phone': phone, 'email': email};
    state = state.copy(guest: j);
    final p = await SharedPreferences.getInstance();
    await p.setString(_kGuest, jsonEncode(j));
  }

  /// Activates The Cut with the invitation code. Returns true when the account is a member now.
  Future<bool> activateMembership(String code) async {
    final p = await api.activateMembership(code);
    if (p != null) state = state.copy(profile: p);
    await refresh(quiet: true);
    return state.isMember;
  }

  /// New details for a guest without an account: a new guest session (the old one keeps the
  /// bookings and orders already made with it; everything from now on uses the new details).
  Future<void> changeGuestDetails({required String name, required String phone, String? email}) async {
    final old = state.guest;
    await continueAsGuest(name: name, phone: phone, email: email);
    final prior = [...asJsonList(old?['previous_tokens']), if (old?['token'] != null) <String, dynamic>{'token': old!['token']}];
    if (prior.length > 3) prior.removeRange(0, prior.length - 3);
    final j = {...?state.guest, if (prior.isNotEmpty) 'previous_tokens': prior};
    state = state.copy(guest: j);
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_kGuest, jsonEncode(j));
    } catch (_) {}
  }

  // ---- changing a reservation: the old table stays until the new one is confirmed ----

  static const _kReplacing = 'pcdReplacing';

  /// new reservation id -> the one it replaces. The old one is cancelled only once OpenTable has
  /// confirmed the new one; if the new one is declined, the old one is simply kept.
  Future<void> replaceWhenConfirmed(String newId, String oldId) async {
    final m = await _replacing();
    m[newId] = oldId;
    await _saveReplacing(m);
    await settleReplacements();
  }

  Future<Map<String, String>> _replacing() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_kReplacing);
      if (raw == null) return {};
      return {for (final e in (jsonDecode(raw) as Map).entries) '${e.key}': '${e.value}'};
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveReplacing(Map<String, String> m) async {
    try {
      final p = await SharedPreferences.getInstance();
      m.isEmpty ? await p.remove(_kReplacing) : await p.setString(_kReplacing, jsonEncode(m));
    } catch (_) {}
  }

  bool _settling = false;

  /// Releases an old table whose replacement OpenTable has now confirmed, and forgets a change
  /// whose new table was declined (the old one stays booked). Runs after every refresh.
  Future<void> settleReplacements() async {
    if (_settling) return;
    _settling = true;
    try {
      final m = await _replacing();
      if (m.isEmpty) return;
      var changed = false;
      for (final e in [...m.entries]) {
        final r = state.reservations.where((x) => x['id'] == e.key).firstOrNull;
        if (r == null) continue;
        final st = '${r['status']}';
        if (const {'CONFIRMED', 'ARRIVED', 'LATE', 'SEATED', 'COMPLETED'}.contains(st)) {
          try {
            await api.cancelReservation(e.value, guestToken: state.guestTokenFor(e.value), reason: 'Changed in the app');
            state = state.copy(reservations: [for (final x in state.reservations) x['id'] == e.value ? {...x, 'status': 'CANCELLED'} : x]);
            m.remove(e.key);
            changed = true;
          } catch (_) {
            // try again on the next refresh
          }
        } else if (!const {'REQUESTED', 'PENDING_PAYMENT'}.contains(st)) {
          m.remove(e.key); // the new table didn't happen: the old one stays
          changed = true;
        }
      }
      if (changed) await _saveReplacing(m);
    } finally {
      _settling = false;
    }
  }

  /// The reservation a pending change will release once the new one is confirmed, if any.
  Future<String?> replacedBy(String newId) async => (await _replacing())[newId];

  Future<Json> book(Json p) async {
    final r = await api.bookReservation({
      ...p,
      if (!state.signedIn && state.guestToken != null) 'guest_token': state.guestToken,
      'idempotency_key': p['idempotency_key'] ?? const Uuid().v4(),
    });
    await refresh(quiet: true);
    return r;
  }

  /// Cancels a reservation. The answer carries `message` (what happens to a deposit) and `refund`.
  Future<Json> cancelReservation(String id) async {
    final r = await api.cancelReservation(id, guestToken: state.guestTokenFor(id), reason: 'Cancelled in the app');
    await refresh(quiet: true);
    return r;
  }

  /// Tells the restaurant the guest is on the way (0) or about [minutes] late
  /// (reservation_guest_eta). Returns the updated reservation.
  Future<Json> sendEta(String reservationId, int minutes) async {
    final out = await pcdEtaRpc(reservationId, state.guestTokenFor(reservationId), minutes);
    final r = out is Map ? Map<String, dynamic>.from(out) : <String, dynamic>{};
    if (r['id'] != null) {
      state = state.copy(reservations: [for (final x in state.reservations) x['id'] == r['id'] ? r : x]);
    }
    unawaited(refresh(quiet: true));
    return r;
  }

  Future<Json> redeem(String rewardId) async {
    final v = await api.redeemReward(rewardId);
    await refresh(quiet: true);
    return v;
  }

  Future<void> updateProfile(Json patch) async {
    final p = await api.updateProfile(patch);
    if (p != null) state = state.copy(profile: p);
  }
}

final liveProvider = NotifierProvider<LiveStore, Live>(LiveStore.new);

/// public.reservation_guest_eta(p_reservation_id, p_guest_token, p_minutes). Tests swap it.
Future<Object?> Function(String reservationId, String? guestToken, int minutes) pcdEtaRpc = (id, token, minutes) =>
    QsrConfig.client.rpc('reservation_guest_eta', params: {'p_reservation_id': id, 'p_guest_token': token, 'p_minutes': minutes});

/// The restaurant's gift card page (PCD Kitchen → Content, gift_card_url) when gift cards are on;
/// null when there is nowhere to buy one (then no screen offers it).
String? giftCardUrl() {
  final cfg = brandStore.config;
  final u = cfg.text('gift_card_url', '').trim();
  return cfg.feature('gift_cards') && u.startsWith('https://') ? u : null;
}

/// Menu, prices, offers and opening state for one restaurant.
final bootProvider = FutureProvider.family<BootData, String>((ref, storeId) => api.boot(storeId: storeId));

/// Money as $12.34.
String cents(num c) => '\$${(c / 100).toStringAsFixed(2)}';

/// Points with thousands separators.
String pts(num n) {
  final s = n.round().abs().toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return '${n < 0 ? '-' : ''}$b';
}

/// Restaurants from the restaurant's content settings (falls back to the built-in list).
class Venue {
  const Venue({required this.name, required this.img, required this.type, required this.cat, this.storeId, this.key, this.soon = false});
  final String name, img, type, cat;
  final String? storeId, key;
  final bool soon;
}

List<Venue> venues() {
  final list = brandStore.config.list('restaurants') ?? asJsonList(asJson(pcdDefaultConfig()['content'])['restaurants']);
  return [
    for (final r in list)
      Venue(
        name: '${r['name'] ?? ''}',
        img: '${r['img'] ?? ''}',
        type: '${r['type'] ?? ''}',
        cat: '${r['cat'] ?? ''}',
        storeId: r['store_id'] as String?,
        key: r['venue_key'] as String?,
        soon: r['soon'] == true,
      ),
  ];
}
