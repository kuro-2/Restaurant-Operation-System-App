import 'package:brand_kit/brand_kit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('live colors follow the palette', () {
    const ink = LiveColor('ink');
    LiveColor.palette = Palette.pcdDark;
    expect(ink.toARGB32(), 0xFFF3F3F2);
    LiveColor.palette = Palette.pcdLight;
    expect(ink.toARGB32(), 0xFF151515);
    expect(ink.withValues(alpha: 0.5).a, closeTo(0.5, 0.01));
    expect(Color.lerp(ink, const Color(0xFFFFFFFF), 0)!.toARGB32(), 0xFF151515);
  });

  testWidgets('paints with the live value', (tester) async {
    LiveColor.palette = Palette.pcdDark.withAccent(const Color(0xFF00FF00));
    await tester.pumpWidget(const Directionality(textDirection: TextDirection.ltr, child: ColoredBox(color: LiveColor('accent'), child: SizedBox(width: 10, height: 10))));
    final box = tester.widget<ColoredBox>(find.byType(ColoredBox));
    expect(box.color.toARGB32(), 0xFF00FF00);
  });

  test('holiday windows', () {
    final t = HolidayTheme.fromJson('ny', {'start': '12-30', 'end': '01-02'});
    expect(t.covers(DateTime(2026, 12, 31)), isTrue);
    expect(t.covers(DateTime(2027, 1, 2)), isTrue);
    expect(t.covers(DateTime(2027, 1, 3)), isFalse);
    final cfg = BrandConfig(pcdDefaultConfig(), today: DateTime(2026, 12, 19));
    expect(cfg.holidayFor('customer')?.key, 'christmas');
    expect(BrandConfig(pcdDefaultConfig(), today: DateTime(2026, 8, 1)).holidayFor('customer'), isNull);
    expect(cfg.palette('customer', dark: true).accent.toARGB32(), 0xFFF70206);
  });
}
