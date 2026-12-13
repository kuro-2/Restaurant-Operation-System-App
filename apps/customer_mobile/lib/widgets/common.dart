import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:material_ui/material_ui.dart';

void showSnack(BuildContext context, String message, {String? action, VoidCallback? onAction}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(message),
      action: action == null ? null : SnackBarAction(label: action, onPressed: onAction ?? () {}),
    ));
}

void showError(BuildContext context, Object error) => showSnack(context, QsrApiException.from(error).friendly);

/// Standard error view with retry and a sorry Pip.
class ErrorRetry extends StatelessWidget {
  const ErrorRetry({super.key, required this.error, required this.onRetry});
  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => QsrEmptyState(
        mascot: const PipMascot(mood: PipMood.sorry, size: 88),
        title: 'Something went wrong',
        message: QsrApiException.from(error).friendly,
        action: 'Try again',
        onAction: onRetry,
      );
}

class LoadingPip extends StatelessWidget {
  const LoadingPip({super.key, this.label = 'Warming up the grill…'});
  final String label;

  @override
  Widget build(BuildContext context) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const PipMascot(mood: PipMood.cooking, size: 84),
          const SizedBox(height: 12),
          Text(label, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: context.qsr.muted)),
        ]),
      );
}

/// Labeled summary row ("Subtotal  $12.34").
class MoneyRow extends StatelessWidget {
  const MoneyRow(this.label, this.cents, {super.key, this.bold = false, this.color, this.hideIfZero = false, this.prefix = ''});
  final String label;
  final int cents;
  final bool bold, hideIfZero;
  final Color? color;
  final String prefix;

  @override
  Widget build(BuildContext context) {
    if (hideIfZero && cents == 0) return const SizedBox.shrink();
    final tt = Theme.of(context).textTheme;
    final style = (bold ? tt.titleMedium : tt.bodyMedium)?.copyWith(color: color);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        Expanded(child: Text(label, style: style)),
        Text('$prefix${formatCents(cents)}', style: style),
      ]),
    );
  }
}

String? validateEmail(String? v) {
  final s = (v ?? '').trim();
  if (s.isEmpty) return 'Enter your email.';
  if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(s)) return 'That email does not look right.';
  return null;
}

String? validatePhone(String? v) {
  final d = (v ?? '').replaceAll(RegExp(r'\D'), '');
  if (d.length == 11 && d.startsWith('1')) return null;
  if (d.length != 10) return 'Enter a 10-digit mobile number.';
  return null;
}

/// 0–4 score used by the password strength meter.
int passwordScore(String p) {
  var s = 0;
  if (p.length >= 8) s++;
  if (p.length >= 12) s++;
  if (RegExp(r'[A-Z]').hasMatch(p) && RegExp(r'[a-z]').hasMatch(p)) s++;
  if (RegExp(r'\d').hasMatch(p)) s++;
  if (RegExp(r'[^A-Za-z0-9]').hasMatch(p)) s++;
  return s.clamp(0, 4);
}

String timeLabel(DateTime? d) {
  if (d == null) return '';
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final m = d.minute.toString().padLeft(2, '0');
  return '$h:$m ${d.hour < 12 ? 'AM' : 'PM'}';
}

String dateLabel(DateTime? d) {
  if (d == null) return '';
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${months[d.month - 1]} ${d.day}, ${timeLabel(d)}';
}
