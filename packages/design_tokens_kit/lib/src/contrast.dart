import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// WCAG 2.2 relative luminance (sRGB).
double relativeLuminance(Color c) {
  double ch(double v) => v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
}

/// Contrast ratio between two opaque colors (1.0 – 21.0).
double contrastRatio(Color a, Color b) {
  final la = relativeLuminance(a), lb = relativeLuminance(b);
  final hi = math.max(la, lb), lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

class ContrastCheck {
  const ContrastCheck({required this.foreground, required this.background, required this.ratio, required this.minimum, required this.usage});
  final String foreground, background, usage;
  final double ratio, minimum;
  bool get passes => ratio >= minimum;

  Map<String, dynamic> toJson() => {
        'fg': foreground, 'bg': background, 'ratio': double.parse(ratio.toStringAsFixed(2)),
        'min': minimum, 'passes': passes, 'usage': usage,
      };
}

class ContrastReport {
  const ContrastReport(this.checks);
  final List<ContrastCheck> checks;
  bool get passes => checks.every((c) => c.passes);
  List<ContrastCheck> get failures => checks.where((c) => !c.passes).toList();

  /// Shape stored in `brand_themes.contrast_audit_jsonb` (required by `op_publish_theme`).
  Map<String, dynamic> toJson() => {'passes': passes, 'standard': 'WCAG 2.2 AA', 'checks': [for (final c in checks) c.toJson()]};
}

/// Audits every foreground/background pairing the design system uses.
/// Text pairs need 4.5:1, large display text / UI graphics 3:1 (WCAG 1.4.3, 1.4.11).
class ContrastAuditor {
  static const _pairs = <(String, String, double, String)>[
    ('ink', 'ground', 4.5, 'Body text on page'),
    ('ink', 'surface', 4.5, 'Body text on cards'),
    ('ink', 'blush', 4.5, 'Text on food wells'),
    ('muted', 'ground', 4.5, 'Secondary text on page'),
    ('muted', 'surface', 4.5, 'Secondary text on cards'),
    ('accent', 'ground', 4.5, 'Brand links/text on page'),
    ('accent', 'surface', 4.5, 'Brand text on cards'),
    ('on-magenta', 'magenta', 4.5, 'Primary button label'),
    ('on-plum', 'plum', 4.5, 'Offer / bag bar text'),
    ('on-success', 'success', 4.5, 'Ready badge text'),
    ('on-gold', 'gold', 4.5, 'Deal badge text'),
    ('on-chili', 'chili', 4.5, 'Hot tag text'),
    ('magenta', 'ground', 3.0, 'Primary button against page (non-text)'),
    ('accent', 'blush', 3.0, 'Selected icons on food wells (non-text)'),
  ];

  static ContrastReport audit(Map<String, int> argbPalette) {
    final checks = <ContrastCheck>[];
    for (final (fg, bg, min, usage) in _pairs) {
      final f = argbPalette[fg], b = argbPalette[bg];
      if (f == null || b == null) continue;
      checks.add(ContrastCheck(foreground: fg, background: bg, ratio: contrastRatio(Color(f), Color(b)), minimum: min, usage: usage));
    }
    return ContrastReport(checks);
  }

  static ContrastReport auditTokens(QsrTokens t) => audit({for (final e in t.palette.entries) e.key: e.value.toARGB32()});

  /// Runs the audit off the UI thread (Isolate.run) on mobile; inline on web.
  static Future<ContrastReport> auditInBackground(QsrTokens t) async {
    final palette = {for (final e in t.palette.entries) e.key: e.value.toARGB32()};
    if (kIsWeb) return audit(palette);
    return Isolate.run(() => audit(palette));
  }
}
