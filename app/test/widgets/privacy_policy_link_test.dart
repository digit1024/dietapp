import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/features/registration/registration_screen.dart';
import 'package:dietapp/features/settings/settings_screen.dart';
import 'package:dietapp/widgets/common.dart';
import 'package:dietapp/widgets/privacy_policy_link.dart';
import 'package:dietapp/domain/models/registration_flag.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../helpers/app_harness.dart';

void main() {
  late MockAuthRepository auth;

  setUp(() {
    auth = MockAuthRepository();
    when(() => auth.registrationStatus(any()))
        .thenAnswer((_) async => const RegistrationFlag(enabled: true));
  });

  Future<void> pump(WidgetTester tester, Widget screen, String url) =>
      pumpScreen(
        tester,
        screen,
        auth: auth,
        authState: const AuthState(
          baseUrl: 'http://test.local',
          token: 'jwt-token',
          username: 'alice',
          role: 'user',
        ),
        overrides: [privacyUrlProvider.overrideWithValue(url)],
      );

  for (final (name, screen) in [
    ('Settings', const SettingsScreen()),
    ('registration', const RegistrationScreen()),
  ]) {
    testWidgets('$name links the privacy policy when the build has one', (
      tester,
    ) async {
      await pump(tester, screen as Widget, 'https://example.com/privacy.html');
      expect(find.byKey(TestKeys.privacyPolicyLink), findsOneWidget);
    });

    testWidgets('$name hides the link when the build has none', (tester) async {
      await pump(tester, screen as Widget, '');
      expect(find.byKey(TestKeys.privacyPolicyLink), findsNothing);
    });
  }

  testWidgets('Settings → About carries the health note', (tester) async {
    await pump(tester, const SettingsScreen(), '');
    expect(find.byKey(TestKeys.settingsHealthNote), findsOneWidget);
    expect(find.text(healthDisclaimer), findsOneWidget);
    expect(healthDisclaimer, contains('not medical advice'));
  });
}
