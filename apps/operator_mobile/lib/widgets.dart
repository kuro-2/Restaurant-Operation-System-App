import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

String roleLabel(String role) => switch (role) {
      'BRAND_HQ_ADMIN' => 'Brand HQ',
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
        mascot: const PipMascot(mood: PipMood.sorry, size: 80),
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
    final tt = Theme.of(context).textTheme;
    final t = context.qsr;
    return Semantics(
      label: '$label: $value',
      excludeSemantics: true,
      child: QsrCard(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            if (icon != null) Icon(icon, size: 18, color: tone ?? t.muted),
            if (icon != null) const SizedBox(width: 6),
            Expanded(child: Text(label, style: tt.labelMedium?.copyWith(color: t.muted))),
          ]),
          const SizedBox(height: 4),
          Text(value, style: tt.headlineSmall?.copyWith(color: tone ?? t.ink)),
        ]),
      ),
    );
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
