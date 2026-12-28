import 'package:flutter/material.dart';

/// The colour themes the user can pick. Each has a light and a dark version.
///
/// [garden] is Diet Tracker's own green and the default. The other twelve are
/// Luna's themes (LunaAI, mobile_app/lib/core/theme, MIT, same author) with the
/// same names and seeds. [garden] and [lagoon] are tuned by hand, the rest are
/// generated from the seed.
///
/// The names are stored in the preferences and known to the server
/// (`PREFERENCE_ENUMS` in server/app/user_settings.py): never rename one.
enum ColorTheme {
  garden('Garden', Color(0xFF2A7F4F), DynamicSchemeVariant.tonalSpot),
  lagoon('Lagoon', Color(0xFF00677F), DynamicSchemeVariant.tonalSpot),
  ocean('Ocean', Color(0xFF1565E0), DynamicSchemeVariant.vibrant),
  midnight('Midnight', Color(0xFF3F51B5), DynamicSchemeVariant.tonalSpot),
  aurora('Aurora', Color(0xFF7C3AED), DynamicSchemeVariant.vibrant),
  orchid('Orchid', Color(0xFFB5179E), DynamicSchemeVariant.vibrant),
  rose('Rose', Color(0xFFC2416B), DynamicSchemeVariant.tonalSpot),
  ember('Ember', Color(0xFFE5391B), DynamicSchemeVariant.vibrant),
  honey('Honey', Color(0xFFE0A100), DynamicSchemeVariant.vibrant),
  forest('Forest', Color(0xFF2E7D32), DynamicSchemeVariant.tonalSpot),
  mint('Mint', Color(0xFF00A884), DynamicSchemeVariant.tonalSpot),
  mocha('Mocha', Color(0xFF7B5236), DynamicSchemeVariant.tonalSpot),
  graphite('Graphite', Color(0xFF6B7280), DynamicSchemeVariant.monochrome);

  const ColorTheme(this.label, this.seed, this.variant);

  final String label;
  final Color seed;
  final DynamicSchemeVariant variant;

  static const fallback = garden;

  /// Unknown names (a newer client, a downgrade) mean the default.
  static ColorTheme byName(String? name) =>
      values.asNameMap()[name] ?? fallback;

  static final Map<(ColorTheme, Brightness, bool), ColorScheme> _cache = {};

  /// The colours for [brightness]. [pureBlack] only affects the dark version.
  ///
  /// Every scheme has the same layers: the page is `surfaceDim`, the navigation
  /// is `surface`, cards and inputs are `surfaceContainerLow`, and the higher
  /// containers stand out from a card.
  ColorScheme scheme(Brightness brightness, {bool pureBlack = false}) {
    final black = pureBlack && brightness == Brightness.dark;
    return _cache.putIfAbsent((this, brightness, black), () {
      if (black) return _toPureBlack(scheme(brightness));
      final dark = brightness == Brightness.dark;
      return switch (this) {
        garden => dark ? _gardenDark : _gardenLight,
        lagoon => _layered(dark ? _lagoonDark : _lagoonLight),
        _ => _layered(_generated(brightness)),
      };
    });
  }

  ColorScheme _generated(Brightness brightness) {
    final s = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
      dynamicSchemeVariant: variant,
    );
    if (variant != DynamicSchemeVariant.monochrome) return s;
    // Monochrome inverts its containers (near-black in the light version).
    // Here a container is always a soft fill, so take the soft greys.
    return s.copyWith(
      primaryContainer: s.secondaryContainer,
      onPrimaryContainer: s.onSecondaryContainer,
      tertiaryContainer: s.surfaceContainerHighest,
      onTertiaryContainer: s.onSurface,
    );
  }

  /// Material puts tinted cards on a nearly white page. This app does the
  /// opposite in light mode, and lifts cards further off the page in dark mode.
  static ColorScheme _layered(ColorScheme s) => s.brightness == Brightness.light
      ? s.copyWith(
          surfaceDim: s.surfaceContainerLow,
          surface: s.surfaceContainerLowest,
          surfaceContainerLow: s.surfaceContainerLowest,
          surfaceContainer: s.surfaceContainerLow,
          surfaceContainerHigh: s.surfaceContainer,
          surfaceContainerHighest: s.surfaceContainerHigh,
        )
      : s.copyWith(
          surfaceDim: s.surface,
          surfaceContainerLow: s.surfaceContainer,
          surfaceContainer: Color.lerp(
            s.surfaceContainer,
            s.surfaceContainerHigh,
            0.5,
          ),
        );

  /// Black page and navigation for OLED screens; raised surfaces stay visible.
  static ColorScheme _toPureBlack(ColorScheme s) {
    Color darker(Color color) => Color.lerp(color, Colors.black, 0.4)!;
    return s.copyWith(
      surface: Colors.black,
      surfaceDim: Colors.black,
      surfaceContainerLowest: Colors.black,
      surfaceContainerLow: darker(s.surfaceContainerLow),
      surfaceContainer: darker(s.surfaceContainer),
      surfaceContainerHigh: darker(s.surfaceContainerHigh),
      surfaceContainerHighest: darker(s.surfaceContainerHighest),
    );
  }
}

const _gardenLight = ColorScheme(
  brightness: Brightness.light,
  primary: Color(0xFF237346),
  onPrimary: Color(0xFFFFFFFF),
  primaryContainer: Color(0xFFD5EBDA),
  onPrimaryContainer: Color(0xFF0F3A24),
  secondary: Color(0xFF96490F),
  onSecondary: Color(0xFFFFFFFF),
  secondaryContainer: Color(0xFFFBE3C8),
  onSecondaryContainer: Color(0xFF5A3410),
  tertiary: Color(0xFFA83D28),
  onTertiary: Color(0xFFFFFFFF),
  tertiaryContainer: Color(0xFFF8CFC2),
  onTertiaryContainer: Color(0xFF6B2616),
  error: Color(0xFFB3302F),
  onError: Color(0xFFFFFFFF),
  errorContainer: Color(0xFFF8D7D4),
  onErrorContainer: Color(0xFF5B1515),
  surface: Color(0xFFFFFFFF),
  onSurface: Color(0xFF14211A),
  surfaceDim: Color(0xFFF0F6F1),
  surfaceBright: Color(0xFFFFFFFF),
  surfaceContainerLowest: Color(0xFFFFFFFF),
  surfaceContainerLow: Color(0xFFFFFFFF),
  surfaceContainer: Color(0xFFF5FAF6),
  surfaceContainerHigh: Color(0xFFECF3ED),
  surfaceContainerHighest: Color(0xFFE3ECE5),
  onSurfaceVariant: Color(0xFF46564C),
  outline: Color(0xFF6C7D72),
  outlineVariant: Color(0xFFC6D3C9),
  shadow: Color(0xFF000000),
  scrim: Color(0xFF000000),
  inverseSurface: Color(0xFF2A3A30),
  onInverseSurface: Color(0xFFF3F8F3),
  inversePrimary: Color(0xFF8FD9AC),
  surfaceTint: Color(0xFF237346),
);

/// Near-black neutrals with only a hint of green, so that the green of the
/// buttons, rings and selected items is the green one sees.
const _gardenDark = ColorScheme(
  brightness: Brightness.dark,
  primary: Color(0xFF7FDBA1),
  onPrimary: Color(0xFF00391C),
  primaryContainer: Color(0xFF1D5234),
  onPrimaryContainer: Color(0xFFC4F3D3),
  secondary: Color(0xFFF2BA85),
  onSecondary: Color(0xFF46280B),
  secondaryContainer: Color(0xFF573A1C),
  onSecondaryContainer: Color(0xFFFFDDBE),
  tertiary: Color(0xFFF6A894),
  onTertiary: Color(0xFF55200F),
  tertiaryContainer: Color(0xFF6B3223),
  onTertiaryContainer: Color(0xFFFFDAD0),
  error: Color(0xFFFFB4AB),
  onError: Color(0xFF690005),
  errorContainer: Color(0xFF8C1D18),
  onErrorContainer: Color(0xFFFFDAD6),
  surface: Color(0xFF0F1311),
  onSurface: Color(0xFFE3E8E4),
  surfaceDim: Color(0xFF0F1311),
  surfaceBright: Color(0xFF383E3A),
  surfaceContainerLowest: Color(0xFF0A0E0C),
  surfaceContainerLow: Color(0xFF1E2421),
  surfaceContainer: Color(0xFF242A27),
  surfaceContainerHigh: Color(0xFF2C332F),
  surfaceContainerHighest: Color(0xFF373E3A),
  onSurfaceVariant: Color(0xFFBDC8C0),
  outline: Color(0xFF89958D),
  outlineVariant: Color(0xFF454E49),
  shadow: Color(0xFF000000),
  scrim: Color(0xFF000000),
  inverseSurface: Color(0xFFE3E8E4),
  onInverseSurface: Color(0xFF2B312D),
  inversePrimary: Color(0xFF237346),
  surfaceTint: Color(0xFF7FDBA1),
);

const _lagoonLight = ColorScheme(
  brightness: Brightness.light,
  primary: Color(0xFF00677F),
  surfaceTint: Color(0xFF00677F),
  onPrimary: Color(0xFFFFFFFF),
  primaryContainer: Color(0xFFB7EAFF),
  onPrimaryContainer: Color(0xFF001F28),
  secondary: Color(0xFF44617D),
  onSecondary: Color(0xFFFFFFFF),
  secondaryContainer: Color(0xFFCEE5FF),
  onSecondaryContainer: Color(0xFF001D32),
  tertiary: Color(0xFF745B13),
  onTertiary: Color(0xFFFFFFFF),
  tertiaryContainer: Color(0xFFFFDF96),
  onTertiaryContainer: Color(0xFF251A00),
  error: Color(0xFFBA1A1A),
  onError: Color(0xFFFFFFFF),
  errorContainer: Color(0xFFFFDAD6),
  onErrorContainer: Color(0xFF410002),
  surface: Color(0xFFF7FAFC),
  onSurface: Color(0xFF181C1E),
  onSurfaceVariant: Color(0xFF3F484D),
  outline: Color(0xFF6F787E),
  outlineVariant: Color(0xFFBFC8CE),
  shadow: Color(0xFF000000),
  scrim: Color(0xFF000000),
  inverseSurface: Color(0xFF2D3133),
  onInverseSurface: Color(0xFFEEF1F4),
  inversePrimary: Color(0xFF6ED3F6),
  surfaceDim: Color(0xFFD7DADD),
  surfaceBright: Color(0xFFF7FAFC),
  surfaceContainerLowest: Color(0xFFFFFFFF),
  surfaceContainerLow: Color(0xFFF1F4F7),
  surfaceContainer: Color(0xFFEBEEF1),
  surfaceContainerHigh: Color(0xFFE6E8EB),
  surfaceContainerHighest: Color(0xFFE0E3E6),
);

const _lagoonDark = ColorScheme(
  brightness: Brightness.dark,
  primary: Color(0xFF6ED3F6),
  surfaceTint: Color(0xFF6ED3F6),
  onPrimary: Color(0xFF003543),
  primaryContainer: Color(0xFF004E61),
  onPrimaryContainer: Color(0xFFB7EAFF),
  secondary: Color(0xFFABCAEA),
  onSecondary: Color(0xFF12334C),
  secondaryContainer: Color(0xFF2B4964),
  onSecondaryContainer: Color(0xFFCEE5FF),
  tertiary: Color(0xFFE5C372),
  onTertiary: Color(0xFF3E2E00),
  tertiaryContainer: Color(0xFF5A4400),
  onTertiaryContainer: Color(0xFFFFDF96),
  error: Color(0xFFFFB4AB),
  onError: Color(0xFF690005),
  errorContainer: Color(0xFF93000A),
  onErrorContainer: Color(0xFFFFDAD6),
  surface: Color(0xFF101416),
  onSurface: Color(0xFFE0E3E6),
  onSurfaceVariant: Color(0xFFBFC8CE),
  outline: Color(0xFF899298),
  outlineVariant: Color(0xFF3F484D),
  shadow: Color(0xFF000000),
  scrim: Color(0xFF000000),
  inverseSurface: Color(0xFFE0E3E6),
  onInverseSurface: Color(0xFF2D3133),
  inversePrimary: Color(0xFF00677F),
  surfaceDim: Color(0xFF101416),
  surfaceBright: Color(0xFF363A3C),
  surfaceContainerLowest: Color(0xFF0B0F11),
  surfaceContainerLow: Color(0xFF181C1E),
  surfaceContainer: Color(0xFF1C2022),
  surfaceContainerHigh: Color(0xFF272A2D),
  surfaceContainerHighest: Color(0xFF313538),
);
