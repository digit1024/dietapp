import 'package:dietapp/app.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Mounts the real app against [baseUrl] with an already-issued [token], the
/// way `bootstrapApp()` does after reading `shared_preferences`.
///
/// [surface] resizes the window for host runs (the default 800x600 test window
/// is shorter than a phone, which hides content in the lazy lists). Leave it
/// null on a device, where the real viewport is what should be tested.
Future<void> launchTestApp(
  WidgetTester tester, {
  required String baseUrl,
  required String token,
  String username = '',
  Size? surface,
}) async {
  final storage = MemoryAuthStorage(baseUrl: baseUrl, token: token);

  if (surface != null) {
    tester.view.physicalSize = surface;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authStorageProvider.overrideWithValue(storage),
        authStateProvider.overrideWith(
          () => AuthNotifier(
            AuthState(baseUrl: baseUrl, token: token, username: username),
          ),
        ),
      ],
      child: const DietApp(),
    ),
  );
  await settle(tester, maxSeconds: 15);
}

/// `pumpAndSettle` that degrades to a single pump when frames never stop.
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

/// Polls (advancing frames by pumping) until [finder] matches, failing only
/// after [maxSeconds] — the anti-flake replacement for "blind settle, then
/// assert" (F2): a slow response delays the assertion, it never races it.
Future<void> waitFor(
  WidgetTester tester,
  Finder finder, {
  int maxSeconds = 15,
  String? reason,
}) async {
  const step = Duration(milliseconds: 100);
  final limit = maxSeconds * 10;
  for (var i = 0; finder.evaluate().isEmpty; i++) {
    if (i >= limit) {
      fail(
        'Timed out after $maxSeconds waiting for $finder'
        '${reason == null ? '' : ' ($reason)'}',
      );
    }
    await tester.pump(step);
  }
  await settle(tester);
}

/// Scrolls the nearest list until [finder] is built, then brings it into view.
/// Needed because a ListView only builds what is on screen.
///
/// P9 follow-up #4: the results scrollable is picked as the LAST onstage
/// ListView, NOT `find.byType(Scrollable).first` — since P9 pins the composer
/// search field above the list, `.first` is the SearchBar's OWN internal text
/// scrollable (proven by the P9 probes), so the old selector scrolled the
/// wrong view the moment anything was lazily unbuilt. Every current call
/// target (Today's meal list, the composer's sections list) IS a ListView;
/// the fallback keeps non-ListView hosts working.
Future<void> reveal(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    final lists = find.byType(ListView);
    await tester.scrollUntilVisible(
      finder,
      200,
      maxScrolls: 20,
      scrollable: lists.evaluate().isNotEmpty
          ? lists.last
          : find.byType(Scrollable).last,
    );
  }
  await tester.ensureVisible(finder);
  await settle(tester);
}

Future<void> tapNav(WidgetTester tester, Key key, String label) async {
  final byKey = find.byKey(key);
  await tester.tap(byKey.evaluate().isNotEmpty ? byKey : find.text(label));
  await settle(tester);
}

Future<void> goToToday(WidgetTester tester) =>
    tapNav(tester, TestKeys.navToday, 'Today');

/// Navigate to a day through the P7b week strip: tap its cell when visible,
/// otherwise fling the strip one week at a time toward it. Assumes the strip
/// starts on TODAY's week (true right after `launch`).
Future<void> openDay(WidgetTester tester, DateTime day) async {
  String iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
  var weeksShifted = 0;
  for (var hops = 0; hops < 4; hops++) {
    final cell = find.byKey(TestKeys.weekDay(iso(day)));
    if (cell.evaluate().isNotEmpty) {
      await tester.tap(cell);
      await settle(tester);
      return;
    }
    final now = DateTime.now();
    final mondayNow = DateTime(
      now.year,
      now.month,
      now.day,
    ).subtract(Duration(days: now.weekday - 1));
    final shownMonday = mondayNow.add(Duration(days: weeksShifted * 7));
    final targetMonday = DateTime(
      day.year,
      day.month,
      day.day,
    ).subtract(Duration(days: day.weekday - 1));
    final goBack = targetMonday.isBefore(shownMonday);
    await tester.fling(
      find.byKey(TestKeys.weekStrip),
      Offset(goBack ? 300 : -300, 0),
      1200,
    );
    await settle(tester);
    weeksShifted += goBack ? -1 : 1;
  }
  fail('week strip never showed ${iso(day)}');
}

/// UI pass: the Log tab and the FAB are gone — the composer opens from
/// a day slot's "+" on Today (the ONE logging door). Waits for the day to
/// load, then taps the lunch slot's add button (slot cards always render,
/// empty day included). P9: the door is a FULL-SCREEN pushed page, so the
/// post-tap wait targets the composer surface — the host screen's keys go
/// offstage beneath it and cannot be polled from there.
Future<void> openComposer(WidgetTester tester) async {
  await waitForLoaded(tester);
  final add = find.byKey(TestKeys.groupAddSlot('lunch'));
  await reveal(tester, add);
  await tester.tap(add);
  await settle(tester);
  await waitFor(
    tester,
    find.byKey(TestKeys.composerSheet),
    reason: 'the full-screen composer page over Today',
  );
}

Future<void> goToWeek(WidgetTester tester) =>
    tapNav(tester, TestKeys.navWeek, 'Week');

/// Waits for the screen's loading spinner to go away. The calorie ring is a
/// [CircularProgressIndicator] too, so this keys off the loading state only.
Future<void> waitForLoaded(WidgetTester tester, {int attempts = 40}) async {
  for (var i = 0; i < attempts; i++) {
    if (find.byKey(TestKeys.loading).evaluate().isEmpty) {
      await settle(tester, maxSeconds: 5);
      return;
    }
    await tester.pump(const Duration(milliseconds: 500));
  }
  fail('The screen never finished loading');
}
