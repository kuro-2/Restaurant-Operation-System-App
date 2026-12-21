// Private events inquiry and The Cut. Socials RSVP: both reach the restaurant for real.
import 'package:customer_mobile/pcd/data.dart';
import 'package:customer_mobile/pcd/live.dart';
import 'package:customer_mobile/pcd/screens/events.dart';
import 'package:customer_mobile/pcd/screens/reserve.dart' show requestedWait, requestedPoll;
import 'package:customer_mobile/pcd/screens/social.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'reserve_fake_backend_test.dart';

// The Concierge note already picked Birthday.
Future<void> fillInquiry(WidgetTester t) async {
  await t.tap(find.text('Sexy Steak'));
  await t.pump();
}

void main() {
  final rpc = pcdRpc;
  tearDown(() => pcdRpc = rpc);
  setUp(() {
    requestedWait = Duration.zero;
    requestedPoll = const Duration(milliseconds: 10);
  });

  testWidgets('an inquiry is sent to the events team, and only then thanked', (t) async {
    final sent = <Map<String, dynamic>>[];
    pcdRpc = (fn, params) async {
      sent.add({'fn': fn, ...params});
      return {'id': 'i1', 'reference': 'EV-1042'};
    };
    await pumpPcd(t, const PrivateEventsScreen(note: 'birthday for 40'));
    await fillInquiry(t);
    await t.tap(find.text('SEND INQUIRY'));
    await settle(t);
    expect(sent.single['fn'], 'submit_event_inquiry');
    final p = sent.single['p'] as Map;
    expect(p['venue'], 'Sexy Steak');
    expect(p['email'], 'rachel@example.com');
    expect(p['idempotency_key'], isNotEmpty);
    expect(find.textContaining('Thank you, Rachel'), findsOneWidget);
    expect(find.textContaining('EV-1042'), findsOneWidget);
    await done(t);
  });

  testWidgets('if the inquiry cannot be sent, the guest is told and given a ready email, not a thank-you', (t) async {
    pcdRpc = (fn, params) async => throw Exception('function submit_event_inquiry does not exist');
    await pumpPcd(t, const PrivateEventsScreen(note: 'birthday for 40'));
    await fillInquiry(t);
    await t.tap(find.text('SEND INQUIRY'));
    await settle(t);
    expect(find.textContaining('Thank you'), findsNothing);
    expect(find.textContaining('Your email is ready to send'), findsOneWidget);
    expect(find.text('EMAIL THE EVENTS TEAM'), findsOneWidget);
    expect(find.text('CALL (313) 470-1233'), findsOneWidget, reason: 'Sexy Steak events line');
    await done(t);
  });

  testWidgets('Socials RSVP is members only', (t) async {
    await pumpPcd(t, const SocialRsvpScreen(), live: const Live());
    await settle(t);
    expect(find.text('SIGN IN TO RSVP'), findsOneWidget);
    expect(find.text('CONFIRM RSVP'), findsNothing);
    expect(find.textContaining('spots left'), findsNothing);
    await done(t);
  });

  testWidgets('Socials RSVP books the guest list at Sexy Steak', (t) async {
    final fake = FakeApi();
    await pumpPcd(t, const SocialRsvpScreen(), fake: fake);
    await settle(t);
    final go = find.text('RSVP');
    if (go.evaluate().isNotEmpty) {
      await t.tap(go.first);
      await settle(t);
    }
    await t.tap(find.text('CONFIRM RSVP'));
    await t.pump();
    expect(find.textContaining('Add your guest'), findsWidgets, reason: 'the plus-one needs a name');
    await t.enterText(find.byType(TextField).at(1), 'Sam Lee');
    final release = find.textContaining('release');
    await t.ensureVisible(release.first);
    await t.tap(release.first);
    await t.tap(find.text('CONFIRM RSVP'));
    await settle(t);
    expect(fake.bookCalls, hasLength(1));
    final b = fake.bookCalls.single;
    expect(b['store_id'], sexySteak);
    expect(b['occasion'], cutSocials.title);
    expect(b['party_size'], 2);
    expect(b['start_at'], cutSocials.startAt);
    expect(b['special_request'], contains('Sam Lee'));
    expect(find.textContaining('on the list'), findsOneWidget);
    await done(t);
  });
}
