import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

/// Design tokens from `design_system/tokens.json` (DTCG 2025.10), exposed as a [ThemeExtension].
@immutable
class QsrTokens extends ThemeExtension<QsrTokens> {
  const QsrTokens({
    required this.brightness,
    required this.ground,
    required this.surface,
    required this.blush,
    required this.ink,
    required this.muted,
    required this.line,
    required this.magenta,
    required this.onMagenta,
    required this.accent,
    required this.plum,
    required this.onPlum,
    required this.success,
    required this.onSuccess,
    required this.gold,
    required this.onGold,
    required this.chili,
    required this.onChili,
    this.radiusMd = 12,
    this.radiusLg = 18,
    this.displayFont = 'Baloo 2',
    this.bodyFont = 'Nunito Sans',
    this.showMascot = true,
  });

  final Brightness brightness;
  final Color ground, surface, blush, ink, muted, line;
  final Color magenta, onMagenta, accent, plum, onPlum;
  final Color success, onSuccess, gold, onGold, chili, onChili;
  final double radiusMd, radiusLg;
  final String displayFont, bodyFont;
  final bool showMascot;

  static const double radiusPill = 999;
  static const double space4 = 4, space8 = 8, space12 = 12, space16 = 16, space24 = 24;
  static const double minTap = 48; // ≥ 44 pt iOS / 48 dp Android

  static const light = QsrTokens(
    brightness: Brightness.light,
    ground: Color(0xFFFFF8EF),
    surface: Color(0xFFFFFFFF),
    blush: Color(0xFFFFEBD9),
    ink: Color(0xFF2B1A14),
    muted: Color(0xFF735E56),
    line: Color(0xFFEADBC9),
    magenta: Color(0xFFC2107A),
    onMagenta: Color(0xFFFFFFFF),
    accent: Color(0xFFC2107A),
    plum: Color(0xFF2B1A14),
    onPlum: Color(0xFFFFFFFF),
    success: Color(0xFF146C3C),
    onSuccess: Color(0xFFFFFFFF),
    gold: Color(0xFFFFB703),
    onGold: Color(0xFF2B1A14),
    chili: Color(0xFFC93A17),
    onChili: Color(0xFFFFFFFF),
  );

  static const dark = QsrTokens(
    brightness: Brightness.dark,
    ground: Color(0xFF1A110D),
    surface: Color(0xFF2A1D17),
    blush: Color(0xFF3A2A21),
    ink: Color(0xFFFFF3E6),
    muted: Color(0xFFCDB8A8),
    line: Color(0xFF4A372B),
    magenta: Color(0xFFC2107A),
    onMagenta: Color(0xFFFFFFFF),
    accent: Color(0xFFFF7CC4),
    plum: Color(0xFF3A241B),
    onPlum: Color(0xFFFFFFFF),
    success: Color(0xFF5FCE8E),
    onSuccess: Color(0xFF0F2417),
    gold: Color(0xFFFFC83D),
    onGold: Color(0xFF2B1A14),
    chili: Color(0xFFFF8A63),
    onChili: Color(0xFF2B1A14),
  );

  /// Token name → color, used by the contrast auditor and the theme studio.
  Map<String, Color> get palette => {
        'ground': ground, 'surface': surface, 'blush': blush, 'ink': ink, 'muted': muted, 'line': line,
        'magenta': magenta, 'on-magenta': onMagenta, 'accent': accent, 'plum': plum, 'on-plum': onPlum,
        'success': success, 'on-success': onSuccess, 'gold': gold, 'on-gold': onGold, 'chili': chili, 'on-chili': onChili,
      };

  /// Applies brand overrides from a published DTCG theme (`customer_boot.theme.tokens`).
  ///
  /// Accepts `{"color": {"magenta": {"$value": {"hex": "#..."}}}}`, `{"$value": "#..."}`,
  /// or per-mode values `{"$value": {"light": "#..", "dark": "#.."}}`.
  QsrTokens withDtcg(Map<String, dynamic>? dtcg, {String? displayFont, String? bodyFont, String? cornerStyle, bool? showMascot}) {
    final colors = <String, Color>{};
    final group = dtcg?['color'];
    if (group is Map) {
      for (final e in group.entries) {
        if (e.key is! String || (e.key as String).startsWith(r'$')) continue;
        final c = _parseDtcgColor(e.value, brightness);
        if (c != null) colors[e.key as String] = c;
      }
    }
    Color pick(String name, Color fallback) => colors[name] ?? fallback;
    final radius = switch (cornerStyle) { 'SHARP' => 0.5, 'ROUND' => 1.4, _ => 1.0 };
    return QsrTokens(
      brightness: brightness,
      ground: brightness == Brightness.light ? pick('ground', ground) : ground,
      surface: surface,
      blush: brightness == Brightness.light ? pick('blush', blush) : blush,
      ink: brightness == Brightness.light ? pick('ink', ink) : ink,
      muted: muted,
      line: line,
      magenta: pick('magenta', magenta),
      onMagenta: pick('on-magenta', onMagenta),
      accent: brightness == Brightness.light ? pick('accent', colors['magenta'] ?? accent) : pick('accent-dark', accent),
      plum: brightness == Brightness.light ? pick('plum', plum) : plum,
      onPlum: pick('on-plum', onPlum),
      success: success,
      onSuccess: onSuccess,
      gold: pick('gold', gold),
      onGold: pick('on-gold', onGold),
      chili: chili,
      onChili: onChili,
      radiusMd: 12 * radius,
      radiusLg: 18 * radius,
      displayFont: displayFont ?? this.displayFont,
      bodyFont: bodyFont ?? this.bodyFont,
      showMascot: showMascot ?? this.showMascot,
    );
  }

  static Color? _parseDtcgColor(Object? node, Brightness b) {
    Object? v = node is Map ? (node[r'$value'] ?? node['value']) : node;
    if (v is Map && (v.containsKey('light') || v.containsKey('dark'))) {
      v = b == Brightness.light ? v['light'] : (v['dark'] ?? v['light']);
    }
    if (v is Map) v = v['hex'];
    return v is String ? parseHex(v) : null;
  }

  static Color? parseHex(String hex) {
    var h = hex.trim().replaceFirst('#', '');
    if (h.length == 3) h = h.split('').map((c) => '$c$c').join();
    if (h.length == 6) h = 'FF$h';
    if (h.length != 8) return null;
    final v = int.tryParse(h, radix: 16);
    return v == null ? null : Color(v);
  }

  static String toHex(Color c) =>
      '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  @override
  QsrTokens copyWith({Color? magenta, Color? accent, Color? plum, Color? gold, Color? ink, Color? ground, double? radiusMd, double? radiusLg}) =>
      QsrTokens(
        brightness: brightness,
        ground: ground ?? this.ground,
        surface: surface,
        blush: blush,
        ink: ink ?? this.ink,
        muted: muted,
        line: line,
        magenta: magenta ?? this.magenta,
        onMagenta: onMagenta,
        accent: accent ?? this.accent,
        plum: plum ?? this.plum,
        onPlum: onPlum,
        success: success,
        onSuccess: onSuccess,
        gold: gold ?? this.gold,
        onGold: onGold,
        chili: chili,
        onChili: onChili,
        radiusMd: radiusMd ?? this.radiusMd,
        radiusLg: radiusLg ?? this.radiusLg,
        displayFont: displayFont,
        bodyFont: bodyFont,
        showMascot: showMascot,
      );

  @override
  QsrTokens lerp(covariant QsrTokens? other, double t) {
    if (other == null) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return QsrTokens(
      brightness: t < .5 ? brightness : other.brightness,
      ground: l(ground, other.ground),
      surface: l(surface, other.surface),
      blush: l(blush, other.blush),
      ink: l(ink, other.ink),
      muted: l(muted, other.muted),
      line: l(line, other.line),
      magenta: l(magenta, other.magenta),
      onMagenta: l(onMagenta, other.onMagenta),
      accent: l(accent, other.accent),
      plum: l(plum, other.plum),
      onPlum: l(onPlum, other.onPlum),
      success: l(success, other.success),
      onSuccess: l(onSuccess, other.onSuccess),
      gold: l(gold, other.gold),
      onGold: l(onGold, other.onGold),
      chili: l(chili, other.chili),
      onChili: l(onChili, other.onChili),
      radiusMd: lerpDouble(radiusMd, other.radiusMd, t)!,
      radiusLg: lerpDouble(radiusLg, other.radiusLg, t)!,
      displayFont: t < .5 ? displayFont : other.displayFont,
      bodyFont: t < .5 ? bodyFont : other.bodyFont,
      showMascot: t < .5 ? showMascot : other.showMascot,
    );
  }
}

extension QsrTokensContext on BuildContext {
  /// The active design tokens. Falls back to light tokens outside a QSR theme.
  QsrTokens get qsr => Theme.of(this).extension<QsrTokens>() ?? QsrTokens.light;

  /// True when the user asked the OS to reduce motion.
  bool get reduceMotion => MediaQuery.maybeDisableAnimationsOf(this) ?? false;
}
