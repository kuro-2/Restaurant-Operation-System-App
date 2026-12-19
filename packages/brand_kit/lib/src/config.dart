// The restaurant's app settings, as saved in PCD Kitchen (table brand_app_config, read through the
// app_config RPC): branding (names, logo, fonts, colours for both apps in dark and light), holiday
// themes, content, concierge knowledge and feature switches.
import 'package:material_ui/material_ui.dart';

Map<String, dynamic> _m(Object? v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
String _s(Object? v, [String d = '']) => v is String && v.isNotEmpty ? v : d;

/// "#RRGGBB" or "#AARRGGBB" → Color.
Color? hexColor(Object? v) {
  if (v is! String) return null;
  final h = v.replaceFirst('#', '');
  if (!RegExp(r'^([0-9a-fA-F]{6}|[0-9a-fA-F]{8})$').hasMatch(h)) return null;
  return Color(int.parse(h.length == 6 ? 'FF$h' : h, radix: 16));
}

String colorHex(Color c) {
  final v = c.toARGB32();
  final a = (v >> 24) & 0xFF;
  final rgb = (v & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();
  return a == 0xFF ? '#$rgb' : '#${a.toRadixString(16).padLeft(2, '0').toUpperCase()}$rgb';
}

/// One colour scheme (an app in dark or light).
class Palette {
  const Palette({
    required this.bg,
    required this.nav,
    required this.card,
    required this.raised,
    required this.border,
    required this.ink,
    required this.mute,
    required this.dim,
    required this.faint,
    required this.accent,
    required this.onAccent,
    required this.success,
    required this.gold,
    required this.dark,
  });
  final Color bg, nav, card, raised, border, ink, mute, dim, faint, accent, onAccent, success, gold;
  final bool dark;

  static const keys = ['bg', 'nav', 'card', 'raised', 'border', 'ink', 'mute', 'dim', 'faint', 'accent', 'on_accent', 'success', 'gold'];
  static const labels = {
    'bg': 'Background',
    'nav': 'Navigation bar',
    'card': 'Cards',
    'raised': 'Raised surfaces',
    'border': 'Borders',
    'ink': 'Main text',
    'mute': 'Secondary text',
    'dim': 'Quiet text',
    'faint': 'Faint text',
    'accent': 'Accent (buttons, the dot)',
    'on_accent': 'Text on accent',
    'success': 'Success',
    'gold': 'Gold / highlights',
  };

  static const pcdDark = Palette(
    bg: Color(0xFF171717),
    nav: Color(0xFF111111),
    card: Color(0xFF222222),
    raised: Color(0xFF2E2E2E),
    border: Color(0xFF3A3A3A),
    ink: Color(0xFFF3F3F2),
    mute: Color(0xFFC9C9C6),
    dim: Color(0xFFA3A3A0),
    faint: Color(0xFF6B6B68),
    accent: Color(0xFFF70206),
    onAccent: Color(0xFFFFFFFF),
    success: Color(0xFF17804A),
    gold: Color(0xFFE8B007),
    dark: true,
  );
  static const pcdLight = Palette(
    bg: Color(0xFFF6F5F2),
    nav: Color(0xFFFFFFFF),
    card: Color(0xFFFFFFFF),
    raised: Color(0xFFEEECE8),
    border: Color(0xFFDAD7D1),
    ink: Color(0xFF151515),
    mute: Color(0xFF3E3E3C),
    dim: Color(0xFF62625F),
    faint: Color(0xFF9A9A96),
    accent: Color(0xFFD60005),
    onAccent: Color(0xFFFFFFFF),
    success: Color(0xFF17804A),
    gold: Color(0xFFB88700),
    dark: false,
  );

  factory Palette.fromJson(Map<String, dynamic> j, {required bool dark}) {
    final d = dark ? pcdDark : pcdLight;
    Color c(String k, Color f) => hexColor(j[k]) ?? f;
    return Palette(
      bg: c('bg', d.bg),
      nav: c('nav', d.nav),
      card: c('card', d.card),
      raised: c('raised', d.raised),
      border: c('border', d.border),
      ink: c('ink', d.ink),
      mute: c('mute', d.mute),
      dim: c('dim', d.dim),
      faint: c('faint', d.faint),
      accent: c('accent', d.accent),
      onAccent: c('on_accent', d.onAccent),
      success: c('success', d.success),
      gold: c('gold', d.gold),
      dark: dark,
    );
  }

  Map<String, String> toJson() => {
        'bg': colorHex(bg),
        'nav': colorHex(nav),
        'card': colorHex(card),
        'raised': colorHex(raised),
        'border': colorHex(border),
        'ink': colorHex(ink),
        'mute': colorHex(mute),
        'dim': colorHex(dim),
        'faint': colorHex(faint),
        'accent': colorHex(accent),
        'on_accent': colorHex(onAccent),
        'success': colorHex(success),
        'gold': colorHex(gold),
      };

  Color get(String key) => switch (key) {
        'bg' => bg,
        'nav' => nav,
        'card' => card,
        'raised' => raised,
        'border' => border,
        'ink' => ink,
        'mute' => mute,
        'dim' => dim,
        'faint' => faint,
        'accent' => accent,
        'on_accent' => onAccent,
        'success' => success,
        _ => gold,
      };

  Palette withAccent(Color? a) => a == null
      ? this
      : Palette(
          bg: bg,
          nav: nav,
          card: card,
          raised: raised,
          border: border,
          ink: ink,
          mute: mute,
          dim: dim,
          faint: faint,
          accent: a,
          onAccent: a.computeLuminance() > 0.55 ? const Color(0xFF111111) : const Color(0xFFFFFFFF),
          success: success,
          gold: gold,
          dark: dark,
        );
}

class HolidayTheme {
  HolidayTheme({
    required this.key,
    required this.name,
    this.emoji = '',
    this.effect = 'none',
    this.accent,
    this.accent2,
    this.title = '',
    this.subtitle = '',
    this.ctaLabel = '',
    this.ctaRoute = '',
    this.start = '',
    this.end = '',
    this.enabled = true,
    this.reason = '',
    this.recolor = true,
    this.imageUrl = '',
  });
  final String key, name, emoji, effect, title, subtitle, ctaLabel, ctaRoute, start, end, reason, imageUrl;
  final Color? accent, accent2;
  final bool enabled, recolor;

  factory HolidayTheme.fromJson(String key, Map<String, dynamic> j) {
    final colors = _m(j['colors']);
    final banner = _m(j['banner']);
    return HolidayTheme(
      key: key,
      name: _s(j['name'], key),
      emoji: _s(j['emoji']),
      effect: _s(j['effect'], 'none'),
      accent: hexColor(colors['accent']),
      accent2: hexColor(colors['accent2']),
      title: _s(banner['title']),
      subtitle: _s(banner['subtitle']),
      ctaLabel: _s(banner['cta_label']),
      ctaRoute: _s(banner['cta_route']),
      imageUrl: _s(banner['image_url']),
      start: _s(j['start']),
      end: _s(j['end']),
      enabled: j['enabled'] != false,
      reason: _s(j['reason']),
      recolor: j['recolor'] != false,
    );
  }

  /// Does the MM-DD window contain [day]? Windows may wrap the new year (12-30 → 01-02).
  bool covers(DateTime day) {
    if (start.length != 5 || end.length != 5) return false;
    final md = '${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';
    return start.compareTo(end) <= 0 ? (md.compareTo(start) >= 0 && md.compareTo(end) <= 0) : (md.compareTo(start) >= 0 || md.compareTo(end) <= 0);
  }
}

/// Same rule as the database (app.active_holiday): a theme switched on by hand wins; otherwise, with
/// automatic switching on, the first enabled theme whose dates include today.
HolidayTheme? activeHolidayFrom(Map<String, dynamic> holidays, DateTime today) {
  final themes = _m(holidays['themes']);
  final manual = holidays['active'];
  if (manual is String && manual.isNotEmpty && themes[manual] is Map) {
    return HolidayTheme.fromJson(manual, {..._m(themes[manual]), 'reason': 'manual'});
  }
  if (holidays['auto'] == false) return null;
  for (final e in themes.entries) {
    final t = HolidayTheme.fromJson(e.key, {..._m(e.value), 'reason': 'auto'});
    if (t.enabled && t.covers(today)) return t;
  }
  return null;
}

/// Everything the app reads from the restaurant's settings.
class BrandConfig {
  BrandConfig(this.raw, {this.today})
      : branding = _m(raw['branding']),
        holidays = _m(raw['holidays']),
        features = _m(raw['features']),
        content = _m(raw['content']),
        concierge = _m(raw['concierge']);

  final Map<String, dynamic> raw;
  final Map<String, dynamic> branding, holidays, features, content, concierge;
  final DateTime? today;

  int get version => (raw['version'] as num?)?.toInt() ?? 0;
  String get brandId => _s(_m(raw['brand'])['id']);
  String get timezone => _s(_m(raw['brand'])['timezone'], 'America/Detroit');

  String get appName => _s(branding['app_name'], 'Prime Concepts Detroit');
  String get shortName => _s(branding['short_name'], 'PCD');
  String get kitchenName => _s(branding['kitchen_name'], 'PCD Kitchen');
  String get tagline => _s(branding['tagline']);
  String get logoUrl => _s(branding['logo_url'], 'asset:d4cb1bf237420c2b255c51825cfddeff.png');
  String get markUrl => _s(branding['mark_url'], 'asset:f7468b0926216ac0301ce86218b557c5.png');
  String get displayFont => _s(_m(branding['fonts'])['display'], 'Poppins');
  String get bodyFont => _s(_m(branding['fonts'])['body'], 'Poppins');
  bool get titleDot => branding['title_dot'] != false;
  double radius(String k, double d) => (_m(branding['radius'])[k] as num?)?.toDouble() ?? d;

  Map<String, dynamic> _app(String app) => _m(branding[app]);

  /// app: "customer" or "restaurant".
  String defaultMode(String app) => _s(_app(app)['default_mode'], 'dark');
  bool allowToggle(String app) => _app(app)['allow_toggle'] == true;
  Palette palette(String app, {required bool dark}) => Palette.fromJson(_m(_app(app)[dark ? 'dark' : 'light']), dark: dark);

  /// The holiday theme showing now (the server's answer, or worked out on the device when offline).
  HolidayTheme? holidayFor(String app) {
    final applyTo = holidays['apply_to'];
    if (applyTo is List && !applyTo.contains(app)) return null;
    final a = raw['active_holiday'];
    if (a is Map && today == null) return HolidayTheme.fromJson(_s(a['key']), _m(a));
    return activeHolidayFrom(holidays, today ?? DateTime.now());
  }

  bool get holidayEffects => feature('holiday_effects');

  bool feature(String key, [bool fallback = true]) {
    final v = features[key];
    return v is bool ? v : fallback;
  }

  T featureValue<T>(String key, T fallback) => features[key] is T ? features[key] as T : fallback;

  /// A content list (slides, restaurants, events…) or null to keep the built-in one.
  List<Map<String, dynamic>>? list(String key) {
    final v = content[key];
    if (v is! List || v.isEmpty) return null;
    return [for (final e in v) if (e is Map && e['hidden'] != true) Map<String, dynamic>.from(e)];
  }

  /// A piece of app wording, or [fallback].
  String text(String key, String fallback) => _s(_m(content['strings'])[key], fallback);

  static BrandConfig fallback() => BrandConfig({'branding': <String, dynamic>{}, 'features': <String, dynamic>{}});
}
