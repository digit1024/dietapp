import 'package:flutter/material.dart';

import 'core/theme/color_theme.dart';

/// Layout tokens shared by every theme.
class AppColors {
  const AppColors._();

  /// Corner radius shared by cards, sheets and buttons.
  static const radius = 16.0;
}

/// Colours that carry meaning and therefore keep their hue in every colour
/// theme: a nutrient is always the same colour. Only the lightness follows the
/// brightness, so that each one stays readable on a card and on a track.
extension DataColors on ColorScheme {
  bool get _dark => brightness == Brightness.dark;

  Color get protein =>
      _dark ? const Color(0xFF64B5F6) : const Color(0xFF1565C0);
  Color get carbs => _dark ? const Color(0xFFFFB74D) : const Color(0xFFA34F00);
  Color get fat => _dark ? const Color(0xFFD59FE0) : const Color(0xFF8E24AA);
  Color get fiber => _dark ? const Color(0xFF4DB6AC) : const Color(0xFF00695C);

  /// A logged day within, or over, the calorie goal.
  Color get withinGoal =>
      _dark ? const Color(0xFF7CD88F) : const Color(0xFF2E7D32);
  Color get overGoal =>
      _dark ? const Color(0xFFFFB74D) : const Color(0xFFB26A00);

  /// The empty part of a ring or bar: visible on a card, quieter than any fill.
  Color get track => Color.alphaBlend(
    onSurface.withValues(alpha: _dark ? 0.2 : 0.13),
    surfaceContainerLow,
  );
}

/// Decorative accent colours for the onboarding hero and the reveal
/// celebration. A nutrient hue keeps its meaning via [DataColors]; these exist
/// so artwork and confetti can be colourful without overloading those tokens.
/// [green] and the ink follow the colour theme, the other hues are fixed.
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

  /// [light] or [dark] with the brand green replaced by the theme's own colour.
  factory AppPalette.forScheme(ColorScheme scheme) =>
      (scheme.brightness == Brightness.dark ? dark : light).copyWith(
        green: scheme.primary,
        greenSoft: scheme.primaryContainer,
        ink: scheme.onSurface,
        inkMuted: scheme.onSurfaceVariant,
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

final Map<(ColorTheme, Brightness, bool), ThemeData> _themes = {};

/// The [ThemeData] of a colour theme. [pureBlack] only affects the dark version.
ThemeData themeData({
  required Brightness brightness,
  ColorTheme theme = ColorTheme.fallback,
  bool pureBlack = false,
}) => _themes.putIfAbsent((
  theme,
  brightness,
  pureBlack && brightness == Brightness.dark,
), () => _build(theme.scheme(brightness, pureBlack: pureBlack)));

/// A component theme that sets a text style must also set its COLOUR: unlike
/// text on a screen, it inherits none and would be painted black.
ThemeData _build(ColorScheme scheme) {
  final base = ThemeData(useMaterial3: true, colorScheme: scheme);
  // Component styles inherit no font either: take the platform's.
  final body = base.textTheme.bodyMedium;
  TextStyle styled(TextStyle style) => style.copyWith(
    fontFamily: body?.fontFamily,
    fontFamilyFallback: body?.fontFamilyFallback,
  );
  Color navigation(Set<WidgetState> states) =>
      states.contains(WidgetState.selected)
      ? scheme.onSurface
      : scheme.onSurfaceVariant;
  IconThemeData navigationIcon(Set<WidgetState> states) => IconThemeData(
    color: states.contains(WidgetState.selected)
        ? scheme.onPrimaryContainer
        : scheme.onSurfaceVariant,
  );

  return base.copyWith(
    extensions: [AppPalette.forScheme(scheme)],
    scaffoldBackgroundColor: scheme.surfaceDim,
    appBarTheme: AppBarTheme(
      centerTitle: false,
      // The page's own colour: next to a rail or in a wide window the bar only
      // spans the content column, and any other fill would look like a patch.
      backgroundColor: scheme.surfaceDim,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: styled(
        AppText.display(size: 20, color: scheme.onSurface),
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: scheme.surfaceContainerLow,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppColors.radius),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: scheme.primary,
      linearTrackColor: scheme.track,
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
        textStyle: styled(AppText.ui(size: 15, weight: FontWeight.w600)),
      ),
    ),
    // As wide as the cards below it, and outlined like every other input.
    searchBarTheme: SearchBarThemeData(
      constraints: const BoxConstraints(minHeight: 52),
      elevation: const WidgetStatePropertyAll(0),
      backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerLow),
      side: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused)
            ? BorderSide(color: scheme.primary, width: 2)
            : BorderSide(color: scheme.outline),
      ),
    ),
    // One colour for "selected" everywhere: segments, chips, cards, navigation.
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        selectedBackgroundColor: scheme.primaryContainer,
        selectedForegroundColor: scheme.onPrimaryContainer,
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
      backgroundColor: scheme.surface,
      indicatorColor: scheme.primaryContainer,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      iconTheme: WidgetStateProperty.resolveWith(navigationIcon),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => styled(
          AppText.ui(
            size: 12,
            weight: FontWeight.w600,
            color: navigation(states),
          ),
        ),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: scheme.surface,
      indicatorColor: scheme.primaryContainer,
      labelType: NavigationRailLabelType.all,
      selectedIconTheme: navigationIcon({WidgetState.selected}),
      unselectedIconTheme: navigationIcon({}),
      selectedLabelTextStyle: styled(
        AppText.ui(
          size: 12,
          weight: FontWeight.w700,
          color: navigation({WidgetState.selected}),
        ),
      ),
      unselectedLabelTextStyle: styled(
        AppText.ui(size: 12, color: navigation({})),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      showDragHandle: true,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
    ),
  );
}
