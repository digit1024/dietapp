// Renders real screenshots of the main screens, with real fonts and made-up data.
//
//   flutter test tool/theme_shots.dart --dart-define=SHOTS=/tmp/theme-shots
//
// ignore_for_file: invalid_use_of_visible_for_testing_member
//
// Not part of the test suite: it writes files and asserts nothing about pixels.
// ONLY=<text> renders just the shots whose name contains it.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/core/theme/color_theme.dart';
import 'package:dietapp/core/utils/date_format.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/domain/models/goals.dart';
import 'package:dietapp/domain/models/recipe.dart';
import 'package:dietapp/domain/models/registration_flag.dart';
import 'package:dietapp/domain/models/user_account.dart';
import 'package:dietapp/domain/models/user_preferences.dart';
import 'package:dietapp/domain/models/weekly_summary.dart';
import 'package:dietapp/features/settings/appearance_provider.dart';
import 'package:dietapp/app.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/helpers/admin_fakes.dart';
import '../test/helpers/app_harness.dart';
import '../test/helpers/profile_fakes.dart';

const _out = String.fromEnvironment('SHOTS');
const _only = String.fromEnvironment('ONLY');

const _phone = Size(390, 844);
const _desktop = Size(1440, 900);

Future<void> _loadFonts() async {
  final flutter = Platform.environment['FLUTTER_ROOT']!;
  final fonts = '$flutter/bin/cache/artifacts/material_fonts';
  Future<ByteData> read(String name) async =>
      ByteData.sublistView(await File('$fonts/$name').readAsBytes());
  final roboto = FontLoader('Roboto');
  for (final weight in ['Regular', 'Medium', 'Bold', 'Black']) {
    roboto.addFont(read('Roboto-$weight.ttf'));
  }
  await roboto.load();
  await (FontLoader(
    'MaterialIcons',
  )..addFont(read('MaterialIcons-Regular.otf'))).load();
}

Map<String, dynamic> _meal(
  int id,
  String type,
  String time,
  String name,
  List<num> v,
) => {
  'id': id,
  'date': formatDate(DateTime.now()),
  'time': time,
  'meal_type': type,
  'meal_name': name,
  'quantity': 1,
  'unit': 'serving',
  'calories': v[0],
  'protein': v[1],
  'carbs': v[2],
  'fat': v[3],
};

DailySummary _day({required bool empty}) => DailySummary.fromJson({
  'date': formatDate(DateTime.now()),
  'meal_count': empty ? 0 : 3,
  'total_calories': empty ? 0 : 1284,
  'total_protein': empty ? 0 : 71,
  'total_carbs': empty ? 0 : 148,
  'total_fat': empty ? 0 : 72,
  'meals': empty
      ? <dynamic>[]
      : [
          _meal(1, 'breakfast', '08:10', 'Oatmeal with blueberries', [
            412, 14, 62, 11, //
          ]),
          _meal(2, 'lunch', '12:45', 'Chicken, rice and salad', [
            638, 48, 66, 19, //
          ]),
          _meal(3, 'snack', '16:20', 'Skyr and an apple', [234, 9, 20, 42]),
        ],
});

WeeklySummary _week() {
  final now = DateTime.now();
  const kcal = [1840, 2390, 1710, 0, 1960, 2050, 1284];
  return WeeklySummary.fromJson({
    'end_date': formatDate(now),
    'days': 7,
    'averages': {'calories': 1605, 'protein': 96, 'carbs': 171, 'fat': 58},
    'summaries': [
      for (var i = 0; i < 7; i++)
        {
          'date': formatDate(DateTime(now.year, now.month, now.day - 6 + i)),
          'meal_count': kcal[i] == 0 ? 0 : 3,
          'total_calories': kcal[i],
        },
    ],
  });
}

Recipe _recipe(int id, String name, List<double> v, {bool shared = false}) =>
    Recipe.fromJson({
      'id': id,
      'name': name,
      'owner_id': shared ? null : 1,
      'is_global': shared,
      'servings': 1,
      'per_serving': {
        'calories': v[0],
        'protein': v[1],
        'carbs': v[2],
        'fat': v[3],
      },
    });

typedef _Look = ({ColorTheme theme, String mode});

void main() {
  setUpAll(_loadFonts);

  Future<void> shoot(
    WidgetTester tester,
    String name, {
    required _Look look,
    required Size size,
    required String location,
    bool empty = false,
    bool signedIn = true,
    bool onboarding = false,
    Future<void> Function()? then,
  }) async {
    if (!name.contains(_only)) return;
    SharedPreferences.setMockInitialValues({});
    registerFallbacks();
    debugDisableShadows = false;
    // No camera here; the scanner is shown with its form.
    const scanner = 'dev.steenbakker.mobile_scanner/scanner';
    for (final channel in [
      '$scanner/method',
      '$scanner/event',
      '$scanner/deviceOrientation',
    ]) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MethodChannel(channel),
        (_) async => null,
      );
    }
    setSurface(tester, size);
    useReducedMotion(tester);

    final meals = MockMealRepository();
    when(() => meals.getDailySummary(any()))
        .thenAnswer((_) async => _day(empty: empty));
    when(
      () => meals.getWeeklySummary(
        endDate: any(named: 'endDate'),
        days: any(named: 'days'),
      ),
    ).thenAnswer((_) async => _week());
    final recipes = MockRecipesRepository();
    when(
      () => recipes.list(
        page: any(named: 'page'),
        limit: any(named: 'limit'),
        scope: any(named: 'scope'),
        q: any(named: 'q'),
      ),
    ).thenAnswer(
      (_) async => (
        total: 4,
        items: [
          _recipe(1, 'Oatmeal with blueberries', [412, 14, 62, 11]),
          _recipe(2, 'Chicken, rice and salad', [638, 48, 66, 19]),
          _recipe(3, 'Tomato soup', [210, 6, 28, 8], shared: true),
          _recipe(4, 'Rye bread with egg', [320, 17, 31, 14]),
        ],
      ),
    );
    final auth = MockAuthRepository();
    when(() => auth.registrationStatus(any())).thenAnswer(
      (_) async => const RegistrationFlag(
        enabled: true,
        automatic: true,
        emailVerification: true,
        passwordReset: true,
      ),
    );
    final email = MockAccountEmailRepository();
    when(email.account).thenAnswer(
      (_) async => const UserAccount(
        username: 'anna',
        email: 'anna@example.com',
        emailVerified: true,
      ),
    );
    final appearance = Appearance(
      mode: look.mode == 'light' ? ThemeMode.light : ThemeMode.dark,
      theme: look.theme,
      pureBlack: look.mode == 'amoled',
    );
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: wrapWithProviders(
          const DietApp(),
          meals: meals,
          recipes: recipes,
          auth: auth,
          accountEmail: email,
          admin: FakeAdminRepository(
            users: [
              adminUser(),
              adminUser(id: 2, username: 'bob', status: 'pending'),
            ],
          ),
          profile: FakeProfileRepository(
            bundle: onboarding ? samplePendingBundle() : sampleDoneBundle(),
          ),
          authState: signedIn
              ? const AuthState(
                  baseUrl: 'https://diet.example.com',
                  token: harnessToken,
                  username: 'anna',
                  role: 'admin',
                )
              : const AuthState(baseUrl: 'https://diet.example.com'),
          goals: const Goals(
            calorieGoal: 1910,
            proteinGoal: 120,
            carbsGoal: 210,
            fatGoal: 64,
          ),
          preferences: UserPreferences.fromJson(appearance.toPreferences()),
          initialLocation: location,
          overrides: [
            appearanceProvider.overrideWith(
              () => AppearanceNotifier((look: appearance, pending: {})),
            ),
          ],
        ),
      ),
    );
    // The scanner waits for a camera that never comes; its spinner never settles.
    if (location == '/scan') {
      await tester.pump(const Duration(seconds: 1));
    } else {
      await tester.pumpAndSettle();
    }
    if (then != null) {
      await then();
      await tester.pumpAndSettle();
    }
    // Illustrations are decoded outside the fake clock.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() async {
      final image =
          await (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$_out/$name.png')
        ..createSync(recursive: true)
        ..writeAsBytesSync(png!.buffer.asUint8List());
    });
    await tester.pumpWidget(const SizedBox());
    debugDisableShadows = true;
  }

  String id(_Look look) => '${look.theme.name}-${look.mode}';

  final looks = <_Look>[
    for (final theme in [
      ColorTheme.garden,
      ColorTheme.ocean,
      ColorTheme.ember,
      ColorTheme.graphite,
    ])
      for (final mode in ['light', 'dark', 'amoled'])
        (theme: theme, mode: mode),
  ];

  for (final look in looks) {
    for (final (label, size) in [('phone', _phone), ('desktop', _desktop)]) {
      testWidgets('${id(look)} $label', (tester) async {
        Future<void> page(
          String name,
          String location, {
          bool empty = false,
          bool signedIn = true,
        }) => shoot(
          tester,
          '${id(look)}-$name-$label',
          look: look,
          size: size,
          location: location,
          empty: empty,
          signedIn: signedIn,
        );
        await page('today', '/today');
        await page('today-empty', '/today', empty: true);
        await page('meals', '/recipes');
        await page('week', '/week');
        await page('settings', '/settings');
        await page('appearance', '/settings/appearance');
        await page('login', '/login', signedIn: false);
      });
    }
  }

  // The other screens: one dark theme that is not green, and three widths.
  const rose = (theme: ColorTheme.rose, mode: 'dark');
  for (final look in const [
    rose,
    (theme: ColorTheme.garden, mode: 'dark'),
    (theme: ColorTheme.honey, mode: 'light'),
  ]) {
    for (final (label, size) in [('phone', _phone), ('desktop', _desktop)]) {
      testWidgets('other screens ${id(look)} $label', (tester) async {
        Future<void> page(
          String name,
          String location, {
          bool signedIn = true,
          bool onboarding = false,
          Future<void> Function()? then,
        }) => shoot(
          tester,
          'x-$name-${id(look)}-$label',
          look: look,
          size: size,
          location: location,
          signedIn: signedIn,
          onboarding: onboarding,
          then: then,
        );
        await page('register', '/register', signedIn: false);
        await page('pending', '/registration/pending', signedIn: false);
        await page('consent', '/health-consent');
        await page('onboarding', '/onboarding', onboarding: true);
        await page(
          'onboarding-goal',
          '/onboarding',
          onboarding: true,
          then: () async {
            await tester.tap(find.byKey(TestKeys.onboardingNext));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Lose weight').last);
          },
        );
        await page(
          'scan',
          '/scan',
          then: () => tester.tap(find.byKey(TestKeys.scanOpenKeyboard)),
        );
        await page('goals', '/goals');
        await page('admin', '/admin');
      });
    }
  }
  for (final width in [1280.0, 1792.0, 2560.0]) {
    testWidgets('widths $width', (tester) async {
      const look = (theme: ColorTheme.garden, mode: 'dark');
      for (final (name, location) in [
        ('today', '/today'),
        ('settings', '/settings'),
        ('goals', '/goals'),
        ('admin', '/admin'),
      ]) {
        await shoot(
          tester,
          'w${width.round()}-$name-${id(look)}',
          look: look,
          size: Size(width, 1000),
          location: location,
        );
      }
    });
  }
}
