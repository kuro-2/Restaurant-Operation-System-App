import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// Primary action button (magenta, ≥ 48 dp, optional trailing amount).
class QsrPrimaryButton extends StatelessWidget {
  const QsrPrimaryButton({super.key, required this.label, this.onPressed, this.trailing, this.busy = false, this.icon, this.expand = true});

  final String label;
  final VoidCallback? onPressed;
  final String? trailing;
  final bool busy;
  final IconData? icon;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final child = busy
        ? SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: t.onMagenta))
        : Row(
            mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
            mainAxisAlignment: trailing == null ? MainAxisAlignment.center : MainAxisAlignment.spaceBetween,
            children: [
              Row(mainAxisSize: MainAxisSize.min, children: [
                if (icon != null) ...[Icon(icon, size: 20), const SizedBox(width: 8)],
                Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
              ]),
              if (trailing != null) Text(trailing!),
            ],
          );
    final button = FilledButton(onPressed: busy ? null : onPressed, child: child);
    return Semantics(button: true, label: trailing == null ? label : '$label, $trailing', excludeSemantics: true, enabled: onPressed != null, child: expand ? SizedBox(width: double.infinity, child: button) : button);
  }
}

/// Section header: display font title with optional action.
class QsrSectionTitle extends StatelessWidget {
  const QsrSectionTitle(this.title, {super.key, this.action, this.onAction});
  final String title;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: QsrTokens.space8, bottom: QsrTokens.space8),
        child: Row(children: [
          Expanded(child: Semantics(header: true, child: Text(title, style: Theme.of(context).textTheme.titleLarge))),
          if (action != null) TextButton(onPressed: onAction, child: Text(action!)),
        ]),
      );
}

enum QsrTone { neutral, brand, success, gold, chili, plum }

/// Small pill badge (deal, hot, ready...). Colors always come in on-/background pairs.
class QsrBadge extends StatelessWidget {
  const QsrBadge(this.label, {super.key, this.tone = QsrTone.neutral, this.icon});
  final String label;
  final QsrTone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final (bg, fg) = switch (tone) {
      QsrTone.brand => (t.magenta, t.onMagenta),
      QsrTone.success => (t.success, t.onSuccess),
      QsrTone.gold => (t.gold, t.onGold),
      QsrTone.chili => (t.chili, t.onChili),
      QsrTone.plum => (t.plum, t.onPlum),
      QsrTone.neutral => (t.blush, t.ink),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(QsrTokens.radiusPill)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 13, color: fg), const SizedBox(width: 3)],
        Text(label, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: fg, fontWeight: FontWeight.w800)),
      ]),
    );
  }
}

/// Card surface with the design-system border and radius.
class QsrCard extends StatelessWidget {
  const QsrCard({super.key, required this.child, this.onTap, this.padding = const EdgeInsets.all(QsrTokens.space16), this.color, this.semanticLabel});
  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsets padding;
  final Color? color;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final radius = BorderRadius.circular(t.radiusLg);
    final content = Padding(padding: padding, child: child);
    return Semantics(
      button: onTap != null,
      label: semanticLabel,
      child: Material(
        color: color ?? t.surface,
        shape: RoundedRectangleBorder(borderRadius: radius, side: BorderSide(color: t.line, width: 1.5)),
        clipBehavior: Clip.antiAlias,
        child: onTap == null ? content : InkWell(onTap: onTap, child: content),
      ),
    );
  }
}

/// − n + stepper with 48 dp targets.
class QsrStepper extends StatelessWidget {
  const QsrStepper({super.key, required this.value, required this.onChanged, this.min = 0, this.max = 50, this.label = 'Quantity'});
  final int value, min, max;
  final ValueChanged<int> onChanged;
  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    return Container(
      decoration: BoxDecoration(border: Border.all(color: t.line, width: 1.5), borderRadius: BorderRadius.circular(QsrTokens.radiusPill), color: t.surface),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(
          tooltip: value - 1 < min ? null : (value == 1 && min == 0 ? 'Remove' : 'Decrease $label'),
          onPressed: value > min ? () => onChanged(value - 1) : null,
          icon: Icon(value == 1 && min == 0 ? Icons.delete_outline : Icons.remove),
        ),
        Semantics(label: '$label $value', liveRegion: true, child: ExcludeSemantics(child: Text('$value', style: Theme.of(context).textTheme.titleMedium))),
        IconButton(tooltip: 'Increase $label', onPressed: value < max ? () => onChanged(value + 1) : null, icon: const Icon(Icons.add)),
      ]),
    );
  }
}

/// Selectable chip with a 48 dp hit area (filter rows, tips, slots...).
class QsrChoiceChip extends StatelessWidget {
  const QsrChoiceChip({super.key, required this.label, required this.selected, required this.onSelected, this.enabled = true, this.leading});
  final String label;
  final bool selected, enabled;
  final ValueChanged<bool> onSelected;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: QsrTokens.minTap),
      child: Center(
        widthFactor: 1, // shrink-wrap horizontally so chips flow side by side inside a Wrap
        child: ChoiceChip(
          avatar: leading,
          label: Text(label),
          selected: selected,
          onSelected: enabled ? onSelected : null,
          labelStyle: Theme.of(context).textTheme.labelMedium?.copyWith(color: selected ? t.onPlum : (enabled ? t.ink : t.muted)),
          materialTapTargetSize: MaterialTapTargetSize.padded,
        ),
      ),
    );
  }
}

/// Progress meter (free-fries meter, tier progress).
class QsrMeter extends StatelessWidget {
  const QsrMeter({super.key, required this.value, required this.label, this.color});
  final double value;
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    return Semantics(
      label: label,
      value: '${(value.clamp(0, 1) * 100).round()} percent',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(QsrTokens.radiusPill),
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: value.clamp(0, 1)),
          duration: context.reduceMotion ? Duration.zero : const Duration(milliseconds: 500),
          curve: Curves.easeOutCubic,
          builder: (_, v, _) => LinearProgressIndicator(value: v, minHeight: 10, color: color ?? t.gold, backgroundColor: t.line),
        ),
      ),
    );
  }
}

/// Empty / error state with Pip.
class QsrEmptyState extends StatelessWidget {
  const QsrEmptyState({super.key, required this.title, this.message, this.action, this.onAction, this.mascot});
  final String title;
  final String? message;
  final String? action;
  final VoidCallback? onAction;
  final Widget? mascot;

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(QsrTokens.space24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ?mascot,
          const SizedBox(height: 12),
          Text(title, style: tt.titleLarge, textAlign: TextAlign.center),
          if (message != null) ...[const SizedBox(height: 6), Text(message!, style: tt.bodyMedium?.copyWith(color: context.qsr.muted), textAlign: TextAlign.center)],
          if (action != null) ...[const SizedBox(height: 16), QsrPrimaryButton(label: action!, onPressed: onAction, expand: false)],
        ]),
      ),
    );
  }
}
