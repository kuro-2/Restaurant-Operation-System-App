// The Cut: forgotten password is reset with the 6-digit code from the email (works on phones).
import 'package:customer_mobile/pcd/live.dart';
import 'package:customer_mobile/pcd/screens/cut.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'reserve_fake_backend_test.dart';

class AuthFake extends FakeApi {
  @override
  Future<void> signIn(String email, String password) async => authCalls.add('signIn:$email:$password');
}

void main() {
  testWidgets('forgot password: code, new password, signed in', (t) async {
    final fake = AuthFake();
    await pumpPcd(t, const CutSignIn(), fake: fake, live: const Live());
    await t.tap(find.text('SIGN IN'));
    await settle(t, frames: 3);
    await t.enterText(find.byType(TextField).first, 'rachel@example.com');
    await t.tap(find.text('Forgot password?'));
    await settle(t, frames: 3);
    expect(fake.authCalls, ['reset:rachel@example.com']);
    expect(find.textContaining('6-digit code to rachel@example.com'), findsOneWidget);
    expect(find.textContaining('link'), findsNothing);

    final fields = find.byType(TextField);
    await t.enterText(fields.at(0), '123456');
    await t.enterText(fields.at(1), 'newpass12');
    await t.enterText(fields.at(2), 'newpass13');
    await t.tap(find.text('SET NEW PASSWORD'));
    await settle(t, frames: 3);
    expect(find.text('The passwords don\'t match.'), findsOneWidget);
    await t.enterText(fields.at(2), 'newpass12');
    await t.tap(find.text('SET NEW PASSWORD'));
    await settle(t, frames: 3);
    expect(fake.authCalls, ['reset:rachel@example.com', 'code:rachel@example.com:123456:newpass12', 'signIn:rachel@example.com:newpass12']);
    await done(t);
  });
}
