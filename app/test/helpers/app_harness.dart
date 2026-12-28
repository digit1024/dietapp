import 'package:dietapp/app.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/auth_storage_base.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/data/repositories/account_email_repository.dart';
import 'package:dietapp/data/repositories/admin_repository.dart';
import 'package:dietapp/data/repositories/auth_repository.dart';
import 'package:dietapp/data/repositories/food_repository.dart';
import 'package:dietapp/data/repositories/meal_repository.dart';
import 'package:dietapp/data/repositories/profile_repository.dart';
import 'package:dietapp/data/repositories/recipes_repository.dart';
import 'package:dietapp/data/repositories/settings_repository.dart';
import 'package:dietapp/data/repositories/tokens_repository.dart';
import 'package:dietapp/domain/models/goals.dart';
import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/domain/models/user_account.dart';
import 'package:dietapp/domain/models/user_preferences.dart';
import 'package:dietapp/domain/models/user_profile.dart';
import 'package:dietapp/domain/models/user_settings.dart';
import 'package:dietapp/features/onboarding/profile_provider.dart';
import 'package:dietapp/features/scan/scan_screen.dart';
import 'package:dietapp/features/settings/settings_provider.dart';
import 'package:dietapp/features/today/today_provider.dart';
import 'package:dietapp/features/trends/trends_provider.dart';
import 'package:dietapp/router.dart';
import 'package:dietapp/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'profile_fakes.dart';

class MockMealRepository extends Mock implements MealRepository {}

class MockFoodRepository extends Mock implements FoodRepository {}

class MockRecipesRepository extends Mock implements RecipesRepository {}

class MockAuthRepository extends Mock implements AuthRepository {}

/// Unless a test stubs more, a server that predates confirmed addresses.
class MockAccountEmailRepository extends Mock
    implements AccountEmailRepository {
  MockAccountEmailRepository() {
    when(account).thenAnswer((_) async => const UserAccount(username: 'admin'));
  }
}

class MockSettingsRepository extends Mock implements SettingsRepository {}

class MockProfileRepository extends Mock implements ProfileRepository {}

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
  AccountEmailRepository? accountEmail,
  SettingsRepository? settings,
  ProfileRepository? profile,
  TokensRepository? tokens,
  AuthState? authState,
  AuthStorageBase? authStorage,
  Goals? goals,
  UserPreferences? preferences,
  DateTime? selectedDate,
  DateTime? weekEnd,
  String? sessionNotice,
  ProfileSeed? profileSeed,
  String? initialLocation,
  List<Override> overrides = const [],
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
  // Existing suites assume the account is past onboarding; the gate tests pass
  // an explicit pending/unknown seed and a matching repository. When a fake
  // bundle is supplied without a seed, infer its status so a pending fixture
  // is not briefly treated as done.
  final profileRepository = profile ?? FakeProfileRepository();
  final inferredStatus = profileRepository is FakeProfileRepository
      ? (profileRepository.bundle.isCompleted
            ? ProfileGateStatus.done
            : ProfileGateStatus.pending)
      : ProfileGateStatus.done;
  final gateSeed =
      profileSeed ?? ProfileSeed(token: session.token, status: inferredStatus);
  final allOverrides = [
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
    accountEmailRepositoryProvider.overrideWithValue(
      accountEmail ?? MockAccountEmailRepository(),
    ),
    settingsRepositoryProvider.overrideWithValue(
      settings ??
          EchoSettingsRepository(goals: goals, preferences: preferences),
    ),
    settingsProvider.overrideWith(() => SettingsNotifier(seed)),
    profileRepositoryProvider.overrideWithValue(profileRepository),
    profileProvider.overrideWith(() => ProfileNotifier(gateSeed)),
    if (initialLocation != null)
      routerInitialLocationProvider.overrideWithValue(initialLocation),
    if (selectedDate != null)
      selectedDateProvider.overrideWith(() => SelectedDate(selectedDate)),
    if (weekEnd != null)
      weekEndDateProvider.overrideWith(() => WeekEndDate(weekEnd)),
    ...overrides,
  ];
  return ProviderScope(overrides: allOverrides, child: child);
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
  AccountEmailRepository? accountEmail,
  SettingsRepository? settings,
  ProfileRepository? profile,
  TokensRepository? tokens,
  AuthState? authState,
  AuthStorageBase? authStorage,
  Goals? goals,
  UserPreferences? preferences,
  DateTime? selectedDate,
  DateTime? weekEnd,
  String? sessionNotice,
  ProfileSeed? profileSeed,
  ProfileDraft? draft,
  Size surface = const Size(460, 1200),
  Brightness brightness = Brightness.light,
  bool settle = true,
  List<Override> overrides = const [],
  Map<String, Object> prefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  registerFallbacks();
  if (draft != null) {
    final token = authState?.token ?? profileSeed?.token ?? harnessToken;
    await const OnboardingDraftStore().save(token, draft);
  }

  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(path: '/', builder: (_, _) => screen),
      GoRoute(path: '/today', builder: (_, _) => const StubScreen(_stubToday)),
      GoRoute(path: '/login', builder: (_, _) => const StubScreen(_stubLogin)),
      // The public registration surfaces a screen under test may navigate to.
      // The pending stub keeps the query string so a test can assert the copy
      // source (`?source=register|login`) and the carried username.
      GoRoute(
        path: '/register',
        builder: (_, _) => const StubScreen('stub:/register'),
      ),
      GoRoute(
        path: '/registration/confirm',
        builder: (_, _) => const StubScreen('stub:/registration/confirm'),
      ),
      GoRoute(
        path: '/registration/pending',
        builder: (_, state) => StubScreen('stub:${state.uri}'),
      ),
      GoRoute(
        path: '/goals',
        builder: (_, _) => const StubScreen('stub:/goals'),
      ),
      GoRoute(
        path: '/settings',
        builder: (_, _) => const StubScreen('stub:/settings'),
      ),
      GoRoute(
        path: '/onboarding',
        builder: (_, _) => const StubScreen('stub:/onboarding'),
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
      // The scan journey routes (P3) a screen under test pushes to: the
      // stubs echo the passed payload so a test can assert what was handed
      // to the next screen, not only that navigation happened.
      GoRoute(path: '/scan', builder: (_, s) => StubScreen('stub:${s.uri}')),
      GoRoute(
        path: '/scan/review',
        builder: (_, state) => StubScreen(
          state.extra is Food
              ? 'stub:/scan/review/${(state.extra as Food).id}'
              : 'stub:/scan/review/-',
        ),
      ),
      GoRoute(
        path: '/scan/manual',
        builder: (_, state) => StubScreen(
          state.extra is ScanMissPayload
              ? 'stub:/scan/manual/${(state.extra as ScanMissPayload).code}'
                    '${(state.extra as ScanMissPayload).pick ? ':pick' : ''}'
              : 'stub:/scan/manual/-',
        ),
      ),
    ],
  );

  setSurface(tester, surface);

  await tester.pumpWidget(
    wrapWithProviders(
      MaterialApp.router(
        theme: themeData(brightness: brightness),
        routerConfig: router,
      ),
      meals: meals,
      foods: foods,
      recipes: recipes,
      admin: admin,
      auth: auth,
      accountEmail: accountEmail,
      settings: settings,
      profile: profile,
      tokens: tokens,
      authState: authState,
      authStorage: authStorage,
      goals: goals,
      preferences: preferences,
      selectedDate: selectedDate,
      weekEnd: weekEnd,
      sessionNotice: sessionNotice,
      profileSeed: profileSeed,
      overrides: overrides,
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
  AccountEmailRepository? accountEmail,
  SettingsRepository? settings,
  ProfileRepository? profile,
  AuthState? authState,
  AuthStorageBase? authStorage,
  Goals? goals,
  UserPreferences? preferences,
  DateTime? selectedDate,
  ProfileSeed? profileSeed,
  String? initialLocation,
  Size surface = const Size(460, 1200),
  bool settle = true,
  bool signedOut = false,
  List<Override> overrides = const [],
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
      accountEmail: accountEmail,
      settings: settings,
      profile: profile,
      authState: signedOut
          ? const AuthState(baseUrl: 'http://test.local')
          : authState,
      overrides: overrides,
      authStorage: authStorage,
      goals: goals,
      preferences: preferences,
      selectedDate: selectedDate,
      profileSeed: profileSeed,
      initialLocation: initialLocation,
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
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

/// Disables animations for the current test. The onboarding hero drifts and
/// spins continuously, so without reduced motion `pumpAndSettle` would never
/// see an idle frame tree. Only widgets that honour reduced motion change.
void useReducedMotion(WidgetTester tester) {
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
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
