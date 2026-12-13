import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// Builds Material 3 [ThemeData] from [QsrTokens]. Every component reads the same tokens.
class QsrThemeBuilder {
  static ThemeData build(QsrTokens t) {
    final scheme = ColorScheme(
      brightness: t.brightness,
      primary: t.magenta,
      onPrimary: t.onMagenta,
      secondary: t.plum,
      onSecondary: t.onPlum,
      tertiary: t.gold,
      onTertiary: t.onGold,
      error: t.chili,
      onError: t.onChili,
      surface: t.surface,
      onSurface: t.ink,
      onSurfaceVariant: t.muted,
      surfaceContainerLowest: t.ground,
      surfaceContainerLow: t.ground,
      surfaceContainer: t.surface,
      surfaceContainerHigh: t.blush,
      outline: t.muted,
      outlineVariant: t.line,
    );
    final display = TextStyle(fontFamily: t.displayFont, fontFamilyFallback: const ['Baloo 2', 'Roboto', 'SF Pro Rounded'], color: t.ink);
    final body = TextStyle(fontFamily: t.bodyFont, fontFamilyFallback: const ['Nunito Sans', 'Roboto', 'SF Pro Text'], color: t.ink);
    final text = TextTheme(
      displaySmall: display.copyWith(fontSize: 32, height: 36 / 32, fontWeight: FontWeight.w800),
      headlineMedium: display.copyWith(fontSize: 26, height: 30 / 26, fontWeight: FontWeight.w800),
      headlineSmall: display.copyWith(fontSize: 22, height: 26 / 22, fontWeight: FontWeight.w800),
      titleLarge: display.copyWith(fontSize: 18, height: 24 / 18, fontWeight: FontWeight.w700),
      titleMedium: body.copyWith(fontSize: 16, height: 22 / 16, fontWeight: FontWeight.w800),
      titleSmall: body.copyWith(fontSize: 14, height: 20 / 14, fontWeight: FontWeight.w800),
      bodyLarge: body.copyWith(fontSize: 16, height: 22 / 16, fontWeight: FontWeight.w600),
      bodyMedium: body.copyWith(fontSize: 15, height: 21 / 15, fontWeight: FontWeight.w600),
      bodySmall: body.copyWith(fontSize: 13, height: 17 / 13, fontWeight: FontWeight.w600, color: t.muted),
      labelLarge: body.copyWith(fontSize: 15, fontWeight: FontWeight.w800),
      labelMedium: body.copyWith(fontSize: 13, fontWeight: FontWeight.w700),
      labelSmall: body.copyWith(fontSize: 12, fontWeight: FontWeight.w700, color: t.muted),
    );
    final md = RoundedRectangleBorder(borderRadius: BorderRadius.circular(t.radiusMd));
    const minSize = Size(QsrTokens.minTap, QsrTokens.minTap);

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      brightness: t.brightness,
      scaffoldBackgroundColor: t.ground,
      canvasColor: t.ground,
      textTheme: text,
      fontFamily: t.bodyFont,
      extensions: [t],
      materialTapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.standard,
      splashFactory: InkSparkle.splashFactory,
      dividerTheme: DividerThemeData(color: t.line, thickness: 1, space: 1),
      appBarTheme: AppBarTheme(
        backgroundColor: t.ground,
        foregroundColor: t.ink,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: text.titleLarge,
      ),
      cardTheme: CardThemeData(
        color: t.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(t.radiusLg), side: BorderSide(color: t.line)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: t.magenta,
          foregroundColor: t.onMagenta,
          disabledBackgroundColor: t.line,
          disabledForegroundColor: t.muted,
          minimumSize: minSize,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: md,
          textStyle: text.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: t.ink,
          minimumSize: minSize,
          side: BorderSide(color: t.line, width: 1.5),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          shape: md,
          textStyle: text.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: t.accent, minimumSize: minSize, textStyle: text.labelLarge, shape: md),
      ),
      iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(minimumSize: minSize, foregroundColor: t.ink)),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: t.surface,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        labelStyle: text.bodyMedium?.copyWith(color: t.muted),
        hintStyle: text.bodyMedium?.copyWith(color: t.muted),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(t.radiusMd), borderSide: BorderSide(color: t.line)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(t.radiusMd), borderSide: BorderSide(color: t.line, width: 1.5)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(t.radiusMd), borderSide: BorderSide(color: t.accent, width: 2)),
        errorBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(t.radiusMd), borderSide: BorderSide(color: t.chili, width: 1.5)),
        focusedErrorBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(t.radiusMd), borderSide: BorderSide(color: t.chili, width: 2)),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: t.surface,
        selectedColor: t.plum,
        secondarySelectedColor: t.plum,
        labelStyle: text.labelMedium?.copyWith(color: t.ink),
        secondaryLabelStyle: text.labelMedium?.copyWith(color: t.onPlum),
        // Selected chips get a brand outline: in dark mode the selected fill is close to the page colour.
        side: WidgetStateBorderSide.resolveWith(
          (states) => states.contains(WidgetState.selected) ? BorderSide(color: t.magenta, width: 2) : BorderSide(color: t.line, width: 1.5),
        ),
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        checkmarkColor: t.onPlum,
        showCheckmark: false,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: t.surface,
        indicatorColor: t.blush,
        height: 68,
        labelTextStyle: WidgetStateProperty.resolveWith(
          (s) => text.labelSmall?.copyWith(color: s.contains(WidgetState.selected) ? t.accent : t.muted, fontWeight: FontWeight.w800),
        ),
        iconTheme: WidgetStateProperty.resolveWith((s) => IconThemeData(color: s.contains(WidgetState.selected) ? t.accent : t.muted)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: t.ground,
        showDragHandle: true,
        dragHandleColor: t.line,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(t.radiusLg + 6))),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: t.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(t.radiusLg)),
        titleTextStyle: text.titleLarge,
        contentTextStyle: text.bodyMedium,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: t.plum,
        contentTextStyle: text.bodyMedium?.copyWith(color: t.onPlum),
        actionTextColor: t.gold,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(t.radiusMd)),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? t.onMagenta : t.muted),
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? t.magenta : t.line),
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
      ),
      radioTheme: RadioThemeData(fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? t.accent : t.muted)),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? t.magenta : Colors.transparent),
        checkColor: WidgetStateProperty.all(t.onMagenta),
        side: BorderSide(color: t.muted, width: 2),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: t.magenta, linearTrackColor: t.line),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          selectedBackgroundColor: t.plum,
          selectedForegroundColor: t.onPlum,
          foregroundColor: t.ink,
          side: BorderSide(color: t.line, width: 1.5),
          minimumSize: minSize,
          textStyle: text.labelMedium,
        ),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: t.ink,
        textColor: t.ink,
        minVerticalPadding: 12,
        titleTextStyle: text.titleSmall,
        subtitleTextStyle: text.bodySmall,
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: t.accent,
        unselectedLabelColor: t.muted,
        indicatorColor: t.accent,
        labelStyle: text.labelLarge,
        dividerColor: t.line,
      ),
    );
  }

  /// Convenience: light + dark themes for a brand override payload (`customer_boot.theme`).
  static (ThemeData light, ThemeData dark) fromBrandTheme(Map<String, dynamic>? theme) {
    final tokens = (theme?['tokens'] as Map?)?.cast<String, dynamic>();
    QsrTokens apply(QsrTokens base) => base.withDtcg(
          tokens,
          displayFont: theme?['font_display'] as String?,
          bodyFont: theme?['font_body'] as String?,
          cornerStyle: theme?['corner_style'] as String?,
          showMascot: theme?['show_mascot'] as bool?,
        );
    return (build(apply(QsrTokens.light)), build(apply(QsrTokens.dark)));
  }
}
