// Who may do what in PCD Kitchen. Each entry is the lowest role the server accepts for the
// action (app.require_operator in supabase/migrations), so a button is only shown to people
// whose tap will work. When a server minimum changes, change it here: test/roles_test.dart
// pins every entry so the two cannot drift silently.
import 'state.dart';

class Perm {
  Perm._();

  /// op_menu: the Menu tab (items, offers, rewards).
  static const viewMenu = 'KITCHEN_STAFF';

  /// op_set_stock: 86 an item, set a count, put it back in stock.
  static const setStock = 'SHIFT_LEAD';

  /// op_retry_pos_handoff + op_fallback_print: rescue an order the POS did not take.
  static const rescue = 'SHIFT_LEAD';

  /// op_create_refund up to $20 (bigger and full refunds need [bigRefund]).
  static const refund = 'SHIFT_LEAD';
  static const bigRefund = 'STORE_MANAGER';
  static const refundLeadCapCents = 2000;

  /// op_mark_toast_refund_done: confirm a refund was finished in Toast.
  static const finishToastRefund = 'SHIFT_LEAD';

  /// op_adjust_points: add or remove a member's points.
  static const adjustPoints = 'STORE_MANAGER';

  /// op_tickets: guest issues and the refunds list.
  static const guests = 'SHIFT_LEAD';

  /// op_update_reservation: arrive, seat, finish, cancel, set table.
  static const updateReservation = 'SHIFT_LEAD';

  /// op_set_store_controls: open/close, pause, busy time.
  static const storeControls = 'SHIFT_LEAD';

  /// op_toggle_promo: switch a store offer on or off.
  static const toggleOffer = 'STORE_MANAGER';

  /// op_pos_status: the POS connection screen.
  static const posStatus = 'KITCHEN_STAFF';
}

extension Can on StoreContext {
  bool can(String perm) => atLeast(perm);
}
