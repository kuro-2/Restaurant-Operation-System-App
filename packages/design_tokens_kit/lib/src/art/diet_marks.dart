import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../tokens.dart';

/// Vegetarian / Vegan / Chicken marks from the design system (with accessible labels).
class DietMark extends StatelessWidget {
  const DietMark(this.kind, {super.key, this.size = 16});

  final String kind; // v | vg | ch
  final double size;

  static const labels = {'v': 'Vegetarian', 'vg': 'Vegan', 'ch': 'Chicken'};
  static const _svg = {
    'v': '<circle cx="12" cy="12" r="11" fill="#1f7a3a"/><path d="M6.5 7l5.5 11L17.5 7" fill="none" stroke="#fff" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/>',
    'vg': '<circle cx="12" cy="12" r="10.2" fill="#fff" stroke="#1f7a3a" stroke-width="2"/><path d="M6.5 16.5C6 9.5 11 6 18 6c0 7-3.5 11.5-9.5 11.5" fill="#2e9e5b"/><path d="M6.5 17.5c2.5-4 5-6 8-7.5" fill="none" stroke="#fff" stroke-width="1.5" stroke-linecap="round"/>',
    'ch': '<circle cx="12" cy="12" r="11" fill="#fff1d6" stroke="#c9792f" stroke-width="1.4"/><circle cx="14.6" cy="9.4" r="5" fill="#c9792f"/><path d="M11.4 12.6L6.2 17.8" stroke="#6b4328" stroke-width="2.6" stroke-linecap="round"/><circle cx="5.3" cy="16.2" r="1.7" fill="#6b4328"/><circle cx="7.8" cy="18.9" r="1.7" fill="#6b4328"/>',
  };

  @override
  Widget build(BuildContext context) {
    final body = _svg[kind];
    if (body == null) return const SizedBox.shrink();
    return Tooltip(
      message: labels[kind]!,
      child: Semantics(
        label: labels[kind],
        child: SvgPicture.string('<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg">$body</svg>', width: size, height: size),
      ),
    );
  }
}

/// 0–3 chilies. 0 renders nothing.
class SpiceMeter extends StatelessWidget {
  const SpiceMeter(this.level, {super.key, this.size = 14});

  final int level;
  final double size;
  static const names = ['', 'Mild', 'Medium', 'Hot'];

  @override
  Widget build(BuildContext context) {
    if (level <= 0) return const SizedBox.shrink();
    final t = context.qsr;
    String chili(bool on) {
      final fill = on ? QsrTokens.toHex(t.chili) : QsrTokens.toHex(t.muted);
      return '<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg"><path d="M16.5 7.5c3.2 1 4.4 4.2 2.6 7.6-2.2 4.2-7.6 6.6-14.1 5.9 3.7-1.8 5.2-4.2 6.2-8.2.6-2.4 2.6-5.3 5.3-5.3z" fill="$fill" fill-opacity="${on ? 1 : .28}"/><path d="M16.5 7.5c-.2-1.8.8-3.1 2.4-3.6" fill="none" stroke="#2e9e5b" stroke-width="2.2" stroke-linecap="round"/></svg>';
    }

    return Tooltip(
      message: names[level.clamp(0, 3)],
      child: Semantics(
        label: 'Spice level: ${names[level.clamp(0, 3)]}',
        child: ExcludeSemantics(
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            for (var i = 1; i <= 3; i++) SvgPicture.string(chili(i <= level), width: size, height: size),
          ]),
        ),
      ),
    );
  }
}

/// Diet marks + spice meter for an item.
class DietMarks extends StatelessWidget {
  const DietMarks({super.key, required this.diet, this.spice = 0, this.size = 16});
  final List<String> diet;
  final int spice;
  final double size;

  @override
  Widget build(BuildContext context) => Wrap(
        spacing: 3,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [for (final d in diet) DietMark(d, size: size), if (spice > 0) SpiceMeter(spice, size: size - 2)],
      );
}

class DietLegend extends StatelessWidget {
  const DietLegend({super.key});

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelSmall;
    Widget entry(Widget mark, String label) => Row(mainAxisSize: MainAxisSize.min, children: [mark, const SizedBox(width: 4), Text(label, style: style)]);
    return Wrap(spacing: 12, runSpacing: 4, children: [
      entry(const DietMark('v', size: 14), 'Vegetarian'),
      entry(const DietMark('vg', size: 14), 'Vegan'),
      entry(const DietMark('ch', size: 14), 'Chicken'),
      entry(const SpiceMeter(2, size: 12), 'Spice: mild, medium, hot'),
    ]);
  }
}
