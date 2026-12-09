import 'package:flutter/material.dart';

/// Colour tokens.
///
/// Diet Tracker keeps its own Material 3 green identity — the light scheme is
/// seeded with [seedLight] and the dark scheme with [seedDark] — so everything
/// else is derived from the generated [ColorScheme] instead of being hardcoded.
/// The named constants below are the few colours that must stay stable across
/// brightnesses because they carry meaning (a nutrient is always the same hue).
class AppColors {
  const AppColors._();

  static const seedLight = Color(0xFF2E7D32);
  static const seedDark = Color(0xFF81C784);

  static const protein = Color(0xFF1E88E5);
  static const carbs = Color(0xFFFB8C00);
  static const fat = Color(0xFF8E24AA);
  static const fiber = Color(0xFF00897B);
  static const sugar = Color(0xFFD81B60);

  /// Corner radius shared by cards, sheets and buttons.
  static const radius = 16.0;
}

/// The only place `TextStyle`s are constructed. Screens compose text from
/// [display] (numbers and headings) and [ui] (everything else).
///
/// `color` defaults to `null` so text inherits the ambient [ColorScheme] and
/// stays correct in both light and dark mode; pass an explicit token only when
/// a colour carries meaning.
class AppText {
  const AppText._();

  static TextStyle display({
    double size = 32,
    FontWeight weight = FontWeight.w700,
    Color? color,
  }) => TextStyle(
    fontSize: size,
    fontWeight: weight,
    color: color,
    height: 1.15,
    // Numbers sit in tables and rings; tabular figures stop them jittering.
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  static TextStyle ui({
    double size = 14,
    FontWeight weight = FontWeight.w400,
    Color? color,
    double? letterSpacing,
  }) => TextStyle(
    fontSize: size,
    fontWeight: weight,
    color: color,
    letterSpacing: letterSpacing,
  );
}

/// Builds the light or dark [ThemeData] from the shared tokens.
ThemeData themeData({required Brightness brightness}) {
  final isLight = brightness == Brightness.light;
  final scheme = ColorScheme.fromSeed(
    seedColor: isLight ? AppColors.seedLight : AppColors.seedDark,
    brightness: brightness,
  );
  final base = ThemeData(useMaterial3: true, colorScheme: scheme);

  return base.copyWith(
    appBarTheme: AppBarTheme(
      centerTitle: false,
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 1,
      titleTextStyle: AppText.display(size: 20, color: scheme.onSurface),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: scheme.surfaceContainerLow,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppColors.radius),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: AppText.ui(size: 15, weight: FontWeight.w600),
      ),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      indicatorColor: scheme.primaryContainer,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      labelTextStyle: WidgetStatePropertyAll(
        AppText.ui(size: 12, weight: FontWeight.w600),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      indicatorColor: scheme.primaryContainer,
      labelType: NavigationRailLabelType.all,
      selectedLabelTextStyle: AppText.ui(size: 12, weight: FontWeight.w700),
      unselectedLabelTextStyle: AppText.ui(size: 12),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      showDragHandle: true,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
    ),
  );
}
