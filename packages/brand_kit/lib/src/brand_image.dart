import 'package:material_ui/material_ui.dart';

/// An image the restaurant chose: "asset:<file>" (bundled with the app), or an https address
/// (e.g. an upload in the brand-assets storage bucket). Falls back to [fallbackAsset] when the
/// address can't be loaded.
class BrandImage extends StatelessWidget {
  const BrandImage(this.src, {super.key, this.width, this.height, this.fit = BoxFit.contain, this.assetDir = 'assets/pcd/', this.fallbackAsset, this.semanticLabel, this.color});
  final String src;
  final double? width, height;
  final BoxFit fit;
  final String assetDir;
  final String? fallbackAsset, semanticLabel;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    Widget asset(String f) => Image.asset(f.startsWith('assets/') ? f : '$assetDir$f',
        width: width, height: height, fit: fit, semanticLabel: semanticLabel, color: color, errorBuilder: (_, _, _) => SizedBox(width: width, height: height));
    if (src.startsWith('asset:')) return asset(src.substring(6));
    if (src.startsWith('https://')) {
      return Image.network(src,
          width: width,
          height: height,
          fit: fit,
          semanticLabel: semanticLabel,
          color: color,
          errorBuilder: (_, _, _) => fallbackAsset != null ? asset(fallbackAsset!) : SizedBox(width: width, height: height));
    }
    if (src.isEmpty) return fallbackAsset != null ? asset(fallbackAsset!) : SizedBox(width: width, height: height);
    return asset(src);
  }
}
