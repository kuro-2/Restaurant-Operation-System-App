// Reserve fixes from the customer-UX review: a change keeps the old table until the new one is
// CONFIRMED, the done screen follows the real booking (not booked, refunds), a failed deposit
// check is never shown as "no deposit", events come from content with the right day and past ones
// hidden, long money messages stay up, and the list's buttons are full-size targets.
import 'package:api_contracts/api_contracts.dart' show Json;
import 'package:customer_mobile/pcd/data.dart';
import 'package:customer_mobile/pcd/live.dart';
import 'package:customer_mobile/pcd/screens/reserve.dart';
import 'package:customer_mobile/pcd/ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'reserve_fake_backend_test.dart';
import 'reserve_manage_test.dart' show res, withRes;

Future<void> _changeTo3At7(WidgetTester t) async {
  await t.tap(find.text('MANAGE'));
  await settle(t);
  await t.tap(find.text('Change time or party'));
  await settle(t);
  await t.tap(find.text('3'));
  await settle(t);
  await t.tap(find.text('7:00 PM'));
  await t.pump();
  await t.tap(find.textContaining('CHANGE TO'));
  await settle(t);
}

void main() {
  final rpc = pcdRpc;
  setUp(() {
    requestedWait = Duration.zero;
    requestedPoll = const Duration(milliseconds: 10);
    pcdRpc = (fn, p) async => {'total_cents': 0};
  });
  tearDown(() => pcdRpc = rpc);

  testWidgets('a change that is only Requested keeps the old table; it is released once OpenTable confirms', (t) async {
    final fake = FakeApi(bookStatus: 'REQUESTED');
    final old = res('old1', 'CONFIRMED', extra: {'confirmation': '111'});
    fake.reservations['old1'] = old;
    final c = await pumpPcd(t, const ReserveScreen(), fake: fake, live: withRes([old]));
    await _changeTo3At7(t);
    expect(fake.cancelCalls, isEmpty, reason: 'a request can still be declined');
    expect(find.textContaining('Request sent'), findsOneWidget);
    expect(find.textContaining('stays booked until OpenTable confirms the new one'), findsOneWidget);
    // OpenTable confirms the new table: the old one goes
    final newId = fake.bookCalls.isEmpty ? null : fake.reservations.keys.firstWhere((k) => k != 'old1');
    fake.reservations[newId]!['status'] = 'CONFIRMED';
    await c.read(liveProvider.notifier).refresh(quiet: true);
    await settle(t);
    expect(fake.cancelCalls, ['old1']);
    await done(t);
  });

  testWidgets('a change OpenTable declines leaves the old table booked, and the done screen says so', (t) async {
    final fake = FakeApi(bookStatus: 'REQUESTED');
    final old = res('old1', 'CONFIRMED', extra: {'confirmation': '111'});
    fake.reservations['old1'] = old;
    final c = await pumpPcd(t, const ReserveScreen(), fake: fake, live: withRes([old]));
    await _changeTo3At7(t);
    final newId = fake.reservations.keys.firstWhere((k) => k != 'old1');
    fake.reservations[newId]!
      ..['status'] = 'CANCELLED'
      ..['cancel_reason'] = 'Declined by the restaurant';
    await c.read(liveProvider.notifier).refresh(quiet: true);
    await settle(t);
    expect(fake.cancelCalls, isEmpty);
    expect(find.textContaining('Not booked'), findsWidgets);
    expect(find.textContaining('Request sent'), findsNothing);
    expect(find.textContaining('is still booked'), findsOneWidget);
    expect(await c.read(liveProvider.notifier).replacedBy(newId), isNull, reason: 'nothing left to release later');
    await done(t);
  });

  testWidgets('done screen: a paid request that fails shows Not booked and the refund, not "paid on Toast"', (t) async {
    pcdRpc = (fn, p) async => {'total_cents': 5000, 'per_guest_cents': 2500, 'label': 'Deposit'};
    final fake = FakeApi(depositPerGuest: 2500, afterPaid: 'REQUESTED');
    final c = await pumpPcd(t, const ReserveScreen(), fake: fake);
    await t.tap(find.text('RESERVE').first);
    await settle(t);
    await t.tap(find.text('7:00 PM'));
    await t.pump();
    await t.tap(find.textContaining('CONTINUE TO'));
    await settle(t);
    await t.tap(find.text('PAY \$50.00'));
    await settle(t, frames: 16);
    expect(find.textContaining('Request sent'), findsOneWidget);
    final id = fake.reservations.keys.single;
    fake.reservations[id]!
      ..['status'] = 'FAILED'
      ..['failure_reason'] = 'OpenTable could not hold that table.'
      ..['deposit'] = {'amount_cents': 5000, 'status': 'REFUND_PENDING'};
    await c.read(liveProvider.notifier).refresh(quiet: true);
    await settle(t);
    expect(find.textContaining('Not booked'), findsWidgets);
    expect(find.text('OpenTable could not hold that table.'), findsOneWidget);
    expect(find.textContaining('your refund is on its way'), findsOneWidget);
    expect(find.textContaining('paid on Toast'), findsNothing);
    expect(find.text('Add to calendar'), findsNothing);
    await done(t);
  });

  testWidgets('a deposit check that fails is never shown as "No deposit needed"', (t) async {
    pcdRpc = (fn, p) async => throw Exception('permission denied for function reservation_cover');
    await pumpPcd(t, const ReserveScreen(), fake: FakeApi());
    await t.tap(find.text('RESERVE').first);
    await settle(t);
    await t.tap(find.text('7:00 PM'));
    await settle(t);
    expect(find.text('No deposit needed for this time.'), findsNothing);
    expect(find.text('We couldn\'t check the deposit for this time. Any deposit is shown before you pay.'), findsOneWidget);
    await done(t);
  });

  test('quoteSlotCover marks a failed quote, and a later good quote clears it', () async {
    pcdRpc = (fn, p) async => throw Exception('offline');
    final s = await quoteSlotCover(prime29, 2, {'start_at': '2027-01-15T01:00:00Z'});
    expect(slotCoverUnknown(s), isTrue);
    pcdRpc = (fn, p) async => {'total_cents': 0};
    final s2 = await quoteSlotCover(prime29, 2, s);
    expect(slotCoverUnknown(s2), isFalse);
    expect(noCoverLine(quoting: false, unknown: false), 'No deposit needed for this time.');
  });

  test('events: past ones are hidden, a weekly night is always this week, dates are the event\'s own', () {
    final now = DateTime(2027, 1, 20, 12);
    final evs = reserveEvents(now: now, content: [
      {'title': 'Old Dinner', 'start_at': '2027-01-10T00:00:00Z'},
      {'title': 'Soon', 'start_at': '2027-01-23T00:00:00Z'},
      {'title': 'Later', 'start_at': '2027-03-01T00:00:00Z'},
      {'title': 'Fridays', 'weekday': 5},
    ]);
    expect([for (final e in evs) e.title], ['Soon', 'Later', 'Fridays']);
    expect(evs[0].thisWeek(now), isTrue);
    expect(evs[1].thisWeek(now), isFalse);
    expect(evs[2].thisWeek(now), isTrue);
    expect(evs[2].day(now), DateTime(2027, 1, 22), reason: 'the next Friday');
    final wine = reserveEvents(now: now).firstWhere((e) => e.title.startsWith('Prime29 Wine'));
    expect(wine.day(now)!.toIso8601String().substring(0, 10), '2027-02-11');
  });

  testWidgets('an event opens the booking form on the event\'s own day; past events are not listed', (t) async {
    final soon = DateTime.now().add(const Duration(days: 3));
    useConfig(content: {
      'events': [
        {'title': 'Gone Gala', 'sub': 'Prime29 Steakhouse', 'when': 'Last month', 'start_at': DateTime.now().subtract(const Duration(days: 30)).toUtc().toIso8601String(), 'venue_key': 'prime'},
        {'title': 'Chef Table', 'sub': 'Prime29 Steakhouse', 'when': 'Soon', 'start_at': soon.toUtc().toIso8601String(), 'venue_key': 'prime'},
        {'title': 'Spring Dinner', 'sub': 'Prime29 Steakhouse', 'when': 'Later', 'start_at': DateTime.now().add(const Duration(days: 40)).toUtc().toIso8601String(), 'venue_key': 'prime'},
      ],
    });
    final fake = FakeApi();
    await pumpPcd(t, const ReserveScreen(start: 'events'), fake: fake);
    await settle(t);
    expect(find.text('Gone Gala'), findsNothing);
    expect(find.text('Chef Table'), findsOneWidget);
    await t.tap(find.text('This Week'));
    await settle(t);
    expect(find.text('Spring Dinner'), findsNothing, reason: 'not this week');
    expect(find.text('Chef Table'), findsOneWidget);
    await t.tap(find.text('Chef Table'));
    await settle(t);
    final d = fake.availDates.last;
    expect(DateTime(d.year, d.month, d.day), DateTime(soon.year, soon.month, soon.day));
    await done(t);
  });

  test('long money messages stay up long enough to read', () {
    expect(toastDuration('Cancelled.'), const Duration(seconds: 2));
    expect(toastDuration('Cancelled. OpenTable has been updated. Your \$100.00 deposit refund is on its way to your card.').inSeconds, greaterThanOrEqualTo(8));
  });

  testWidgets('a cancel with a refund message is shown with an OK and a long duration', (t) async {
    final fake = _RefundingApi();
    final r = res('p1', 'CONFIRMED');
    fake.reservations['p1'] = r;
    await pumpPcd(t, const ReserveScreen(), fake: fake, live: withRes([r]));
    await t.tap(find.text('MANAGE'));
    await settle(t);
    await t.tap(find.text('Cancel booking'));
    await settle(t);
    await t.tap(find.text('YES, CANCEL'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    final bar = t.widget<SnackBar>(find.byType(SnackBar));
    expect(bar.duration.inSeconds, greaterThanOrEqualTo(8));
    expect(bar.action?.label, 'OK');
    expect(find.textContaining('refund is on its way'), findsOneWidget);
    await t.pump(const Duration(seconds: 4));
    expect(find.textContaining('refund is on its way'), findsOneWidget, reason: 'still there after 4 seconds');
    await done(t);
  });

  testWidgets('Reserve list: chips and the Reserve button are full 44pt targets', (t) async {
    await pumpPcd(t, const ReserveScreen(), fake: FakeApi());
    await settle(t);
    expect(t.getSize(find.ancestor(of: find.text('RESERVE').first, matching: find.byType(Container)).first).height, greaterThanOrEqualTo(44));
    expect(t.getSize(find.ancestor(of: find.text('All').first, matching: find.byType(AnimatedContainer)).first).height, greaterThanOrEqualTo(44));
    await t.tap(find.text('Events'));
    await settle(t);
    expect(t.getSize(find.ancestor(of: find.text('Members Only').first, matching: find.byType(AnimatedContainer)).first).height, greaterThanOrEqualTo(44));
    await t.tap(find.text('Tables'));
    await settle(t);
    await t.tap(find.text('RESERVE').first);
    await settle(t);
    final chip = find.text('Celebrating something?');
    await t.ensureVisible(chip);
    expect(t.getSize(find.ancestor(of: chip, matching: find.byType(AnimatedContainer)).first).height, greaterThanOrEqualTo(44));
    expect(t.getSize(find.byType(BackBtn).first).height, greaterThanOrEqualTo(44));
    await done(t);
  });
}

/// cancel_reservation answers with what happens to the deposit (as the server does).
class _RefundingApi extends FakeApi {
  @override
  Future<Json> cancelReservation(String id, {String? guestToken, String? reason}) async => {
        ...await super.cancelReservation(id, guestToken: guestToken, reason: reason),
        'message': 'Your \$100.00 deposit refund is on its way to your card.',
      };
}
