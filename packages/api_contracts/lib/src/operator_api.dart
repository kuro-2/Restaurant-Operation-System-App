import 'dart:async';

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
  Future<List<Json>> orders(String storeId, {String scope = 'ACTIVE', int limit = 60}) async =>
      asJsonList(await _rpc<Object?>('op_orders', {'p_store_id': storeId, 'p_scope': scope, 'p_limit': limit}));
  Future<Json> order(String orderId) => _obj('get_order', {'p_order_id': orderId});
  Future<Json> advance(String orderId, String toStatus, {String? note}) =>
      _obj('op_advance_order', {'p_order_id': orderId, 'p_to_status': toStatus, 'p_note': note});

  Future<Json> storeControls(String storeId, {bool? isOpen, int? snoozeMinutes, int? busyExtra}) => _obj('op_set_store_controls', {
        'p_store_id': storeId,
        'p_is_open': isOpen,
        'p_snooze_minutes': snoozeMinutes,
        'p_busy_extra': busyExtra,
      });
  Future<Json> setCapacity(String storeId, int maxOrders, int maxPoints, {bool curbsideOnly = false}) => _obj('op_set_capacity', {
        'p_store_id': storeId,
        'p_max_orders': maxOrders,
        'p_max_points': maxPoints,
        'p_curbside_only': curbsideOnly,
      });

  Future<Json> menu(String storeId) => _obj('op_menu', {'p_store_id': storeId});
  Future<Json> setStock(String storeId, String itemId, String status, {int? quantity}) =>
      _obj('op_set_stock', {'p_store_id': storeId, 'p_item_id': itemId, 'p_status': status, 'p_quantity': quantity});
  Future<Json> updateItem(String storeId, String itemId, Json patch) =>
      _obj('op_update_item', {'p_store_id': storeId, 'p_item_id': itemId, 'p_patch': patch});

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
  Future<Json> markToastRefundDone(String refundId) => _obj('op_mark_toast_refund_done', {'p_refund_id': refundId});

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
}
