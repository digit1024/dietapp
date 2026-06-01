import 'package:dietapp_mobile/app.dart';
import 'package:dietapp_mobile/core/auth/auth_provider.dart';
import 'package:dietapp_mobile/core/auth/memory_auth_storage.dart';
import 'package:dietapp_mobile/core/config/test_keys.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> launchTestApp(
  WidgetTester tester, {
  required String baseUrl,
}) async {
  final storage = MemoryAuthStorage(baseUrl: baseUrl);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authStorageProvider.overrideWithValue(storage),
      ],
      child: const DietApp(),
    ),
  );
  await _settle(tester, maxSeconds: 15);
}

Future<void> _settle(WidgetTester tester, {int maxSeconds = 10}) async {
  try {
    await tester.pumpAndSettle(
      const Duration(milliseconds: 200),
      EnginePhase.sendSemanticsUpdate,
      Duration(seconds: maxSeconds),
    );
  } catch (_) {
    await tester.pump(const Duration(seconds: 1));
  }
}

Future<void> _tapNav(WidgetTester tester, Key key, String label) async {
  final byKey = find.byKey(key);
  if (byKey.evaluate().isNotEmpty) {
    await tester.tap(byKey);
  } else {
    await tester.tap(find.text(label));
  }
  await _settle(tester);
}

Future<void> goToToday(WidgetTester tester) async {
  await _tapNav(tester, TestKeys.navToday, 'Today');
}

Future<void> goToLog(WidgetTester tester) async {
  await _tapNav(tester, TestKeys.navLog, 'Log');
}

Future<void> goToWeek(WidgetTester tester) async {
  await _tapNav(tester, TestKeys.navWeek, 'Week');
}
