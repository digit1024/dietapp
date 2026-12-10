import 'package:dietapp/app.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/auth_storage_base.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/data/repositories/admin_repository.dart';
import 'package:dietapp/data/repositories/auth_repository.dart';
import 'package:dietapp/data/repositories/food_repository.dart';
import 'package:dietapp/data/repositories/meal_repository.dart';
import 'package:dietapp/data/repositories/recipes_repository.dart';
import 'package:dietapp/data/repositories/settings_repository.dart';
import 'package:dietapp/data/repositories/tokens_repository.dart';
import 'package:dietapp/domain/models/goals.dart';
import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/domain/models/user_preferences.dart';
import 'package:dietapp/domain/models/user_settings.dart';
import 'package:dietapp/features/settings/settings_provider.dart';
import 'package:dietapp/features/today/today_provider.dart';
import 'package:dietapp/features/trends/trends_provider.dart';
import 'package:dietapp/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MockMealRepository extends Mock implements MealRepository {}

class MockFoodRepository extends Mock implements FoodRepository {}

class MockRecipesRepository extends Mock implements RecipesRepository {}

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSettingsRepository extends Mock implements SettingsRepository {}

/// Settings repository behaving as if the server already holds exactly these
/// values: fetch echoes them and save adopts the patch and echoes the merge —
/// close enough to the server's semantics for widget tests, and it keeps the
/// seeded goals stable across the notifier's startup sync.
class EchoSettingsRepository implements SettingsRepository {
  EchoSettingsRepository({Goals? goals, UserPreferences? preferences})
    : _goals = goals ?? const Goals(),
      _preferences = preferences ?? const UserPreferences();

  Goals _goals;
  UserPreferences _preferences;

  @override
  Future<UserSettings> fetch() async =>
      UserSettings(goals: _goals, preferences: _preferences);

  @override
  Future<UserSettings> save({
    Goals? goals,
    Map<String, dynamic>? preferences,
  }) async {
    if (goals != null) _goals = goals;
    if (preferences != null) {
      // Mirror the server's per-key merge: only the sent keys change.
      _preferences = UserPreferences.fromJson({
        ..._preferences.toJson(),
        ...preferences,
      });
    }
    return UserSettings(goals: _goals, preferences: _preferences);
  }
}

/// Placeholder for a route a test only navigates *to*, so the navigation can be
/// asserted by looking for this label.
class StubScreen extends StatelessWidget {
  const StubScreen(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) =>
      Scaffold(body: Center(child: Text(label)));
}

const _stubToday = 'stub:/today';
const _stubLogin = 'stub:/login';

/// The token the default harness session carries; the settings seed must use
/// the same one so `SettingsNotifier` accepts it.
const harnessToken = 'jwt-token';

/// Wraps [child] in a ProviderScope whose repositories are the given fakes.
///
/// Nothing here touches the network or the platform: `shared_preferences` is
/// mocked so a settings cache write cannot blow up a widget test, and the
/// settings repository defaults to an in-memory echo of the seeded values.
Widget wrapWithProviders(
  Widget child, {
  MealRepository? meals,
  FoodRepository? foods,
  RecipesRepository? recipes,
  AdminRepository? admin,
  AuthRepository? auth,
  SettingsRepository? settings,
  TokensRepository? tokens,
  AuthState? authState,
  AuthStorageBase? authStorage,
  Goals? goals,
  UserPreferences? preferences,
  DateTime? selectedDate,
  DateTime? weekEnd,
  String? sessionNotice,
}) {
  // A non-empty username AND role keep `currentUsernameProvider` and
  // `currentAccountProvider` off the network (both short-circuit when the
  // session already carries them).
  final session =
      authState ??
      const AuthState(
        baseUrl: 'http://test.local',
        token: harnessToken,
        username: 'admin',
        role: 'admin',
      );
  final seed = SettingsSeed(
    token: session.token,
    goals: goals ?? const Goals(),
    preferences: preferences ?? const UserPreferences(),
  );
  final overrides = [
    authStorageProvider.overrideWithValue(
      authStorage ??
          MemoryAuthStorage(baseUrl: session.baseUrl, token: session.token),
    ),
    authStateProvider.overrideWith(() => AuthNotifier(session)),
    if (sessionNotice != null)
      sessionNoticeProvider.overrideWith(() => SessionNotice(sessionNotice)),
    if (meals != null) mealRepositoryProvider.overrideWithValue(meals),
    if (foods != null) foodRepositoryProvider.overrideWithValue(foods),
    if (recipes != null) recipesRepositoryProvider.overrideWithValue(recipes),
    if (admin != null) adminRepositoryProvider.overrideWithValue(admin),
    if (tokens != null) tokensRepositoryProvider.overrideWithValue(tokens),
    if (auth != null) authRepositoryProvider.overrideWithValue(auth),
    settingsRepositoryProvider.overrideWithValue(
      settings ??
          EchoSettingsRepository(goals: goals, preferences: preferences),
    ),
    settingsProvider.overrideWith(() => SettingsNotifier(seed)),
    if (selectedDate != null)
      selectedDateProvider.overrideWith(() => SelectedDate(selectedDate)),
    if (weekEnd != null)
      weekEndDateProvider.overrideWith(() => WeekEndDate(weekEnd)),
  ];
  return ProviderScope(overrides: overrides, child: child);
}

/// Mounts a single screen behind a router with stubbed sibling routes.
Future<void> pumpScreen(
  WidgetTester tester,
  Widget screen, {
  MealRepository? meals,
  FoodRepository? foods,
  RecipesRepository? recipes,
  AdminRepository? admin,
  AuthRepository? auth,
  SettingsRepository? settings,
  TokensRepository? tokens,
  AuthState? authState,
  AuthStorageBase? authStorage,
  Goals? goals,
  UserPreferences? preferences,
  DateTime? selectedDate,
  DateTime? weekEnd,
  String? sessionNotice,
  Size surface = const Size(460, 1200),
  bool settle = true,
}) async {
  SharedPreferences.setMockInitialValues({});
  registerFallbacks();

  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(path: '/', builder: (_, _) => screen),
      GoRoute(path: '/today', builder: (_, _) => const StubScreen(_stubToday)),
      GoRoute(path: '/login', builder: (_, _) => const StubScreen(_stubLogin)),
      GoRoute(
        path: '/goals',
        builder: (_, _) => const StubScreen('stub:/goals'),
      ),
      GoRoute(
        path: '/recipes',
        builder: (_, _) => const StubScreen('stub:/recipes'),
      ),
      GoRoute(
        path: '/recipes/new',
        builder: (_, _) => const StubScreen('stub:/recipes/new'),
      ),
      GoRoute(
        path: '/recipes/:id',
        builder: (_, state) =>
            StubScreen('stub:/recipes/${state.pathParameters['id']}'),
      ),
      GoRoute(
        path: '/tokens',
        builder: (_, _) => const StubScreen('stub:/tokens'),
      ),
      GoRoute(
        path: '/admin',
        builder: (_, _) => const StubScreen('stub:/admin'),
      ),
      GoRoute(
        path: '/admin/recipes/new',
        builder: (_, _) => const StubScreen('stub:/admin/recipes/new'),
      ),
      GoRoute(
        path: '/admin/recipes/:id',
        builder: (_, state) =>
            StubScreen('stub:/admin/recipes/${state.pathParameters['id']}'),
      ),
    ],
  );

  setSurface(tester, surface);

  await tester.pumpWidget(
    wrapWithProviders(
      MaterialApp.router(
        theme: themeData(brightness: Brightness.light),
        routerConfig: router,
      ),
      meals: meals,
      foods: foods,
      recipes: recipes,
      admin: admin,
      auth: auth,
      settings: settings,
      tokens: tokens,
      authState: authState,
      authStorage: authStorage,
      goals: goals,
      preferences: preferences,
      selectedDate: selectedDate,
      weekEnd: weekEnd,
      sessionNotice: sessionNotice,
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    // For screens whose initial load is intentionally left pending (e.g. a
    // gated repository future) — `pumpAndSettle` would spin forever on the
    // indeterminate progress indicator.
    await tester.pump();
  }
}

/// Mounts the real [DietApp] — real router, real auth redirect — with faked
/// repositories. Used to prove the login flow lands on Today.
Future<void> pumpApp(
  WidgetTester tester, {
  MealRepository? meals,
  FoodRepository? foods,
  RecipesRepository? recipes,
  AdminRepository? admin,
  AuthRepository? auth,
  SettingsRepository? settings,
  AuthState? authState,
  AuthStorageBase? authStorage,
  Goals? goals,
  UserPreferences? preferences,
  DateTime? selectedDate,
  Size surface = const Size(460, 1200),
}) async {
  SharedPreferences.setMockInitialValues({});
  registerFallbacks();

  setSurface(tester, surface);

  await tester.pumpWidget(
    wrapWithProviders(
      const DietApp(),
      meals: meals,
      foods: foods,
      recipes: recipes,
      admin: admin,
      auth: auth,
      settings: settings,
      authState: authState,
      authStorage: authStorage,
      goals: goals,
      preferences: preferences,
      selectedDate: selectedDate,
    ),
  );
  await tester.pumpAndSettle();
}

/// Asserts the app ended up on the stubbed `/today` route.
void expectRoutedToToday(WidgetTester tester) =>
    expect(find.text(_stubToday), findsOneWidget);

/// Asserts the app ended up on the stubbed `/login` route.
void expectRoutedToLogin(WidgetTester tester) =>
    expect(find.text(_stubLogin), findsOneWidget);

/// Registers the fallback values mocktail needs for `any()` on our models.
/// Call it from `setUpAll` in any suite that stubs with matchers.
void registerFallbacks() {
  registerFallbackValue(_fallbackMeal);
}

/// Resizes the test window in logical pixels (the shell's rail breakpoint and
/// every responsive layout is driven by `MediaQuery.sizeOf`).
void setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

/// The current text of a keyed [TextField].
String fieldValue(WidgetTester tester, Key key) =>
    tester.widget<TextField>(find.byKey(key)).controller?.text ?? '';

/// Scrolls [finder] into view and taps it.
Future<void> tapFinder(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// Scrolls a keyed field into view and types into it.
Future<void> enterTextAt(WidgetTester tester, Key key, String text) async {
  final finder = find.byKey(key);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.enterText(finder, text);
  await tester.pumpAndSettle();
}

const _fallbackMeal = Meal(
  id: 0,
  date: '2026-12-09',
  time: '12:00',
  mealName: '',
  quantity: 1,
  unit: 'serving',
  calories: 0,
);
