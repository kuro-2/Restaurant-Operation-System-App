// The Concierge books under the same cover rule as Reserve, never picks a time for the guest,
// and never books twice on a double tap.
import 'package:customer_mobile/pcd/screens/concierge.dart';
import 'package:customer_mobile/pcd/screens/reserve.dart' show requestedWait, requestedPoll;
import 'package:flutter_test/flutter_test.dart';

import 'reserve_fake_backend_test.dart';

void main() {
  setUp(() {
    requestedWait = Duration.zero;
    requestedPoll = const Duration(milliseconds: 10);
  });

  testWidgets('a time that is not open is offered, not booked; tapping the offer books it', (t) async {
    final fake = FakeApi()..availabilityDelay = const Duration(milliseconds: 400); // OpenTable takes a moment
    await pumpPcd(t, const ConciergeScreen(ask: 'Book Prime29 tonight at 7:30pm for 2'), fake: fake);
    await settle(t);
    expect(find.text('CONFIRM'), findsOneWidget);
    await t.tap(find.text('CONFIRM'));
    await t.tap(find.text('CONFIRM'), warnIfMissed: false); // a double tap
    await settle(t);
    expect(fake.calls.where((c) => c == 'availability'), hasLength(1));
    expect(fake.bookCalls, isEmpty, reason: 'never books a different time without asking');
    expect(find.textContaining('The closest times are'), findsOneWidget);
    await t.tap(find.text('7:00 PM'));
    await settle(t);
    expect(fake.bookCalls, hasLength(1));
    expect(find.textContaining('Booked at Prime29 Steakhouse'), findsOneWidget);
    await done(t);
  });

  testWidgets('a cover is shown first and paid on Toast before OpenTable books it', (t) async {
    final fake = FakeApi(depositPerGuest: 2500);
    await pumpPcd(t, const ConciergeScreen(ask: 'Book Prime29 tonight at 7pm for 2'), fake: fake);
    await settle(t);
    await t.tap(find.text('CONFIRM'));
    await settle(t);
    expect(fake.bookCalls, isEmpty, reason: 'the guest sees the deposit before anything is booked');
    expect(find.textContaining('CONTINUE TO DEPOSIT · \$50.00'), findsOneWidget);
    await t.tap(find.textContaining('CONTINUE TO DEPOSIT'));
    await settle(t);
    expect(find.textContaining('Pay with Toast'), findsOneWidget);
    await t.tap(find.text('PAY \$50.00'));
    await settle(t, frames: 20);
    expect(fake.bookCalls, hasLength(1));
    expect(fake.reservations['r1']!['status'], 'CONFIRMED');
    expect(find.textContaining('Booked at'), findsOneWidget);
    await done(t);
  });

  testWidgets('a declined deposit is reported, not booked', (t) async {
    final fake = FakeApi(depositPerGuest: 2500);
    await pumpPcd(t, const ConciergeScreen(ask: 'Book Prime29 tonight at 7pm for 2'), fake: fake);
    await settle(t);
    await t.tap(find.text('CONFIRM'));
    await settle(t);
    await t.tap(find.textContaining('CONTINUE TO DEPOSIT'));
    await settle(t);
    await t.tap(find.text('CARD DECLINED (TEST)'));
    await settle(t);
    await t.tap(find.text('CLOSE'));
    await settle(t);
    expect(find.textContaining('Booked at'), findsNothing);
    expect(find.textContaining('The deposit wasn\'t paid'), findsOneWidget);
    await done(t);
  });
}
