// Profile: dietary needs, allergies and the birthday are saved to the account; sign-out clears this phone.
import 'package:customer_mobile/pcd/live.dart';
import 'package:customer_mobile/pcd/screens/profile.dart';
import 'package:customer_mobile/pcd/state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'reserve_fake_backend_test.dart';

Future<void> scrollTo(WidgetTester t, String text) async {
  await t.scrollUntilVisible(find.text(text), 300, scrollable: find.byType(Scrollable).first);
  await Scrollable.ensureVisible(t.element(find.text(text)), alignment: 0.5);
  await t.pump();
}

void main() {
  group('diet chips and allergen words', () {
    test('chips map to the allergen words the menus use, and back', () {
      expect(codesFor(['Nut Allergy', 'Shellfish Allergy'], const []), ['peanut', 'tree nut', 'shellfish']);
      expect(dietsFrom(['gluten', 'celiac']), ['Celiac']);
      expect(dietsFrom(['gluten']), ['Gluten Free']);
      expect(codesFor(['Vegetarian'], ['sesame', 'gluten']), ['sesame', 'vegetarian'], reason: 'keeps words set elsewhere, drops unticked chips');
    });

    test('birthdays need a real date with a year', () {
      expect(parseBirthday('3/14/1990'), DateTime(1990, 3, 14));
      expect(parseBirthday('March 14, 1990'), DateTime(1990, 3, 14));
      expect(parseBirthday('1990-03-14'), DateTime(1990, 3, 14));
      expect(parseBirthday('2/30/1990'), isNull);
      expect(parseBirthday('March 14'), isNull);
    });
  });

  testWidgets('a dietary chip saves allergens to the account', (t) async {
    final fake = FakeApi()..profile = {'first_name': 'Rachel', 'allergens': ['sesame']};
    await pumpPcd(t, const FamilyScreen(), fake: fake, live: const Live(userId: 'u1', profile: {'first_name': 'Rachel', 'allergens': ['sesame']}));
    await t.tap(find.text('Nut Allergy'));
    await settle(t);
    expect(fake.profilePatches.single, {'allergens': ['sesame', 'peanut', 'tree nut']});
    expect(find.textContaining('Saved to your account'), findsOneWidget);
    await done(t);
  });

  testWidgets('allergies text and birthday are saved to the account', (t) async {
    final fake = FakeApi()..profile = {'first_name': 'Rachel'};
    await pumpPcd(t, const FamilyScreen(), fake: fake, live: const Live(userId: 'u1', profile: {'first_name': 'Rachel'}));
    await scrollTo(t, 'Allergies & dietary needs');
    await t.tap(find.text('Allergies & dietary needs'));
    await settle(t, frames: 3);
    await t.enterText(find.byType(TextField).last, 'Severe peanut allergy');
    await t.tap(find.text('SAVE'));
    await settle(t);
    expect(fake.profilePatches.last, {'dietary_notes': 'Severe peanut allergy'});

    await scrollTo(t, 'Birthday');
    await t.tap(find.text('Birthday'));
    await settle(t, frames: 3);
    await t.enterText(find.byType(TextField).last, 'March 14');
    await t.tap(find.text('SAVE'));
    await settle(t, frames: 3);
    expect(find.textContaining('Add the month, day and year'), findsOneWidget);
    expect(fake.profilePatches, hasLength(1), reason: 'nothing saved without a year');
    await t.enterText(find.byType(TextField).last, '3/14/1990');
    await t.tap(find.text('SAVE'));
    await settle(t);
    expect(fake.profilePatches.last, {'birthday': '1990-03-14'});
    expect(find.text('March 14'), findsOneWidget);
    await done(t);
  });

  testWidgets('log out clears what this phone kept', (t) async {
    final c = await pumpPcd(t, const FamilyScreen(), router: true, prefs: {
      'pcdDemo': '{"profile":{"wine":"Barolo"},"family":[{"name":"Sam","rel":"Spouse"}]}',
    });
    c.read(pcdProvider.notifier).edit((d) => d['profile'] = {'wine': 'Barolo'});
    await t.pump();
    await scrollTo(t, 'Log Out');
    await t.tap(find.text('Log Out'));
    await t.pump();
    expect(c.read(pcdProvider).demo, isEmpty);
    await done(t);
  });
}
