import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/providers.dart';

class HomeShell extends ConsumerWidget {
  const HomeShell({super.key, required this.shell});
  final StatefulNavigationShell shell;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cart = ref.watch(cartProvider);
    return Scaffold(
      body: shell,
      bottomNavigationBar: Column(mainAxisSize: MainAxisSize.min, children: [
        if (!cart.isEmpty && shell.currentIndex == 0) const BagBar(),
        NavigationBar(
          selectedIndex: shell.currentIndex,
          onDestinationSelected: (i) => shell.goBranch(i, initialLocation: i == shell.currentIndex),
          destinations: const [
            NavigationDestination(icon: Icon(Icons.restaurant_menu_outlined), selectedIcon: Icon(Icons.restaurant_menu), label: 'Menu'),
            NavigationDestination(icon: Icon(Icons.receipt_long_outlined), selectedIcon: Icon(Icons.receipt_long), label: 'Orders'),
            NavigationDestination(icon: Icon(Icons.card_giftcard_outlined), selectedIcon: Icon(Icons.card_giftcard), label: 'Rewards'),
            NavigationDestination(icon: Icon(Icons.person_outline), selectedIcon: Icon(Icons.person), label: 'Me'),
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
