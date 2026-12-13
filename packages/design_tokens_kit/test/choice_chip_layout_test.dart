import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('QsrChoiceChips flow side by side inside a Wrap', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: QsrThemeBuilder.build(QsrTokens.light),
      home: Scaffold(
        body: ListView(children: [
          Wrap(spacing: 8, children: [
            for (final l in ['No', 'Light', 'Extra', 'On the side']) QsrChoiceChip(label: l, selected: l == 'No', onSelected: (_) {}),
          ]),
        ]),
      ),
    ));
    final boxes = [for (final l in ['No', 'Light', 'Extra', 'On the side']) tester.getRect(find.widgetWithText(QsrChoiceChip, l))];
    for (final b in boxes) {
      // ignore: avoid_print
      print(b);
    }
    expect(boxes[1].top, boxes[0].top, reason: 'second chip should be on the same row');
    expect(boxes[0].width, lessThan(200));
  });
}
