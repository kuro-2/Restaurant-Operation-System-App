import 'package:material_ui/material_ui.dart';

/// Wide-screen helpers. Phones are unchanged; on tablets and desktop browsers, detail screens are centered
/// at a readable width instead of stretching edge to edge, and the home shell switches to a side rail.
const double kRailBreakpoint = 840;
const double kReadableWidth = 720;

bool isWide(BuildContext context) => MediaQuery.sizeOf(context).width >= kRailBreakpoint;

/// Centers [child] at [maxWidth] on wide screens; the backdrop keeps the scaffold color.
class Readable extends StatelessWidget {
  const Readable({super.key, required this.child, this.maxWidth = kReadableWidth});
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    if (width <= maxWidth + 48) return child;
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(size: Size(maxWidth, MediaQuery.sizeOf(context).height)),
            child: child,
          ),
        ),
      ),
    );
  }
}
