import 'package:flutter_test/flutter_test.dart';
import 'package:operator_mobile/main.dart';
import 'package:operator_mobile/roles.dart';
import 'package:operator_mobile/state.dart';

StoreContext ctx(String role) => StoreContext(membership: {'role': role, 'brand_id': 'b', 'brand_name': 'Pip\'s'}, store: {'id': 's', 'is_training_mode': false});

void main() {
  test('role ladder matches the server (app.require_operator)', () {
    expect(ctx('CURBSIDE_RUNNER').atLeast('KITCHEN_STAFF'), isFalse);
    expect(ctx('KITCHEN_STAFF').atLeast('KITCHEN_STAFF'), isTrue);
    expect(ctx('SHIFT_LEAD').atLeast('STORE_MANAGER'), isFalse);
    expect(ctx('STORE_MANAGER').atLeast('SHIFT_LEAD'), isTrue);
    expect(ctx('BRAND_HQ_ADMIN').isHq, isTrue);
    expect(ctx('STORE_MANAGER').isHq, isFalse);
  });

  // Each value is the minimum role in the RPC's app.require_operator call. If the server changes,
  // this test and lib/roles.dart change together, so buttons never promise what the server refuses.
  test('UI gates match the server minimum role for each RPC', () {
    expect(Perm.viewMenu, 'KITCHEN_STAFF'); // op_menu
    expect(Perm.setStock, 'SHIFT_LEAD'); // op_set_stock
    expect(Perm.rescue, 'SHIFT_LEAD'); // op_retry_pos_handoff, op_fallback_print
    expect(Perm.refund, 'SHIFT_LEAD'); // op_create_refund up to $20
    expect(Perm.bigRefund, 'STORE_MANAGER'); // op_create_refund over $20 or FULL
    expect(Perm.refundLeadCapCents, 2000);
    expect(Perm.finishToastRefund, 'SHIFT_LEAD'); // op_mark_toast_refund_done
    expect(Perm.adjustPoints, 'STORE_MANAGER'); // op_adjust_points
    expect(Perm.guests, 'SHIFT_LEAD'); // op_tickets
    expect(Perm.updateReservation, 'SHIFT_LEAD'); // op_update_reservation
    expect(Perm.storeControls, 'SHIFT_LEAD'); // op_set_store_controls
    expect(Perm.toggleOffer, 'STORE_MANAGER'); // op_toggle_promo (store offers)
    expect(Perm.posStatus, 'KITCHEN_STAFF'); // op_pos_status
  });

  test('who sees which workspace tab', () {
    List<String> tabs(String role) => [for (final d in workspaceDestinations(ctx(role))) d.id];
    expect(tabs('CURBSIDE_RUNNER'), ['home', 'orders', 'guests', 'more']); // no Menu: op_menu refuses runners
    for (final r in ['KITCHEN_STAFF', 'SHIFT_LEAD', 'STORE_MANAGER', 'BRAND_HQ_ADMIN']) {
      expect(tabs(r), ['home', 'orders', 'menu', 'guests', 'more'], reason: r);
    }
  });

  test('can() follows the ladder', () {
    expect(ctx('KITCHEN_STAFF').can(Perm.setStock), isFalse);
    expect(ctx('SHIFT_LEAD').can(Perm.setStock), isTrue);
    expect(ctx('SHIFT_LEAD').can(Perm.adjustPoints), isFalse);
    expect(ctx('BRAND_HQ_ADMIN').can(Perm.adjustPoints), isTrue);
  });
}
