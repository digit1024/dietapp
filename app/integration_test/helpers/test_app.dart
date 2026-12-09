import 'package:dietapp/app.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Mounts the real app against [baseUrl] with an already-issued [token], the
/// way `bootstrapApp()` does after reading `shared_preferences`.
Future<void> launchTestApp(
  WidgetTester tester, {
  required String baseUrl,
  required String token,
}) async {
  final storage = MemoryAuthStorage(baseUrl: baseUrl, token: token);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authStorageProvider.overrideWithValue(storage),
        authStateProvider.overrideWith(
          () => AuthNotifier(AuthState(baseUrl: baseUrl, token: token)),
        ),
      ],
      child: const DietApp(),
    ),
  );
  await settle(tester, maxSeconds: 15);
}

/// `pumpAndSettle` that degrades to a single pump when an animation never
/// settles (a network call still in flight, for instance).
Future<void> settle(WidgetTester tester, {int maxSeconds = 10}) async {
  try {
    await tester.pumpAndSettle(
      const Duration(milliseconds: 200),
      EnginePhase.sendSemanticsUpdate,
      Duration(seconds: maxSeconds),
    );
  } on Object {
    await tester.pump(const Duration(seconds: 1));
  }
}

Future<void> tapNav(WidgetTester tester, Key key, String label) async {
  final byKey = find.byKey(key);
  await tester.tap(byKey.evaluate().isNotEmpty ? byKey : find.text(label));
  await settle(tester);
}

Future<void> goToToday(WidgetTester tester) =>
    tapNav(tester, TestKeys.navToday, 'Today');

Future<void> goToLog(WidgetTester tester) =>
    tapNav(tester, TestKeys.navLog, 'Log');

Future<void> goToWeek(WidgetTester tester) =>
    tapNav(tester, TestKeys.navWeek, 'Week');
