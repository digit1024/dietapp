@Tags(['e2e'])
library;

import 'package:dietapp/core/api/api_client.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/data/repositories/food_repository.dart';
import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/features/scan/scan_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/app_harness.dart';
import '../integration_test/helpers/api_test_helper.dart';
import '../integration_test/helpers/test_app.dart';

/// Real-server scan-journey e2e (P3), keyboard entry only — NO camera.
///
/// The live mobile_scanner camera needs a physical device/emulator and is
/// exercised in `integration_test/` under P3b; faking it here would be
/// dishonest. What CAN be proven off-device is the ladder against the real
/// enriched `/foods/barcode` + `/foods/scan-miss` contract:
///
///   docker compose up -d db && (migrated, foods populated by
///   ../scripts/import_foods.py) then run the server and
///   `flutter test --tags e2e --run-skipped --dart-define=API_BASE_URL=…`
///
/// A barcode is taken from the live DB (an OFF row), so no value is invented.
void main() {
  final apiUrl = const String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://127.0.0.1:8000',
  );

  late ApiTestHelper api;
  late FoodRepository foods;

  setUpAll(() async {
    api = ApiTestHelper(apiUrl);
    await api.ensureHealthy();
    await api.login();
    foods = FoodRepository(ApiClient(buildDio(apiUrl, token: api.token)));
  });

  tearDown(() async {
    await api.cleanupTestMeals();
    await api.cleanupPrefixedMeals(ApiTestHelper.isoDate());
  });

  Future<void> pumpScan(WidgetTester tester) => pumpScreen(
    tester,
    // startWithKeyboard: the no-camera entry (identical to web).
    const ScanScreen(startWithKeyboard: true),
    foods: foods,
    selectedDate: DateTime.now(),
    surface: const Size(500, 1400),
  );

  testWidgets(
    'a real OFF barcode resolves to the review card and logs a meal',
    (tester) async {
      // Find an OFF product the server actually has (source='off' + a code).
      final probe = await _findOffBarcode(foods);
      if (probe == null) {
        // No OFF rows imported — there is no barcode to prove, so skip rather
        // than fake one (the food table may legitimately be empty).
        markTestSkipped('no Open Food Facts product on the server to scan');
        return;
      }
      final (code, name) = probe;

      await pumpScan(tester);
      await tester.enterText(find.byKey(TestKeys.scanCodeField), code);
      await tester.tap(find.byKey(TestKeys.scanSubmit));
      await settle(tester, maxSeconds: 15);

      // Ladder step 1: a hit opens the review card for the resolved product.
      expect(find.byKey(TestKeys.reviewScreen), findsOneWidget);
      expect(find.text(name), findsWidgets);

      // Invariant: the journey ends in a logged meal — since P6b the review
      // card saves through the v2 composite endpoint (ONE catalog line,
      // food_id + canonical grams; docs/STACK.md §4).
      await tester.tap(find.byKey(TestKeys.reviewSave));
      await settle(tester, maxSeconds: 15);
      final summary = await api.getSummary(ApiTestHelper.isoDate());
      final meals = ((summary['meals'] as List?) ?? [])
          .cast<Map<String, dynamic>>();
      final logged = meals.firstWhere(
        (m) => (m['name'] ?? m['meal_name']) == name,
        orElse: () => const <String, dynamic>{},
      );
      expect(logged['id'], isNotNull);
      final items = (logged['items'] as List?) ?? const [];
      expect(items, hasLength(1));
      expect(((items.first as Map)['unit']), 'g'); // canonical grams (B2)
    },
  );

  testWidgets('a well-formed unknown barcode lands on the manual-prefill '
      'screen (never a dead toast)', (tester) async {
    // 4001234500008 is a valid GTIN-13 shape but deliberately absent.
    const unknown = '4001234500008';
    await pumpScan(tester);
    await tester.enterText(find.byKey(TestKeys.scanCodeField), unknown);
    await tester.enterText(
      find.byKey(TestKeys.scanNameField),
      '${ApiTestHelper.mealPrefix}ScannedBar',
    );
    await tester.tap(find.byKey(TestKeys.scanSubmit));
    await settle(tester, maxSeconds: 15);

    expect(find.byKey(TestKeys.missPrefillScreen), findsOneWidget);
    expect(find.textContaining('not in our database'), findsOneWidget);
    // The typed name seeded the prefill (D2).
    expect(
      fieldValue(tester, TestKeys.manualName),
      '${ApiTestHelper.mealPrefix}ScannedBar',
    );

    await tester.enterText(find.byKey(TestKeys.manualCalories), '90');
    await tester.tap(find.byKey(TestKeys.manualSubmit));
    await settle(tester, maxSeconds: 15);

    final summary = await api.getSummary(ApiTestHelper.isoDate());
    final meals = ((summary['meals'] as List?) ?? [])
        .cast<Map<String, dynamic>>();
    final logged = meals.firstWhere(
      (m) =>
          (m['name'] ?? m['meal_name']) ==
          '${ApiTestHelper.mealPrefix}ScannedBar',
      orElse: () => const <String, dynamic>{},
    );
    expect(logged['id'], isNotNull);
    // P6b: the miss path saves ONE free-text v2 line (no catalog id).
    final items = (logged['items'] as List?) ?? const [];
    expect(items, hasLength(1));
    expect((items.first as Map)['food_id'], isNull);
  });

  testWidgets('scanning FROM the composer (pick mode) stages a primed line '
      'and saves a composite meal', (tester) async {
    final probe = await _findOffBarcode(foods);
    if (probe == null) {
      markTestSkipped('no Open Food Facts product on the server to scan');
      return;
    }
    final (code, name) = probe;
    final today = ApiTestHelper.isoDate();
    final before = await api.mealIdsOn(today);

    // The REAL router: /scan?pick=1 is route wiring, absent from the
    // standalone pump above.
    await launchTestApp(
      tester,
      baseUrl: apiUrl,
      token: api.token,
      username: api.loggedInUsername,
      surface: const Size(500, 1400),
    );
    await openComposer(tester);
    // P9 follow-up #5: waitForLoaded() here was VACUOUS — TestKeys.loading
    // belongs to the HOST screen, now offstage under the opaque composer
    // page, so it returned instantly without waiting or asserting. Wait on
    // the composer surface itself: the pinned search exists only once the
    // page is onstage and built.
    await waitFor(
      tester,
      find.byKey(TestKeys.composerSearch),
      reason: 'the composer page is onstage and interactive',
    );

    await tester.tap(find.byKey(TestKeys.composerScan));
    await settle(tester, maxSeconds: 15);
    await tester.enterText(find.byKey(TestKeys.scanCodeField), code);
    await tester.tap(find.byKey(TestKeys.scanSubmit));
    await settle(tester, maxSeconds: 15);

    // PICK mode: the screen pops the Food straight back into the composer —
    // no review card, one staged line at its default portion, the line
    // editor primed open.
    expect(find.byKey(TestKeys.reviewScreen), findsNothing);
    // F2: the pop→line staging is a route result round trip — poll for it.
    await waitFor(tester, find.text('1 item ·'), reason: 'the picked line');

    // P9: create mode hides name/notes behind the disclosure — reveal first.
    await reveal(tester, find.byKey(TestKeys.composerDetailsToggle));
    await tester.tap(find.byKey(TestKeys.composerDetailsToggle));
    await settle(tester);
    await tester.enterText(
      find.byKey(TestKeys.composerName),
      '${ApiTestHelper.mealPrefix}PickedScan',
    );
    await tester.tap(find.byKey(TestKeys.composerSave));
    // F2: poll for the caller snack instead of a blind settle.
    await waitFor(
      tester,
      find.byKey(TestKeys.loggedUndo),
      reason: 'the logged snack',
    );

    final summary = await api.getSummary(today);
    final meals = ((summary['meals'] as List?) ?? [])
        .cast<Map<String, dynamic>>();
    final logged = meals.firstWhere(
      (m) =>
          (m['name'] ?? m['meal_name']) ==
          '${ApiTestHelper.mealPrefix}PickedScan',
      orElse: () => const <String, dynamic>{},
    );
    final items = (logged['items'] as List?) ?? const [];
    expect(items, hasLength(1));
    expect((items.first as Map)['label'], name);

    final added = (await api.mealIdsOn(today)).difference(before);
    for (final id in added) {
      await api.deleteMeal(id);
    }
  });
}

/// Ask the server for one OFF product and return (barcode, display name).
/// Search items carry the same enriched shape as the detail body (STACK §4),
/// so no second request is needed.
Future<(String, String)?> _findOffBarcode(FoodRepository foods) async {
  for (final q in const ['coca cola', 'nutella', 'red bull', 'water']) {
    final result = await foods.search(q, limit: 20);
    for (final Food item in result.items) {
      final code = item.sourceId;
      if (item.source == 'off' && code != null && code.length >= 8) {
        return (code, item.description);
      }
    }
  }
  return null;
}
