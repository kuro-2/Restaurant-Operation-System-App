import 'dart:ui' show ColorSpace;

import 'package:material_ui/material_ui.dart';

import 'config.dart';

/// A colour token that reads the restaurant's current palette whenever it is used. It stays a
/// compile-time constant, so screens can keep `const` widgets; the app rebuilds its tree when the
/// palette changes (see BrandStore), and every paint picks up the new value.
class LiveColor extends Color {
  const LiveColor(this.token, {this.mix}) : super(0xFF000000);

  /// A palette key (Palette.keys) or one of: black, soft, track, line, white.
  final String token;

  /// Optional derived colour: blend toward another token, e.g. ('bg', 0.5).
  final (String, double)? mix;

  static Palette palette = Palette.pcdDark;

  /// Holiday accent, when the restaurant lets the holiday recolour the app.
  static Color? accentOverride;

  static Color resolve(String token) {
    final p = palette;
    return switch (token) {
      'accent' => accentOverride ?? p.accent,
      'on_accent' => accentOverride == null ? p.onAccent : (accentOverride!.computeLuminance() > 0.55 ? const Color(0xFF111111) : const Color(0xFFFFFFFF)),
      'black' => Color.lerp(p.bg, p.dark ? const Color(0xFF000000) : const Color(0xFFFFFFFF), 0.45)!,
      'soft' => Color.lerp(p.ink, p.mute, 0.45)!,
      'line' => p.raised,
      'track' => Color.lerp(p.raised, p.border, 0.5)!,
      'white' => const Color(0xFFFFFFFF),
      _ => p.get(token),
    };
  }

  Color get _c {
    final base = resolve(token);
    final m = mix;
    return m == null ? base : Color.lerp(base, resolve(m.$1), m.$2)!;
  }

  @override
  double get a => _c.a;
  @override
  double get r => _c.r;
  @override
  double get g => _c.g;
  @override
  double get b => _c.b;
  @override
  ColorSpace get colorSpace => ColorSpace.sRGB;
  @override
  int toARGB32() => _c.toARGB32();
  @override
  // ignore: deprecated_member_use
  int get value => _c.toARGB32();
  @override
  bool operator ==(Object other) => other is LiveColor ? other.token == token && other.mix == mix : (other is Color && other.toARGB32() == toARGB32());
  @override
  int get hashCode => Object.hash('LiveColor', token, mix);
  @override
  String toString() => 'LiveColor($token)';
}
