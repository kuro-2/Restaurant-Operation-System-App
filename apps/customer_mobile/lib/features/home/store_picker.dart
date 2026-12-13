import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/providers.dart';

IconData modeIcon(String mode) => switch (mode) {
      'CURBSIDE' => Icons.directions_car_outlined,
      'DRIVE_THRU' => Icons.drive_eta_outlined,
      'DELIVERY' => Icons.delivery_dining_outlined,
      _ => Icons.shopping_bag_outlined,
    };

/// Store + fulfillment mode + ETA strip on the menu.
class StoreHeader extends ConsumerWidget {
  const StoreHeader({super.key, required this.store, required this.boot});
  final StoreInfo? store;
  final BootData boot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final session = ref.watch(sessionProvider);
    final s = store;
    if (s == null) return const SizedBox.shrink();
    final mode = s.modes.contains(session.mode) ? session.mode : s.modes.first;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
      child: QsrCard(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Column(children: [
          InkWell(
            onTap: () => showStorePicker(context, boot),
            borderRadius: BorderRadius.circular(t.radiusMd),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Row(children: [
                Icon(Icons.storefront_outlined, color: t.accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Pip\'s ${s.name}', style: tt.titleSmall),
                    Text(s.state.accepting ? 'Ready in about ${s.state.etaMinutes} min · ${s.address}' : (s.state.reason ?? 'Paused'),
                        style: tt.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ]),
                ),
                Text('Change', style: tt.labelMedium?.copyWith(color: t.accent)),
              ]),
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<String>(
              showSelectedIcon: false,
              segments: [for (final m in s.modes) ButtonSegment(value: m, label: Text(modeLabel(m)), icon: Icon(modeIcon(m), size: 18))],
              selected: {mode},
              onSelectionChanged: (v) => ref.read(sessionProvider.notifier).setMode(v.first),
            ),
          ),
        ]),
      ),
    );
  }
}

Future<void> showStorePicker(BuildContext context, BootData boot) => showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      builder: (context) => Consumer(builder: (context, ref, _) {
        final tt = Theme.of(context).textTheme;
        final t = context.qsr;
        final current = ref.watch(sessionProvider).storeId ?? boot.storeId;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Semantics(header: true, child: Text('Pick a store', style: tt.titleLarge)),
              const SizedBox(height: 12),
              for (final s in boot.stores) ...[
                QsrCard(
                  color: s.id == current ? t.blush : null,
                  onTap: () {
                    ref.read(sessionProvider.notifier).setStore(s.id);
                    ref.read(cartProvider.notifier).setSchedule(null, null);
                    Navigator.pop(context);
                  },
                  semanticLabel: '${s.name}, ${s.address}, ${s.state.accepting ? 'open, about ${s.state.etaMinutes} minutes' : 'paused'}${s.id == current ? ', selected' : ''}',
                  child: Row(children: [
                    Icon(s.id == current ? Icons.radio_button_checked : Icons.radio_button_off, color: t.accent),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('Pip\'s ${s.name}', style: tt.titleSmall),
                        Text(s.address, style: tt.bodySmall),
                        const SizedBox(height: 4),
                        Wrap(spacing: 6, children: [
                          QsrBadge(s.state.accepting ? '~${s.state.etaMinutes} min' : 'Paused', tone: s.state.accepting ? QsrTone.success : QsrTone.neutral),
                          for (final m in s.modes) QsrBadge(modeLabel(m)),
                        ]),
                      ]),
                    ),
                  ]),
                ),
                const SizedBox(height: 10),
              ],
            ]),
          ),
        );
      }),
    );
