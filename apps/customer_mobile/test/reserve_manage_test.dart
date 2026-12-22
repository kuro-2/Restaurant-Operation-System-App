// Reserve: managing an upcoming booking (pay a deposit that's due, change, cancel, past visits).
import 'package:api_contracts/api_contracts.dart' show Json, QsrApiException;
import 'package:customer_mobile/pcd/live.dart';
import 'package:customer_mobile/pcd/screens/reserve.dart';
import 'package:flutter_test/flutter_test.dart';

import 'reserve_fake_backend_test.dart';

final _eta = pcdEtaRpc;
String _inHours(int h) => DateTime.now().add(Duration(hours: h)).toUtc().toIso8601String();
String _soon({int days = 2}) => DateTime.now().add(Duration(days: days)).toUtc().toIso8601String();

Json res(String id, String status, {int deposit = 0, Json extra = const {}}) => {
      'id': id,
      'store_id': prime29,
      'store_name': 'Prime29 Steakhouse',
      'status': status,
      'party_size': 2,
      'start_at': _soon(),
      'local_time': 'Fri, Jan 15 · 8:00 PM',
      'local_date': '2027-01-15',
      'deposit_cents': deposit,
      'source': 'APP',
      ...extra,
    };

Live withRes(List<Json> rs) => Live(userId: 'u1', profile: const {'first_name': 'Rachel', 'membership': activeMembership}, reservations: rs);

void main() {
  setUp(() {
    requestedWait = Duration.zero;
    requestedPoll = const Duration(milliseconds: 10);
  });

  testWidgets('a Deposit due booking can be paid from its card, and there is no demo arrival link', (t) async {
    final fake = FakeApi(depositPerGuest: 2500);
    final r = await fake.bookReservation({'store_id': prime29, 'party_size': 2, 'start_at': _soon(), 'idempotency_key': 'k'});
    await pumpPcd(t, const ReserveScreen(), fake: fake, live: withRes([{...fake.reservations[r['id']]!, 'checkout': fake.sessions['cs_${r['id']}']}]));
    expect(find.text('DEPOSIT DUE'), findsOneWidget);
    expect(find.textContaining('Deposit \$50.00 due'), findsOneWidget);
    expect(find.textContaining('I\'ve arrived'), findsNothing);
    await t.tap(find.text('PAY DEPOSIT'));
    await settle(t);
    expect(find.textContaining('Pay with Toast'), findsOneWidget);
    await t.tap(find.text('PAY \$50.00'));
    await settle(t, frames: 16);
    expect(fake.reservations[r['id']]!['status'], 'CONFIRMED');
    expect(find.text('CONFIRMED'), findsOneWidget, reason: 'the card follows the booking once Toast confirms the deposit');
    expect(find.textContaining('Deposit \$50.00 paid on Toast'), findsOneWidget);
    await done(t);
  });

  testWidgets('change time or party books the new table first, then releases the old one', (t) async {
    final fake = FakeApi();
    final old = res('old1', 'CONFIRMED', extra: {'confirmation': '111'});
    fake.reservations['old1'] = old;
    await pumpPcd(t, const ReserveScreen(), fake: fake, live: withRes([old]));
    await t.tap(find.text('MANAGE'));
    await settle(t);
    expect(find.text('Share with your party'), findsOneWidget);
    // two days out: too early to tell the restaurant you're running late (the server allows it from 3 hours before)
    expect(find.text('Running late or on your way'), findsNothing);
    await t.tap(find.text('Change time or party'));
    await settle(t);
    expect(find.text('CHANGING YOUR TABLE'), findsOneWidget);
    await t.tap(find.text('3'));
    await settle(t);
    await t.tap(find.text('7:00 PM'));
    await t.pump();
    await t.tap(find.textContaining('CHANGE TO'));
    await settle(t);
    expect(fake.bookCalls.single['party_size'], 3);
    expect(fake.cancelCalls, ['old1'], reason: 'the old table is released only after the new one is booked');
    expect(find.textContaining('You\'re booked'), findsOneWidget);
    await done(t);
  });

  testWidgets('a booking with a paid cover is changed by phone so the deposit carries over', (t) async {
    final fake = FakeApi();
    final paid = res('p1', 'CONFIRMED', deposit: 5000);
    await pumpPcd(t, const ReserveScreen(), fake: fake, live: withRes([paid]));
    expect(find.textContaining('Deposit \$50.00 paid on Toast'), findsOneWidget);
    await t.tap(find.text('MANAGE'));
    await settle(t);
    expect(find.textContaining('so your deposit carries over'), findsOneWidget);
    await done(t);
  });

  testWidgets('cancel asks first, then cancels on OpenTable', (t) async {
    final fake = FakeApi();
    final r = res('c1', 'CONFIRMED');
    fake.reservations['c1'] = r;
    await pumpPcd(t, const ReserveScreen(), fake: fake, live: withRes([r]));
    await t.tap(find.text('MANAGE'));
    await settle(t);
    await t.tap(find.text('Cancel booking'));
    await settle(t);
    expect(fake.cancelCalls, isEmpty);
    expect(find.textContaining('Cancel your table at'), findsOneWidget);
    await t.tap(find.text('YES, CANCEL'));
    await settle(t);
    expect(fake.cancelCalls, ['c1']);
    await done(t);
  });

  testWidgets('running late tries the restaurant message and falls back to a call', (t) async {
    final fake = FakeApi();
    pcdEtaRpc = (id, token, minutes) async => throw const QsrApiException('Running-late messages are not set up yet.');
    addTearDown(() => pcdEtaRpc = _eta);
    final r = res('l1', 'CONFIRMED', extra: {'start_at': _inHours(1)});
    await pumpPcd(t, const ReserveScreen(), fake: fake, live: withRes([r]));
    await settle(t); // the restaurant directory (phone numbers) loads
    await t.tap(find.text('MANAGE'));
    await settle(t);
    await t.tap(find.text('Running late or on your way'));
    await settle(t);
    await t.tap(find.text('15 min'));
    await settle(t);
    // the test backend has no message channel: the guest is pointed to a call, never told it was sent
    expect(find.textContaining('quick call'), findsOneWidget);
    expect(find.textContaining('knows you'), findsNothing);
    expect(find.text('CALL PRIME29 STEAKHOUSE'), findsOneWidget);
    await done(t);
  });

  testWidgets('a failed availability lookup offers Try again', (t) async {
    final fake = FakeApi()..availabilityError = const QsrApiException('Network is unreachable.');
    await pumpPcd(t, const ReserveScreen(), fake: fake);
    await t.tap(find.text('RESERVE').first);
    await settle(t);
    expect(find.text('TRY AGAIN'), findsOneWidget);
    fake.availabilityError = null;
    await t.tap(find.text('TRY AGAIN'));
    await settle(t);
    expect(find.text('7:00 PM'), findsOneWidget);
    await done(t);
  });

  testWidgets('My Reservations: requested tables stay upcoming and past rows are labelled honestly', (t) async {
    final past = DateTime.now().subtract(const Duration(days: 5)).toUtc().toIso8601String();
    await pumpPcd(t, const MyReservationsScreen(), live: withRes([
      res('u1', 'REQUESTED'),
      res('p1', 'FAILED', extra: {'start_at': past, 'local_time': 'Mon, Dec 14 · 7:00 PM'}),
      res('p2', 'COMPLETED', extra: {'start_at': past, 'local_time': 'Tue, Dec 15 · 7:00 PM'}),
    ]));
    expect(find.text('REQUESTED'), findsOneWidget);
    await t.tap(find.text('Past'));
    await settle(t);
    expect(find.text('NOT BOOKED'), findsOneWidget);
    expect(find.text('VISITED'), findsOneWidget);
    expect(find.text('BOOK AGAIN'), findsNWidgets(2));
    await done(t);
  });
}
