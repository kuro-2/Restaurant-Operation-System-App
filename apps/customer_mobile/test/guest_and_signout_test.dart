// Signed-out guests get the guest screens (Scan & Pay, PCD profile) and can't open The Cut: they
// see its members-only sign-in with "Invited? Activate it". Signing out (or Log Out on a guest
// profile) forgets everything personal on the phone: the account or guest session, the bag, the
// saved demo record and the concierge chat. The wallet never shows the design's sample gift cards.
import 'dart:convert';

import 'package:customer_mobile/pcd/live.dart';
import 'package:customer_mobile/pcd/screens/cut.dart';
import 'package:customer_mobile/pcd/screens/guest.dart';
import 'package:customer_mobile/pcd/screens/wallet.dart';
import 'package:customer_mobile/pcd/state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show EditableText;
import 'package:shared_preferences/shared_preferences.dart';

import 'reserve_fake_backend_test.dart';

const _guest = Live(guest: {'token': 'g-1', 'name': 'Sam Lee', 'phone': '2485550100', 'email': 'sam@example.com'});

final _sampleCards = {
  'pcdDemo': jsonEncode({
    'giftCards': [
      {'last4': '4242', 'balCents': 10000, 'to': ''},
    ],
  }),
};

void main() {
  testWidgets('a non-member opening The Cut gets the members-only sign-in with "Invited? Activate it"', (t) async {
    await pumpPcd(t, const CutScreen(), live: const Live());
    await settle(t);
    expect(find.text('SIGN IN'), findsOneWidget);
    expect(find.text('DISCOVER THE CUT'), findsOneWidget);
    expect(find.text('Invited? Activate it'), findsOneWidget);
    await t.tap(find.text('DISCOVER THE CUT'));
    await settle(t);
    expect(find.text('HOW TO BE INVITED'), findsOneWidget);
    expect(find.textContaining('3,150'), findsNothing, reason: 'no sample points or progress');
    await t.tap(find.text('Invited? Activate it').last);
    await settle(t);
    expect(find.text('Activate your invitation.'), findsOneWidget);
    expect(find.text('ACTIVATE'), findsOneWidget);
    await done(t);
  });

  testWidgets('guest Scan & Pay: no code to scan without membership, and no sample cards', (t) async {
    useConfig(strings: {'gift_card_url': 'https://www.toasttab.com/pcd/giftcards'});
    await pumpPcd(t, const GuestWalletScreen(), live: _guest, prefs: _sampleCards);
    await settle(t);
    expect(find.text('Sam Lee'), findsOneWidget);
    expect(find.text('Sign in to The Cut to show your code'), findsOneWidget);
    expect(find.textContaining('4242'), findsNothing);
    expect(find.text('Buy one in Order › Gift Card'), findsOneWidget);
    await done(t);
  });

  testWidgets('member wallet ignores the saved sample gift cards', (t) async {
    useConfig(strings: {'gift_card_url': 'https://www.toasttab.com/pcd/giftcards'});
    await pumpPcd(t, const WalletScreen(), prefs: _sampleCards);
    await settle(t);
    expect(find.textContaining('4242'), findsNothing);
    expect(find.text('Buy one in Order › Gift Card'), findsOneWidget);
    await done(t);
  });

  testWidgets('guest profile shows the real guest details and Log Out forgets them', (t) async {
    final c = await pumpPcd(t, const GuestProfileScreen(), live: _guest, router: true);
    await settle(t);
    expect(find.text('Sam Lee'), findsWidgets);
    expect(find.text('sam@example.com'), findsOneWidget);
    expect(find.text('Add'), findsNothing);
    expect(find.text('Edit'), findsOneWidget, reason: 'details already given can be corrected');
    expect(find.text('Your reservations show here once you book.'), findsOneWidget);
    await t.ensureVisible(find.text('Log Out'));
    await t.tap(find.text('Log Out'));
    await settle(t);
    expect(c.read(liveProvider).guest, isNull);
    expect(find.text('route /home'), findsOneWidget);
    await done(t);
  });

  testWidgets('a phone with no details offers Add, which starts a guest session', (t) async {
    final fake = FakeApi();
    final c = await pumpPcd(t, const GuestProfileScreen(), fake: fake, live: const Live());
    await settle(t);
    await t.tap(find.text('Add').first);
    await settle(t);
    await t.enterText(find.byType(EditableText).at(0), 'Ana Diaz');
    await t.enterText(find.byType(EditableText).at(1), '(248) 555-0199');
    await t.tap(find.text('SAVE'));
    await settle(t);
    expect(c.read(liveProvider).guest?['name'], 'Ana Diaz');
    await done(t);
  });

  testWidgets('sign out clears the account, the bag, the demo record and the chats', (t) async {
    final c = await pumpPcd(t, const WalletScreen(), prefs: {
      ..._sampleCards,
      'pcdChatHistory': jsonEncode([
        {'who': 'me', 'text': 'table for 2'},
      ]),
    });
    await settle(t);
    await c.read(bagProvider.notifier).ready;
    c.read(bagProvider.notifier).add(prime29, const BagLine(itemId: 'i1', name: 'Filet', qty: 1, unit: 5000));
    expect(c.read(bagProvider).count(prime29), 1);
    expect(c.read(pcdProvider).demo, isNotEmpty);
    await c.read(liveProvider.notifier).signOut();
    await t.pump();
    expect(c.read(liveProvider).signedIn, isFalse);
    expect(c.read(bagProvider).count(prime29), 0);
    expect(c.read(pcdProvider).demo, isEmpty);
    final p = await SharedPreferences.getInstance();
    expect(p.getString('pcdChatHistory'), isNull);
    await done(t);
  });
}
