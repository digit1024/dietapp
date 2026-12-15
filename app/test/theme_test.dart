import 'dart:math' as math;

import 'package:dietapp/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// WCAG 2.x relative luminance for one sRGB channel in 0..1.
double _channel(double value) => value <= 0.03928
    ? value / 12.92
    : math.pow((value + 0.055) / 1.055, 2.4).toDouble();

double _luminance(Color color) =>
    0.2126 * _channel(color.r) +
    0.7152 * _channel(color.g) +
    0.0722 * _channel(color.b);

double _contrast(Color foreground, Color background) {
  final a = _luminance(foreground);
  final b = _luminance(background);
  final lighter = math.max(a, b);
  final darker = math.min(a, b);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  // Every role the app reads from Theme.of(context).colorScheme. A missing role
  // cannot compile, so this list guards against a token silently landing on a
  // generated default that clashes with the hand-written palette.
  const usedRoles = <String>[
    'primary',
    'primaryContainer',
    'onPrimaryContainer',
    'secondaryContainer',
    'onSecondaryContainer',
    'tertiaryContainer',
    'onTertiaryContainer',
    'error',
    'errorContainer',
    'onError',
    'onErrorContainer',
    'surface',
    'onSurface',
    'onSurfaceVariant',
    'surfaceContainer',
    'surfaceContainerLow',
    'surfaceContainerHigh',
    'surfaceContainerHighest',
    'outline',
    'outlineVariant',
  ];

  for (final brightness in Brightness.values) {
    final name = brightness == Brightness.light ? 'light' : 'dark';

    test(
      '$name scheme defines the roles the app uses and wires the widgets',
      () {
        final scheme = colorSchemeFor(brightness);
        final theme = themeData(brightness: brightness);

        expect(scheme.brightness, brightness);
        expect(theme.colorScheme, scheme);
        expect(theme.brightness, brightness);

        // Cards, dividers, the app bar and both navigation surfaces all resolve
        // from the explicit scheme rather than a seed-generated fallback.
        expect(
          theme.scaffoldBackgroundColor,
          brightness == Brightness.light
              ? AppColors.scaffoldLight
              : AppColors.scaffoldDark,
        );
        expect(theme.cardTheme.color, scheme.surfaceContainerLow);
        expect(
          theme.inputDecorationTheme.fillColor,
          scheme.surfaceContainerLow,
        );
        expect(theme.dividerTheme.color, scheme.outlineVariant);
        expect(theme.appBarTheme.backgroundColor, scheme.surface);
        expect(theme.appBarTheme.foregroundColor, scheme.onSurface);
        expect(
          theme.navigationBarTheme.indicatorColor,
          scheme.primaryContainer,
        );
        expect(
          theme.navigationRailTheme.indicatorColor,
          scheme.primaryContainer,
        );

        // The decorative palette is registered as an extension and follows the
        // active brightness.
        final palette = theme.extension<AppPalette>();
        expect(palette, isNotNull);
        expect(
          palette!.green,
          brightness == Brightness.light
              ? AppPalette.light.green
              : AppPalette.dark.green,
        );
        expect(
          palette.ink,
          brightness == Brightness.light
              ? AppPalette.light.ink
              : AppPalette.dark.ink,
        );

        for (final role in usedRoles) {
          expect(
            _roleColors(scheme)[role],
            isNotNull,
            reason: '$name is missing $role',
          );
        }
        // Opaque surfaces/ink: no accidental translucent token.
        for (final color in _roleColors(scheme).values) {
          expect(color!.a, 1.0, reason: 'a role colour is translucent');
        }
      },
    );

    test('$name key text and CTA pairs clear WCAG AA contrast', () {
      final scheme = colorSchemeFor(brightness);
      final pairs = <String, (Color, Color)>{
        'body text': (scheme.onSurface, scheme.surface),
        'secondary text': (scheme.onSurfaceVariant, scheme.surface),
        'card body': (scheme.onSurface, scheme.surfaceContainerLow),
        'card secondary': (scheme.onSurfaceVariant, scheme.surfaceContainerLow),
        'primary number': (scheme.primary, scheme.surface),
        'primary CTA': (scheme.onPrimary, scheme.primary),
        'selected card': (scheme.onPrimaryContainer, scheme.primaryContainer),
        'selected card subtitle': (
          scheme.onSurfaceVariant,
          scheme.primaryContainer,
        ),
        'info note': (scheme.onSecondaryContainer, scheme.secondaryContainer),
        'error text': (scheme.onError, scheme.error),
        'accent text': (scheme.onTertiary, scheme.tertiary),
        'inverse surface': (scheme.onInverseSurface, scheme.inverseSurface),
      };

      pairs.forEach((label, pair) {
        expect(
          _contrast(pair.$1, pair.$2),
          greaterThanOrEqualTo(4.5),
          reason: '$name $label must meet AA for normal text',
        );
      });
    });

    test('$name cards, inputs and outlines keep visible boundaries', () {
      final scheme = colorSchemeFor(brightness);
      final theme = themeData(brightness: brightness);
      final scaffold = theme.scaffoldBackgroundColor;
      final card = theme.cardTheme.color!;
      final inputFill = theme.inputDecorationTheme.fillColor!;

      // A card is not the page: the two fills must differ and be visibly
      // separable even before a shadow or border is considered.
      expect(card, isNot(scaffold));
      expect(
        _contrast(card, scaffold),
        greaterThan(1.05),
        reason: '$name card must separate from the scaffold',
      );
      expect(inputFill, card);

      // WCAG 1.4.11 non-text contrast for the input boundary.
      expect(
        _contrast(scheme.outline, inputFill),
        greaterThanOrEqualTo(3.0),
        reason: '$name input outline must meet 3:1 against its fill',
      );

      // M3 container ramp: light gets darker as elevation rises, dark gets
      // lighter. A swapped pair (the previous dark Highest) would fail here.
      final ramp = [
        scheme.surfaceContainerLowest,
        scheme.surfaceContainerLow,
        scheme.surfaceContainer,
        scheme.surfaceContainerHigh,
        scheme.surfaceContainerHighest,
      ].map(_luminance).toList();
      for (var i = 1; i < ramp.length; i++) {
        if (brightness == Brightness.light) {
          expect(
            ramp[i],
            lessThanOrEqualTo(ramp[i - 1] + 1e-9),
            reason: '$name container ramp must darken with elevation',
          );
        } else {
          expect(
            ramp[i],
            greaterThanOrEqualTo(ramp[i - 1] - 1e-9),
            reason: '$name container ramp must lighten with elevation',
          );
        }
      }
    });

    test('$name scaffold and outline tokens match the audited boundaries', () {
      final scheme = colorSchemeFor(brightness);
      final theme = themeData(brightness: brightness);
      final scaffold = theme.scaffoldBackgroundColor;

      // The exact audited page tints.
      expect(
        scaffold,
        brightness == Brightness.light
            ? const Color(0xFFF3F8F3)
            : const Color(0xFF101A14),
      );

      // The card is a distinct fill from the page in both themes.
      final card = theme.cardTheme.color!;
      expect(card, isNot(scaffold));
      expect(_contrast(card, scaffold), greaterThan(1.05));

      // `outline` is the control boundary token: it must clear WCAG 1.4.11's
      // 3:1 against every adjacent fill it is drawn on (page, card, input).
      for (final fill in [
        scaffold,
        card,
        theme.inputDecorationTheme.fillColor!,
      ]) {
        expect(
          _contrast(scheme.outline, fill),
          greaterThanOrEqualTo(3.0),
          reason: '$name outline vs $fill must meet 3:1',
        );
      }
    });
  }

  test('macro colours are identical in both themes', () {
    // A nutrient hue carries meaning, so it must not shift with brightness.
    expect(AppColors.protein, const Color(0xFF1E88E5));
    expect(AppColors.carbs, const Color(0xFFFB8C00));
    expect(AppColors.fat, const Color(0xFF8E24AA));
    expect(AppColors.fiber, const Color(0xFF00897B));
    expect(AppColors.sugar, const Color(0xFFD81B60));

    // The same constants are used by the reveal chips in both themes (the code
    // references AppColors directly), so a seeded scheme cannot recolour them.
    final light = colorSchemeFor(Brightness.light);
    final dark = colorSchemeFor(Brightness.dark);
    expect(light.primary, isNot(AppColors.protein));
    expect(dark.primary, isNot(AppColors.protein));
  });
}

Map<String, Color?> _roleColors(ColorScheme scheme) => {
  'primary': scheme.primary,
  'primaryContainer': scheme.primaryContainer,
  'onPrimaryContainer': scheme.onPrimaryContainer,
  'secondaryContainer': scheme.secondaryContainer,
  'onSecondaryContainer': scheme.onSecondaryContainer,
  'tertiaryContainer': scheme.tertiaryContainer,
  'onTertiaryContainer': scheme.onTertiaryContainer,
  'error': scheme.error,
  'errorContainer': scheme.errorContainer,
  'onError': scheme.onError,
  'onErrorContainer': scheme.onErrorContainer,
  'surface': scheme.surface,
  'onSurface': scheme.onSurface,
  'onSurfaceVariant': scheme.onSurfaceVariant,
  'surfaceContainer': scheme.surfaceContainer,
  'surfaceContainerLow': scheme.surfaceContainerLow,
  'surfaceContainerHigh': scheme.surfaceContainerHigh,
  'surfaceContainerHighest': scheme.surfaceContainerHighest,
  'outline': scheme.outline,
  'outlineVariant': scheme.outlineVariant,
};
