import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/features/onboarding/profile_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/profile_fakes.dart';

/// An account that has not finished setup cannot reach Settings, so logging out
/// and deleting the account must work from the screens that hold it. These run
/// against the real router.
void main() {
  late MockAuthRepository auth;
  late MemoryAuthStorage storage;

  setUp(() {
    auth = MockAuthRepository();
    when(() => auth.deleteAccount(any())).thenAnswer((_) async {});
    storage = MemoryAuthStorage(
      baseUrl: 'http://test.local',
      token: harnessToken,
    );
  });

  Future<void> pump(WidgetTester tester, {required bool offline}) async {
    useReducedMotion(tester);
    final profile = FakeProfileRepository(bundle: samplePendingBundle());
    if (offline) profile.fetchError = ApiException('Cannot reach the server');
    await pumpApp(
      tester,
      auth: auth,
      authStorage: storage,
      profile: profile,
      profileSeed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.pending,
      ),
      authState: const AuthState(
        baseUrl: 'http://test.local',
        token: harnessToken,
        username: 'alice',
        role: 'user',
      ),
      surface: const Size(360, 740),
    );
    expect(
      find.byKey(offline ? TestKeys.gateScreen : TestKeys.onboardingScreen),
      findsOneWidget,
    );
  }

  for (final offline in [false, true]) {
    final name = offline ? 'gate' : 'setup';

    testWidgets('$name: log out', (tester) async {
      await pump(tester, offline: offline);
      await tapFinder(tester, find.byKey(TestKeys.accountMenu));
      await tapFinder(tester, find.byKey(TestKeys.accountMenuLogout));
      await tapFinder(tester, find.widgetWithText(FilledButton, 'Log out'));
      expect(find.byKey(TestKeys.loginScreen), findsOneWidget);
      expect(await storage.getToken(), isNull);
    });

    testWidgets('$name: delete account', (tester) async {
      await pump(tester, offline: offline);
      await tapFinder(tester, find.byKey(TestKeys.accountMenu));
      await tapFinder(tester, find.byKey(TestKeys.accountMenuDelete));
      await tester.enterText(
        find.byKey(TestKeys.deleteAccountPassword),
        'alice-pass',
      );
      await tapFinder(tester, find.byKey(TestKeys.deleteAccountSubmit));
      verify(() => auth.deleteAccount('alice-pass')).called(1);
      expect(find.byKey(TestKeys.loginScreen), findsOneWidget);
      expect(await storage.getToken(), isNull);
      expect(tester.takeException(), isNull);
    });
  }
}
