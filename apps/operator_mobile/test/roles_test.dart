import 'package:flutter_test/flutter_test.dart';
import 'package:operator_mobile/main.dart';
import 'package:operator_mobile/roles.dart';
import 'package:operator_mobile/state.dart';

StoreContext ctx(String role) => StoreContext(membership: {'role': role, 'brand_id': 'b', 'brand_name': 'Pip\'s'}, store: {'id': 's', 'is_training_mode': false});

void main() {
  test('role ladder matches the server (app.role_rank)', () {
    // Same numbers as app.role_rank: runner and kitchen share 20, franchise owner is 50.
    expect(StoreContext.rank, {'CURBSIDE_RUNNER': 20, 'KITCHEN_STAFF': 20, 'SHIFT_LEAD': 30, 'STORE_MANAGER': 40, 'FRANCHISE_OWNER': 50, 'BRAND_HQ_ADMIN': 60});
    expect(ctx('CURBSIDE_RUNNER').atLeast('KITCHEN_STAFF'), isTrue);
    expect(ctx('KITCHEN_STAFF').atLeast('CURBSIDE_RUNNER'), isTrue);
    expect(ctx('CURBSIDE_RUNNER').atLeast('SHIFT_LEAD'), isFalse);
    expect(ctx('CURBSIDE_RUNNER').isRunner, isTrue);
    expect(ctx('KITCHEN_STAFF').isRunner, isFalse);
    expect(ctx('FRANCHISE_OWNER').atLeast('STORE_MANAGER'), isTrue);
    expect(ctx('FRANCHISE_OWNER').atLeast('BRAND_HQ_ADMIN'), isFalse);
    expect(ctx('FRANCHISE_OWNER').isHq, isFalse);
    expect(ctx('SOMETHING_NEW').atLeast('CURBSIDE_RUNNER'), isFalse);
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
    expect(Perm.makeGoodLeadCapPoints, 2000); // op_create_refund MAKE_GOOD_CREDIT for leads
    expect(Perm.syncOpenTable, 'SHIFT_LEAD'); // op_sync_opentable
    expect(Perm.inviteMember, 'STORE_MANAGER'); // op_invite_member, op_member_invitations
    expect(Perm.seeMoney, 'STORE_MANAGER'); // op_orders totals / payments
    expect(Perm.finishToastRefund, 'SHIFT_LEAD'); // op_mark_toast_refund_done
    expect(Perm.adjustPoints, 'STORE_MANAGER'); // op_adjust_points
    expect(Perm.guests, 'SHIFT_LEAD'); // op_tickets
    expect(Perm.updateReservation, 'SHIFT_LEAD'); // op_update_reservation
    expect(Perm.storeControls, 'SHIFT_LEAD'); // op_set_store_controls
    expect(Perm.toggleOffer, 'STORE_MANAGER'); // op_toggle_promo (store offers)
    expect(Perm.posStatus, 'KITCHEN_STAFF'); // op_pos_status
    expect(Perm.paymentIssues, 'SHIFT_LEAD'); // op_payment_issues
    expect(Perm.readControls, 'KITCHEN_STAFF'); // op_store_controls
    expect(Perm.capacity, 'STORE_MANAGER'); // op_set_capacity
    expect(Perm.createReservation, 'SHIFT_LEAD'); // op_create_reservation
    expect(Perm.eventInquiries, 'SHIFT_LEAD'); // op_event_inquiries, op_update_event_inquiry
    expect(Perm.keepDeposit, 'STORE_MANAGER'); // op_update_reservation keep_deposit
    expect(Perm.editConnections, 'BRAND_HQ_ADMIN'); // op_save_integration
  });

  test('who sees which workspace tab', () {
    List<String> tabs(String role) => [for (final d in workspaceDestinations(ctx(role))) d.id];
    // op_menu needs KITCHEN_STAFF (20), which a runner (20) meets. A franchise owner gets every tab.
    for (final r in ['CURBSIDE_RUNNER', 'KITCHEN_STAFF', 'SHIFT_LEAD', 'STORE_MANAGER', 'FRANCHISE_OWNER', 'BRAND_HQ_ADMIN']) {
      expect(tabs(r), ['home', 'orders', 'menu', 'guests', 'more'], reason: r);
    }
  });

  test('can() follows the ladder', () {
    expect(ctx('KITCHEN_STAFF').can(Perm.setStock), isFalse);
    expect(ctx('SHIFT_LEAD').can(Perm.setStock), isTrue);
    expect(ctx('SHIFT_LEAD').can(Perm.adjustPoints), isFalse);
    expect(ctx('BRAND_HQ_ADMIN').can(Perm.adjustPoints), isTrue);
    expect(ctx('FRANCHISE_OWNER').can(Perm.adjustPoints), isTrue);
    expect(ctx('FRANCHISE_OWNER').seesMoney, isTrue);
    expect(ctx('SHIFT_LEAD').seesMoney, isFalse);
  });
}
