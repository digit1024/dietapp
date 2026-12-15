import 'package:flutter/material.dart';

/// Colour tokens.
///
/// Diet Tracker keeps its own Material 3 green identity; [colorSchemeFor] spells
/// out the light and dark roles explicitly so the palette stays auditable.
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

  /// The page behind cards and inputs. Deliberately a step away from both
  /// [ColorScheme.surface] and the card fill so no boundary disappears.
  static const scaffoldLight = Color(0xFFF3F8F3);
  static const scaffoldDark = Color(0xFF101A14);

  /// Corner radius shared by cards, sheets and buttons.
  static const radius = 16.0;
}

/// Decorative accent colours for the onboarding hero and the reveal
/// celebration. A nutrient hue keeps its meaning via [AppColors]; these exist
/// so artwork and confetti can be colourful without overloading those tokens.
///
/// Registered as a [ThemeExtension] so the palette follows the active theme and
/// `AppPalette.of(context)` always resolves, even on a bare `ThemeData`.
class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    required this.green,
    required this.amber,
    required this.coral,
    required this.blue,
    required this.purple,
    required this.greenSoft,
    required this.amberSoft,
    required this.coralSoft,
    required this.blueSoft,
    required this.purpleSoft,
    required this.ink,
    required this.inkMuted,
  });

  final Color green;
  final Color amber;
  final Color coral;
  final Color blue;
  final Color purple;

  /// Low-saturation fills used behind the hero illustration.
  final Color greenSoft;
  final Color amberSoft;
  final Color coralSoft;
  final Color blueSoft;
  final Color purpleSoft;

  /// Text and icon colours that read on the themed surface.
  final Color ink;
  final Color inkMuted;

  static const light = AppPalette(
    green: Color(0xFF2A7F4F),
    amber: Color(0xFFE0A21B),
    coral: Color(0xFFD9654B),
    blue: Color(0xFF4F8FD6),
    purple: Color(0xFF8E5BB8),
    greenSoft: Color(0xFFDDEEDF),
    amberSoft: Color(0xFFFBE3C8),
    coralSoft: Color(0xFFF8CFC2),
    blueSoft: Color(0xFFD6E6F5),
    purpleSoft: Color(0xFFE7D9F3),
    ink: Color(0xFF14211A),
    inkMuted: Color(0xFF52645A),
  );

  static const dark = AppPalette(
    green: Color(0xFF8FC9A2),
    amber: Color(0xFFF2C45A),
    coral: Color(0xFFF09A85),
    blue: Color(0xFF8DB4EA),
    purple: Color(0xFFB98CD9),
    greenSoft: Color(0xFF24382B),
    amberSoft: Color(0xFF3A2F22),
    coralSoft: Color(0xFF3D2824),
    blueSoft: Color(0xFF1E2C3A),
    purpleSoft: Color(0xFF2E2438),
    ink: Color(0xFFE6F0E8),
    inkMuted: Color(0xFF9BB0A2),
  );

  /// The palette for [context]'s brightness, with a stable fallback for a
  /// `ThemeData` that does not register the extension (e.g. a bare test theme).
  static AppPalette of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<AppPalette>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  AppPalette copyWith({
    Color? green,
    Color? amber,
    Color? coral,
    Color? blue,
    Color? purple,
    Color? greenSoft,
    Color? amberSoft,
    Color? coralSoft,
    Color? blueSoft,
    Color? purpleSoft,
    Color? ink,
    Color? inkMuted,
  }) => AppPalette(
    green: green ?? this.green,
    amber: amber ?? this.amber,
    coral: coral ?? this.coral,
    blue: blue ?? this.blue,
    purple: purple ?? this.purple,
    greenSoft: greenSoft ?? this.greenSoft,
    amberSoft: amberSoft ?? this.amberSoft,
    coralSoft: coralSoft ?? this.coralSoft,
    blueSoft: blueSoft ?? this.blueSoft,
    purpleSoft: purpleSoft ?? this.purpleSoft,
    ink: ink ?? this.ink,
    inkMuted: inkMuted ?? this.inkMuted,
  );

  @override
  AppPalette lerp(covariant AppPalette? other, double t) {
    if (other == null) return this;
    return AppPalette(
      green: Color.lerp(green, other.green, t)!,
      amber: Color.lerp(amber, other.amber, t)!,
      coral: Color.lerp(coral, other.coral, t)!,
      blue: Color.lerp(blue, other.blue, t)!,
      purple: Color.lerp(purple, other.purple, t)!,
      greenSoft: Color.lerp(greenSoft, other.greenSoft, t)!,
      amberSoft: Color.lerp(amberSoft, other.amberSoft, t)!,
      coralSoft: Color.lerp(coralSoft, other.coralSoft, t)!,
      blueSoft: Color.lerp(blueSoft, other.blueSoft, t)!,
      purpleSoft: Color.lerp(purpleSoft, other.purpleSoft, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      inkMuted: Color.lerp(inkMuted, other.inkMuted, t)!,
    );
  }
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

/// The explicit Material 3 roles for each brightness. Keeping the full set
/// (rather than a generated seed) makes the palette auditable and stops a
/// component silently falling back to a role that clashes with the artwork.
ColorScheme colorSchemeFor(Brightness brightness) {
  if (brightness == Brightness.light) {
    return const ColorScheme(
      brightness: Brightness.light,
      primary: Color(0xFF2A7F4F),
      onPrimary: Color(0xFFFFFFFF),
      primaryContainer: Color(0xFFDDEEDF),
      onPrimaryContainer: Color(0xFF14402A),
      secondary: Color(0xFFA65314),
      onSecondary: Color(0xFFFFFFFF),
      secondaryContainer: Color(0xFFFBE3C8),
      onSecondaryContainer: Color(0xFF5A3410),
      tertiary: Color(0xFFB8462F),
      onTertiary: Color(0xFFFFFFFF),
      tertiaryContainer: Color(0xFFF8CFC2),
      onTertiaryContainer: Color(0xFF6B2616),
      error: Color(0xFFC23B3B),
      onError: Color(0xFFFFFFFF),
      errorContainer: Color(0xFFF8D7D4),
      onErrorContainer: Color(0xFF5B1515),
      surface: Color(0xFFFFFFFF),
      onSurface: Color(0xFF14211A),
      surfaceDim: Color(0xFFE4EFE6),
      surfaceBright: Color(0xFFFFFFFF),
      surfaceContainerLowest: Color(0xFFFFFFFF),
      surfaceContainerLow: Color(0xFFFFFFFF),
      surfaceContainer: Color(0xFFF7FBF7),
      surfaceContainerHigh: Color(0xFFEFF6F0),
      surfaceContainerHighest: Color(0xFFE8F3EA),
      onSurfaceVariant: Color(0xFF52645A),
      outline: Color(0xFF7D9283),
      outlineVariant: Color(0xFFC9D8CC),
      shadow: Color(0xFF000000),
      scrim: Color(0xFF000000),
      inverseSurface: Color(0xFF2A3A30),
      onInverseSurface: Color(0xFFF3F8F3),
      inversePrimary: Color(0xFF8FC9A2),
      surfaceTint: Color(0xFF2A7F4F),
    );
  }
  return const ColorScheme(
    brightness: Brightness.dark,
    primary: Color(0xFF8FC9A2),
    onPrimary: Color(0xFF0E2A1A),
    primaryContainer: Color(0xFF24382B),
    onPrimaryContainer: Color(0xFFDDEEDF),
    secondary: Color(0xFFF0B27A),
    onSecondary: Color(0xFF3A2410),
    secondaryContainer: Color(0xFF3A2F22),
    onSecondaryContainer: Color(0xFFFBE3C8),
    tertiary: Color(0xFFF09A85),
    onTertiary: Color(0xFF4A1B0C),
    tertiaryContainer: Color(0xFF3D2824),
    onTertiaryContainer: Color(0xFFF8CFC2),
    error: Color(0xFFF08080),
    onError: Color(0xFF3A0F0F),
    errorContainer: Color(0xFF4A1F1F),
    onErrorContainer: Color(0xFFF8D7D4),
    surface: Color(0xFF16241B),
    onSurface: Color(0xFFE6F0E8),
    surfaceDim: Color(0xFF101A14),
    surfaceBright: Color(0xFF2F4A38),
    surfaceContainerLowest: Color(0xFF101A14),
    surfaceContainerLow: Color(0xFF1B2B21),
    surfaceContainer: Color(0xFF22352A),
    surfaceContainerHigh: Color(0xFF2A4232),
    surfaceContainerHighest: Color(0xFF2F4A38),
    onSurfaceVariant: Color(0xFF9BB0A2),
    outline: Color(0xFF6F8F78),
    outlineVariant: Color(0xFF2F4A38),
    shadow: Color(0xFF000000),
    scrim: Color(0xFF000000),
    inverseSurface: Color(0xFFE6F0E8),
    onInverseSurface: Color(0xFF16241B),
    inversePrimary: Color(0xFF2A7F4F),
    surfaceTint: Color(0xFF8FC9A2),
  );
}

/// Builds the light or dark [ThemeData] from the shared tokens.
ThemeData themeData({required Brightness brightness}) {
  final scheme = colorSchemeFor(brightness);
  final palette = brightness == Brightness.light
      ? AppPalette.light
      : AppPalette.dark;
  final base = ThemeData(useMaterial3: true, colorScheme: scheme);

  return base.copyWith(
    extensions: [palette],
    scaffoldBackgroundColor: brightness == Brightness.light
        ? AppColors.scaffoldLight
        : AppColors.scaffoldDark,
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
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant,
      thickness: 1,
      space: 1,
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
      // Cards and filled inputs share the low container; the scaffold sits one
      // step away, so every field keeps a visible boundary.
      fillColor: scheme.surfaceContainerLow,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.outline),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.outline),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.primary, width: 2),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.error),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.error, width: 2),
      ),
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
