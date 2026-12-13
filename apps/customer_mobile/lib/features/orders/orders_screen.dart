import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:toast_modifier_engine/toast_modifier_engine.dart';

import '../../state/providers.dart';
import '../../widgets/common.dart';

class OrdersScreen extends ConsumerWidget {
  const OrdersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final orders = ref.watch(myOrdersProvider);
    final tt = Theme.of(context).textTheme;
    final t = context.qsr;
    return Scaffold(
      appBar: AppBar(title: const Text('Orders')),
      body: RefreshIndicator(
        onRefresh: () => ref.refresh(myOrdersProvider.future),
        child: orders.when(
          loading: () => const LoadingPip(label: 'Digging up your orders…'),
          error: (e, _) => ErrorRetry(error: e, onRetry: () => ref.invalidate(myOrdersProvider)),
          data: (list) => list.isEmpty
              ? ListView(children: [
                  const SizedBox(height: 80),
                  QsrEmptyState(
                    mascot: const PipMascot(mood: PipMood.happy, size: 96),
                    title: 'No orders yet',
                    message: 'Your first Smash Burger is a few taps away.',
                    action: 'Start an order',
                    onAction: () => context.go('/menu'),
                  ),
                ])
              : ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: list.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (context, i) {
                    final o = list[i];
                    final status = o['status'] as String;
                    final active = const {'RECEIVED', 'PREPARING', 'READY', 'FAILED_POS_HANDOFF'}.contains(status);
                    return QsrCard(
                      onTap: () => context.push('/order/${o['id']}'),
                      semanticLabel: 'Order ${o['order_number']}, ${statusLabel(status)}, ${formatCents(asInt(o['total_cents']))}',
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          Text('#${o['order_number']}', style: tt.titleMedium),
                          const SizedBox(width: 8),
                          QsrBadge(statusLabel(status), tone: status == 'READY' ? QsrTone.success : (active ? QsrTone.brand : QsrTone.neutral)),
                          const Spacer(),
                          Text(formatCents(asInt(o['total_cents'])), style: tt.titleMedium),
                        ]),
                        const SizedBox(height: 4),
                        Text(o['summary'] as String? ?? '', style: tt.bodyMedium, maxLines: 2, overflow: TextOverflow.ellipsis),
                        Text('${modeLabel(o['fulfillment_mode'] as String? ?? 'PICKUP')} · ${dateLabel(asDate(o['placed_at']))}', style: tt.bodySmall),
                        if (!active) ...[
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: OutlinedButton.icon(
                              icon: Icon(Icons.replay, color: t.accent),
                              label: const Text('Order again'),
                              onPressed: () async {
                                final boot = await ref.read(bootProvider.future);
                                var added = 0, skipped = 0;
                                for (final it in asJsonList(o['reorder_items'])) {
                                  final sels = [for (final s in (it['selections'] as List? ?? const [])) Selection.fromJson(asJson(s))];
                                  final ok = ref.read(cartProvider.notifier).quickAdd(boot, it['catalog_item_id'] as String, quantity: asInt(it['quantity'], 1), selections: sels);
                                  ok ? added++ : skipped++;
                                }
                                if (!context.mounted) return;
                                showSnack(context, skipped == 0 ? 'Added $added items to your bag.' : 'Added $added items. $skipped are sold out or changed.',
                                    action: 'View bag', onAction: () => context.push('/bag'));
                              },
                            ),
                          ),
                        ],
                      ]),
                    );
                  },
                ),
        ),
      ),
    );
  }
}
