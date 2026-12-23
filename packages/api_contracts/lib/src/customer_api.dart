import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'errors.dart';
import 'models.dart';

/// Customer-facing endpoints (guest + member).
class CustomerApi {
  CustomerApi({SupabaseClient? client, String? brandId})
      : _client = client ?? QsrConfig.client,
        brandId = brandId ?? QsrConfig.brandId;

  final SupabaseClient _client;
  final String brandId;

  Future<T> _rpc<T>(String fn, [Map<String, dynamic>? params]) => guard(() async {
        final r = await _client.rpc(fn, params: params);
        // Some RPCs return {__error} instead of raising, so a counted failure (e.g. a wrong gift card PIN) is kept.
        if (r is Map && r['__error'] is String) throw QsrApiException(r['__error'] as String);
        return r as T;
      });

  // ---------- auth ----------
  User? get currentUser => _client.auth.currentUser;
  Stream<AuthState> get authChanges => _client.auth.onAuthStateChange;

  Future<void> signIn(String email, String password) =>
      guard(() => _client.auth.signInWithPassword(email: email.trim(), password: password));

  /// Returns true when the project issued a session immediately (email confirmation off),
  /// false when the user must enter the 6-digit code sent by email.
  Future<bool> signUp({
    required String email,
    required String password,
    required String firstName,
    String? lastName,
    String? phone,
    String? postalCode,
    String? referralCode,
    bool marketingEmail = false,
    bool marketingSms = false,
  }) =>
      guard(() async {
        final res = await _client.auth.signUp(email: email.trim(), password: password, data: {
          'first_name': firstName.trim(),
          if (lastName != null && lastName.trim().isNotEmpty) 'last_name': lastName.trim(),
          if (phone != null && phone.trim().isNotEmpty) 'phone': phone.trim(),
          if (postalCode != null && postalCode.trim().isNotEmpty) 'postal_code': postalCode.trim(),
          if (referralCode != null && referralCode.trim().isNotEmpty) 'referral_code': referralCode.trim(),
          'marketing_email': marketingEmail,
          'marketing_sms': marketingSms,
        });
        // With email confirmation on, Supabase answers an email that already has an account with a
        // look-alike user that has no identities (and sends no code). Say so instead of waiting
        // for a code that never comes.
        final u = res.user;
        if (res.session == null && u != null && (u.identities?.isEmpty ?? false)) {
          throw const QsrApiException('That email already has an account. Try signing in.', code: 'already_registered');
        }
        return res.session != null;
      });

  Future<void> verifyEmailCode(String email, String code) =>
      guard(() => _client.auth.verifyOTP(email: email.trim(), token: code.trim(), type: OtpType.signup));

  Future<void> resendCode(String email) => guard(() => _client.auth.resend(type: OtpType.signup, email: email.trim()));

  Future<void> sendPasswordReset(String email) => guard(() => _client.auth.resetPasswordForEmail(email.trim()));

  /// Finishes a reset with the 6-digit code from the email (the "Reset password" template must include {{ .Token }}).
  /// Works on phones without deep links; the user is signed in afterwards.
  Future<void> resetPasswordWithCode(String email, String code, String newPassword) => guard(() async {
        await _client.auth.verifyOTP(email: email.trim(), token: code.trim(), type: OtpType.recovery);
        await _client.auth.updateUser(UserAttributes(password: newPassword));
      });

  Future<void> signOut() => guard(() => _client.auth.signOut());

  // ---------- boot & profile ----------
  Future<BootData> boot({String? storeId, String? themeEtag}) async => BootData(asJson(await _rpc<Object?>('customer_boot', {
        'p_brand_id': brandId,
        'p_store_id': storeId,
        'p_theme_etag': themeEtag,
      })));

  Future<Json> createGuestSession({required String name, required String phone, String? email, String? deviceFingerprint}) async =>
      asJson(await _rpc<Object?>('create_guest_session', {
        'p_brand_id': brandId,
        'p_name': name,
        'p_phone': phone,
        'p_email': email,
        'p_device_fingerprint': deviceFingerprint,
      }));

  /// Creates the customer + loyalty account (+100 pts) on first sign-in; idempotent afterwards.
  /// Passing the guest token claims Shadow Points earned as a guest.
  Future<Json?> ensureProfile({String? guestToken}) async {
    final r = await _rpc<Object?>('ensure_customer_profile', {'p_brand_id': brandId, 'p_guest_token': guestToken});
    return r == null ? null : asJson(r);
  }

  Future<Json?> myProfile() async {
    final r = await _rpc<Object?>('my_profile', {'p_brand_id': brandId});
    return r == null ? null : asJson(r);
  }

  /// Activates The Cut with an invitation code (activate_membership). The signed-in account's
  /// email must match an unused, unexpired invitation. Returns my_profile, whose
  /// `membership.status` is 'ACTIVE' afterwards. Safe to repeat.
  Future<Json?> activateMembership(String code) async {
    final r = await _rpc<Object?>('activate_membership', {'p_code': code.trim().toUpperCase()});
    return r == null ? null : asJson(r);
  }

  Future<Json?> updateProfile(Json patch) async {
    final r = await _rpc<Object?>('update_my_profile', {'p_brand_id': brandId, 'p_patch': patch});
    return r == null ? null : asJson(r);
  }

  Future<void> recordConsent(String channel, bool optIn) => _rpc<Object?>('record_consent', {
        'p_brand_id': brandId,
        'p_channel': channel,
        'p_action': optIn ? 'OPT_IN' : 'OPT_OUT',
        'p_source': 'PREFERENCE_CENTER',
      });

  Future<Json> requestErasure() async => asJson(await _rpc<Object?>('request_account_erasure', {'p_brand_id': brandId}));

  Future<Json> claimShadowPoints(String guestToken) async =>
      asJson(await _rpc<Object?>('claim_shadow_points', {'p_brand_id': brandId, 'p_guest_token': guestToken}));

  /// Favorites are plain rows protected by RLS (`own_insert` / `own_delete`).
  Future<void> setFavorite(String customerId, String itemId, bool favorite) => guard(() async {
        if (favorite) {
          await _client.from('customer_favorites').upsert(
            {'brand_id': brandId, 'customer_id': customerId, 'catalog_item_id': itemId},
            onConflict: 'brand_id,customer_id,catalog_item_id',
            ignoreDuplicates: true,
          );
        } else {
          await _client.from('customer_favorites').delete().eq('customer_id', customerId).eq('catalog_item_id', itemId);
        }
      });

  // ---------- ordering ----------
  Future<Json> pickupSlots(String storeId, {int dayOffset = 0}) async =>
      asJson(await _rpc<Object?>('get_pickup_slots', {'p_store_id': storeId, 'p_day_offset': dayOffset}));

  Future<Json> quote(Json payload) async => asJson(await _rpc<Object?>('quote_cart', {'p_payload': {...payload, 'brand_id': brandId}}));

  Future<Json> placeOrder(Json payload) async =>
      asJson(await _rpc<Object?>('place_order', {'p_payload': {...payload, 'brand_id': brandId}}));

  Future<Json> order(String orderId, {String? guestToken}) async =>
      asJson(await _rpc<Object?>('get_order', {'p_order_id': orderId, 'p_guest_token': guestToken}));

  Future<List<Json>> myOrders({String? guestToken, int limit = 20}) async =>
      asJsonList(await _rpc<Object?>('get_my_orders', {'p_brand_id': brandId, 'p_guest_token': guestToken, 'p_limit': limit}));

  Future<Json> curbsideCheckIn(String orderId, {String? vehicle, String? spot, String? guestToken}) async =>
      asJson(await _rpc<Object?>('curbside_check_in', {'p_order_id': orderId, 'p_vehicle': vehicle, 'p_spot': spot, 'p_guest_token': guestToken}));

  Future<Json> reportIssue(String orderId, String category, {String? description, String? guestToken}) async =>
      asJson(await _rpc<Object?>('report_order_issue', {
        'p_order_id': orderId,
        'p_category': category,
        'p_description': description,
        'p_guest_token': guestToken,
      }));

  /// Live order updates. Members get Supabase Realtime (RLS-filtered); guests poll every 5 s.
  Stream<Json> watchOrder(String orderId, {String? guestToken}) {
    late final StreamController<Json> ctrl;
    Timer? poll;
    RealtimeChannel? channel;
    Future<void> refresh() async {
      try {
        ctrl.add(await order(orderId, guestToken: guestToken));
      } catch (e) {
        if (!ctrl.isClosed) ctrl.addError(e);
      }
    }

    ctrl = StreamController<Json>(
      onListen: () {
        refresh();
        if (currentUser != null) {
          channel = _client
              .channel('order-$orderId')
              .onPostgresChanges(
                event: PostgresChangeEvent.update,
                schema: 'public',
                table: 'orders',
                filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'id', value: orderId),
                callback: (_) => refresh(),
              )
              .subscribe();
        }
        poll = Timer.periodic(Duration(seconds: currentUser != null ? 20 : 5), (_) => refresh());
      },
      onCancel: () async {
        poll?.cancel();
        if (channel != null) await _client.removeChannel(channel!);
      },
    );
    return ctrl.stream;
  }

  // ---------- group orders ----------
  Future<Json> createGroup({required String storeId, required String hostName, String? guestToken}) async =>
      asJson(await _rpc<Object?>('create_group_order', {
        'p_brand_id': brandId,
        'p_store_id': storeId,
        'p_host_name': hostName,
        'p_guest_token': guestToken,
      }));

  Future<Json> joinGroup(String code, String name) async =>
      asJson(await _rpc<Object?>('join_group_order', {'p_brand_id': brandId, 'p_code': code, 'p_name': name}));

  Future<Json> setGroupItems(String code, String token, List<Json> items, {bool done = false}) async =>
      asJson(await _rpc<Object?>('set_group_items', {
        'p_brand_id': brandId,
        'p_code': code,
        'p_participant_token': token,
        'p_items': items,
        'p_done': done,
      }));

  Future<Json> group(String code, String token) async =>
      asJson(await _rpc<Object?>('get_group_order', {'p_brand_id': brandId, 'p_code': code, 'p_participant_token': token}));

  Future<Json> lockGroup(String code, String token, {bool lock = true}) async =>
      asJson(await _rpc<Object?>('lock_group_order', {'p_brand_id': brandId, 'p_code': code, 'p_participant_token': token, 'p_lock': lock}));

  // ---------- gift cards & wallet ----------
  Future<Json> checkGiftCard(String number, String pin) async =>
      asJson(await _rpc<Object?>('check_gift_card', {'p_brand_id': brandId, 'p_number': number, 'p_pin': pin}));

  Future<Json> issueWalletPass(String platform) async =>
      asJson(await _rpc<Object?>('issue_wallet_pass', {'p_brand_id': brandId, 'p_platform': platform}));

  // ---------- app settings (branding, holiday themes, content, concierge, features) ----------
  Future<Json> appConfig() async => asJson(await _rpc<Object?>('app_config', {'p_brand_id': brandId}));

  // ---------- online checkout ----------
  Future<Json> checkoutStatus(String sessionRef) async => asJson(await _rpc<Object?>('checkout_status', {'p_session_ref': sessionRef}));

  /// Simulated checkouts only (the test stand-in). outcome: PAID, DECLINED or CANCELLED.
  Future<Json> checkoutSimulate(String sessionRef, String outcome) async =>
      asJson(await _rpc<Object?>('checkout_simulate', {'p_session_ref': sessionRef, 'p_outcome': outcome}));

  Future<Json> checkoutCancel(String sessionRef) async => asJson(await _rpc<Object?>('checkout_cancel', {'p_session_ref': sessionRef}));

  /// Live checkouts: opens the payment page (action create) or asks the provider again (action verify).
  /// [provider] is the checkout's own: PAYMENTS (the payment service) or TOAST_CHECKOUT.
  Future<Json> checkoutLive(String sessionRef, String action, {String? provider}) => guard(() async {
        final r = await _client.functions.invoke(provider == 'PAYMENTS' ? 'pcd-pay' : 'toast-checkout', body: {'action': action, 'session_ref': sessionRef});
        final d = asJson(r.data);
        if (d['error'] is String) throw QsrApiException(d['error'] as String);
        return d;
      });

  // ---------- reservations (OpenTable) ----------
  Future<Json> availability(String storeId, DateTime date, int party) async {
    final d = '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    final r = asJson(await _rpc<Object?>('reservation_availability', {'p_store_id': storeId, 'p_date': d, 'p_party_size': party}));
    if (r['use_function'] == true) {
      return guard(() async {
        final f = await _client.functions.invoke('opentable',
            body: {'action': 'availability', 'brand_id': brandId, 'store_id': storeId, 'date': d, 'party_size': party});
        return asJson(f.data);
      });
    }
    return r;
  }

  Future<Json> bookReservation(Json p) async => asJson(await _rpc<Object?>('book_reservation', {'p': {...p, 'brand_id': brandId}}));
  Future<List<Json>> myReservations({String? guestToken}) async =>
      asJsonList(await _rpc<Object?>('my_reservations', {'p_brand_id': brandId, 'p_guest_token': guestToken}));
  Future<Json> reservation(String id, {String? guestToken}) async =>
      asJson(await _rpc<Object?>('get_reservation', {'p_reservation_id': id, 'p_guest_token': guestToken}));
  Future<Json> cancelReservation(String id, {String? guestToken, String? reason}) async =>
      asJson(await _rpc<Object?>('cancel_reservation', {'p_reservation_id': id, 'p_guest_token': guestToken, 'p_reason': reason}));

  // ---------- rewards ----------
  Future<Json> redeemReward(String rewardId) async =>
      asJson(await _rpc<Object?>('redeem_reward_voucher', {'p_brand_id': brandId, 'p_reward_id': rewardId}));
  Future<List<Json>> myVouchers() async => asJsonList(await _rpc<Object?>('my_vouchers', {'p_brand_id': brandId}));
}
