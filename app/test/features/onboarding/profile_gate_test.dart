import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/domain/models/user_profile.dart';
import 'package:dietapp/domain/models/weekly_summary.dart';
import 'package:dietapp/features/onboarding/profile_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/profile_fakes.dart';

void main() {
  late MockMealRepository meals;

  setUp(() {
    meals = MockMealRepository();
    when(() => meals.getDailySummary(any()))
        .thenAnswer((_) async => DailySummary.fromJson({'date': '2026-12-09'}));
    when(
      () => meals.getWeeklySummary(
        endDate: any(named: 'endDate'),
        days: any(named: 'days'),
      ),
    ).thenAnswer(
      (_) async => WeeklySummary.fromJson({
        'end_date': '2026-12-09',
        'days': 7,
        'summaries': <Map<String, dynamic>>[],
        'averages': <String, dynamic>{},
      }),
    );
  });

  testWidgets('a completed account lands on Today', (tester) async {
    await pumpApp(
      tester,
      meals: meals,
      profile: FakeProfileRepository(),
      profileSeed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.done,
      ),
    );

    expect(find.byKey(TestKeys.todayScreen), findsOneWidget);
    expect(find.byKey(TestKeys.gateScreen), findsNothing);
    expect(find.byKey(TestKeys.onboardingScreen), findsNothing);
  });

  testWidgets('a pending account is sent to onboarding', (tester) async {
    useReducedMotion(tester);
    await pumpApp(
      tester,
      meals: meals,
      profile: FakeProfileRepository(bundle: samplePendingBundle()),
      profileSeed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.pending,
      ),
    );

    expect(find.byKey(TestKeys.onboardingScreen), findsOneWidget);
    expect(find.byKey(TestKeys.todayScreen), findsNothing);
  });

  testWidgets('a server that marks onboarding optional does not gate', (
    tester,
  ) async {
    final optional = ProfileBundle.fromJson({
      'onboarding': {
        'completed_at': null,
        'version': 0,
        'required': false,
        'setup': 'pending',
      },
    });
    await pumpApp(
      tester,
      meals: meals,
      profile: FakeProfileRepository(bundle: optional),
      profileSeed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.pending,
      ),
    );

    expect(find.byKey(TestKeys.todayScreen), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingScreen), findsNothing);
    expect(find.byKey(TestKeys.gateScreen), findsNothing);
  });

  testWidgets('unknown shows the gate splash, never Today', (tester) async {
    final profile = FakeProfileRepository()..fetchNeverCompletes = true;
    await pumpApp(
      tester,
      meals: meals,
      profile: profile,
      profileSeed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.unknown,
      ),
      settle: false,
    );
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byKey(TestKeys.gateScreen), findsOneWidget);
    expect(find.byKey(TestKeys.gateSplash), findsOneWidget);
    expect(find.byKey(TestKeys.todayScreen), findsNothing);
  });

  testWidgets('an unreachable check with no cache is unavailable + retry', (
    tester,
  ) async {
    final profile = FakeProfileRepository()
      ..fetchError = ApiException('Cannot reach the server (network or URL)');
    await pumpApp(
      tester,
      meals: meals,
      profile: profile,
      profileSeed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.unknown,
      ),
    );

    expect(find.byKey(TestKeys.gateScreen), findsOneWidget);
    expect(find.byKey(TestKeys.gateError), findsOneWidget);
    expect(find.byKey(TestKeys.gateRetry), findsOneWidget);
    expect(find.textContaining('Connection needed'), findsOneWidget);

    // Retry re-fetches; a now-healthy server releases the gate.
    profile
      ..fetchError = null
      ..bundle = sampleDoneBundle();
    await tapFinder(tester, find.byKey(TestKeys.gateRetry));

    expect(find.byKey(TestKeys.todayScreen), findsOneWidget);
  });

  testWidgets('a cached done survives an offline check', (tester) async {
    final profile = FakeProfileRepository()
      ..fetchError = ApiException('Cannot reach the server (network or URL)');
    await pumpApp(
      tester,
      meals: meals,
      profile: profile,
      profileSeed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.done,
      ),
    );

    // Never punishes an offline start with a wizard that cannot save.
    expect(find.byKey(TestKeys.todayScreen), findsOneWidget);
    expect(find.byKey(TestKeys.gateScreen), findsNothing);
  });

  testWidgets('cached pending + offline shows the connection-needed gate', (
    tester,
  ) async {
    final profile = FakeProfileRepository()
      ..fetchError = ApiException('Cannot reach the server (network or URL)');
    await pumpApp(
      tester,
      meals: meals,
      profile: profile,
      profileSeed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.pending,
      ),
    );

    expect(find.byKey(TestKeys.gateScreen), findsOneWidget);
    expect(find.byKey(TestKeys.gateError), findsOneWidget);
    expect(find.textContaining('Connection needed'), findsOneWidget);
    expect(find.byKey(TestKeys.gateRetry), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingScreen), findsNothing);
  });

  testWidgets('a GET without onboarding is unavailable, not Today', (
    tester,
  ) async {
    await pumpApp(
      tester,
      meals: meals,
      profile: FakeProfileRepository(bundle: samplePreviewBundle()),
      profileSeed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.unknown,
      ),
    );

    expect(find.byKey(TestKeys.gateScreen), findsOneWidget);
    expect(find.textContaining('did not report'), findsOneWidget);
    expect(find.byKey(TestKeys.todayScreen), findsNothing);
  });

  testWidgets('a deep link is preserved through the gate detour', (
    tester,
  ) async {
    useReducedMotion(tester);
    await pumpApp(
      tester,
      meals: meals,
      profile: FakeProfileRepository(bundle: samplePendingBundle()),
      profileSeed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.pending,
      ),
      initialLocation: '/week',
    );

    expect(find.byKey(TestKeys.onboardingScreen), findsOneWidget);
    final context = tester.element(find.byKey(TestKeys.onboardingScreen));
    final uri = GoRouter.of(context).routeInformationProvider.value.uri;
    expect(uri.path, '/onboarding');
    expect(uri.queryParameters['from'], '/week');
  });

  testWidgets('a done gate redirects to the saved from path', (tester) async {
    await pumpApp(
      tester,
      meals: meals,
      profile: FakeProfileRepository(),
      profileSeed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.done,
      ),
      initialLocation: '/gate?from=%2Fweek',
    );

    expect(find.byKey(TestKeys.weekScreen), findsOneWidget);
    expect(find.byKey(TestKeys.gateScreen), findsNothing);
  });

  testWidgets('a not-logged-in deep link still goes to login', (tester) async {
    await pumpApp(
      tester,
      meals: meals,
      profile: FakeProfileRepository(bundle: samplePendingBundle()),
      profileSeed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.pending,
      ),
      authState: const AuthState(baseUrl: 'http://test.local'),
    );

    expect(find.byKey(TestKeys.loginScreen), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingScreen), findsNothing);
  });
}
