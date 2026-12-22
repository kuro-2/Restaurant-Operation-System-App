import 'dart:async';
import 'dart:collection';
import 'dart:math';
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'errors.dart';
import 'models.dart';

/// Restaurant-app endpoints. Every call is role-checked server-side (`app.require_operator`).
class OperatorApi {
  OperatorApi({SupabaseClient? client}) : _client = client ?? QsrConfig.client;

  final SupabaseClient _client;

  Future<T> _rpc<T>(String fn, [Map<String, dynamic>? params]) => guard(() async {
        final r = await _client.rpc(fn, params: params);
        // Some RPCs return {__error} instead of raising, so a counted failure (e.g. a wrong gift card PIN) is kept.
        if (r is Map && r['__error'] is String) throw QsrApiException(r['__error'] as String);
        return r as T;
      });
  Future<Json> _obj(String fn, [Map<String, dynamic>? params]) async => asJson(await _rpc<Object?>(fn, params));

  User? get currentUser => _client.auth.currentUser;
  Stream<AuthState> get authChanges => _client.auth.onAuthStateChange;
  Future<void> signIn(String email, String password) =>
      guard(() => _client.auth.signInWithPassword(email: email.trim(), password: password));
  Future<void> signOut() => guard(() => _client.auth.signOut());
  Future<void> sendPasswordReset(String email) => guard(() => _client.auth.resetPasswordForEmail(email.trim()));

  /// Finishes a reset with the 6-digit code from the email (the "Reset password" template must include {{ .Token }}).
  /// Works on phones without deep links; the user is signed in afterwards.
  Future<void> resetPasswordWithCode(String email, String code, String newPassword) => guard(() async {
        await _client.auth.verifyOTP(email: email.trim(), token: code.trim(), type: OtpType.recovery);
        await _client.auth.updateUser(UserAttributes(password: newPassword));
      });

  /// Brands/stores this login can operate.
  Future<List<Json>> bootstrap() async => asJsonList(await _rpc<Object?>('operator_bootstrap'));

  Future<Json> dashboard(String storeId) => _obj('op_dashboard', {'p_store_id': storeId});
  /// The most op_orders sends at once (the board asks for all of it).
  static const activeOrdersLimit = 200;

  /// op_orders. ACTIVE comes most urgent first (promised time, then placed time). The result is an
  /// [OrderPage]: a list of orders that also says whether the server held more back. Totals and
  /// payment amounts are null below store manager.
  Future<List<Json>> orders(String storeId, {String scope = 'ACTIVE', int limit = activeOrdersLimit}) async =>
      OrderPage.parse(await _rpc<Object?>('op_orders', {'p_store_id': storeId, 'p_scope': scope, 'p_limit': limit, 'p_envelope': true}), limit: limit);
  Future<Json> order(String orderId) => _obj('get_order', {'p_order_id': orderId});
  Future<Json> advance(String orderId, String toStatus, {String? note}) =>
      _obj('op_advance_order', {'p_order_id': orderId, 'p_to_status': toStatus, 'p_note': note});

  Future<Json> storeControls(String storeId, {bool? isOpen, int? snoozeMinutes, int? busyExtra}) => _obj('op_set_store_controls', {
        'p_store_id': storeId,
        'p_is_open': isOpen,
        'p_snooze_minutes': snoozeMinutes,
        'p_busy_extra': busyExtra,
      });
  /// What the rush controls and capacity form start from (kitchen staff and up): `{is_open, snooze_until,
  /// busy_extra_minutes, max_orders_per_slot, max_points_per_slot, curbside_only, accepting, closes_next_day}`.
  Future<Json> readStoreControls(String storeId) => _obj('op_store_controls', {'p_store_id': storeId});
  Future<Json> setCapacity(String storeId, int maxOrders, int maxPoints, {bool curbsideOnly = false}) => _obj('op_set_capacity', {
        'p_store_id': storeId,
        'p_max_orders': maxOrders,
        'p_max_points': maxPoints,
        'p_curbside_only': curbsideOnly,
      });

  Future<Json> menu(String storeId) => _obj('op_menu', {'p_store_id': storeId});
  Future<Json> setStock(String storeId, String itemId, String status, {int? quantity}) =>
      _obj('op_set_stock', {'p_store_id': storeId, 'p_item_id': itemId, 'p_status': status, 'p_quantity': quantity});
  /// Store-level only: `store_price_cents` (null = use the menu price) and `is_visible`.
  Future<Json> updateItem(String storeId, String itemId, Json patch) =>
      _obj('op_update_item', {'p_store_id': storeId, 'p_item_id': itemId, 'p_patch': patch});

  // ---- Team and opening hours ----
  Future<Json> team(String storeId) => _obj('op_team', {'p_store_id': storeId});
  Future<Json> addStaff(String storeId, Json member) => _obj('op_add_staff', {'p_store_id': storeId, 'p_member': member});
  Future<Json> removeStaff(String storeId, String operatorId) => _obj('op_remove_staff', {'p_store_id': storeId, 'p_operator_id': operatorId});
  Future<Json> acceptInvite(String code) => _obj('op_accept_invite', {'p_code': code});
  Future<Json> setStoreHours(String storeId, List<Json> hours) => _obj('op_set_store_hours', {'p_store_id': storeId, 'p_hours': hours});

  /// Creates a staff account (for someone with an invite code). Returns true when they are signed in
  /// straight away, false when they first need to confirm their email.
  Future<bool> signUp(String email, String password) => guard(() async {
        final r = await _client.auth.signUp(email: email.trim(), password: password);
        return r.session != null;
      });

  // ---- Menu setup: one method per brand (MANUAL editor or POS_API import) ----
  Future<Json> menuSetup(String storeId) => _obj('op_menu_setup', {'p_store_id': storeId});
  Future<Json> setMenuSource(String storeId, String source) => _obj('op_set_menu_source', {'p_store_id': storeId, 'p_source': source});
  Future<Json> saveMenuItem(String storeId, Json item) => _obj('op_save_menu_item', {'p_store_id': storeId, 'p_item': item});
  Future<Json> removeMenuItem(String storeId, String itemId) => _obj('op_remove_menu_item', {'p_store_id': storeId, 'p_item_id': itemId});
  Future<Json> restoreMenuItem(String storeId, String itemId) => _obj('op_restore_menu_item', {'p_store_id': storeId, 'p_item_id': itemId});
  Future<Json> saveMenuCategory(String storeId, Json category) =>
      _obj('op_save_menu_category', {'p_store_id': storeId, 'p_category': category});
  Future<Json> removeMenuCategory(String storeId, String categoryId) =>
      _obj('op_remove_menu_category', {'p_store_id': storeId, 'p_category_id': categoryId});
  Future<Json> reorderMenuCategories(String storeId, List<String> ids) =>
      _obj('op_reorder_menu_categories', {'p_store_id': storeId, 'p_ids': ids});
  Future<Json> saveOptionGroup(String storeId, Json group) => _obj('op_save_option_group', {'p_store_id': storeId, 'p_group': group});
  Future<Json> removeOptionGroup(String storeId, String groupId) =>
      _obj('op_remove_option_group', {'p_store_id': storeId, 'p_group_id': groupId});
  Future<Json> createMenuApiKey(String storeId, String label) => _obj('op_create_menu_api_key', {'p_store_id': storeId, 'p_label': label});
  Future<Json> revokeMenuApiKey(String storeId, String keyId) => _obj('op_revoke_menu_api_key', {'p_store_id': storeId, 'p_key_id': keyId});
  Future<Json> addReward(String brandId, Json reward) => _obj('op_add_reward', {'p_brand_id': brandId, 'p_reward': reward});

  /// Uploads a menu photo to the public `menu-images` bucket under the brand's folder
  /// (only that brand's HQ admins may write there) and returns its public address.
  Future<String> uploadMenuPhoto(String brandId, Uint8List bytes) => guard(() async {
        final type = imageTypeOf(bytes);
        if (type == null) throw const QsrApiException('Use a JPG, PNG or WebP photo.');
        if (bytes.length > 3 * 1024 * 1024) throw const QsrApiException('That photo is over 3 MB. Pick a smaller one.');
        final rnd = Random.secure();
        final name = List.generate(20, (_) => 'abcdefghijklmnopqrstuvwxyz0123456789'[rnd.nextInt(36)]).join();
        final path = '$brandId/$name.${type.ext}';
        final bucket = _client.storage.from('menu-images');
        await bucket.uploadBinary(path, bytes, fileOptions: FileOptions(contentType: type.mime, cacheControl: '31536000'));
        return bucket.getPublicUrl(path);
      });

  /// Deletes a photo this brand uploaded (best effort: a photo that is already gone is fine).
  Future<void> deleteMenuPhoto(String? url) async {
    final i = url?.indexOf('/menu-images/') ?? -1;
    if (url == null || i < 0) return;
    try {
      await _client.storage.from('menu-images').remove([Uri.decodeComponent(url.substring(i + '/menu-images/'.length))]);
    } catch (_) {}
  }

  /// Recognises JPG / PNG / WebP from the file's first bytes (not from its name).
  static ({String ext, String mime})? imageTypeOf(Uint8List b) {
    if (b.length > 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return (ext: 'jpg', mime: 'image/jpeg');
    if (b.length > 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return (ext: 'png', mime: 'image/png');
    if (b.length > 12 && b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 && b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50) {
      return (ext: 'webp', mime: 'image/webp');
    }
    return null;
  }

  /// The address a POS (or the restaurant's own system) posts its menu to.
  static String get menuImportUrl => '${QsrConfig.supabaseUrl}/rest/v1/rpc/menu_api_import';

  Future<Json> createPromo(String storeId, Json payload) => _obj('op_create_promo', {'p_store_id': storeId, 'p_payload': payload});
  Future<Json> reviewPromo(String promoId, bool approve) => _obj('op_review_promo', {'p_promo_id': promoId, 'p_approve': approve});
  Future<Json> togglePromo(String promoId, bool active) => _obj('op_toggle_promo', {'p_promo_id': promoId, 'p_active': active});

  Future<Json> refund(String orderId, {required String scope, required String reason, int? amountCents, String? note}) => _obj('op_create_refund', {
        'p_order_id': orderId,
        'p_scope': scope,
        'p_reason': reason,
        'p_amount_cents': amountCents,
        'p_note': note,
      });
  /// Staff finished a refund by hand in Toast. [reference] (optional) is Toast's refund or check number.
  Future<Json> markToastRefundDone(String refundId, {String? reference}) => _obj('op_mark_toast_refund_done', {
        'p_refund_id': refundId,
        'p_reference': (reference ?? '').trim().isEmpty ? null : reference!.trim(),
      });

  /// Payments that need a person (shift lead and up): `{refunds_to_finish[], late_payments[],
  /// amount_mismatches[], awaiting_payment}`.
  Future<Json> paymentIssues(String storeId) => _obj('op_payment_issues', {'p_store_id': storeId});

  Future<Json> posStatus(String storeId) => _obj('op_pos_status', {'p_store_id': storeId});
  Future<Json> posSettings(String storeId, Json patch) => _obj('op_pos_settings', {'p_store_id': storeId, 'p_patch': patch});
  Future<Json> retryPos(String orderId) => _obj('op_retry_pos_handoff', {'p_order_id': orderId});
  Future<Json> fallbackPrint(String orderId) => _obj('op_fallback_print', {'p_order_id': orderId});
  Future<Json> autoRefundFailed(String orderId) => _obj('op_auto_refund_failed', {'p_order_id': orderId});
  Future<Json> runMenuSync(String storeId) => _obj('op_run_menu_sync', {'p_store_id': storeId});
  Future<Json> courierSeal(String orderId, String courier) => _obj('op_courier_seal', {'p_order_id': orderId, 'p_courier_name': courier});

  Future<List<Json>> customers(String brandId, {String? query}) async =>
      asJsonList(await _rpc<Object?>('op_customers', {'p_brand_id': brandId, 'p_query': query}));
  Future<Json> adjustPoints(String customerId, int delta, String reason) =>
      _obj('op_adjust_points', {'p_customer_id': customerId, 'p_delta': delta, 'p_reason': reason});
  Future<Json> tickets(String storeId) => _obj('op_tickets', {'p_store_id': storeId});
  Future<Json> resolveTicket(String ticketId, String resolution, {int creditPoints = 0}) =>
      _obj('op_resolve_ticket', {'p_ticket_id': ticketId, 'p_resolution': resolution, 'p_credit_points': creditPoints});

  Future<Json> storeAdmin(String storeId) => _obj('op_store_admin', {'p_store_id': storeId});
  Future<Json> publishTheme(String brandId, Json payload) => _obj('op_publish_theme', {'p_brand_id': brandId, 'p_payload': payload});
  Future<Json> updateLoyalty(String brandId, Json patch) => _obj('op_update_loyalty', {'p_brand_id': brandId, 'p_patch': patch});
  Future<Json> settlement(String storeId, String periodCode, DateTime start, DateTime end) => _obj('op_generate_settlement', {
        'p_store_id': storeId,
        'p_period_code': periodCode,
        'p_start': start.toUtc().toIso8601String(),
        'p_end': end.toUtc().toIso8601String(),
      });
  Future<Json> salesReport(String storeId, DateTime from, DateTime to) => _obj('op_sales_report', {
        'p_store_id': storeId,
        'p_from': _date(from),
        'p_to': _date(to),
      });
  static String _date(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  Future<Json> issueGiftCard(String storeId, int amountCents) =>
      _obj('op_issue_gift_card', {'p_store_id': storeId, 'p_amount_cents': amountCents});

  /// Fires [onChange] whenever an order for this store is inserted/updated (kitchen board, curbside queue).
  RealtimeChannel watchStore(String storeId, void Function() onChange) => _client
      .channel('store-$storeId')
      .onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'orders',
        filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'store_id', value: storeId),
        callback: (_) => onChange(),
      )
      .onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'customer_support_tickets',
        callback: (_) => onChange(),
      )
      .subscribe();

  Future<void> unwatch(RealtimeChannel channel) => _client.removeChannel(channel);

  // ---------- app studio: every setting the two apps read (branding, holidays, content, concierge, features) ----------
  Future<Json> appConfig(String brandId) => _obj('op_app_config', {'p_brand_id': brandId});
  Future<Json> publicAppConfig(String brandId) => _obj('app_config', {'p_brand_id': brandId});
  Future<Json> publicAppConfigBySlug(String slug) => _obj('app_config_by_slug', {'p_slug': slug});
  Future<Json> saveAppConfig(String brandId, String section, Json data, {int? expectedVersion, String? note}) => _obj('op_save_app_config',
      {'p_brand_id': brandId, 'p_section': section, 'p_data': data, 'p_expected_version': expectedVersion, 'p_note': note});
  Future<List<Json>> appConfigHistory(String brandId, String section) async =>
      asJsonList(await _rpc<Object?>('op_app_config_history', {'p_brand_id': brandId, 'p_section': section}));
  Future<Json> restoreAppConfig(String brandId, String section, int version) =>
      _obj('op_restore_app_config', {'p_brand_id': brandId, 'p_section': section, 'p_version': version});

  /// Uploads a logo, picture or video to the public `brand-assets` bucket and returns its address.
  Future<String> uploadBrandAsset(String brandId, Uint8List bytes, {String? fileName}) => guard(() async {
        final type = imageTypeOf(bytes) ?? _otherType(bytes, fileName);
        if (type == null) throw const QsrApiException('Use a PNG, JPG, WebP, SVG or MP4 file.');
        if (bytes.length > 20 * 1024 * 1024) throw const QsrApiException('That file is over 20 MB.');
        final rnd = Random.secure();
        final name = List.generate(20, (_) => 'abcdefghijklmnopqrstuvwxyz0123456789'[rnd.nextInt(36)]).join();
        final path = '$brandId/$name.${type.ext}';
        final bucket = _client.storage.from('brand-assets');
        await bucket.uploadBinary(path, bytes, fileOptions: FileOptions(contentType: type.mime, cacheControl: '31536000'));
        return bucket.getPublicUrl(path);
      });

  static ({String ext, String mime})? _otherType(Uint8List b, String? name) {
    final n = (name ?? '').toLowerCase();
    if (b.length > 8 && b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70) return (ext: 'mp4', mime: 'video/mp4');
    if (b.length > 6 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) return (ext: 'gif', mime: 'image/gif');
    if (n.endsWith('.svg') || (b.length > 5 && String.fromCharCodes(b.take(200)).contains('<svg'))) return (ext: 'svg', mime: 'image/svg+xml');
    return null;
  }

  // ---------- rewards ----------
  Future<Json> loyaltySettings(String brandId) => _obj('op_loyalty_settings', {'p_brand_id': brandId});
  Future<Json> saveLoyalty(String brandId, Json patch) => _obj('op_save_loyalty', {'p_brand_id': brandId, 'p': patch});
  Future<Json> saveReward(String brandId, Json reward) => _obj('op_save_reward', {'p_brand_id': brandId, 'p': reward});
  Future<Json> useVoucher(String brandId, String code) => _obj('op_use_voucher', {'p_brand_id': brandId, 'p_code': code});

  // ---------- offers ----------
  Future<Json> offers(String brandId) => _obj('op_offers', {'p_brand_id': brandId});
  Future<Json> saveOffer(String brandId, Json offer) => _obj('op_save_offer', {'p_brand_id': brandId, 'p': offer});

  // ---------- Toast, OpenTable, Guest 360 ----------
  Future<Json> integrations(String brandId) => _obj('op_integrations', {'p_brand_id': brandId});
  Future<Json> saveIntegration(String brandId, String? storeId, String provider, {String? mode, Json? settings, int? interval}) => _obj('op_save_integration',
      {'p_brand_id': brandId, 'p_store_id': storeId, 'p_provider': provider, 'p_mode': mode, 'p_settings': settings, 'p_interval': interval});
  /// Stores a key in the server's vault. It is never sent back: only a "…last4" hint is shown.
  Future<Json> setIntegrationSecret(String brandId, String? storeId, String provider, String key, String value) => _obj('op_set_integration_secret',
      {'p_brand_id': brandId, 'p_store_id': storeId, 'p_provider': provider, 'p_key': key, 'p_value': value});
  Future<Json> syncToastMenu(String storeId) => _obj('op_sync_toast_menu', {'p_store_id': storeId});
  /// `{ok, skipped, queued, message}`: [message] is a plain sentence to show staff as it is.
  Future<Json> syncOpenTable(String storeId) => _obj('op_sync_opentable', {'p_store_id': storeId});
  Future<Json> guest360Backfill(String brandId) => _obj('op_guest360_backfill', {'p_brand_id': brandId});
  Future<Json> guest360PushNow(String brandId) => _obj('op_guest360_push_now', {'p_brand_id': brandId});

  // ---------- reservations ----------
  /// One or more days of the book. With no [from] the server picks the store's current business
  /// day (4 AM to 4 AM in the store's timezone); the result says which `date` and `timezone`.
  Future<Json> reservations(String storeId, {DateTime? from, int days = 1}) => _obj('op_reservations', {
        'p_store_id': storeId,
        'p_from': from == null ? null : '${from.year.toString().padLeft(4, '0')}-${from.month.toString().padLeft(2, '0')}-${from.day.toString().padLeft(2, '0')}',
        'p_days': days,
      });
  /// The booking after the change, with `sent_to_opentable` true only when OpenTable was written to.
  Future<Json> updateReservation(String reservationId, Json patch) => _obj('op_update_reservation', {'p_reservation_id': reservationId, 'p_patch': patch});

  // ---------- The Cut: invitation-only membership ----------
  /// Invites a guest to The Cut (store manager and up). Returns `{code, expires_at}`; the code is
  /// never shown again, so hand it over straight away.
  Future<Json> inviteMember(String brandId, String email, {String? name}) => _obj('op_invite_member', {
        'p_brand_id': brandId,
        'p_email': email.trim().toLowerCase(),
        'p_name': (name ?? '').trim().isEmpty ? null : name!.trim(),
      });

  /// Invitations sent for this brand (store manager and up), newest first. Codes are not included.
  Future<List<Json>> memberInvitations(String brandId) async {
    final r = await _rpc<Object?>('op_member_invitations', {'p_brand_id': brandId});
    if (r is Map) return asJsonList(r['invitations'] ?? r['items']);
    return asJsonList(r);
  }

  /// Staff phone / walk-in booking (shift lead and up). [booking] = {name, phone, email?, party_size,
  /// start_at, source 'PHONE'|'WALK_IN', notes?, table_label?}. Never charges a cover.
  Future<Json> createReservation(String storeId, Json booking) => _obj('op_create_reservation', {'p_store_id': storeId, 'p': booking});

  /// Private-event inquiries from the guest app (shift lead and up), newest first.
  Future<List<Json>> eventInquiries(String brandId, {String? storeId, String? status}) async {
    final r = await _rpc<Object?>('op_event_inquiries', {'p_brand_id': brandId, 'p_store_id': storeId, 'p_status': status});
    if (r is Map) return asJsonList(r['inquiries'] ?? r['items']);
    return asJsonList(r);
  }

  /// Moves an inquiry on: NEW → CONTACTED → BOOKED / CLOSED, with an optional staff note.
  Future<Json> updateEventInquiry(String id, String status, {String? note}) => _obj('op_update_event_inquiry', {
        'p_id': id,
        'p_status': status,
        'p_note': (note ?? '').trim().isEmpty ? null : note!.trim(),
      });

}

/// One page of op_orders: the orders, plus whether the server held more back. The server sends
/// either a bare list (older) or `{orders, has_more}`; a bare list that fills the limit counts as
/// possibly more.
class OrderPage extends UnmodifiableListView<Json> {
  OrderPage(super.source, {this.hasMore = false});
  final bool hasMore;

  static OrderPage parse(Object? r, {required int limit}) {
    if (r is Map) {
      final list = asJsonList(r['orders'] ?? r['items']);
      return OrderPage(list, hasMore: r['has_more'] == true);
    }
    final list = asJsonList(r);
    return OrderPage(list, hasMore: list.length >= limit);
  }
}
