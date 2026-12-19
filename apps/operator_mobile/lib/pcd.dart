// Prime Concepts Detroit look for the restaurant app: the same tokens, type and
// building blocks as the customer app (apps/customer_mobile/lib/pcd/ui.dart).
// Screens keep using Material widgets; [pcdTheme] dresses them in the PCD style.
import 'dart:ui' show ImageFilter;

import 'package:brand_kit/brand_kit.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import 'brand.dart';

/// The brand's dark restaurant palette (App studio → Branding). Each token reads the live
/// palette, so a published change shows without a new app build.
class C {
  static const black = LiveColor('black');
  static const bg = LiveColor('bg');
  static const nav = LiveColor('nav');
  static const card = LiveColor('card');
  static const raised = LiveColor('raised');
  static const border = LiveColor('border');
  static const ink = LiveColor('ink');
  static const mute = LiveColor('mute');
  static const dim = LiveColor('dim');
  static const faint = LiveColor('faint');
  static const red = LiveColor('accent');
  static const white = Color(0xFFFFFFFF);
}

/// Files from the PCD design export.
class A {
  static const logo = 'assets/pcd/d4cb1bf237420c2b255c51825cfddeff.png';
  static const appIcon = 'assets/pcd/f7468b0926216ac0301ce86218b557c5.png';
  static const video = 'assets/pcd/7944209eb07f507df7e70157ab1f11ed.mp4';
  static const poster = 'assets/pcd/f3795045bdeb399d295716a545f182bb.jpg';
}

TextStyle ts(double size, {FontWeight w = FontWeight.w400, Color? c, double? ls, double? h}) =>
    brandFont(size >= 20 && w.value >= 600 ? F.display : F.body, TextStyle(fontSize: size, fontWeight: w, color: c, letterSpacing: ls, height: h));

const w4 = FontWeight.w400, w5 = FontWeight.w500, w6 = FontWeight.w600, w7 = FontWeight.w700;

/// PCD tokens for the shared design kit. Dark is the brand look; light keeps the same
/// monochrome + red-dot language for bright kitchens.
final pcdDark = QsrTokens(
  brightness: Brightness.dark,
  ground: C.bg,
  surface: C.card,
  blush: C.raised,
  ink: C.ink,
  muted: C.dim,
  line: C.border,
  magenta: C.ink,
  onMagenta: C.bg,
  accent: C.ink,
  plum: C.raised,
  onPlum: C.ink,
  success: Color(0xFF17804A),
  onSuccess: C.white,
  gold: Color(0xFFE8B007),
  onGold: C.black,
  chili: Color(0xFFD60005),
  onChili: C.white,
  radiusMd: 14,
  radiusLg: 16,
  displayFont: 'Poppins',
  bodyFont: 'Poppins',
  showMascot: false,
);

final pcdLight = QsrTokens(
  brightness: Brightness.light,
  ground: Color(0xFFF5F5F3),
  surface: C.white,
  blush: Color(0xFFECECE9),
  ink: C.bg,
  muted: Color(0xFF5E5E5B),
  line: Color(0xFFDADAD6),
  magenta: C.bg,
  onMagenta: C.white,
  accent: C.bg,
  plum: C.bg,
  onPlum: C.white,
  success: Color(0xFF17804A),
  onSuccess: C.white,
  gold: Color(0xFFE8B007),
  onGold: C.black,
  chili: Color(0xFFD60005),
  onChili: C.white,
  radiusMd: 14,
  radiusLg: 16,
  displayFont: 'Poppins',
  bodyFont: 'Poppins',
  showMascot: false,
);

ThemeData pcdTheme(QsrTokens t) {
  final base = QsrThemeBuilder.build(t);
  TextStyle s(double size, FontWeight w, {Color? c, double? h, double? ls}) => ts(size, w: w, c: c ?? t.ink, h: h, ls: ls);
  final text = TextTheme(
    displaySmall: s(30, w7, h: 1.15),
    headlineMedium: s(26, w7, h: 1.2),
    headlineSmall: s(22, w7, h: 1.25),
    titleLarge: s(18, w6, h: 1.35),
    titleMedium: s(15, w6, h: 1.4),
    titleSmall: s(14, w6, h: 1.4),
    bodyLarge: s(15, w4, h: 1.45),
    bodyMedium: s(14, w4, h: 1.45),
    bodySmall: s(12.5, w4, c: t.muted, h: 1.4),
    labelLarge: s(13, w6, ls: 1.2),
    labelMedium: s(12.5, w5),
    labelSmall: s(11, w5, c: t.muted),
  );
  const pill = StadiumBorder();
  final input = OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: t.line));
  final selectedFg = t.onMagenta;
  return base.copyWith(
    textTheme: text,
    primaryTextTheme: text,
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    hoverColor: t.ink.withValues(alpha: 0.04),
    textSelectionTheme: TextSelectionThemeData(cursorColor: t.ink, selectionColor: t.ink.withValues(alpha: 0.3), selectionHandleColor: t.ink),
    appBarTheme: base.appBarTheme.copyWith(
      backgroundColor: t.ground,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: s(22, w7, h: 1.3),
      toolbarHeight: 64,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: t.magenta,
        foregroundColor: t.onMagenta,
        disabledBackgroundColor: t.line,
        disabledForegroundColor: t.muted,
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
        shape: pill,
        textStyle: text.labelLarge,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: t.ink,
        minimumSize: const Size(48, 48),
        side: BorderSide(color: t.ink.withValues(alpha: 0.55)),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        shape: pill,
        textStyle: text.labelLarge,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: t.ink, minimumSize: const Size(48, 48), shape: pill, textStyle: s(13, w5)),
    ),
    inputDecorationTheme: base.inputDecorationTheme.copyWith(
      fillColor: t.surface,
      labelStyle: s(14, w4, c: t.muted),
      floatingLabelStyle: s(13, w5, c: t.ink),
      hintStyle: s(14, w4, c: t.muted),
      border: input,
      enabledBorder: input,
      focusedBorder: input.copyWith(borderSide: BorderSide(color: t.ink.withValues(alpha: 0.8))),
      errorBorder: input.copyWith(borderSide: BorderSide(color: t.chili)),
      focusedErrorBorder: input.copyWith(borderSide: BorderSide(color: t.chili, width: 1.5)),
    ),
    chipTheme: base.chipTheme.copyWith(
      backgroundColor: t.surface,
      selectedColor: t.magenta,
      secondarySelectedColor: t.magenta,
      labelStyle: s(13, w5).copyWith(color: WidgetStateColor.resolveWith((st) => st.contains(WidgetState.selected) ? selectedFg : t.ink)),
      secondaryLabelStyle: s(13, w6, c: selectedFg),
      side: WidgetStateBorderSide.resolveWith((st) => BorderSide(color: st.contains(WidgetState.selected) ? t.magenta : t.line)),
      checkmarkColor: selectedFg,
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        selectedBackgroundColor: t.magenta,
        selectedForegroundColor: selectedFg,
        foregroundColor: t.ink,
        side: BorderSide(color: t.line),
        minimumSize: const Size(48, 46),
        textStyle: s(13, w6),
        shape: pill,
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: t.brightness == Brightness.dark ? C.nav : t.surface,
      indicatorColor: Colors.transparent,
      height: 66,
      surfaceTintColor: Colors.transparent,
      labelTextStyle: WidgetStateProperty.resolveWith((st) => s(11, st.contains(WidgetState.selected) ? w6 : w4, c: st.contains(WidgetState.selected) ? t.ink : t.muted)),
      iconTheme: WidgetStateProperty.resolveWith((st) => IconThemeData(color: st.contains(WidgetState.selected) ? t.ink : t.muted)),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: t.brightness == Brightness.dark ? C.nav : t.surface,
      indicatorColor: t.blush,
      selectedLabelTextStyle: s(11, w6),
      unselectedLabelTextStyle: s(11, w4, c: t.muted),
      selectedIconTheme: IconThemeData(color: t.ink),
      unselectedIconTheme: IconThemeData(color: t.muted),
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: t.ink,
      unselectedLabelColor: t.muted,
      indicatorColor: C.red,
      indicatorSize: TabBarIndicatorSize.label,
      labelStyle: s(13, w6, ls: 0.5),
      unselectedLabelStyle: s(13, w4),
      dividerColor: t.line,
    ),
    cardTheme: base.cardTheme.copyWith(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: t.line))),
    dialogTheme: DialogThemeData(
      backgroundColor: t.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22), side: BorderSide(color: t.line)),
      titleTextStyle: s(20, w7),
      contentTextStyle: s(14, w4),
    ),
    bottomSheetTheme: base.bottomSheetTheme.copyWith(
      backgroundColor: t.ground,
      surfaceTintColor: Colors.transparent,
      dragHandleColor: t.muted,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: t.ink,
      contentTextStyle: s(13, w5, c: t.ground),
      actionTextColor: t.ground,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    sliderTheme: SliderThemeData(activeTrackColor: t.ink, inactiveTrackColor: t.line, thumbColor: t.ink, valueIndicatorColor: t.ink, valueIndicatorTextStyle: s(12, w6, c: t.ground)),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: t.ink, linearTrackColor: t.line),
    popupMenuTheme: PopupMenuThemeData(color: t.surface, surfaceTintColor: Colors.transparent, textStyle: s(14, w4), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: t.line))),
    dropdownMenuTheme: DropdownMenuThemeData(textStyle: s(14, w4)),
    floatingActionButtonTheme: FloatingActionButtonThemeData(backgroundColor: t.magenta, foregroundColor: t.onMagenta, shape: pill, extendedTextStyle: s(13, w6, ls: 1)),
    badgeTheme: BadgeThemeData(backgroundColor: C.red, textColor: C.white, textStyle: s(10, w6)),
    listTileTheme: base.listTileTheme.copyWith(titleTextStyle: s(14, w5), subtitleTextStyle: s(12.5, w4, c: t.muted)),
  );
}

/// "Orders." — bold title with the red full stop, like the customer app.
class PcdTitle extends StatelessWidget {
  const PcdTitle(this.text, {super.key, this.size, this.sub});
  final String text;
  final double? size;
  final String? sub;
  @override
  Widget build(BuildContext context) {
    final base = size == null ? (Theme.of(context).appBarTheme.titleTextStyle ?? ts(22, w: w7)) : ts(size!, w: w7, c: context.qsr.ink, h: 1.2);
    final title = Text.rich(
      TextSpan(text: text, children: [
        if (F.titleDot && !text.endsWith('.') && !text.endsWith('?')) TextSpan(text: '.', style: base.copyWith(color: C.red)),
      ]),
      style: base,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    if (sub == null) return title;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      title,
      Text(sub!, style: ts(12, c: context.qsr.muted), maxLines: 1, overflow: TextOverflow.ellipsis),
    ]);
  }
}

/// Small uppercase label with wide tracking ("RUSH CONTROLS").
class Kicker extends StatelessWidget {
  const Kicker(this.text, {super.key, this.color, this.size = 11, this.ls = 3});
  final String text;
  final Color? color;
  final double size, ls;
  @override
  Widget build(BuildContext context) => Text(text.toUpperCase(), style: ts(size, w: w6, ls: ls, c: color ?? context.qsr.muted));
}

/// PCD wordmark (white artwork; tinted for light mode).
class PcdLogo extends StatelessWidget {
  const PcdLogo({super.key, this.height = 28, this.color});
  final double height;
  final Color? color;
  @override
  Widget build(BuildContext context) => Semantics(
        label: kitchenBrand.config.appName,
        image: true,
        child: SizedBox(height: height, child: _brandPic(kitchenBrand.config.logoUrl, color: color)),
      );
}

/// The red "C" mark from the customer app's nav, used as the app mark here.
class PcdMark extends StatelessWidget {
  const PcdMark({super.key, this.size = 40});
  final double size;
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        padding: EdgeInsets.all(size * 0.2),
        decoration: BoxDecoration(color: C.black, borderRadius: BorderRadius.circular(size * 0.26), border: Border.all(color: C.border)),
        child: Semantics(label: kitchenBrand.config.shortName, image: true, child: _brandPic(kitchenBrand.config.markUrl)),
      );
}

/// `asset:<file>` (bundled), an https address (uploaded in App studio) or the bundled default.
Widget _brandPic(String src, {Color? color}) {
  if (src.startsWith('http')) {
    if (src.toLowerCase().endsWith('.svg')) return SvgPicture.network(src, fit: BoxFit.contain, colorFilter: color == null ? null : ColorFilter.mode(color, BlendMode.srcIn));
    return Image.network(src, color: color, fit: BoxFit.contain, errorBuilder: (_, _, _) => Image.asset(A.logo, color: color, fit: BoxFit.contain));
  }
  final file = src.startsWith('asset:') ? src.substring(6) : src;
  return Image.asset('assets/pcd/$file', color: color, fit: BoxFit.contain, errorBuilder: (_, _, _) => Image.asset(A.logo, color: color, fit: BoxFit.contain));
}

/// Red dot used as a live / status indicator.
class Dot extends StatelessWidget {
  const Dot({super.key, this.color = C.red, this.size = 8});
  final Color color;
  final double size;
  @override
  Widget build(BuildContext context) => Container(width: size, height: size, decoration: BoxDecoration(color: color, shape: BoxShape.circle));
}

/// Stroke icons drawn the same way as the customer app's.
class Ic extends StatelessWidget {
  const Ic(this.svg, {super.key, this.size = 22, this.color, this.stroke = 1.8});
  final String svg;
  final double size, stroke;
  final Color? color;

  static const grid = '<rect x="3.5" y="3.5" width="7" height="7" rx="1.5"/><rect x="13.5" y="3.5" width="7" height="7" rx="1.5"/><rect x="3.5" y="13.5" width="7" height="7" rx="1.5"/><rect x="13.5" y="13.5" width="7" height="7" rx="1.5"/>';
  static const receipt = '<path d="M6 3h12v18l-3-2-3 2-3-2-3 2z"/><path d="M9 8h6M9 12h6M9 16h4"/>';
  static const menu = '<path d="M7 3v8M5 3v5a2 2 0 0 0 4 0V3M7 11v10"/><path d="M17 21V3c-2 0-3.5 2.5-3.5 6.5S15 13 17 13"/>';
  static const users = '<circle cx="9" cy="8" r="3.5"/><path d="M2.5 20a6.5 6.5 0 0 1 13 0"/><path d="M16 4.6a3.5 3.5 0 0 1 0 6.8M18 14.2a6.5 6.5 0 0 1 3.5 5.8"/>';
  static const more = '<circle cx="5" cy="12" r="1.3"/><circle cx="12" cy="12" r="1.3"/><circle cx="19" cy="12" r="1.3"/>';

  @override
  Widget build(BuildContext context) {
    final c = color ?? IconTheme.of(context).color ?? C.ink;
    final hex = '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
    final svgStr = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="$hex" stroke-width="$stroke" '
        'stroke-linecap="round" stroke-linejoin="round" opacity="${c.a}">$svg</svg>';
    return SvgPicture.string(svgStr, width: size, height: size);
  }
}

/// Ribbed glass over the sign-in video (same treatment as The Cut sign-in).
class Frosted extends StatelessWidget {
  const Frosted({super.key});
  @override
  Widget build(BuildContext context) => ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 5, sigmaY: 5),
          child: Stack(fit: StackFit.expand, children: [
            CustomPaint(painter: _Ribs()),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x4D000000), Color(0x8C000000), Color(0xE6000000)], stops: [0, 0.45, 1]),
              ),
            ),
          ]),
        ),
      );
}

class _Ribs extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    for (double x = 0; x < size.width; x += 13) {
      final shader = const LinearGradient(
        colors: [Color(0x1AFFFFFF), Color(0x4D000000), Color(0x0FFFFFFF), Color(0x4D000000)],
        stops: [0, 5 / 13, 9 / 13, 1],
      ).createShader(Rect.fromLTWH(x, 0, 13, size.height));
      canvas.drawRect(Rect.fromLTWH(x, 0, 13, size.height), Paint()..shader = shader);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
