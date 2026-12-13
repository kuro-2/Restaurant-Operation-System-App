import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

/// Vector food illustrations from the design system (burger, chicken, fries, shake) plus
/// salad, bowl and a covered plate drawn in the same style. Decorative: hidden from screen readers.
class FoodArt extends StatelessWidget {
  const FoodArt(this.artKey, {super.key, this.size = 96});

  final String? artKey;
  final double size;

  static const _art = <String, String>{
    'burger':
        '<ellipse cx="60" cy="101" rx="46" ry="7" fill="#000" opacity=".13"/><path d="M17 52C17 28 36 17 60 17s43 11 43 35z" fill="#e8962e"/><path d="M28 36q12-13 32-13" fill="none" stroke="#ffd08a" stroke-width="5" stroke-linecap="round"/><g fill="#fff1cf"><ellipse cx="48" cy="34" rx="3" ry="1.8"/><ellipse cx="66" cy="28" rx="3" ry="1.8"/><ellipse cx="80" cy="39" rx="3" ry="1.8"/></g><path d="M14 56q8-8 15 0t16 0 15 0 15 0 16 0 15 0l-3 8H17z" fill="#5da52f"/><rect x="18" y="61" width="84" height="8" rx="4" fill="#d8352a"/><rect x="15" y="69" width="90" height="14" rx="7" fill="#6b3319"/><path d="M20 68h80l-9 8-8-5-9 12-9-13H38l-9 7z" fill="#ffc22e"/><path d="M18 83h84q-2 15-18 15H36q-16 0-18-15z" fill="#dd8a27"/>',
    'chicken':
        '<ellipse cx="60" cy="101" rx="46" ry="7" fill="#000" opacity=".13"/><path d="M19 50C19 27 38 18 60 18s41 9 41 32z" fill="#eaa23c"/><path d="M30 35q11-11 30-11" fill="none" stroke="#ffd795" stroke-width="5" stroke-linecap="round"/><path d="M13 63l8-9 10 5 9-7 11 6 11-6 11 6 10-5 9 7 12-3 3 12-9 10-12-3-9 8-12-5-11 7-11-6-12 4-8-8-9-3z" fill="#c9781f"/><g fill="#eaa94a"><circle cx="30" cy="68" r="5"/><circle cx="52" cy="65" r="6"/><circle cx="76" cy="69" r="5"/><circle cx="93" cy="65" r="4"/></g><path d="M18 76q9-6 17 1t17 0 17 0 17 0 16-1l-3 8H21z" fill="#6cb33a"/><path d="M19 83h82q-2 16-18 16H37q-16 0-18-16z" fill="#dd8f2d"/>',
    'fries':
        '<ellipse cx="60" cy="108" rx="32" ry="6" fill="#000" opacity=".13"/><g fill="#ffc933" stroke="#d99a12" stroke-width="1.5"><path d="M32 22l10-2 8 50-10 2z"/><path d="M47 12h10v56H47z"/><path d="M62 18l10 2-8 50-10-2z"/><path d="M76 14l10 4-16 52-9-3z"/><path d="M28 40l8-6 18 34-8 5z"/><path d="M88 32l7 7-24 33-7-5z"/></g><path d="M28 55q32 18 64 0l-9 50q-1 5-6 5H43q-5 0-6-5z" fill="#c2107a"/><path d="M36 70q24 11 48 0l-2 11q-22 10-44 0z" fill="#fff" opacity=".9"/>',
    'shake':
        '<ellipse cx="60" cy="109" rx="28" ry="5" fill="#000" opacity=".13"/><path d="M68 36L80 6h9L78 37z" fill="#c2107a"/><path d="M34 46h52l-8 58q-1 5-6 5H48q-5 0-6-5z" fill="#f6dfae"/><path d="M40 52l7 52" stroke="#fff" stroke-width="5" opacity=".7" stroke-linecap="round"/><path d="M37 66h46l-3 22H40z" fill="#c2107a"/><rect x="29" y="40" width="62" height="9" rx="4.5" fill="#e9d3e0"/><path d="M34 40q-2-14 13-14 3-13 17-9 13-3 13 9 13 1 9 14z" fill="#fff6e4" stroke="#eed9b4" stroke-width="2"/><circle cx="55" cy="16" r="7" fill="#d1203a"/>',
    'salad':
        '<ellipse cx="60" cy="104" rx="44" ry="6" fill="#000" opacity=".13"/><path d="M22 40q8-16 22-10 6-14 20-8 14-8 22 6 14 0 14 14" fill="#5da52f"/><path d="M28 44q10-12 22-4 8-10 20-2 12-6 20 6" fill="#86c442"/><circle cx="44" cy="46" r="7" fill="#d8352a"/><circle cx="74" cy="44" r="6" fill="#d8352a"/><circle cx="60" cy="40" r="5" fill="#f2f0d0"/><g fill="#d9a066"><ellipse cx="52" cy="52" rx="4" ry="2.4" transform="rotate(-20 52 52)"/><ellipse cx="68" cy="54" rx="4" ry="2.4" transform="rotate(25 68 54)"/></g><path d="M14 52h92q-4 46-46 46T14 52z" fill="#ffffff" stroke="#eadbc9" stroke-width="3"/><path d="M24 62h72" stroke="#c2107a" stroke-width="5" stroke-linecap="round"/>',
    'bowl':
        '<ellipse cx="60" cy="104" rx="44" ry="6" fill="#000" opacity=".13"/><path d="M22 50q38-22 76 0" fill="#f6efe0"/><g fill="#c9781f"><rect x="30" y="36" width="20" height="10" rx="4" transform="rotate(-12 40 41)"/><rect x="54" y="32" width="20" height="10" rx="4" transform="rotate(8 64 37)"/></g><g fill="#2b1a14"><circle cx="78" cy="44" r="2.6"/><circle cx="84" cy="47" r="2.6"/><circle cx="74" cy="48" r="2.6"/></g><g fill="#d8352a"><rect x="38" y="46" width="6" height="6" rx="1.5"/><rect x="47" y="48" width="6" height="6" rx="1.5"/></g><path d="M60 45q6-4 12 0" stroke="#5da52f" stroke-width="4" stroke-linecap="round" fill="none"/><path d="M14 52h92q-4 46-46 46T14 52z" fill="#c2107a"/><path d="M26 62q34 12 68 0" stroke="#fff" stroke-width="4" opacity=".55" fill="none" stroke-linecap="round"/>',
    // a covered dish: the neutral picture for items that are none of the above
    'plate':
        '<ellipse cx="60" cy="104" rx="46" ry="6" fill="#000" opacity=".13"/><ellipse cx="60" cy="91" rx="48" ry="11" fill="#e6e0d4"/><ellipse cx="60" cy="89" rx="40" ry="7" fill="#fbf8f2"/><path d="M22 87C22 59 39 40 60 40s38 19 38 47z" fill="#cfd6dd"/><path d="M31 76q4-23 25-30" fill="none" stroke="#fff" stroke-width="5" stroke-linecap="round" opacity=".75"/><rect x="53" y="30" width="14" height="11" rx="5.5" fill="#a9b3bd"/><rect x="18" y="84" width="84" height="6" rx="3" fill="#a9b3bd"/>',
  };

  static bool has(String? key) => _art.containsKey(key);

  @override
  Widget build(BuildContext context) {
    final body = _art[artKey] ?? _art['burger']!;
    return ExcludeSemantics(
      child: SvgPicture.string('<svg viewBox="0 0 120 120" xmlns="http://www.w3.org/2000/svg">$body</svg>', width: size, height: size),
    );
  }
}
