// Prime Concepts Detroit design kit: tokens and the building blocks every screen uses.
// Values come straight from the PCD design export (Poppins, #0B0B0B / #171717, red dot #F70206).
import 'dart:ui' show ImageFilter;

import 'package:brand_kit/brand_kit.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'live.dart' show brandStore;

/// Colour tokens. Each one reads the restaurant's current palette (PCD Kitchen → Branding), so the
/// whole app recolours when the restaurant changes it, switches light/dark or a holiday theme starts.
class C {
  static const black = LiveColor('black');
  static const bg = LiveColor('bg');
  static const nav = LiveColor('nav');
  static const card = LiveColor('card');
  static const raised = LiveColor('raised');
  static const line = LiveColor('line');
  static const border = LiveColor('border');
  static const track = LiveColor('track');
  static const ink = LiveColor('ink');
  static const soft = LiveColor('soft');
  static const mute = LiveColor('mute');
  static const dim = LiveColor('dim');
  static const faint = LiveColor('faint');
  static const red = LiveColor('accent');
  static const onRed = LiveColor('on_accent');
  static const gold = LiveColor('gold');
  static const success = LiveColor('success');
  static const white = Color(0xFFFFFFFF);
}

/// Fonts the restaurant picked (display for headings, body for everything else).
class F {
  static String display = 'Poppins';
  static String body = 'Poppins';
  static bool titleDot = true;
}

String _brandLogo() => brandStore.config.logoUrl;
String _brandMark() => brandStore.config.markUrl;

/// Asset path for a file from the design export.
String pa(String file) => 'assets/pcd/$file';

class A {
  /// The restaurant's logo and mark (PCD Kitchen → Branding); bundled files or uploaded images.
  static String get logo => _brandLogo();
  static String get appIcon => _brandMark();
  static const cutLogo = '14e61d16c3f32965f605a93d22a2819a.png';
  static const editLogo = '6fdbc259281447d5cefd1a4dd353b036.png';
  static const prima = 'a0b854c9f0af79bae98ec20e4d72f135.png';
  static const cutBg = '6f552cd53b1bfda3cfa1fe656713280c.jpg';
  static const giftCard = 'e478c5cbb30bc9612d1eb35e2aec66d2.jpg';
  static const giftCard2 = 'd98b62a5238c631026d03de631517d69.jpg';
  static const steakVideo = 'c5c3babbc6acec562ece7aa0e70b81d3.mp4';
  static const steakPoster = '186479e8248588de3d15e9e901d2bb60.jpg';
}

TextStyle ts(double size, {FontWeight w = FontWeight.w400, Color c = C.ink, double? ls, double? h, TextDecoration? deco, bool display = false}) =>
    brandFont(display || (size >= 20 && w.value >= 600) ? F.display : F.body,
        TextStyle(fontSize: size, fontWeight: w, color: c, letterSpacing: ls, height: h, decoration: deco, decorationColor: c));

const w4 = FontWeight.w400, w5 = FontWeight.w500, w6 = FontWeight.w600, w7 = FontWeight.w700;

/// Plain text with the design's defaults.
class Tx extends StatelessWidget {
  const Tx(this.text, {super.key, this.size = 14, this.w = w4, this.c = C.ink, this.ls, this.h, this.upper = false, this.align, this.max, this.deco});
  final String text;
  final double size;
  final FontWeight w;
  final Color c;
  final double? ls, h;
  final bool upper;
  final TextAlign? align;
  final int? max;
  final TextDecoration? deco;
  @override
  Widget build(BuildContext context) => Text(upper ? text.toUpperCase() : text,
      textAlign: align, maxLines: max, overflow: max == null ? null : TextOverflow.ellipsis, style: ts(size, w: w, c: c, ls: ls, h: h, deco: deco));
}

/// "Reserve." — bold title with the red full stop.
class DotTitle extends StatelessWidget {
  const DotTitle(this.text, {super.key, this.size = 30, this.h = 1.1, this.align});
  final String text;
  final double size, h;
  final TextAlign? align;
  @override
  Widget build(BuildContext context) => Text.rich(
        TextSpan(text: text, children: [if (F.titleDot) TextSpan(text: '.', style: ts(size, w: w7, c: C.red, h: h))]),
        textAlign: align,
        style: ts(size, w: w7, h: h, display: true),
      );
}

/// Small uppercase label with wide tracking ("POPULAR ITEMS").
class Kicker extends StatelessWidget {
  const Kicker(this.text, {super.key, this.c = C.dim, this.size = 11, this.ls = 3});
  final String text;
  final Color c;
  final double size, ls;
  @override
  Widget build(BuildContext context) => Tx(text, size: size, w: w6, ls: ls, c: c, upper: true);
}

/// Tap target without ink splash (the design has none).
class Tap extends StatelessWidget {
  const Tap({super.key, required this.child, this.onTap, this.label});
  final Widget child;
  final VoidCallback? onTap;
  final String? label;
  @override
  Widget build(BuildContext context) => Semantics(
        button: onTap != null,
        label: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap == null ? null : () { HapticFeedback.selectionClick(); onTap!(); },
          child: MouseRegion(cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click, child: child),
        ),
      );
}

/// White (or outlined) pill button: the design's main action.
class Pill extends StatelessWidget {
  const Pill(this.label, {super.key, this.onTap, this.h = 54, this.outline = false, this.size = 14, this.ls = 2, this.w = w6, this.expand = true, this.pad = 22, this.icon, this.dark = false});
  final String label;
  final VoidCallback? onTap;
  final double h, size, ls, pad;
  final bool outline, expand, dark;
  final FontWeight w;
  final Widget? icon;
  @override
  Widget build(BuildContext context) {
    final fg = outline || dark ? C.ink : C.bg;
    final child = Container(
      height: h,
      width: expand ? double.infinity : null,
      padding: EdgeInsets.symmetric(horizontal: pad),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: dark ? Colors.black : (outline ? Colors.transparent : C.ink),
        borderRadius: BorderRadius.circular(999),
        border: outline ? Border.all(color: C.ink) : (dark ? Border.all(color: C.border) : null),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[icon!, const SizedBox(width: 10)],
        Flexible(child: Tx(label, size: size, w: w, ls: ls, c: fg, upper: true, max: 1)),
      ]),
    );
    return Opacity(opacity: onTap == null ? 0.45 : 1, child: Tap(onTap: onTap, label: label, child: child));
  }
}

/// Dark rounded panel.
class Panel extends StatelessWidget {
  const Panel({super.key, required this.child, this.pad = const EdgeInsets.all(16), this.color = C.card, this.border = C.border, this.r = 16, this.dashed = false});
  final Widget child;
  final EdgeInsets pad;
  final Color color, border;
  final double r;
  final bool dashed;
  @override
  Widget build(BuildContext context) {
    if (dashed) {
      return CustomPaint(
        painter: _DashPainter(border, r),
        child: Padding(padding: pad, child: child),
      );
    }
    return Container(
      padding: pad,
      decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(r), border: Border.all(color: border)),
      child: child,
    );
  }
}

class _DashPainter extends CustomPainter {
  _DashPainter(this.color, this.r);
  final Color color;
  final double r;
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = color..style = PaintingStyle.stroke..strokeWidth = 1;
    final path = Path()..addRRect(RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(r)));
    for (final m in path.computeMetrics()) {
      for (double d = 0; d < m.length; d += 7) {
        canvas.drawPath(m.extractPath(d, d + 4), p);
      }
    }
  }

  @override
  bool shouldRepaint(_DashPainter o) => o.color != color;
}

/// Frosted panel over photos and video.
class Glass extends StatelessWidget {
  const Glass({super.key, required this.child, this.r = 16, this.pad = const EdgeInsets.symmetric(horizontal: 14, vertical: 12), this.tint = const Color(0x59141414), this.border = const Color(0x38FFFFFF), this.blur = 14});
  final Widget child;
  final double r, blur;
  final EdgeInsets pad;
  final Color tint, border;
  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(r),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: Container(
            padding: pad,
            decoration: BoxDecoration(color: tint, borderRadius: BorderRadius.circular(r), border: Border.all(color: border)),
            child: child,
          ),
        ),
      );
}

/// Segmented control (Tables / Events, Carry Out / Delivery / Gift Card).
class Segments extends StatelessWidget {
  const Segments({super.key, required this.items, required this.value, required this.onPick, this.h = 52});
  final List<String> items;
  final String value;
  final ValueChanged<String> onPick;
  final double h;
  @override
  Widget build(BuildContext context) => Container(
        height: h,
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: C.bg, borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
        child: Row(children: [
          for (final it in items)
            Expanded(
              child: Tap(
                onTap: () => onPick(it),
                label: it,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: it == value ? C.ink : Colors.transparent, borderRadius: BorderRadius.circular(999)),
                  child: Tx(it, size: 14, w: w6, c: it == value ? C.bg : C.ink),
                ),
              ),
            ),
        ]),
      );
}

/// Filter / option chip.
class Chip2 extends StatelessWidget {
  const Chip2(this.label, {super.key, required this.on, this.onTap, this.h = 44, this.size = 14, this.pad = 16, this.w = w5});
  final String label;
  final bool on;
  final VoidCallback? onTap;
  final double h, size, pad;
  final FontWeight w;
  @override
  Widget build(BuildContext context) => Tap(
        onTap: onTap,
        label: label,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: h,
          padding: EdgeInsets.symmetric(horizontal: pad),
          // Sized to its label in a Wrap; still fills a tight slot (Expanded) and centers there.
          decoration: BoxDecoration(
            color: on ? C.ink : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: on ? C.ink : C.border),
          ),
          child: Center(widthFactor: 1, child: Tx(label, size: size, w: w, c: on ? C.bg : C.ink)),
        ),
      );
}

/// Horizontal list of chips with the design's spacing.
class ChipRow extends StatelessWidget {
  const ChipRow({super.key, required this.items, required this.value, required this.onPick, this.pad = 20, this.h = 44, this.size = 14});
  final List<String> items;
  final String? value;
  final ValueChanged<String> onPick;
  final double pad, h, size;
  @override
  Widget build(BuildContext context) => SizedBox(
        height: h,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: pad),
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (_, i) => Chip2(items[i], on: items[i] == value, h: h, size: size, onTap: () => onPick(items[i])),
        ),
      );
}

/// The design's on/off switch.
class Toggle extends StatelessWidget {
  const Toggle({super.key, required this.on, this.w = 44, this.h = 26, this.offTrack = C.bg});
  final bool on;
  final double w, h;
  final Color offTrack;
  @override
  Widget build(BuildContext context) => AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        width: w,
        height: h,
        padding: const EdgeInsets.all(3),
        alignment: on ? Alignment.centerRight : Alignment.centerLeft,
        decoration: BoxDecoration(color: on ? C.ink : offTrack, borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
        child: Container(width: h - 8, height: h - 8, decoration: BoxDecoration(shape: BoxShape.circle, color: on ? C.bg : C.dim)),
      );
}

/// A row with a label and a switch, the whole row tappable.
class SwitchRow extends StatelessWidget {
  const SwitchRow({super.key, required this.label, required this.on, required this.onTap, this.sub});
  final String label;
  final String? sub;
  final bool on;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Semantics(
        toggled: on,
        child: Tap(
          onTap: onTap,
          label: label,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Tx(label, size: 14),
                  if (sub != null) Tx(sub!, size: 12, c: C.dim, h: 1.4),
                ]),
              ),
              const SizedBox(width: 12),
              Toggle(on: on),
            ]),
          ),
        ),
      );
}

/// Round outlined back button ("‹").
class BackBtn extends StatelessWidget {
  const BackBtn({super.key, this.onTap, this.size = 44});
  final VoidCallback? onTap;
  final double size;
  @override
  Widget build(BuildContext context) => Tap(
        onTap: onTap ?? () => Navigator.of(context).maybePop(),
        label: 'Back',
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: C.border), color: C.card.withValues(alpha: 0.72)),
          child: Ic(Ic.chevronLeft, size: 18),
        ),
      );
}

/// Round outlined icon button.
class RoundBtn extends StatelessWidget {
  const RoundBtn({super.key, this.icon, this.text, this.onTap, this.size = 44, this.border = const Color(0x80FFFFFF), this.fill = Colors.transparent, required this.label});
  final String? icon;
  final String? text;
  final VoidCallback? onTap;
  final double size;
  final Color border, fill;
  final String label;
  @override
  Widget build(BuildContext context) => Tap(
        onTap: onTap,
        label: label,
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: border), color: fill),
          child: icon != null ? Ic(icon!, size: 20) : Tx(text ?? '', size: 13, w: w6),
        ),
      );
}

/// Thin progress bar (red on grey).
class Bar extends StatelessWidget {
  const Bar(this.value, {super.key, this.h = 5, this.track = C.track});
  final double value;
  final double h;
  final Color track;
  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: SizedBox(
          height: h,
          child: Stack(children: [
            Positioned.fill(child: ColoredBox(color: track)),
            FractionallySizedBox(widthFactor: value.clamp(0, 1), child: Container(decoration: BoxDecoration(color: C.red, borderRadius: BorderRadius.circular(999)))),
          ]),
        ),
      );
}

/// Key/value row with a hairline under it.
class KV extends StatelessWidget {
  const KV(this.k, this.v, {super.key, this.last = false, this.line = C.line, this.pad = 9, this.size = 14, this.vColor = C.ink, this.kColor = C.ink, this.vWeight = w6});
  final String k, v;
  final bool last;
  final Color line, vColor, kColor;
  final double pad, size;
  final FontWeight vWeight;
  @override
  Widget build(BuildContext context) => Container(
        padding: EdgeInsets.symmetric(vertical: pad),
        decoration: BoxDecoration(border: last ? null : Border(bottom: BorderSide(color: line))),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Flexible(child: Tx(k, size: size, c: kColor)),
          const SizedBox(width: 12),
          Flexible(child: Tx(v, size: size, w: vWeight, c: vColor, align: TextAlign.right)),
        ]),
      );
}

/// Stripe texture used on The Cut cards.
class Stripes extends StatelessWidget {
  const Stripes({super.key, this.alpha = 0.05, this.gap = 9});
  final double alpha, gap;
  @override
  Widget build(BuildContext context) => CustomPaint(painter: _StripePainter(alpha, gap), size: Size.infinite);
}

class _StripePainter extends CustomPainter {
  _StripePainter(this.alpha, this.gap);
  final double alpha, gap;
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = Colors.white.withValues(alpha: alpha);
    for (double x = 0; x < size.width; x += gap) {
      canvas.drawRect(Rect.fromLTWH(x, 0, 2, size.height), p);
    }
  }

  @override
  bool shouldRepaint(_StripePainter o) => false;
}

/// Image from the design export, cover-fit, with a dark placeholder.
class Pic extends StatelessWidget {
  const Pic(this.file, {super.key, this.w, this.h, this.r = 0, this.fit = BoxFit.cover, this.gray = false, this.align = Alignment.center});
  final String file;
  final double? w, h;
  final double r;
  final BoxFit fit;
  final bool gray;
  final Alignment align;
  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cw = (w != null && w!.isFinite) ? (w! * dpr).round() : null;
    final src = file.startsWith('asset:') ? file.substring(6) : file;
    Widget img = src.startsWith('https://')
        ? Image.network(src, width: w, height: h, fit: fit, alignment: align, cacheWidth: cw, gaplessPlayback: true, errorBuilder: (_, _, _) => Container(width: w, height: h, color: C.card))
        : Image.asset(
            pa(src),
            width: w,
            height: h,
            fit: fit,
            alignment: align,
            cacheWidth: cw,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => Container(width: w, height: h, color: C.card),
          );
    if (gray) {
      img = ColorFiltered(
        colorFilter: const ColorFilter.matrix([0.2126, 0.7152, 0.0722, 0, 0, 0.2126, 0.7152, 0.0722, 0, 0, 0.2126, 0.7152, 0.0722, 0, 0, 0, 0, 0, 1, 0]),
        child: img,
      );
    }
    return r == 0 ? img : ClipRRect(borderRadius: BorderRadius.circular(r), child: img);
  }
}

/// Stroke icons drawn from the design's SVG paths.
class Ic extends StatelessWidget {
  const Ic(this.svg, {super.key, this.size = 22, this.color = C.ink, this.stroke = 1.8});
  final String svg;
  final double size, stroke;
  final Color color;

  static const home = '<path d="M3 11l9-7 9 7v9a1 1 0 0 1-1 1h-5v-6H9v6H4a1 1 0 0 1-1-1z"/>';
  static const calendar = '<rect x="3" y="5" width="18" height="16" rx="2"/><path d="M3 10h18M8 3v4M16 3v4"/>';
  static const bag = '<path d="M5 8h14l-1 13H6z"/><path d="M9 8V6a3 3 0 0 1 6 0v2"/>';
  static const edit = '<path d="M4 5h13v14a2 2 0 0 0 2 2H6a2 2 0 0 1-2-2z"/><path d="M17 9h3v10a2 2 0 0 1-2 2"/><path d="M7 9h7M7 13h7M7 17h4"/>';
  static const qr = '<path d="M4 4h6v6H4zM14 4h6v6h-6zM4 14h6v6H4z"/><path d="M14 14h2v2h-2zM18 18h2v2h-2z"/>';
  static const user = '<circle cx="12" cy="8" r="4"/><path d="M4 21a8 8 0 0 1 16 0"/>';
  static const search = '<circle cx="11" cy="11" r="7"/><path d="M20 20l-3.5-3.5"/>';
  static const arrowUp = '<path d="M12 19V5M5 12l7-7 7 7"/>';
  static const chevronLeft = '<path d="M15 18l-6-6 6-6"/>';
  static const chevronRight = '<path d="M9 6l6 6-6 6"/>';
  static const check = '<path d="M5 12l5 5 9-10"/>';
  static const close = '<path d="M6 6l12 12M18 6L6 18"/>';
  static const pin = '<path d="M12 21s-7-6.2-7-11.5A7 7 0 0 1 19 9.5C19 14.8 12 21 12 21z"/><circle cx="12" cy="9.5" r="2.5"/>';
  static const clock = '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>';
  static const tie = '<path d="M10 3h4l-1 3 2 11-3 4-3-4 2-11z"/>';
  static const receipt = '<path d="M6 3h12v18l-3-2-3 2-3-2-3 2z"/><path d="M9 8h6M9 12h6M9 16h4"/>';
  static const scan = '<path d="M4 8V5a1 1 0 0 1 1-1h3M16 4h3a1 1 0 0 1 1 1v3M20 16v3a1 1 0 0 1-1 1h-3M8 20H5a1 1 0 0 1-1-1v-3"/><path d="M8 12h8M8 9h8M8 15h5"/>';
  static const card = '<rect x="3" y="6" width="18" height="13" rx="2"/><path d="M3 10h18M7 15h3"/>';
  static const history = '<path d="M3 12a9 9 0 1 0 3-6.7L3 8"/><path d="M3 3v5h5M12 7v5l3 2"/>';
  static const pen = '<path d="M4 20h4L19 9l-4-4L4 16z"/><path d="M14 6l4 4"/>';
  static const phone = '<path d="M5 4h4l2 5-2.5 1.5a11 11 0 0 0 5 5L15 13l5 2v4a2 2 0 0 1-2 2A16 16 0 0 1 3 6a2 2 0 0 1 2-2z"/>';
  static const mail = '<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M3 7l9 6 9-6"/>';
  static const plus = '<path d="M12 5v14M5 12h14"/>';
  static const minus = '<path d="M5 12h14"/>';
  static const gift = '<rect x="3" y="8" width="18" height="13" rx="1"/><path d="M12 8v13M3 12h18M12 8S10 3 7.5 4.5 9 8 12 8zM12 8s2-5 4.5-3.5S15 8 12 8z"/>';
  static const chat = '<path d="M4 5h16v11H9l-5 4z"/>';
  static const sparkle = '<path d="M12 3l1.8 5.2L19 10l-5.2 1.8L12 17l-1.8-5.2L5 10l5.2-1.8z"/>';
  static const logout = '<path d="M15 4h4v16h-4M10 8l-4 4 4 4M6 12h11"/>';
  static const wallet = '<rect x="3" y="6" width="18" height="14" rx="2"/><path d="M3 10h18M16 15h2"/>';
  static const share = '<path d="M12 3v12M7 8l5-5 5 5M5 13v7h14v-7"/>';

  @override
  Widget build(BuildContext context) {
    final hex = '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
    final svgStr = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="$hex" stroke-width="$stroke" '
        'stroke-linecap="round" stroke-linejoin="round" opacity="${color.a}">$svg</svg>';
    return SvgPicture.string(svgStr, width: size, height: size);
  }
}

/// Diamond glyph next to "The Cut".
class Diamond extends StatelessWidget {
  const Diamond({super.key, this.size = 9, this.color = C.ink});
  final double size;
  final Color color;
  @override
  Widget build(BuildContext context) {
    final hex = '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
    return SvgPicture.string('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="M6 3h12l4 6-10 12L2 9z" fill="$hex"/></svg>', width: size, height: size);
  }
}

/// Text field in the design's style.
class Field extends StatelessWidget {
  const Field({super.key, this.controller, required this.hint, this.label, this.obscure = false, this.keyboard, this.lines = 1, this.onChanged, this.fill = C.card, this.h = 52, this.ls, this.autofill});
  final TextEditingController? controller;
  final String hint;
  final String? label;
  final bool obscure;
  final TextInputType? keyboard;
  final int lines;
  final ValueChanged<String>? onChanged;
  final Color fill;
  final double h;
  final double? ls;
  final Iterable<String>? autofill;
  @override
  Widget build(BuildContext context) {
    final field = TextField(
      controller: controller,
      obscureText: obscure,
      keyboardType: keyboard,
      minLines: lines,
      maxLines: lines,
      onChanged: onChanged,
      autofillHints: autofill,
      cursorColor: C.ink,
      style: ts(h < 50 ? 14 : 15, ls: ls),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: ts(h < 50 ? 14 : 15, c: C.faint),
        filled: true,
        fillColor: fill,
        isDense: true,
        contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: lines > 1 ? 12 : (h - 22) / 2),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: C.border)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: C.mute)),
      ),
    );
    if (label == null) return field;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Tx(label!, size: 13, c: C.mute),
      const SizedBox(height: 6),
      field,
    ]);
  }
}

/// Bottom sheet in the design's style (dark, rounded top, grabber).
/// [root] puts it above the bottom navigation (so a tab change can't close it mid-task);
/// [dismissible] false keeps it open until one of its own buttons closes it (payments).
Future<T?> pcdSheet<T>(BuildContext context, Widget Function(BuildContext) builder, {bool root = false, bool dismissible = true}) => showModalBottomSheet<T>(
      context: context,
      useRootNavigator: root,
      isDismissible: dismissible,
      enableDrag: dismissible,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: const Color(0x9E000000),
      builder: (c) => Container(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.9),
        decoration: const BoxDecoration(color: C.bg, borderRadius: BorderRadius.vertical(top: Radius.circular(24)), border: Border(top: BorderSide(color: C.border))),
        padding: EdgeInsets.fromLTRB(20, 12, 20, 24 + MediaQuery.viewInsetsOf(c).bottom),
        child: SafeArea(
          top: false,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: C.border, borderRadius: BorderRadius.circular(999)))),
            const SizedBox(height: 16),
            Flexible(child: SingleChildScrollView(child: builder(c))),
          ]),
        ),
      ),
    );

/// How long a toast stays up: a short confirmation goes after 2 seconds; a longer message (what
/// happened to a deposit or a refund) stays long enough to read and has an OK to close it.
Duration toastDuration(String msg) => msg.length > 60 ? const Duration(seconds: 10) : const Duration(seconds: 2);

/// Confirmation toast.
void toast(BuildContext context, String msg) {
  final long = msg.length > 60;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Semantics(liveRegion: true, child: Tx(msg, size: 13, c: C.bg, w: w5, h: 1.4)),
      backgroundColor: C.ink,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      duration: toastDuration(msg),
      action: long ? SnackBarAction(label: 'OK', textColor: C.bg, onPressed: () {}) : null,
    ));
}

/// Top inset: the design's 56px on a phone without a status bar inset, else the inset plus 12.
double topPad(BuildContext context) {
  final v = MediaQuery.viewPaddingOf(context).top;
  return v > 0 ? v + 12 : 56;
}

/// Page scaffold for the scrolling screens: dark background, safe top padding.
class PcdPage extends StatelessWidget {
  const PcdPage({super.key, required this.children, this.bg = C.bg, this.pad = const EdgeInsets.fromLTRB(20, 0, 20, 24), this.gap = 16, this.controller});
  final List<Widget> children;
  final Color bg;
  final EdgeInsets pad;
  final double gap;
  final ScrollController? controller;
  @override
  Widget build(BuildContext context) => ColoredBox(
        color: bg,
        child: ListView(
            controller: controller,
            padding: pad.copyWith(top: pad.top + topPad(context)),
            children: [
              for (var i = 0; i < children.length; i++) ...[if (i > 0) SizedBox(height: gap), children[i]],
            ],
          ),
      );
}

/// Title block: "Order." + subtitle, optional back button and right-side action.
class Header extends StatelessWidget {
  const Header(this.title, {super.key, this.sub, this.back = false, this.onBack, this.trailing});
  final String title;
  final String? sub;
  final bool back;
  final VoidCallback? onBack;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (back) ...[BackBtn(onTap: onBack), const SizedBox(width: 12)],
        Expanded(
          child: Padding(
            padding: EdgeInsets.zero,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              DotTitle(title, size: 24, h: 1.5),
              if (sub != null) Tx(sub!, size: 13, c: C.dim, h: 1.45),
            ]),
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 12), trailing!],
      ]);
}

/// Opens the phone dialer.
void launchTel(String phone) => launchUrl(Uri.parse('tel:${phone.replaceAll(RegExp(r'[^0-9+]'), '')}'));
