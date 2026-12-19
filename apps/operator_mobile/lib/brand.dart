// The restaurant app dresses itself from the same settings the customer app reads
// (PCD Kitchen → App studio): logo, mark, fonts, corner radius and the restaurant palette.
// Settings are cached on the device and refreshed every few minutes and on resume.
import 'package:api_contracts/api_contracts.dart';
import 'package:brand_kit/brand_kit.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:material_ui/material_ui.dart';

String? _brandId;

/// The brand the signed-in team member works for (PCD until someone signs in).
final kitchenBrand = BrandStore(
  slug: 'kitchen',
  defaults: pcdDefaultConfig(),
  fetch: () async {
    final api = OperatorApi();
    return _brandId == null ? api.publicAppConfigBySlug('pcd') : api.publicAppConfig(_brandId!);
  },
);

/// Switches the look to another brand (called once a store is picked).
void useKitchenBrand(String brandId) {
  if (_brandId == brandId) return;
  _brandId = brandId;
  kitchenBrand.refresh();
}

/// Fonts and the title dot, read by [ts] and the title widgets.
class F {
  static String display = 'Poppins';
  static String body = 'Poppins';
  static bool titleDot = true;
}

/// Turns the restaurant palette into the shared design kit's tokens.
QsrTokens kitchenTokens(BrandConfig cfg, {required bool dark}) {
  final p = cfg.palette('restaurant', dark: dark);
  const white = Color(0xFFFFFFFF), black = Color(0xFF0B0B0B);
  return QsrTokens(
    brightness: dark ? Brightness.dark : Brightness.light,
    ground: p.bg,
    surface: p.card,
    blush: p.raised,
    ink: p.ink,
    muted: p.dim,
    line: p.border,
    magenta: p.ink,
    onMagenta: p.bg,
    accent: p.ink,
    plum: dark ? p.raised : p.ink,
    onPlum: dark ? p.ink : p.bg,
    success: p.success,
    onSuccess: white,
    gold: p.gold,
    onGold: black,
    chili: p.accent,
    onChili: p.onAccent,
    radiusMd: cfg.radius('input', 14),
    radiusLg: cfg.radius('card', 16).clamp(0, 28).toDouble(),
    displayFont: cfg.displayFont,
    bodyFont: cfg.bodyFont,
    showMascot: false,
  );
}
