// The Cut is by invitation only (review: customer UX). The server decides who is a member
// (activate_membership checks the invitation code against the account's email); the app shows the
// member screens only when my_profile.membership.status is ACTIVE. Also: Discover The Cut shows the
// restaurant's real program, the Membership Terms can be read, The Cut stays readable in light
// mode, and Reduce Motion is respected.
import 'package:brand_kit/brand_kit.dart' show LiveColor, Palette;
import 'package:customer_mobile/pcd/live.dart';
import 'package:customer_mobile/pcd/screens/cut.dart';
import 'package:customer_mobile/pcd/screens/guest.dart';
import 'package:customer_mobile/pcd/ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart' show VideoPlayer;

import 'reserve_fake_backend_test.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (la > lb ? la + 0.05 : lb + 0.05) / (la > lb ? lb + 0.05 : la + 0.05);
}

/// The Cut with Reduce Motion on (iOS) / Remove animations (Android).
Widget still(Widget child) => Builder(builder: (c) => MediaQuery(data: MediaQuery.of(c).copyWith(disableAnimations: true), child: child));

void main() {
  tearDown(() {
    LiveColor.palette = Palette.pcdDark;
    justJoined.value = false;
  });

  test('a signed-in account is a member only when my_profile says the membership is ACTIVE', () {
    expect(member.isMember, isTrue);
    expect(accountOnly.signedIn, isTrue);
    expect(accountOnly.isMember, isFalse);
    expect(const Live(userId: 'u9', profile: {'first_name': 'X'}).isMember, isFalse, reason: 'no membership block, no member screens');
    expect(const Live().isMember, isFalse);
  });

  testWidgets('a signed-in account without a membership gets the invitation path, never the member view', (t) async {
    await pumpPcd(t, const CutScreen(), live: accountOnly);
    await settle(t);
    expect(find.text('Your Member Profile'.toUpperCase()), findsNothing);
    expect(find.text('ACTIVATE WITH YOUR INVITATION CODE'), findsOneWidget);
    expect(find.textContaining('by invitation only'), findsOneWidget);
    expect(find.text('SIGN IN'), findsNothing, reason: 'already signed in');
    await done(t);
  });

  testWidgets('a wrong invitation code is refused with a clear reason and nothing changes', (t) async {
    final fake = FakeApi()..profile = {'first_name': 'Sam', 'membership': {'status': 'NONE'}};
    final c = await pumpPcd(t, const CutScreen(), fake: fake, live: accountOnly);
    await settle(t);
    await t.tap(find.text('ACTIVATE WITH YOUR INVITATION CODE'));
    await settle(t);
    await t.enterText(find.byType(EditableText).first, 'WRONG1');
    await t.tap(find.text('ACTIVATE'));
    await settle(t);
    expect(fake.activateCalls, ['WRONG1']);
    expect(find.text('That code doesn\'t match an invitation for sam@example.com. Check the code, and use the email your invitation was sent to.'), findsOneWidget);
    expect(c.read(liveProvider).isMember, isFalse);
    expect(find.text('You Made'.toUpperCase()), findsNothing);
    await done(t);
  });

  testWidgets('the invitation code activates the membership: welcome, then the member view', (t) async {
    final fake = FakeApi()..profile = {'first_name': 'Sam', 'membership': {'status': 'NONE'}};
    final c = await pumpPcd(t, const CutScreen(), fake: fake, live: accountOnly);
    await settle(t);
    await t.tap(find.text('ACTIVATE WITH YOUR INVITATION CODE'));
    await settle(t);
    await t.enterText(find.byType(EditableText).first, 'cut2026');
    await t.tap(find.text('ACTIVATE'));
    await settle(t);
    expect(fake.activateCalls, ['CUT2026']);
    expect(c.read(liveProvider).isMember, isTrue);
    expect(find.text('YOU MADE'), findsOneWidget);
    await t.tap(find.text('EXPLORE THE CUT'));
    await settle(t);
    expect(find.text('YOUR MEMBER PROFILE'), findsOneWidget);
    await done(t);
  });

  test('activation errors read plainly', () {
    expect(activationError(Exception('Too many attempts. Try again in an hour.'), 'a@b.c'), startsWith('Too many tries'));
    expect(activationError(Exception('This invitation has expired.'), 'a@b.c'), contains('expired'));
    expect(activationError(Exception('Invitation code not found'), 'a@b.c'), contains('for a@b.c'));
  });

  testWidgets('"Invited? Activate it" needs the invitation code before any account is made', (t) async {
    final fake = FakeApi();
    await pumpPcd(t, const CutScreen(), fake: fake, live: const Live());
    await settle(t);
    await t.tap(find.text('Invited? Activate it'));
    await settle(t);
    expect(find.text('Activate your invitation.'), findsOneWidget);
    await t.ensureVisible(find.text('ACTIVATE'));
    await t.tap(find.text('ACTIVATE'));
    await settle(t);
    expect(find.text('Enter the invitation code from your invitation.'), findsOneWidget);
    expect(fake.activateCalls, isEmpty);
    await done(t);
  });

  testWidgets('Membership Terms can be read before agreeing (the restaurant\'s own text)', (t) async {
    useConfig(strings: {'membership_terms': 'Points have no cash value. Membership is personal.'});
    await pumpPcd(t, const CutScreen(), live: const Live());
    await settle(t);
    await t.tap(find.text('Invited? Activate it'));
    await settle(t);
    final link = find.text('Read the Membership Terms');
    await t.ensureVisible(link);
    expect(t.getSize(find.ancestor(of: link, matching: find.byType(ConstrainedBox)).first).height, greaterThanOrEqualTo(44));
    await t.tap(link);
    await settle(t);
    expect(find.text('Points have no cash value. Membership is personal.'), findsOneWidget);
    await done(t);
  });

  testWidgets('Discover The Cut shows the restaurant\'s real levels and earn rate, nothing fixed', (t) async {
    const program = {
      'name': 'The Prime Cut',
      'earn_points_per_dollar': 2,
      'points_label': 'points',
      'tiers': [
        {'key': 'MEMBER', 'name': 'Member', 'threshold': 0, 'multiplier': 1, 'perks': ['Birthday treat']},
        {'key': 'GOLD', 'name': 'Gold', 'threshold': 1500, 'multiplier': 1.25, 'perks': ['Secret menu']},
      ],
    };
    await pumpPcd(t, CutDiscover(onBack: () {}, onLogIn: () {}, onActivate: () {}), live: const Live(program: program));
    await settle(t);
    expect(find.text('Gold'), findsOneWidget);
    expect(find.text('Secret menu'), findsOneWidget);
    expect(find.text('1.25x on every \$1'), findsOneWidget);
    expect(find.text('1,500 points'), findsOneWidget);
    expect(find.text('Birthday treat'), findsOneWidget);
    expect(find.text('Every \$1 at a PCD restaurant earns 2 points.'), findsOneWidget);
    for (final fixed in ['5% off', '10% off', '\$125 every 2,500 pts', '\$50', 'Diamond', 'Reach \$5,000 & watch your inbox.']) {
      expect(find.textContaining(fixed), findsNothing, reason: '"$fixed" is not in this program');
    }
    await done(t);
  });

  testWidgets('light mode: The Cut sign-in reads, with token fills (no hard-coded dark field)', (t) async {
    LiveColor.palette = Palette.pcdLight;
    await pumpPcd(t, const CutScreen(), live: const Live());
    await settle(t);
    await t.tap(find.text('SIGN IN'));
    await settle(t);
    final field = t.widget<TextField>(find.byType(TextField).first);
    final fill = field.decoration!.fillColor!;
    expect(fill.toARGB32(), isNot(0xB8171717));
    expect(fill.computeLuminance(), greaterThan(0.5), reason: 'a light field in light mode');
    // the wash over the dark video is light enough for the dark text
    final wash = Color.alphaBlend(cutWash(0.35), const Color(0xFF000000));
    expect(_contrast(C.ink, wash), greaterThanOrEqualTo(4.5));
    await done(t);
  });

  test('dark mode keeps the design\'s dark wash', () {
    LiveColor.palette = Palette.pcdDark;
    expect(cutWash(0.25).a, closeTo(0.25, 0.01));
    expect(Color.alphaBlend(cutWash(0.75), const Color(0xFF000000)).computeLuminance(), lessThan(0.05));
  });

  testWidgets('the member Sign out link is a full 44pt target', (t) async {
    await pumpPcd(t, const CutScreen());
    await settle(t);
    await t.scrollUntilVisible(find.text('Sign out'), 300, scrollable: find.byType(Scrollable).first);
    final box = find.ancestor(of: find.text('Sign out'), matching: find.byType(SizedBox)).first;
    expect(t.getSize(box).height, greaterThanOrEqualTo(44));
    await done(t);
  });

  testWidgets('Reduce Motion: The Cut sign-in shows the poster and switches pages without animating', (t) async {
    await pumpPcd(t, still(const CutScreen()), live: const Live());
    await settle(t);
    expect(find.byType(VideoPlayer), findsNothing);
    final sw = t.widget<AnimatedSwitcher>(find.byType(AnimatedSwitcher).first);
    expect(sw.duration, Duration.zero);
    await done(t);
  });

  testWidgets('"Send it again" on the code step is a full 44pt target', (t) async {
    await pumpPcd(t, const CutScreen(), live: const Live());
    await settle(t);
    await t.tap(find.text('SIGN IN'));
    await settle(t);
    await t.enterText(find.byType(EditableText).first, 'rachel@pcd.test');
    await t.tap(find.text('Forgot password?'));
    await settle(t);
    final again = find.bySemanticsLabel(RegExp('Send the code again'));
    expect(again, findsOneWidget);
    expect(t.getSize(find.ancestor(of: find.textContaining('Send it again', findRichText: true), matching: find.byType(ConstrainedBox)).first).height, greaterThanOrEqualTo(44));
    await done(t);
  });
}
