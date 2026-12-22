// Reserve: booking under PCD's cover rule against a fake backend.
import 'package:customer_mobile/pcd/data.dart' show pcdRpc;
import 'package:customer_mobile/pcd/screens/reserve.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'reserve_fake_backend_test.dart';

Future<void> openPrime29(WidgetTester t) async {
  await t.tap(find.text('RESERVE').first);
  await settle(t);
  expect(find.textContaining('Prime29 Steakhouse'), findsWidgets);
}

Finder pill(String startsWith) => find.byWidgetPredicate((w) => w is Text && (w.data ?? '').startsWith(startsWith));

void main() {
  setUp(() {
    requestedWait = Duration.zero;
    requestedPoll = const Duration(milliseconds: 10);
  });

  testWidgets('no cover: books straight on OpenTable and says booked only when CONFIRMED', (t) async {
    final rpc = pcdRpc;
    addTearDown(() => pcdRpc = rpc);
    pcdRpc = (fn, p) async => {'total_cents': 0}; // reservation_cover: no cover for this time
    final fake = FakeApi();
    await pumpPcd(t, const ReserveScreen(), fake: fake);
    await openPrime29(t);
    await t.tap(find.text('7:00 PM'));
    await t.pump();
    expect(find.text('No deposit needed for this time.'), findsOneWidget);
    await t.tap(pill('CONFIRM ·'));
    await settle(t);
    expect(fake.bookCalls, hasLength(1));
    expect(fake.calls.where((c) => c.startsWith('simulate')), isEmpty, reason: 'no payment step without a cover');
    expect(find.textContaining('You\'re booked'), findsOneWidget);
    expect(find.text('48211'), findsOneWidget);
    await done(t);
  });

  testWidgets('FAILED keeps the guest on the form with the reason', (t) async {
    final fake = FakeApi(bookStatus: 'FAILED');
    await pumpPcd(t, const ReserveScreen(), fake: fake);
    await openPrime29(t);
    await t.tap(find.text('7:00 PM'));
    await t.pump();
    await t.tap(pill('CONFIRM ·'));
    await settle(t);
    expect(find.textContaining('You\'re booked'), findsNothing);
    expect(find.textContaining('That time was taken while you were booking'), findsOneWidget);
    await done(t);
  });

  testWidgets('REQUESTED says the request is sent, not booked', (t) async {
    final fake = FakeApi(bookStatus: 'REQUESTED');
    await pumpPcd(t, const ReserveScreen(), fake: fake);
    await openPrime29(t);
    await t.tap(find.text('7:00 PM'));
    await t.pump();
    await t.tap(pill('CONFIRM ·'));
    await settle(t);
    expect(find.textContaining('Request sent'), findsOneWidget);
    expect(find.textContaining('You\'re booked'), findsNothing);
    await done(t);
  });

  testWidgets('cover: amount shown first, declined deposit is not booked, retry uses a new key and books after payment', (t) async {
    final fake = FakeApi(depositPerGuest: 2500);
    await pumpPcd(t, const ReserveScreen(), fake: fake);
    await openPrime29(t);
    expect(find.text('\$50.00'), findsWidgets, reason: 'the cover shows on the slot before booking');
    await t.tap(find.text('7:00 PM'));
    await t.pump();
    expect(find.textContaining('Deposit \$50.00 (\$25.00 × 2 guests)'), findsOneWidget);
    expect(find.textContaining('refunded automatically'), findsOneWidget);
    expect(pill('CONTINUE TO DEPOSIT · \$50.00'), findsOneWidget);

    await t.tap(pill('CONTINUE TO DEPOSIT'));
    await settle(t);
    expect(find.textContaining('Pay with Toast'), findsOneWidget);
    await t.tap(find.text('CARD DECLINED (TEST)'));
    await settle(t);
    await t.tap(find.text('CLOSE'));
    await settle(t);
    expect(find.textContaining('You\'re booked'), findsNothing);
    expect(find.textContaining('The deposit wasn\'t paid'), findsOneWidget);

    await t.tap(pill('CONTINUE TO DEPOSIT'));
    await settle(t);
    expect(fake.bookCalls, hasLength(2));
    expect(fake.bookCalls[1]['idempotency_key'], isNot(fake.bookCalls[0]['idempotency_key']), reason: 'never replay the cancelled attempt');
    await t.tap(find.text('PAY \$50.00'));
    await settle(t, frames: 20);
    expect(find.textContaining('You\'re booked'), findsOneWidget);
    expect(fake.reservations['r2']!['status'], 'CONFIRMED');
    await done(t);
  });

  testWidgets('cover paid but OpenTable fails: the guest is told the deposit is refunded', (t) async {
    final fake = FakeApi(depositPerGuest: 2500, afterPaid: 'FAILED');
    await pumpPcd(t, const ReserveScreen(), fake: fake);
    await openPrime29(t);
    await t.tap(find.text('7:00 PM'));
    await t.pump();
    await t.tap(pill('CONTINUE TO DEPOSIT'));
    await settle(t);
    await t.tap(find.text('PAY \$50.00'));
    await settle(t, frames: 20);
    expect(find.textContaining('You\'re booked'), findsNothing);
    expect(find.textContaining('Your deposit is refunded automatically'), findsOneWidget);
    await done(t);
  });

  testWidgets('a replay of an ended attempt is never shown as booked: it is retried as a new booking', (t) async {
    final fake = FakeApi();
    fake.replayOnce = {'id': 'old', 'status': 'CANCELLED', 'cancel_reason': 'Deposit not paid', 'party_size': 2, 'start_at': slotAt(19)};
    await pumpPcd(t, const ReserveScreen(), fake: fake);
    await openPrime29(t);
    await t.tap(find.text('7:00 PM'));
    await t.pump();
    await t.tap(pill('CONFIRM ·'));
    await settle(t);
    expect(fake.bookCalls.length, 2);
    expect(fake.bookCalls[1]['idempotency_key'], isNot(fake.bookCalls[0]['idempotency_key']));
    expect(find.textContaining('You\'re booked'), findsOneWidget);
    await done(t);
  });
}
