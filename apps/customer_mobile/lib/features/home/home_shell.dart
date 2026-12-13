import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/providers.dart';
import '../../widgets/readable.dart';

class HomeShell extends ConsumerWidget {
  const HomeShell({super.key, required this.shell});
  final StatefulNavigationShell shell;

  static const _tabs = [
    (Icons.restaurant_menu_outlined, Icons.restaurant_menu, 'Menu'),
    (Icons.receipt_long_outlined, Icons.receipt_long, 'Orders'),
    (Icons.card_giftcard_outlined, Icons.card_giftcard, 'Rewards'),
    (Icons.person_outline, Icons.person, 'Me'),
  ];

  void _go(int i) => shell.goBranch(i, initialLocation: i == shell.currentIndex);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cart = ref.watch(cartProvider);
    final showBag = !cart.isEmpty && shell.currentIndex == 0;
    if (isWide(context)) {
      // Tablet / desktop: side rail, content centered (menu gets a wider grid).
      final maxWidth = shell.currentIndex == 0 ? 1200.0 : kReadableWidth;
      return Scaffold(
        body: SafeArea(
          right: false,
          child: Row(children: [
            NavigationRail(
              selectedIndex: shell.currentIndex,
              onDestinationSelected: _go,
              labelType: NavigationRailLabelType.all,
              leading: const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: PipMascot(size: 44, animate: false)),
              destinations: [
                for (final (icon, selected, label) in _tabs)
                  NavigationRailDestination(icon: Icon(icon), selectedIcon: Icon(selected), label: Text(label)),
              ],
            ),
            const VerticalDivider(width: 1),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxWidth),
                  child: Column(children: [
                    Expanded(child: shell),
                    if (showBag) const Padding(padding: EdgeInsets.only(top: 8), child: BagBar()),
                  ]),
                ),
              ),
            ),
          ]),
        ),
      );
    }
    return Scaffold(
      body: shell,
      bottomNavigationBar: Column(mainAxisSize: MainAxisSize.min, children: [
        if (showBag) const BagBar(),
        NavigationBar(
          selectedIndex: shell.currentIndex,
          onDestinationSelected: _go,
          destinations: [
            for (final (icon, selected, label) in _tabs)
              NavigationDestination(icon: Icon(icon), selectedIcon: Icon(selected), label: label),
          ],
        ),
      ]),
    );
  }
}

/// Plum bag bar: item count + estimate, opens the bag.
class BagBar extends ConsumerWidget {
  const BagBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.qsr;
    final cart = ref.watch(cartProvider);
    final tt = Theme.of(context).textTheme;
    return SafeArea(
      top: false,
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        child: Semantics(
          button: true,
          label: 'View bag, ${cart.count} items, ${formatCents(cart.estimateCents)}',
          excludeSemantics: true,
          child: Material(
            color: t.plum,
            borderRadius: BorderRadius.circular(t.radiusLg),
            child: InkWell(
              borderRadius: BorderRadius.circular(t.radiusLg),
              onTap: () => context.push('/bag'),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Row(children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                    decoration: BoxDecoration(color: t.gold, borderRadius: BorderRadius.circular(QsrTokens.radiusPill)),
                    child: Text('${cart.count}', style: tt.labelLarge?.copyWith(color: t.onGold)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: Text('View bag', style: tt.titleMedium?.copyWith(color: t.onPlum))),
                  Text(formatCents(cart.estimateCents), style: tt.titleMedium?.copyWith(color: t.onPlum)),
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right, color: t.onPlum),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
