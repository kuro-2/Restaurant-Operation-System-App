import 'package:material_ui/material_ui.dart';

import '../tokens.dart';
import 'food_art.dart';

/// A menu item's picture: the restaurant's photo when it has one, otherwise the drawing
/// for its [artKey]. The photo fills [width]×[height] (cropped to fit), is decoded at the
/// size it is shown rather than full resolution, fades in once, and falls back to the
/// drawing if it cannot be loaded. The drawing is [artSize] (default: the smaller side),
/// centred. Decorative: hidden from screen readers.
class MenuImage extends StatelessWidget {
  const MenuImage({super.key, this.url, this.artKey, this.size = 96, this.width, this.height, this.artSize, this.radius = 12});

  final String? url;
  final String? artKey;
  final double size;
  final double? width, height, artSize;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final w = width ?? size, h = height ?? size;
    final art = SizedBox(
      width: w,
      height: h,
      child: Center(child: FoodArt(artKey, size: artSize ?? (w < h ? w : h))),
    );
    final src = url;
    if (src == null || src.isEmpty) return art;
    // Decode at 1.5× the shown width: enough for a 4:3 photo cropped to the box, far less memory than full size.
    final decode = ((w.isFinite ? w : 600) * MediaQuery.devicePixelRatioOf(context) * 1.5).round();
    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: SizedBox(
          width: w,
          height: h,
          child: Image.network(
            src,
            width: w,
            height: h,
            fit: BoxFit.cover,
            cacheWidth: decode,
            gaplessPlayback: true,
            filterQuality: FilterQuality.medium,
            // On the web, a photo host without CORS headers is still shown (as a plain <img>).
            webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
            frameBuilder: (context, child, frame, sync) {
              if (sync) return child;
              return AnimatedOpacity(
                opacity: frame == null ? 0 : 1,
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOut,
                child: frame == null ? ColoredBox(color: context.qsr.blush, child: child) : child,
              );
            },
            errorBuilder: (_, _, _) => art,
          ),
        ),
      ),
    );
  }
}
