// Sharing a booking on phones: the system share sheet (share_plus) for the text and the .ics file.
import 'dart:convert';

import 'package:customer_mobile/pcd/screens/reserve.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import 'reserve_fake_backend_test.dart';

void main() {
  final share = pcdShare;
  tearDown(() => pcdShare = share);

  test('the calendar file is a real .ics for the booking', () async {
    final p = icsShare('Prime29 Steakhouse', 'Fri, Jan 15 · 8:00 PM · 2 guests', '6545 Orchard Lake Rd', start: DateTime.utc(2027, 1, 16, 1), uid: 'r-1');
    final f = p.files!.single;
    expect(p.fileNameOverrides, ['reservation-r-1.ics']); // share_plus names the data file with this
    expect(f.mimeType, 'text/calendar');
    final body = utf8.decode(await f.readAsBytes());
    expect(body, contains('BEGIN:VEVENT'));
    expect(body, contains('DTSTART:20270116T010000Z'));
    expect(body, contains('Prime29 Steakhouse'));
  });

  testWidgets('phones share the booking through the system share sheet', (t) async {
    final shared = <ShareParams>[];
    pcdShare = (p) async => shared.add(p);
    await pumpPcd(t, Builder(builder: (c) => TextButton(onPressed: () => shareSheet(c, 'Dinner at Prime29, Fri 8 PM'), child: const Text('open'))));
    await t.tap(find.text('open'));
    await settle(t);
    await t.tap(find.text('SHARE'));
    await settle(t);
    expect(shared.single.text, 'Dinner at Prime29, Fri 8 PM');
    await done(t);
  });

  testWidgets('phones add the booking to a calendar app with the .ics file', (t) async {
    final shared = <ShareParams>[];
    pcdShare = (p) async => shared.add(p);
    await pumpPcd(t, Builder(builder: (c) => TextButton(onPressed: () => calendarSheet(c, 'Prime29 Steakhouse', 'Fri, Jan 15 · 8:00 PM', 'Detroit', start: DateTime.utc(2027, 1, 16, 1), uid: 'r-2'), child: const Text('open'))));
    await t.tap(find.text('open'));
    await settle(t);
    await t.tap(find.text('Calendar app (.ics)'));
    await settle(t);
    expect(shared.single.fileNameOverrides, ['reservation-r-2.ics']);
    expect(shared.single.files, hasLength(1));
    expect(find.textContaining('Couldn\'t open'), findsNothing);
    await done(t);
  });
}
