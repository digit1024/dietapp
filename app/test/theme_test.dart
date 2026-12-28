import 'dart:math' as math;

import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/core/theme/color_theme.dart';
import 'package:dietapp/domain/models/registration_flag.dart';
import 'package:dietapp/domain/models/user_preferences.dart';
import 'package:dietapp/features/scan/widgets/review_logic.dart';
import 'package:dietapp/features/settings/appearance_provider.dart';
import 'package:dietapp/shell.dart';
import 'package:dietapp/theme.dart';
import 'package:dietapp/widgets/themed_artwork.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'helpers/app_harness.dart';

/// Every theme in light, dark and pure black.
final variants = [
  for (final theme in ColorTheme.values)
    for (final (name, brightness, black) in [
      ('light', Brightness.light, false),
      ('dark', Brightness.dark, false),
      ('amoled', Brightness.dark, true),
    ])
      (
        name: '${theme.name} $name',
        theme: theme,
        brightness: brightness,
        black: black,
      ),
];

typedef Variant = ({
  String name,
  ColorTheme theme,
  Brightness brightness,
  bool black,
});

ThemeData dataOf(Variant v) =>
    themeData(brightness: v.brightness, theme: v.theme, pureBlack: v.black);

/// WCAG 2.x contrast. [Color.computeLuminance] is the WCAG relative luminance.
double contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

/// The colour pairs the app really paints: name -> (foreground, background).
({Map<String, (Color, Color)> text, Map<String, (Color, Color)> graphics})
pairsOf(ThemeData theme) {
  final s = theme.colorScheme;
  final page = theme.scaffoldBackgroundColor;
  final card = theme.cardTheme.color!;
  final input = theme.inputDecorationTheme.fillColor!;
  final nav = theme.navigationRailTheme.backgroundColor!;
  final dialog = s.surfaceContainerHigh;
  final rail = theme.navigationRailTheme;
  final bar = theme.navigationBarTheme;
  Color tint(Color color, double alpha, Color on) =>
      Color.alphaBlend(color.withValues(alpha: alpha), on);
  const selected = {WidgetState.selected};
  final nutrients = {
    'protein': s.protein,
    'carbs': s.carbs,
    'fat': s.fat,
    'fiber': s.fiber,
  };
  return (
    text: {
      for (final (where, fill) in [
        ('page', page),
        ('card', card),
        ('dialog', dialog),
        ('bottom sheet', s.surfaceContainerLow),
        ('composer', s.surface),
        ('menu', s.surfaceContainer),
      ]) ...{
        'text on $where': (s.onSurface, fill),
        'secondary text on $where': (s.onSurfaceVariant, fill),
        'link on $where': (s.primary, fill),
        'error on $where': (s.error, fill),
      },
      'text in input': (s.onSurface, input),
      'hint in input': (s.onSurfaceVariant, input),
      'app bar title': (
        theme.appBarTheme.titleTextStyle!.color!,
        theme.appBarTheme.backgroundColor!,
      ),
      'rail label': (rail.unselectedLabelTextStyle!.color!, nav),
      'rail label selected': (rail.selectedLabelTextStyle!.color!, nav),
      'bar label': (
        bar.labelTextStyle!.resolve({})!.color!,
        bar.backgroundColor!,
      ),
      'bar label selected': (
        bar.labelTextStyle!.resolve(selected)!.color!,
        bar.backgroundColor!,
      ),
      'filled button': (s.onPrimary, s.primary),
      'destructive button': (s.onError, s.error),
      'selected (primary container)': (
        s.onPrimaryContainer,
        s.primaryContainer,
      ),
      'tonal button, note': (s.onSecondaryContainer, s.secondaryContainer),
      'warning note': (s.onTertiaryContainer, s.tertiaryContainer),
      'error chip': (s.onErrorContainer, s.errorContainer),
      'snack bar': (s.onInverseSurface, s.inverseSurface),
      'snack bar action': (s.inversePrimary, s.inverseSurface),
      'date pill': (s.onSurface, tint(s.surfaceContainerHighest, 0.6, page)),
      'info chip': (s.onSurfaceVariant, tint(s.onSurfaceVariant, 0.1, card)),
      'allergen chip': (s.tertiary, tint(s.tertiary, 0.1, card)),
      for (final MapEntry(:key, :value) in nutrients.entries) ...{
        '$key chip letter': (value, tint(value, 0.12, card)),
        '$key chip value': (s.onSurface, tint(value, 0.12, card)),
      },
    },
    graphics: {
      'icon on page': (s.onSurfaceVariant, page),
      'rail icon': (rail.unselectedIconTheme!.color!, nav),
      'rail icon selected': (
        rail.selectedIconTheme!.color!,
        rail.indicatorColor!,
      ),
      'bar icon selected': (
        bar.iconTheme!.resolve(selected)!.color!,
        bar.indicatorColor!,
      ),
      'outline on page': (s.outline, page),
      'outline on card': (s.outline, card),
      'focus ring on input': (s.primary, input),
      'ring fill on card': (s.primary, card),
      'ring fill on track': (s.primary, s.track),
      'over goal on track': (s.error, s.track),
      'week bar on page': (s.primary, page),
      'week bar over goal': (s.error, page),
      'goal line on page': (s.onSurfaceVariant, page),
      'day dot within goal': (s.withinGoal, page),
      'day dot over goal': (s.overGoal, page),
      'switch thumb': (s.onPrimary, s.primary),
      for (final MapEntry(:key, :value) in nutrients.entries) ...{
        '$key bar on track': (value, s.track),
        '$key bar on card': (value, card),
      },
    },
  );
}

void main() {
  test('every painted colour pair is readable in every theme', () {
    final lowest = <String, (double, String)>{};
    final failures = <String>[];
    void check(
      String kind,
      double minimum,
      String pair,
      String variant,
      (Color, Color) c,
    ) {
      final value = contrast(c.$1, c.$2);
      final id = '$kind | $pair';
      if (value < (lowest[id]?.$1 ?? 99)) lowest[id] = (value, variant);
      if (value < minimum) {
        failures.add('$variant: $pair ${value.toStringAsFixed(2)} < $minimum');
      }
    }

    for (final v in variants) {
      final pairs = pairsOf(dataOf(v));
      pairs.text.forEach((n, c) => check('text', 4.5, n, v.name, c));
      pairs.graphics.forEach((n, c) => check('graphics', 3, n, v.name, c));
    }
    for (final grade in ['a', 'b', 'c', 'd', 'e']) {
      final fill = NutriScoreView.from(grade)!.color;
      final text = fill.computeLuminance() > 0.179
          ? Colors.black
          : Colors.white;
      check('text', 4.5, 'Nutri-Score $grade', 'all', (text, fill));
    }
    // The table for docs/BRAND_AND_GRAPHIC_GUIDELINES.md:
    //   flutter test test/theme_test.dart --dart-define=CONTRAST_TABLE=true
    if (const bool.fromEnvironment('CONTRAST_TABLE')) {
      final rows = lowest.entries.toList()
        ..sort((a, b) => a.value.$1.compareTo(b.value.$1));
      for (final row in rows) {
        // ignore: avoid_print
        print(
          '${row.value.$1.toStringAsFixed(2)} | ${row.key} | ${row.value.$2}',
        );
      }
    }
    expect(failures, isEmpty, reason: failures.join('\n'));
  });

  test('surfaces are layered the same way in every theme', () {
    for (final v in variants) {
      final theme = dataOf(v);
      final s = theme.colorScheme;
      final page = theme.scaffoldBackgroundColor;
      final card = theme.cardTheme.color!;
      expect(contrast(card, page), greaterThan(1.05), reason: v.name);
      // The empty track is visible on a card.
      expect(contrast(s.track, card), greaterThan(1.25), reason: v.name);
      // The bar must not look like a strip on the page.
      expect(theme.appBarTheme.backgroundColor, page, reason: v.name);
      if (v.black) expect(page, Colors.black);

      final ramp = [
        s.surfaceContainerLowest,
        s.surfaceContainerLow,
        s.surfaceContainer,
        s.surfaceContainerHigh,
        s.surfaceContainerHighest,
      ].map((c) => c.computeLuminance()).toList();
      for (var i = 1; i < ramp.length; i++) {
        final step = v.brightness == Brightness.light
            ? ramp[i - 1] - ramp[i]
            : ramp[i] - ramp[i - 1];
        expect(step, greaterThanOrEqualTo(-1e-9), reason: '${v.name} step $i');
      }
    }
  });

  test('component text styles bring their own colour and font', () {
    // A style without a colour is painted black by the rail and the bar. That
    // was the unreadable navigation in dark mode.
    final theme = themeData(brightness: Brightness.dark);
    for (final style in [
      theme.navigationRailTheme.selectedLabelTextStyle,
      theme.navigationRailTheme.unselectedLabelTextStyle,
      theme.navigationBarTheme.labelTextStyle!.resolve({}),
      theme.appBarTheme.titleTextStyle,
    ]) {
      expect(style!.color, isNotNull);
      expect(style.fontFamily, theme.textTheme.bodyMedium!.fontFamily);
    }
  });

  test('a nutrient keeps its hue in every theme', () {
    double hue(Color c) => HSLColor.fromColor(c).hue;
    final light = ColorTheme.garden.scheme(Brightness.light);
    for (final v in variants) {
      final s = dataOf(v).colorScheme;
      for (final (a, b) in [
        (s.protein, light.protein),
        (s.carbs, light.carbs),
        (s.fat, light.fat),
        (s.fiber, light.fiber),
      ]) {
        expect((hue(a) - hue(b)).abs(), lessThan(12), reason: v.name);
      }
    }
  });

  test('unknown theme names fall back, known ones are stable', () {
    expect(ColorTheme.byName('sunset'), ColorTheme.garden);
    expect(ColorTheme.byName(null), ColorTheme.garden);
    expect(ColorTheme.values.map((t) => t.name), [
      'garden', 'lagoon', 'ocean', 'midnight', 'aurora', 'orchid', 'rose', //
      'ember', 'honey', 'forest', 'mint', 'mocha', 'graphite',
    ]);
  });

  test('artwork takes the ink, the green and the paper from the theme', () {
    final s = ColorTheme.rose.scheme(Brightness.dark);
    Color paint(Color c) =>
        ThemedArtwork(s).substitute(null, 'path', 'fill', c);
    expect(paint(AppPalette.dark.green), s.primary);
    expect(paint(AppPalette.dark.ink), s.onSurface);
    expect(paint(const Color(0xFF16241B)), s.surfaceContainerLow);
    expect(paint(AppPalette.dark.amber), AppPalette.dark.amber);
    expect(
      paint(AppPalette.dark.green.withValues(alpha: 0.5)).a,
      closeTo(0.5, 0.01),
    );
  });

  // --- Rendered ---------------------------------------------------------------

  Future<void> pumpLook(
    WidgetTester tester,
    Variant v, {
    required Size size,
    String location = '/settings',
    MockAuthRepository? auth,
    bool signedIn = true,
  }) async {
    final look = Appearance(
      mode: v.brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
      theme: v.theme,
      pureBlack: v.black,
    );
    await pumpApp(
      tester,
      auth: auth,
      surface: size,
      initialLocation: location,
      signedOut: !signedIn,
      preferences: UserPreferences.fromJson(look.toPreferences()),
      overrides: [
        appearanceProvider.overrideWith(
          () => AppearanceNotifier((look: look, pending: {})),
        ),
      ],
    );
  }

  Color painted(WidgetTester tester, Finder label) {
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: label, matching: find.byType(RichText)).first,
    );
    return paragraph.text.style!.color!;
  }

  for (final (name, size, bar) in [
    ('rail', const Size(1280, 900), NavigationRail),
    ('bottom bar', const Size(390, 844), NavigationBar),
  ]) {
    testWidgets('the $name paints readable labels in every theme', (
      tester,
    ) async {
      for (final v in variants) {
        await pumpLook(tester, v, size: size);
        final scheme = dataOf(v).colorScheme;
        for (final destination in destinations) {
          final label = find.descendant(
            of: find.byType(bar),
            matching: find.text(destination.label),
          );
          expect(
            contrast(painted(tester, label.first), scheme.surface),
            greaterThanOrEqualTo(4.5),
            reason: '${v.name}: ${destination.label}',
          );
        }
        await tester.pumpWidget(const SizedBox());
      }
    });
  }

  testWidgets('rendered text passes the contrast guideline', (tester) async {
    final auth = MockAuthRepository();
    when(() => auth.registrationStatus(any())).thenAnswer(
      (_) async => const RegistrationFlag(enabled: true, automatic: true),
    );
    for (final v in variants) {
      for (final (location, signedIn) in [
        ('/settings', true),
        ('/settings/appearance', true),
        ('/goals', true),
        ('/register', false),
      ]) {
        await pumpLook(
          tester,
          v,
          size: const Size(1280, 1600),
          location: location,
          auth: auth,
          signedIn: signedIn,
        );
        final result = await textContrastGuideline.evaluate(tester);
        expect(
          result.passed,
          isTrue,
          reason: '${v.name} $location: ${result.reason}',
        );
        await tester.pumpWidget(const SizedBox());
      }
    }
  });

  testWidgets('content is centred beside the rail and above the navigation', (
    tester,
  ) async {
    final garden = variants[1];
    for (final width in [1280.0, 1792.0, 2560.0]) {
      await pumpLook(tester, garden, size: Size(width, 1000));
      final rail = tester.getRect(find.byType(NavigationRail));
      final content = tester.getRect(find.byKey(TestKeys.settingsScreen));
      expect(content.width, AppShell.wideContentWidth);
      expect(content.center.dx, closeTo((rail.right + 1 + width) / 2, 1));
      final appBar = tester.getRect(find.byType(AppBar));
      expect((appBar.left, appBar.right), (content.left, content.right));
      await tester.pumpWidget(const SizedBox());

      await pumpLook(
        tester,
        garden,
        size: Size(width, 1000),
        location: '/goals',
      );
      final goals = tester.getRect(find.byType(AppBar));
      expect(goals.width, AppShell.narrowContentWidth);
      expect(goals.center.dx, closeTo(width / 2, 1));
      await tester.pumpWidget(const SizedBox());
    }
  });
}
