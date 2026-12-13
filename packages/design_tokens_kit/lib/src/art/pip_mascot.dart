import 'dart:async';

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../tokens.dart';

enum PipMood { happy, excited, cooking, sorry }

/// Pip, the talking takeout bag (ported 1:1 from design_system/components/bundle.js).
class PipMascot extends StatefulWidget {
  const PipMascot({super.key, this.mood = PipMood.happy, this.size = 96, this.animate = true, this.semanticLabel});

  final PipMood mood;
  final double size;
  final bool animate;
  final String? semanticLabel;

  static String svg(PipMood mood, {required String magenta, required String onMagenta, required String ink}) {
    final s = '" fill="none" stroke-linecap="round" stroke-width="5" stroke="$onMagenta"';
    final eyes = mood == PipMood.excited
        ? '<path d="M38 66q7-10 14 0M68 66q7-10 14 0$s/>'
        : '<circle cx="45" cy="63" r="6" fill="$onMagenta"/><circle cx="75" cy="63" r="6" fill="$onMagenta"/>';
    final brow = mood == PipMood.sorry ? '<path d="M37 53l14-5M83 53l-14-5$s/>' : '';
    final mouth = mood == PipMood.sorry ? '<path d="M50 88q10-8 20 0$s/>' : '<path d="M47 77q13 20 26 0z" fill="$onMagenta"/>';
    final steam = mood == PipMood.cooking
        ? '<path d="M20 28q-9-9 0-18M100 28q9-9 0-18" fill="none" stroke="$ink" stroke-width="4" stroke-linecap="round"/>'
        : '';
    final arms = mood == PipMood.excited
        ? '<g fill="none" stroke-width="7" stroke-linecap="round" stroke="$magenta"><path d="M27 62Q8 54 7 34"/><path d="M93 62q19-8 20-28"/></g>'
        : '';
    return '<svg viewBox="0 0 120 120" xmlns="http://www.w3.org/2000/svg">$steam'
        '<path d="M44 26C44 2 76 2 76 26" fill="none" stroke="$ink" stroke-width="6"/>'
        '<path d="M24 24l9 7 9-7 9 7 9-7 9 7 9-7 9 7 9-7 5 82q0 8-8 8H27q-8 0-8-8z" fill="$magenta"/>'
        '$arms$eyes$brow$mouth</svg>';
  }

  @override
  State<PipMascot> createState() => _PipMascotState();
}

class _PipMascotState extends State<PipMascot> with SingleTickerProviderStateMixin {
  late final AnimationController _bob = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600));

  /// Pip bobs a few times when it appears, then rests. A never-ending animation would redraw
  /// the screen 60 times a second for as long as Pip is visible (battery drain and jank).
  bool _played = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(covariant PipMascot oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    final moving = widget.animate && !context.reduceMotion;
    if (moving && !_played) {
      _played = true;
      _bob.repeat(reverse: true, count: 4).whenCompleteOrCancel(() {
        if (mounted) _bob.value = 0;
      });
    } else if (!moving && _bob.isAnimating) {
      _bob.stop();
      _bob.value = 0;
    }
  }

  @override
  void dispose() {
    _bob.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final svg = PipMascot.svg(widget.mood,
        magenta: QsrTokens.toHex(t.magenta), onMagenta: QsrTokens.toHex(t.onMagenta), ink: QsrTokens.toHex(t.ink));
    final picture = SvgPicture.string(svg, width: widget.size, height: widget.size);
    return Semantics(
      image: true,
      label: widget.semanticLabel ?? 'Pip the takeout bag mascot, ${widget.mood.name}',
      child: ExcludeSemantics(
        child: RepaintBoundary(
          child: AnimatedBuilder(
          animation: _bob,
          builder: (context, child) {
            final v = Curves.easeInOut.transform(_bob.value);
            return Transform.translate(
              offset: Offset(0, -4 * v),
              child: Transform.rotate(angle: widget.mood == PipMood.excited ? (v - .5) * .12 : 0, child: child),
            );
          },
          child: picture,
          ),
        ),
      ),
    );
  }
}

/// Pip with a speech bubble that "types" its line (instant when reduce motion is on).
class PipSays extends StatefulWidget {
  const PipSays({super.key, required this.text, this.mood = PipMood.happy, this.size = 72, this.compact = false});

  final String text;
  final PipMood mood;
  final double size;
  final bool compact;

  @override
  State<PipSays> createState() => _PipSaysState();
}

class _PipSaysState extends State<PipSays> {
  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final style = Theme.of(context).textTheme.bodyMedium;
    return Semantics(
      liveRegion: true,
      label: 'Pip says: ${widget.text}',
      child: ExcludeSemantics(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (t.showMascot) PipMascot(mood: widget.mood, size: widget.size),
            if (t.showMascot) const SizedBox(width: 8),
            Flexible(
              child: Container(
                padding: EdgeInsets.symmetric(horizontal: 14, vertical: widget.compact ? 8 : 12),
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: t.surface,
                  border: Border.all(color: t.line, width: 1.5),
                  borderRadius: BorderRadius.only(
                    topLeft: Radius.circular(t.radiusLg),
                    topRight: Radius.circular(t.radiusLg),
                    bottomRight: Radius.circular(t.radiusLg),
                    bottomLeft: const Radius.circular(4),
                  ),
                ),
                child: _TypingText(text: widget.text, style: style),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Types its text a few letters at a time. Only this text repaints while it types (not Pip),
/// and it types once: a keyboard opening or a theme change doesn't start it over.
class _TypingText extends StatefulWidget {
  const _TypingText({required this.text, this.style});
  final String text;
  final TextStyle? style;
  @override
  State<_TypingText> createState() => _TypingTextState();
}

class _TypingTextState extends State<_TypingText> {
  Timer? _timer;
  int _shown = 0;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) _start();
  }

  @override
  void didUpdateWidget(covariant _TypingText old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text) _start();
  }

  void _start() {
    _started = true;
    _timer?.cancel();
    if (context.reduceMotion) {
      _shown = widget.text.length;
      return;
    }
    _shown = 0;
    _timer = Timer.periodic(const Duration(milliseconds: 32), (t) {
      if (!mounted) return t.cancel();
      setState(() => _shown = (_shown + 2).clamp(0, widget.text.length));
      if (_shown >= widget.text.length) t.cancel();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: Stack(
          children: [
            // Reserve the full height so the bubble doesn't jump while typing.
            Visibility(
              visible: false,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              child: Text(widget.text, style: widget.style),
            ),
            Text(widget.text.substring(0, _shown.clamp(0, widget.text.length)), style: widget.style),
          ],
        ),
      );
}
