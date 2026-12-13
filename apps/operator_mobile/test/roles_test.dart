import 'package:flutter_test/flutter_test.dart';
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
}
