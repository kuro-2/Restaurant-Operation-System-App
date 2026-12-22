// Home, profile and wallet fixes from the customer-UX review: no made-up push banner, an honest
// Notifications row, Reduce Motion (posters, no auto-advance, no card flip), the gift card row
// only where a gift card can be bought, a guest who can correct their details, and full-size
// tap targets.
import 'package:customer_mobile/pcd/data.dart' show pcdSlides;
import 'package:customer_mobile/pcd/live.dart';
import 'package:customer_mobile/pcd/screens/guest.dart';
import 'package:customer_mobile/pcd/screens/home.dart';
import 'package:customer_mobile/pcd/screens/profile.dart';
import 'package:customer_mobile/pcd/screens/wallet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'reserve_fake_backend_test.dart';

const _guest = Live(guest: {'token': 'g-1', 'name': 'Sam Lee', 'phone': '2485550100', 'email': 'sam@example.com'});

Widget still(Widget child) => Builder(builder: (c) => MediaQuery(data: MediaQuery.of(c).copyWith(disableAnimations: true), child: child));

/// The name of the slide the reel is showing (its big title at the bottom).
String _slideTitle(WidgetTester t) {
  final shown = t.widgetList<RichText>(find.byType(RichText)).map((r) => r.text.toPlainText()).toSet();
  return pcdSlides.map((s) => s.name).firstWhere((n) => shown.contains('$n.') || shown.contains(n));
}

void main() {
  testWidgets('home never shows a made-up "Happy hour… your table\'s waiting" banner', (t) async {
    await pumpPcd(t, const HomeScreen());
    for (var i = 0; i < 16; i++) {
      await t.pump(const Duration(seconds: 1));
    }
    expect(find.textContaining('Happy hour'), findsNothing);
    expect(find.textContaining('table\'s waiting'), findsNothing);
    await done(t);
  });

  testWidgets('Reduce Motion: the home reel does not move on its own', (t) async {
    await pumpPcd(t, still(const HomeScreen()));
    await t.pump(const Duration(seconds: 3));
    final first = _slideTitle(t);
    for (var i = 0; i < 14; i++) {
      await t.pump(const Duration(seconds: 1));
    }
    expect(_slideTitle(t), first, reason: 'no auto-advance with Reduce Motion');
    await t.tap(find.bySemanticsLabel('Next'));
    await t.pump();
    expect(_slideTitle(t), isNot(first), reason: 'the guest can still move it by hand');
    await done(t);
  });

  testWidgets('without Reduce Motion the reel still advances by itself', (t) async {
    await pumpPcd(t, const HomeScreen());
    await t.pump(const Duration(seconds: 3));
    final first = _slideTitle(t);
    for (var i = 0; i < 14; i++) {
      await t.pump(const Duration(seconds: 1));
    }
    expect(_slideTitle(t), isNot(first));
    await done(t);
  });

  testWidgets('Reduce Motion: the member card turns over without the 3D flip', (t) async {
    await pumpPcd(t, still(const WalletScreen()));
    await settle(t);
    final flip = t.widget<TweenAnimationBuilder<double>>(find.byType(TweenAnimationBuilder<double>).first);
    expect(flip.duration, Duration.zero);
    await done(t);
  });

  testWidgets('Notifications says honestly how the restaurant reaches you', (t) async {
    await pumpPcd(t, const FamilyScreen());
    await settle(t);
    final row = find.text('Notifications');
    await t.scrollUntilVisible(row, 400, scrollable: find.byType(Scrollable).first);
    await t.pump();
    await t.tap(row);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Notifications are on'), findsNothing);
    expect(find.textContaining('doesn\'t send notifications yet'), findsOneWidget);
    await done(t);
  });

  testWidgets('no gift card row where no gift card can be bought (guest and member wallets)', (t) async {
    await pumpPcd(t, const GuestWalletScreen(), live: _guest);
    await settle(t);
    expect(find.text('Buy one in Order › Gift Card'), findsNothing);
    await done(t);
    await pumpPcd(t, const WalletScreen());
    await settle(t);
    expect(find.text('Buy one in Order › Gift Card'), findsNothing);
    await done(t);
  });

  testWidgets('a guest can correct their details: a new guest session, and they are told what it changes', (t) async {
    final fake = FakeApi();
    final c = await pumpPcd(t, const GuestProfileScreen(), fake: fake, live: _guest);
    await settle(t);
    await t.tap(find.text('Edit'));
    await settle(t);
    await t.enterText(find.byType(EditableText).at(1), '(248) 555-0199');
    await t.tap(find.text('SAVE'));
    await settle(t);
    expect(fake.guestSessions.single, {'name': 'Sam Lee', 'phone': '(248) 555-0199', 'email': 'sam@example.com'});
    final g = c.read(liveProvider);
    expect(g.guest?['phone'], '(248) 555-0199');
    expect(g.guestToken, 'g-token');
    expect(g.previousGuestTokens, ['g-1'], reason: 'bookings made with the old details stay reachable');
    expect(find.textContaining('your next booking or order uses these details'.substring(1)), findsOneWidget);
    expect(find.text('(248) 555-0199'), findsOneWidget);
    await done(t);
  });

  testWidgets('bookings made before a correction stay listed and are cancelled with their own guest session', (t) async {
    final fake = FakeApi();
    fake.reservations['old'] = {'id': 'old', '_owner': 'g-1', 'store_id': prime29, 'store_name': 'Prime29 Steakhouse', 'status': 'CONFIRMED', 'party_size': 2, 'start_at': DateTime.now().add(const Duration(days: 2)).toUtc().toIso8601String()};
    final c = await pumpPcd(t, const GuestProfileScreen(), fake: fake, live: const Live(guest: {
      'token': 'g-new',
      'name': 'Sam Lee',
      'phone': '2485550199',
      'previous_tokens': [
        {'token': 'g-1'},
      ],
    }));
    await c.read(liveProvider.notifier).refresh(quiet: true);
    final l = c.read(liveProvider);
    expect([for (final r in l.reservations) r['id']], ['old']);
    expect(l.guestTokenFor('old'), 'g-1');
    await c.read(liveProvider.notifier).cancelReservation('old');
    expect(fake.cancelTokens.single, 'g-1');
    await done(t);
  });

  testWidgets('guest profile: Edit and See all are full 44pt targets', (t) async {
    await pumpPcd(t, const GuestProfileScreen(), live: _guest, router: true);
    await settle(t);
    expect(t.getSize(find.ancestor(of: find.text('Edit'), matching: find.byType(SizedBox)).first).height, greaterThanOrEqualTo(44));
    expect(t.getSize(find.ancestor(of: find.text('See all'), matching: find.byType(SizedBox)).first).height, greaterThanOrEqualTo(44));
    await done(t);
  });

  testWidgets('a signed-in account without a membership gets the guest profile with its account details', (t) async {
    await pumpPcd(t, const GuestProfileScreen(), live: accountOnly, router: true);
    await settle(t);
    expect(find.text('Sam Lee'), findsWidgets);
    expect(find.text('sam@example.com'), findsOneWidget);
    expect(find.text('Sign Out'), findsOneWidget, reason: 'signing out of the account, not just forgetting the phone');
    await done(t);
  });

  testWidgets('the review sheet\'s Not now / Skip links are full 44pt targets', (t) async {
    await pumpPcd(t, const HomeScreen(), prefs: {
      'pcdDemo': '{"dined":[{"name":"Prime29 Steakhouse","at":1}]}',
    });
    await t.pump(const Duration(seconds: 3));
    final later = find.text('Not now');
    expect(later, findsOneWidget);
    expect(t.getSize(find.ancestor(of: later, matching: find.byType(SizedBox)).first).height, greaterThanOrEqualTo(44));
    await t.tap(find.text('Needs work'));
    await t.pump(const Duration(milliseconds: 400));
    final skip = find.text('Skip');
    expect(skip, findsOneWidget);
    expect(t.getSize(find.ancestor(of: skip, matching: find.byType(SizedBox)).first).height, greaterThanOrEqualTo(44));
    await done(t);
  });
}
