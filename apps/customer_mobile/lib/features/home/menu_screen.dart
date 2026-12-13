import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/providers.dart';
import '../../widgets/common.dart';
import 'item_sheet.dart';
import 'store_picker.dart';

enum MenuSort { popular, priceLow, priceHigh, calories }

class MenuScreen extends ConsumerStatefulWidget {
  const MenuScreen({super.key});
  @override
  ConsumerState<MenuScreen> createState() => _MenuScreenState();
}

class _MenuScreenState extends ConsumerState<MenuScreen> {
  String _group = 'all';
  String _query = '';
  MenuSort _sort = MenuSort.popular;
  bool _goodFit = false;

  @override
  Widget build(BuildContext context) {
    final boot = ref.watch(bootProvider);
    return boot.when(
      loading: () => const Scaffold(body: LoadingPip()),
      error: (e, _) => Scaffold(body: ErrorRetry(error: e, onRetry: () => ref.invalidate(bootProvider))),
      data: (b) => _build(context, b),
    );
  }

  Widget _build(BuildContext context, BootData boot) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final session = ref.watch(sessionProvider);
    final store = boot.store(session.storeId ?? boot.storeId);
    final avoid = ref.watch(allergenAvoidProvider);
    final favorites = ref.watch(favoritesProvider);
    final firstName = (boot.me?['first_name'] as String?) ?? session.guestName?.split(' ').first;

    var items = boot.items.where((i) {
      if (_group == 'faves' && !favorites.contains(i.id)) return false;
      if (_group != 'all' && _group != 'faves' && i.groupId != _group) return false;
      if (_goodFit && avoid.isNotEmpty && !i.fitsAllergies(avoid)) return false;
      if (_query.isNotEmpty) {
        final q = _query.toLowerCase();
        return i.name.toLowerCase().contains(q) || i.description.toLowerCase().contains(q) || (i.tag ?? '').toLowerCase().contains(q);
      }
      return true;
    }).toList();
    switch (_sort) {
      case MenuSort.priceLow:
        items.sort((a, b) => a.priceCents.compareTo(b.priceCents));
      case MenuSort.priceHigh:
        items.sort((a, b) => b.priceCents.compareTo(a.priceCents));
      case MenuSort.calories:
        items.sort((a, b) => a.calories.compareTo(b.calories));
      case MenuSort.popular:
        break;
    }
    // Sold-out items sink to the bottom but stay visible (with "Sold out").
    items = [...items.where((i) => !i.soldOut), ...items.where((i) => i.soldOut)];

    return Scaffold(
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(bootProvider);
          ref.invalidate(profileProvider);
          await ref.read(bootProvider.future);
        },
        child: CustomScrollView(slivers: [
          SliverAppBar(
            floating: true,
            titleSpacing: 16,
            toolbarHeight: 64,
            title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(firstName == null ? 'Hungry?' : 'Hi $firstName!', style: tt.headlineSmall),
              Text(boot.brandName, style: tt.bodySmall),
            ]),
            actions: [
              IconButton(tooltip: 'Ask Pip', onPressed: () => context.push('/ask'), icon: const PipMascot(size: 34, animate: false, semanticLabel: 'Ask Pip')),
              if (boot.flag('group_ordering'))
                IconButton(tooltip: 'Group order', onPressed: () => context.push('/group'), icon: const Icon(Icons.groups_2_outlined)),
              const SizedBox(width: 4),
            ],
          ),
          SliverToBoxAdapter(child: StoreHeader(store: store, boot: boot)),
          if (store != null && !store.state.accepting)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: QsrCard(
                  color: t.blush,
                  child: PipSays(text: '${store.state.reason ?? 'This store is paused.'} You can still browse or schedule for later.', mood: PipMood.sorry, size: 56, compact: true),
                ),
              ),
            ),
          if (boot.offers.isNotEmpty) SliverToBoxAdapter(child: _OffersCarousel(boot: boot)),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: TextField(
                decoration: const InputDecoration(hintText: 'Search burgers, shakes, vegan…', prefixIcon: Icon(Icons.search), isDense: true),
                onChanged: (v) => setState(() => _query = v.trim()),
                textInputAction: TextInputAction.search,
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: SizedBox(
              height: 56,
              child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
                for (final (id, label) in [('all', 'All'), ('faves', '♥ Faves'), for (final g in boot.groups) (g.id, g.name)])
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: QsrChoiceChip(label: label, selected: _group == id, onSelected: (_) => setState(() => _group = id)),
                  ),
              ]),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(children: [
                Expanded(
                  child: Semantics(
                    toggled: _goodFit,
                    child: InkWell(
                      onTap: () => avoid.isEmpty ? _openAllergens(context) : setState(() => _goodFit = !_goodFit),
                      borderRadius: BorderRadius.circular(t.radiusMd),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: Row(children: [
                          Icon(_goodFit ? Icons.check_circle : Icons.health_and_safety_outlined, color: _goodFit ? t.success : t.muted, size: 20),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              avoid.isEmpty ? 'Set allergies' : (_goodFit ? 'Good fit only (${avoid.length})' : 'Show good fit'),
                              style: tt.labelMedium,
                            ),
                          ),
                        ]),
                      ),
                    ),
                  ),
                ),
                PopupMenuButton<MenuSort>(
                  tooltip: 'Sort menu',
                  initialValue: _sort,
                  onSelected: (s) => setState(() => _sort = s),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: MenuSort.popular, child: Text('Popular')),
                    PopupMenuItem(value: MenuSort.priceLow, child: Text('Price: low to high')),
                    PopupMenuItem(value: MenuSort.priceHigh, child: Text('Price: high to low')),
                    PopupMenuItem(value: MenuSort.calories, child: Text('Calories')),
                  ],
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.swap_vert, color: t.ink, size: 20),
                      const SizedBox(width: 4),
                      Text(switch (_sort) {
                        MenuSort.popular => 'Popular',
                        MenuSort.priceLow => 'Price ↑',
                        MenuSort.priceHigh => 'Price ↓',
                        MenuSort.calories => 'Calories',
                      }, style: tt.labelMedium),
                    ]),
                  ),
                ),
              ]),
            ),
          ),
          if (items.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: QsrEmptyState(
                mascot: const PipMascot(mood: PipMood.sorry, size: 72),
                title: _group == 'faves' ? 'No faves yet' : 'Nothing matches',
                message: _group == 'faves' ? 'Tap the heart on anything you love.' : 'Try another search or filter.',
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              // One column on phones; 2 or 3 columns on tablets / desktop browsers.
              sliver: SliverLayoutBuilder(builder: (context, c) {
                final cols = c.crossAxisExtent >= 1060 ? 3 : c.crossAxisExtent >= 680 ? 2 : 1;
                final rows = (items.length / cols).ceil();
                Widget card(int i) => ItemCard(
                    item: items[i], boot: boot, favorite: favorites.contains(items[i].id), goodFit: avoid.isNotEmpty && items[i].fitsAllergies(avoid));
                return SliverList.separated(
                  itemCount: rows + 1,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (context, r) {
                    if (r == rows) return const Padding(padding: EdgeInsets.only(top: 8), child: DietLegend());
                    if (cols == 1) return card(r);
                    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      for (var k = 0; k < cols; k++) ...[
                        if (k > 0) const SizedBox(width: 12),
                        Expanded(child: r * cols + k < items.length ? card(r * cols + k) : const SizedBox.shrink()),
                      ],
                    ]);
                  },
                );
              }),
            ),
        ]),
      ),
    );
  }

  Future<void> _openAllergens(BuildContext context) async {
    showSnack(context, 'Set your allergies in Me → Allergies to filter the menu.', action: 'Open', onAction: () => context.go('/profile'));
  }
}

class _OffersCarousel extends ConsumerStatefulWidget {
  const _OffersCarousel({required this.boot});
  final BootData boot;
  @override
  ConsumerState<_OffersCarousel> createState() => _OffersCarouselState();
}

class _OffersCarouselState extends ConsumerState<_OffersCarousel> {
  final _controller = PageController(viewportFraction: .88);
  int _page = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final offers = widget.boot.offers;
    return Column(children: [
      SizedBox(
        height: 150,
        child: PageView.builder(
          controller: _controller,
          itemCount: offers.length,
          onPageChanged: (p) => setState(() => _page = p),
          itemBuilder: (context, i) {
            final o = offers[i];
            final (bg, fg) = switch (o.variant) {
              'gold' => (t.gold, t.onGold),
              'alt' => (t.magenta, t.onMagenta),
              'soft' => (t.blush, t.ink),
              _ => (t.plum, t.onPlum),
            };
            return Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
              child: Semantics(
                button: o.itemId != null,
                label: '${o.title}. ${o.subtitle}${o.priceCents != null ? '. ${formatCents(o.priceCents!)}' : ''}',
                excludeSemantics: true,
                child: Material(
                  color: bg,
                  borderRadius: BorderRadius.circular(t.radiusLg),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: o.itemId == null
                        ? null
                        : () {
                            final item = widget.boot.item(o.itemId!);
                            if (item != null) showItemSheet(context, item);
                          },
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(children: [
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                            Text(o.title, style: tt.titleLarge?.copyWith(color: fg), maxLines: 2),
                            const SizedBox(height: 4),
                            Text(o.subtitle, style: tt.bodySmall?.copyWith(color: fg), maxLines: 2),
                            if (o.priceCents != null) ...[
                              const SizedBox(height: 8),
                              Text(formatCents(o.priceCents!), style: tt.titleMedium?.copyWith(color: fg)),
                            ],
                          ]),
                        ),
                        FoodArt(o.artKey, size: 96),
                      ]),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
      if (offers.length > 1)
        ExcludeSemantics(
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (var i = 0; i < offers.length; i++)
              AnimatedContainer(
                duration: context.reduceMotion ? Duration.zero : const Duration(milliseconds: 200),
                width: i == _page ? 18 : 6,
                height: 6,
                margin: const EdgeInsets.all(3),
                decoration: BoxDecoration(color: i == _page ? t.accent : t.line, borderRadius: BorderRadius.circular(3)),
              ),
          ]),
        ),
    ]);
  }
}

class ItemCard extends ConsumerWidget {
  const ItemCard({super.key, required this.item, required this.boot, required this.favorite, this.goodFit = false});
  final MenuItem item;
  final BootData boot;
  final bool favorite, goodFit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final muted = item.soldOut;
    // A sold-out card is dimmed with a light veil painted on top (cheaper than Opacity, which repaints the card offscreen).
    return Container(
      foregroundDecoration: muted ? BoxDecoration(color: t.ground.withValues(alpha: .45), borderRadius: BorderRadius.circular(t.radiusLg)) : null,
      child: QsrCard(
        padding: const EdgeInsets.all(12),
        onTap: muted ? null : () => showItemSheet(context, item),
        semanticLabel: '${item.name}, ${formatCents(item.priceCents)}, ${item.calories} calories${muted ? ', sold out' : ''}',
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 92,
            height: 92,
            decoration: BoxDecoration(color: t.blush, borderRadius: BorderRadius.circular(t.radiusMd)),
            alignment: Alignment.center,
            child: MenuImage(url: item.imageUrl, artKey: item.artKey, size: 92, artSize: 80, radius: t.radiusMd),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(item.name, style: tt.titleMedium)),
                _FavoriteButton(item: item, favorite: favorite),
              ]),
              Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                if (item.soldOut) const QsrBadge('Sold out', tone: QsrTone.neutral),
                if (!item.soldOut && item.tag != null)
                  QsrBadge(item.tag!, tone: item.tag == 'Spicy' ? QsrTone.chili : (item.isSecret ? QsrTone.plum : QsrTone.gold)),
                if (item.lowStock && !item.soldOut) QsrBadge('Only ${item.quantity} left', tone: QsrTone.chili),
                if (goodFit) const QsrBadge('Good fit', tone: QsrTone.success, icon: Icons.check),
                DietMarks(diet: item.diet, spice: item.spice),
              ]),
              const SizedBox(height: 4),
              Text(item.description, style: tt.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 6),
              Row(children: [
                Text(formatCents(item.priceCents), style: tt.titleMedium),
                const SizedBox(width: 8),
                Text('${item.calories} cal', style: tt.labelSmall),
                const Spacer(),
                if (!item.soldOut)
                  IconButton.filled(
                    tooltip: 'Add ${item.name}',
                    style: IconButton.styleFrom(backgroundColor: t.magenta, foregroundColor: t.onMagenta),
                    onPressed: () {
                      final simple = item.modifierGroupIds.every((g) => (boot.engine.group(g)?.min ?? 0) == 0 || (boot.engine.group(g)?.options.any((o) => o.isDefault) ?? false));
                      if (item.modifierGroupIds.isEmpty || (simple && item.isCombo)) {
                        if (ref.read(cartProvider.notifier).quickAdd(boot, item.id)) showSnack(context, '${item.name} added to your bag.');
                      } else {
                        showItemSheet(context, item);
                      }
                    },
                    icon: const Icon(Icons.add),
                  ),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _FavoriteButton extends ConsumerWidget {
  const _FavoriteButton({required this.item, required this.favorite});
  final MenuItem item;
  final bool favorite;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.qsr;
    return IconButton(
      tooltip: favorite ? 'Remove ${item.name} from faves' : 'Add ${item.name} to faves',
      icon: Icon(favorite ? Icons.favorite : Icons.favorite_border, color: favorite ? t.accent : t.muted),
      onPressed: () async {
        final profile = ref.read(profileProvider).value;
        if (profile == null) {
          ref.read(sessionProvider.notifier).toggleGuestFavorite(item.id);
          return;
        }
        try {
          await ref.read(apiProvider).setFavorite(profile['id'] as String, item.id, !favorite);
          ref.invalidate(profileProvider);
        } catch (e) {
          if (context.mounted) showError(context, e);
        }
      },
    );
  }
}
