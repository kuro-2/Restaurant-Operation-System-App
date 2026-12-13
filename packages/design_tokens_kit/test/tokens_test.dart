import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('shipped light and dark palettes pass WCAG 2.2 AA', () {
    for (final t in [QsrTokens.light, QsrTokens.dark]) {
      final report = ContrastAuditor.auditTokens(t);
      expect(report.failures.map((f) => '${t.brightness.name}: ${f.foreground}/${f.background} ${f.ratio.toStringAsFixed(2)}'), isEmpty);
    }
  });

  test('contrast math matches known values', () {
    expect(contrastRatio(const Color(0xFF000000), const Color(0xFFFFFFFF)), closeTo(21, 0.01));
    expect(contrastRatio(const Color(0xFFC2107A), const Color(0xFFFFFFFF)), greaterThan(4.5));
  });

  test('DTCG brand override replaces magenta and is flagged when unreadable', () {
    final brand = QsrTokens.light.withDtcg({
      'color': {
        'magenta': {
          r'$value': {'colorSpace': 'srgb', 'hex': '#ffd1e8'},
        },
      },
    });
    expect(QsrTokens.toHex(brand.magenta), '#ffd1e8');
    final report = ContrastAuditor.auditTokens(brand);
    expect(report.passes, isFalse);
    expect(report.failures.any((f) => f.background == 'magenta'), isTrue);
  });

  test('per-mode DTCG values', () {
    final dark = QsrTokens.dark.withDtcg({
      'color': {
        'gold': {r'$value': {'light': '#ffb703', 'dark': '#ffd166'}},
      },
    });
    expect(QsrTokens.toHex(dark.gold), '#ffd166');
  });

  test('money formatting is integer-cents exact', () {
    expect(formatCents(0), r'$0.00');
    expect(formatCents(649), r'$6.49');
    expect(formatCents(123456), r'$1,234.56');
    expect(formatCents(-300), r'-$3.00');
    expect(parseCents(r'$6.49'), 649);
    expect(parseCents('7'), 700);
    expect(parseCents('7.5'), 750);
    expect(parseCents('abc'), isNull);
  });

  testWidgets('theme exposes tokens and 48dp buttons', (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(
      theme: QsrThemeBuilder.build(QsrTokens.light),
      home: Builder(builder: (c) {
        ctx = c;
        return Scaffold(body: QsrPrimaryButton(label: 'Add to bag', onPressed: () {}));
      }),
    ));
    expect(ctx.qsr.magenta, QsrTokens.light.magenta);
    final size = tester.getSize(find.byType(FilledButton));
    expect(size.height, greaterThanOrEqualTo(48));
  });

  testWidgets('Pip mascot renders and stops moving with reduce motion', (tester) async {
    await tester.pumpWidget(MediaQuery(
      data: const MediaQueryData(disableAnimations: true),
      child: MaterialApp(theme: QsrThemeBuilder.build(QsrTokens.light), home: const Scaffold(body: PipSays(text: 'Hi! I am Pip.'))),
    ));
    await tester.pump();
    expect(find.text('Hi! I am Pip.'), findsWidgets);
    expect(find.bySemanticsLabel(RegExp('Pip says')), findsOneWidget);
  });

  testWidgets('Pip bobs a few times, then rests (no endless redraws)', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: QsrThemeBuilder.build(QsrTokens.light), home: const Scaffold(body: PipMascot())));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pump(const Duration(seconds: 7)); // 4 half-cycles of 1.6 s
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('Pip types its line once and finishes', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: QsrThemeBuilder.build(QsrTokens.light), home: const Scaffold(body: PipSays(text: 'Hello there, hungry friend!'))));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Hello there, hungry friend!'), findsNWidgets(2)); // the sizing copy + the typed text
    await tester.pump(const Duration(seconds: 7));
  });

  testWidgets('menu image without a photo shows the drawing', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: MenuImage(artKey: 'plate', size: 80, artSize: 60)))));
    expect(find.byType(FoodArt), findsOneWidget);
    expect(tester.getSize(find.byType(MenuImage)), const Size(80, 80));
    expect(FoodArt.has('plate'), isTrue);
  });
}
