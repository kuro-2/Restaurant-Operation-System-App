import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'pcd.dart';

String roleLabel(String role) => switch (role) {
      'BRAND_HQ_ADMIN' => 'Brand HQ',
      'FRANCHISE_OWNER' => 'Franchise owner',
      'STORE_MANAGER' => 'Store manager',
      'SHIFT_LEAD' => 'Shift lead',
      'KITCHEN_STAFF' => 'Kitchen',
      'CURBSIDE_RUNNER' => 'Curbside runner',
      _ => role,
    };

void snack(BuildContext context, String message) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(message)));

/// Runs an operator action with friendly error + optional success message.
Future<T?> act<T>(BuildContext context, Future<T> Function() f, {String? done}) async {
  try {
    final r = await f();
    if (done != null && context.mounted) snack(context, done);
    return r;
  } catch (e) {
    if (context.mounted) snack(context, QsrApiException.from(e).friendly);
    return null;
  }
}

class ErrorView extends StatelessWidget {
  const ErrorView({super.key, required this.error, required this.onRetry});
  final Object error;
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) => QsrEmptyState(
        mascot: Icon(Icons.cloud_off_outlined, size: 44, color: context.qsr.muted),
        title: 'Could not load',
        message: QsrApiException.from(error).friendly,
        action: 'Retry',
        onAction: onRetry,
      );
}

/// Standard async section body.
Widget asyncBody<T>(AsyncValue<T> v, Widget Function(T) data, {required VoidCallback retry}) => v.when(
      skipLoadingOnRefresh: true,
      skipLoadingOnReload: true,
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => ErrorView(error: e, onRetry: retry),
      data: data,
    );

class StatTile extends StatelessWidget {
  const StatTile({super.key, required this.label, required this.value, this.tone, this.icon});
  final String label, value;
  final Color? tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    return LayoutBuilder(builder: (context, c) {
      // In a grid the value sits at the bottom of the tile; in a list row (unbounded height) a
      // Spacer would throw, so the value follows the label with a fixed gap instead.
      final bounded = c.hasBoundedHeight;
      return Semantics(
      label: '$label: $value',
      excludeSemantics: true,
      child: QsrCard(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(label.toUpperCase(), maxLines: 1, overflow: TextOverflow.ellipsis, style: ts(10, w: w6, ls: 1.8, c: t.muted))),
            if (icon != null) Icon(icon, size: 16, color: tone ?? t.muted),
          ]),
          if (bounded) const Spacer() else const SizedBox(height: 10),
          FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(value, style: ts(24, w: w7, c: tone ?? t.ink))),
        ]),
      ),
    );
    });
  }
}

String ago(DateTime? d) {
  if (d == null) return '';
  final m = DateTime.now().difference(d).inMinutes;
  if (m < 1) return 'just now';
  if (m < 60) return '${m}m ago';
  if (m < 1440) return '${m ~/ 60}h ago';
  return '${m ~/ 1440}d ago';
}

String clock(DateTime? d) {
  if (d == null) return '';
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '$h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
}

const refundReasons = {
  'ITEM_MISSING': 'Item missing',
  'FOOD_QUALITY': 'Food quality',
  'LATE_DELIVERY': 'Too late',
  'CUSTOMER_CANCEL': 'Customer cancelled',
  'STORE_OFFLINE': 'Store problem',
  'POS_HANDOFF_TIMEOUT': 'Kitchen never got it',
  'COURIER_DAMAGE': 'Courier damage',
};

/// Section heading in the PCD style: small uppercase tracked label, optional action on the right.
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.title, {super.key, this.action, this.onAction});
  final String title;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 10),
        child: Row(children: [
          Expanded(child: Semantics(header: true, child: Kicker(title))),
          if (action != null)
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(minimumSize: const Size(48, 36), padding: const EdgeInsets.symmetric(horizontal: 8)),
              child: Text(action!, style: ts(12.5, w: w6, c: context.qsr.ink)),
            ),
        ]),
      );
}

/// Item photo, or (with no photo) a dark PCD tile with the item's initial.
class ItemThumb extends StatelessWidget {
  const ItemThumb({super.key, this.url, required this.name, this.size = 48, this.radius = 10});
  final String? url;
  final String name;
  final double size, radius;

  @override
  Widget build(BuildContext context) {
    final src = url;
    if (src != null && src.isNotEmpty) return MenuImage(url: src, size: size, radius: radius);
    final t = context.qsr;
    final initial = name.trim().isEmpty ? '·' : name.trim()[0].toUpperCase();
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: t.blush, borderRadius: BorderRadius.circular(radius), border: Border.all(color: t.line)),
        child: Text.rich(
          TextSpan(text: initial, children: [TextSpan(text: '.', style: TextStyle(color: C.red))]),
          style: ts(size * 0.38, w: w7, c: t.ink, h: 1),
        ),
      ),
    );
  }
}
