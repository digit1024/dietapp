import 'package:dietapp/app.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/auth_storage_base.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/data/repositories/auth_repository.dart';
import 'package:dietapp/data/repositories/food_repository.dart';
import 'package:dietapp/data/repositories/goals_repository.dart';
import 'package:dietapp/data/repositories/meal_repository.dart';
import 'package:dietapp/domain/models/goals.dart';
import 'package:dietapp/domain/models/meal.dart';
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

class MockAuthRepository extends Mock implements AuthRepository {}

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

/// Wraps [child] in a ProviderScope whose repositories are the given fakes.
///
/// Nothing here touches the network or the platform: `shared_preferences` is
/// mocked so a goals save cannot blow up a widget test.
Widget wrapWithProviders(
  Widget child, {
  MealRepository? meals,
  FoodRepository? foods,
  AuthRepository? auth,
  AuthState? authState,
  AuthStorageBase? authStorage,
  Goals? goals,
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
        token: 'jwt-token',
        username: 'admin',
        role: 'admin',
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
    if (auth != null) authRepositoryProvider.overrideWithValue(auth),
    if (goals != null)
      goalsProvider.overrideWith(
        () => GoalsNotifier(goals, const GoalsRepository()),
      ),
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
  AuthRepository? auth,
  AuthState? authState,
  AuthStorageBase? authStorage,
  Goals? goals,
  DateTime? selectedDate,
  DateTime? weekEnd,
  String? sessionNotice,
  Size surface = const Size(460, 1200),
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
      auth: auth,
      authState: authState,
      authStorage: authStorage,
      goals: goals,
      selectedDate: selectedDate,
      weekEnd: weekEnd,
      sessionNotice: sessionNotice,
    ),
  );
  await tester.pumpAndSettle();
}

/// Mounts the real [DietApp] — real router, real auth redirect — with faked
/// repositories. Used to prove the login flow lands on Today.
Future<void> pumpApp(
  WidgetTester tester, {
  MealRepository? meals,
  FoodRepository? foods,
  AuthRepository? auth,
  AuthState? authState,
  AuthStorageBase? authStorage,
  Goals? goals,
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
      auth: auth,
      authState: authState,
      authStorage: authStorage,
      goals: goals,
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
