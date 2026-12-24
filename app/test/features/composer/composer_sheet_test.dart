import 'dart:async';
import 'dart:convert';

import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/data/repositories/meal_repository.dart';
import 'package:dietapp/domain/models/weekly_summary.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/domain/models/food_history.dart';
import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/domain/models/recipe.dart';
import 'package:dietapp/domain/models/recipe_macros.dart';
import 'package:dietapp/features/composer/composer_common.dart';
import 'package:dietapp/features/composer/composer_controller.dart';
import 'package:dietapp/features/composer/composer_draft.dart';
import 'package:dietapp/features/composer/composer_motion.dart';
import 'package:dietapp/features/composer/composer_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/recipes_fakes.dart';

Food _food({int id = 7}) => Food.fromJson({
  'id': id,
  'description': 'Fruit musli',
  'calories': 360.0,
  'protein': 9.0,
  'carbs': 66.0,
  'fat': 6.0,
  'brands': 'Kofita',
  'quantity_raw': '900 g',
  'quantity_g': 900.0,
});

FoodSearchPage _pageWithHistory() => FoodSearchPage.fromJson({
  'items': [
    {
      'id': 7,
      'description': 'Fruit musli',
      'calories': 360.0,
      'protein': 9.0,
      'carbs': 66.0,
      'fat': 6.0,
      'brands': 'Kofita',
      'quantity_raw': '900 g',
      'quantity_g': 900.0,
    },
  ],
  'total': 1,
  'history': {
    'recent_items': [
      {
        'label': 'Oats',
        'unit': 'g',
        'grams': 80,
        'uses': 4,
        'food_id': 10,
        'snapshot': {'calories': 380.0, 'protein': 13.0},
      },
    ],
  },
}, history: true);

/// A host screen with the ONE button every real entry point has.
/// A meal repository with a GATE on createMealV2 and read counters, so a test
/// can hold the POST mid-flight and still watch the diary refetch that the
/// controller must fire regardless (B4).
class _GatedMeals implements MealRepository {
  Completer<Meal>? createGate;
  int dailyReads = 0;
  DailySummary Function(String date)? summary;

  @override
  Future<DailySummary> getDailySummary(String date) async {
    dailyReads++;
    return (summary ?? ((d) => DailySummary.fromJson({'date': d})))(date);
  }

  @override
  Future<WeeklySummary> getWeeklySummary({
    required String endDate,
    int days = 7,
  }) async => WeeklySummary.fromJson({'end_date': endDate, 'days': days});

  @override
  Future<Meal> getMeal(int id) async => _meal(id);

  @override
  Future<Meal> createMealV2(Map<String, dynamic> body) {
    if (createGate != null) return createGate!.future;
    return Future.value(_meal(5));
  }

  @override
  Future<Meal> patchMeal(int id, Map<String, dynamic> body) async => _meal(id);

  @override
  Future<Meal> relogMeal(int id, {String? date}) async => _meal(id);

  @override
  Future<void> deleteMeal(int id) async {}

  Meal _meal(int id) =>
      Meal.fromJson({'id': id, 'date': '2026-12-19', 'name': 'Lunch'});
}

class _Host extends StatelessWidget {
  const _Host({
    this.args = const ComposerOpenArgs(
      mode: ComposerMode.create,
      date: '2026-12-19',
    ),
  });

  final ComposerOpenArgs args;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: FilledButton(
        key: const Key('open_composer'),
        onPressed: () => openComposerSheet(context, args: args),
        child: const Text('open'),
      ),
    ),
  );
}

void main() {
  late MockMealRepository meals;
  late MockFoodRepository foods;
  late FakeRecipesRepository recipes;

  setUpAll(() {
    registerFallbacks();
    registerFallbackValue(<String, dynamic>{});
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    meals = MockMealRepository();
    foods = MockFoodRepository();
    recipes = FakeRecipesRepository();
    when(() => meals.deleteMeal(any())).thenAnswer((_) async {});
    when(() => meals.createMealV2(any())).thenAnswer(
      (_) async => Meal.fromJson({
        'id': 5,
        'date': '2026-12-19',
        'time': '13:42',
        'name': 'Lunch',
        'items': [
          {
            'id': 1,
            'position': 1,
            'label': 'Fruit musli',
            'grams': 120,
            'unit': 'g',
            'food_id': 7,
            'macro_snapshot': {'calories': 360},
            'macros': {'calories': 432},
          },
          {
            'id': 2,
            'position': 2,
            'label': 'Beer',
            'grams': 250,
            'unit': 'ml',
            'macro_snapshot': {'calories': 43},
            'macros': {'calories': 108},
          },
        ],
        'totals': {'calories': 540, 'protein': 10, 'carbs': 60, 'fat': 7},
      }),
    );
    when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
        .thenAnswer((_) async => _pageWithHistory());
    // P6c: the query-free recall endpoint — the chips come from HERE on open
    when(() => foods.fetchHistory()).thenAnswer(
      (_) async => FoodHistory(recentItems: _pageWithHistory().recentItems),
    );
  });

  Future<void> openSheet(
    WidgetTester tester, {
    ComposerOpenArgs? args,
    Size surface = const Size(460, 1200),
    Map<String, Object> prefs = const {},
  }) async {
    await pumpScreen(
      tester,
      _Host(
        args:
            args ??
            const ComposerOpenArgs(
              mode: ComposerMode.create,
              date: '2026-12-19',
            ),
      ),
      meals: meals,
      foods: foods,
      recipes: recipes,
      surface: surface,
      prefs: prefs,
    );
    await tapFinder(tester, find.byKey(const Key('open_composer')));
    await tester.pumpAndSettle();
  }

  /// Stage one catalog line through the real UI path (search → tap → add).
  Future<void> addMusliLine(WidgetTester tester, {String grams = '120'}) async {
    await enterTextAt(tester, TestKeys.composerSearch, 'musli');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tapFinder(tester, find.byKey(TestKeys.composerFoodResult(0)));
    await enterTextAt(tester, TestKeys.composerExpansionGrams('food-7'), grams);
    await tapFinder(
      tester,
      find.byKey(TestKeys.composerExpansionAdd('food-7')),
    );
    await tester.pumpAndSettle();
  }

  group('surface shape', () {
    testWidgets('phones get a FULL-SCREEN composer page — every pixel is '
        'working area (P9)', (tester) async {
      await openSheet(tester);
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
      // P9: the ~92% bottom sheet is GONE — keyboard + chrome left ~0 px of
      // list inside it. A pushed fullscreenDialog route owns the surface.
      expect(find.byType(BottomSheet), findsNothing);
      expect(
        tester.getRect(find.byKey(TestKeys.composerSheet)),
        const Rect.fromLTRB(0, 0, 460, 1200),
      );
    });

    testWidgets('web-wide opens a centered dialog instead', (tester) async {
      await openSheet(tester, surface: const Size(1280, 900));
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
    });

    testWidgets('the empty surface leads with the PINNED search and the '
        'recent chips — no hint row (P9)', (tester) async {
      await openSheet(tester);
      // The old "Add items — search, scan, or start with your recent." row
      // is deleted: the pinned search, the header scan X and the chips are
      // the doors, and a text row was a result row on short surfaces.
      expect(
        find.text('Add items — search, scan, or start with your recent.'),
        findsNothing,
      );
      expect(find.byKey(TestKeys.composerSearch), findsOneWidget);
      expect(find.byKey(TestKeys.composerScan), findsOneWidget);
      // the session cache feeds chips WITHOUT a new round trip — prime it via
      // a first search, close, reopen.
      await enterTextAt(tester, TestKeys.composerSearch, 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute(); // rung 1: keyboard down
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute(); // no items → silent exit
      await tester.pumpAndSettle();
      await tapFinder(tester, find.byKey(const Key('open_composer')));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerRecentRow(0)), findsOneWidget);
      expect(find.text('×4 · last 80 g'), findsOneWidget); // the badge
    });
  });

  group('P9: keyboard-height budget (the visible-results regression)', () {
    // The bug: inside a keyboard-squeezed surface the single ListView stacked
    // ~370 dp of chrome (drag row, title, day, chips, name, notes, hint)
    // above the results, so a real query painted NOTHING the owner could see.
    // These assertions are RECT-BASED on purpose: `ensureVisible`/`tapFinder`
    // scroll a widget into view and happily "pass" one that starts
    // off-screen — that is exactly why the old suite never caught this.
    testWidgets('a 400x560 surface shows the pinned search + 3 full result '
        'rows, hides name/notes, and drops the zero-line totals bar', (
      tester,
    ) async {
      when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
          .thenAnswer(
            (_) async => FoodSearchPage(
              total: 4,
              items: [
                for (final id in const [7, 8, 9, 11]) _food(id: id),
              ],
            ),
          );
      // 560 dp ≈ what the owner's 92% sheet measured WITH the keyboard up.
      await openSheet(tester, surface: const Size(400, 560));

      // (3) the optional fields do not exist until the disclosure is tapped
      // (…and once revealed they are LIST children, not pinned chrome)…
      expect(find.byKey(TestKeys.composerName), findsNothing);
      expect(find.byKey(const Key('composer_notes')), findsNothing);
      // (4) …and the totals bar is absent at zero lines.
      expect(find.byKey(TestKeys.composerTotalsBar), findsNothing);

      await tester.enterText(find.byKey(TestKeys.composerSearch), 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();

      // (2) the search field is visible WITHOUT scrolling.
      final search = tester.getRect(find.byKey(TestKeys.composerSearch));
      expect(search.top, greaterThanOrEqualTo(0));
      expect(search.bottom, lessThanOrEqualTo(560));

      // (1) at least three result rows FULLY inside the visible rect.
      var fullyVisible = 0;
      for (var i = 0; i < 4; i++) {
        final rect = tester.getRect(find.byKey(TestKeys.composerFoodResult(i)));
        if (rect.top >= 0 && rect.bottom <= 560) fullyVisible++;
      }
      expect(fullyVisible, greaterThanOrEqualTo(3));

      // the disclosure reveals BOTH fields (values live in the controllers,
      // so hiding/revealing never loses them).
      await tapFinder(tester, find.byKey(TestKeys.composerDetailsToggle));
      expect(find.byKey(TestKeys.composerName), findsOneWidget);
      expect(find.byKey(const Key('composer_notes')), findsOneWidget);
      await tapFinder(tester, find.byKey(TestKeys.composerDetailsToggle));
      expect(find.byKey(TestKeys.composerName), findsNothing);
      expect(find.byKey(const Key('composer_notes')), findsNothing);

      // (4 cont.) the bar APPEARS with the first line.
      await tapFinder(tester, find.byKey(TestKeys.composerFoodResult(0)));
      await tapFinder(
        tester,
        find.byKey(TestKeys.composerExpansionAdd('food-7')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerTotalsBar), findsOneWidget);
    });

    testWidgets('THE reported condition: 412x915 phone + a 300 dp soft '
        'keyboard still shows >=3 full result rows above the inset', (
      tester,
    ) async {
      // The 400x560 case above simulates the squeezed HEIGHT; this one
      // squeezes through the REAL mechanism — `viewInsets.bottom` driving
      // `resizeToAvoidBottomInset` — which is what the owner actually hit
      // (their old ~92% sheet measured ~340 dp with the keyboard up and
      // rendered ~2 — in practice 0 usable — result rows). The old layout
      // failed THIS test; it is the permanent guard.
      when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
          .thenAnswer(
            (_) async => FoodSearchPage(
              total: 4,
              items: [
                for (final id in const [7, 8, 9, 11]) _food(id: id),
              ],
            ),
          );
      await openSheet(tester, surface: const Size(412, 915));
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets); // no leak into other tests
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(TestKeys.composerSearch), 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();

      const aboveKeyboard = 915.0 - 300.0;
      // the pinned search stays fully above the keyboard, unscrolled
      final search = tester.getRect(find.byKey(TestKeys.composerSearch));
      expect(search.top, greaterThanOrEqualTo(0));
      expect(search.bottom, lessThanOrEqualTo(aboveKeyboard));
      // >=3 result rows FULLY visible above the keyboard
      var full = 0;
      for (var i = 0; i < 4; i++) {
        final r = tester.getRect(find.byKey(TestKeys.composerFoodResult(i)));
        if (r.top >= 0 && r.bottom <= aboveKeyboard) full++;
      }
      expect(full, greaterThanOrEqualTo(3), reason: 'measured: 4 fit here');
    });

    testWidgets('SMALL-WINDOW OVERFLOW PROBE: 400x420 + a 200 dp keyboard '
        'with the disclosure EXPANDED and results loaded must not '
        'RenderFlex-overflow', (tester) async {
      // The pinned chrome (header X-row + merged chip + disclosure +
      // search, plus ~124 dp when expanded) is NON-scrollable by design.
      // This deliberately tiny usable band (220 dp) probes whether it
      // DEGRADES or BREAKS. Reviewer follow-up #3: if this fails, the fix
      // is a layout decision (make the header block shrink/scroll), not a
      // test edit.
      when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
          .thenAnswer(
            (_) async => FoodSearchPage(
              total: 4,
              items: [
                for (final id in const [7, 8, 9, 11]) _food(id: id),
              ],
            ),
          );
      await openSheet(tester, surface: const Size(400, 420));
      tester.view.viewInsets = const FakeViewPadding(bottom: 200);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();

      await enterTextAt(tester, TestKeys.composerSearch, 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();

      // Expand the name/notes disclosure — the ~124 dp worst case. The tap
      // itself lands while the block is still collapsed (the toggle sits
      // well inside the band); the overflow, if any, paints on the frames
      // after it, which takeException collects.
      await tester.tap(find.byKey(TestKeys.composerDetailsToggle));
      await tester.pumpAndSettle();

      expect(
        tester.takeException(),
        isNull,
        reason: 'a 220 dp usable band must degrade, never RenderFlex-overflow',
      );

      // FOLLOW-UP assertions for the move: the fields revealed INSIDE the
      // list, and the PINNED chrome did not budge — the search keeps its
      // place above the keyboard.
      expect(
        find.ancestor(
          of: find.byKey(TestKeys.composerName),
          matching: find.byType(ListView),
        ),
        findsOneWidget,
        reason: 'the revealed fields are LIST children now',
      );
      expect(
        find.ancestor(
          of: find.byKey(TestKeys.composerSearch),
          matching: find.byType(ListView),
        ),
        findsNothing,
        reason: 'the search field stays PINNED',
      );
      expect(
        tester.getRect(find.byKey(TestKeys.composerSearch)).bottom,
        lessThanOrEqualTo(220),
        reason: 'reveal must never push the search under the keyboard',
      );
    });

    testWidgets('SMALL-WINDOW OVERFLOW PROBE (template mode): embedded '
        'ComposerHost at 400x420 + a 200 dp keyboard, name/servings/'
        'description ALWAYS visible in the list — no RenderFlex overflow', (
      tester,
    ) async {
      await pumpScreen(
        // The real My-Meal editor shape (template_composer_screen.dart).
        tester,
        Scaffold(
          appBar: AppBar(),
          body: const ComposerHost(
            args: ComposerOpenArgs(mode: ComposerMode.templateCreate),
          ),
        ),
        meals: meals,
        foods: foods,
        recipes: recipes,
        surface: const Size(400, 420),
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 200);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();

      // Template mode keeps the trio ALWAYS visible (no disclosure) — but the
      // fields moved too: they are the lead of the scroll area, while title
      // row + search stay pinned and ComposerHost still shows no close X.
      // The NAME (first child) builds immediately; the servings/description
      // row follows it INSIDE the list — reachable by a small scroll, which
      // is exactly the proof that they are no longer pinned chrome.
      expect(find.byKey(TestKeys.composerName), findsOneWidget);
      await tester.drag(find.byType(ListView), const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerServings), findsOneWidget);
      expect(find.byKey(TestKeys.composerDescription), findsOneWidget);
      expect(
        find.ancestor(
          of: find.byKey(TestKeys.composerServings),
          matching: find.byType(ListView),
        ),
        findsOneWidget,
        reason: 'the template trio are LIST children now',
      );
      expect(
        find.ancestor(
          of: find.byKey(TestKeys.composerSearch),
          matching: find.byType(ListView),
        ),
        findsNothing,
        reason: 'the search field stays PINNED',
      );
      expect(find.byKey(TestKeys.composerClose), findsNothing);
      expect(
        tester.takeException(),
        isNull,
        reason:
            'a 164 dp body (420 − 200 inset − 56 AppBar) must degrade, '
            'never RenderFlex-overflow',
      );
    });

    testWidgets('revealed fields scroll away and BACK with their values '
        '(controllers outlive the tree); the PINNED search never moves', (
      tester,
    ) async {
      when(
        () => foods.searchWithHistory(any(), limit: any(named: 'limit')),
      ).thenAnswer(
        (_) async => FoodSearchPage(
          total: 8,
          items: [
            for (final id in const [7, 8, 9, 11, 12, 13, 14, 15]) _food(id: id),
          ],
        ),
      );
      await openSheet(tester, surface: const Size(400, 560));
      await enterTextAt(tester, TestKeys.composerSearch, 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tapFinder(tester, find.byKey(TestKeys.composerDetailsToggle));
      await enterTextAt(tester, TestKeys.composerName, 'Sunday reset');

      // Scroll the fields well past the cache area: the EditableText ELEMENT
      // dies (the ListView is lazy even for its children list), the
      // TextEditingController lives in the view state.
      await tester.drag(find.byType(ListView), const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(
        find.byKey(TestKeys.composerName),
        findsNothing,
        reason: 'the field genuinely left the built tree',
      );
      // The PINNED stack did not move with it — the scroll drove the LIST.
      final search = tester.getRect(find.byKey(TestKeys.composerSearch));
      expect(search.top, greaterThanOrEqualTo(0));
      expect(search.bottom, lessThanOrEqualTo(560));
      expect(find.byKey(TestKeys.composerDetailsToggle), findsOneWidget);
      // The reveal choice latched in the STATE, not the field: still open.
      expect(find.text('Hide name & notes'), findsOneWidget);

      // Scroll back: the rebuilt field carries the value (controller →
      // EditableText), and `_syncHeader` keeps it re-seeded from state.
      await tester.drag(find.byType(ListView), const Offset(0, 600));
      await tester.pumpAndSettle();
      expect(fieldValue(tester, TestKeys.composerName), 'Sunday reset');
    });

    testWidgets('a MID-SCROLL reveal animates the list back to the top so '
        'the newly revealed fields are actually onstage', (tester) async {
      when(
        () => foods.searchWithHistory(any(), limit: any(named: 'limit')),
      ).thenAnswer(
        (_) async => FoodSearchPage(
          total: 8,
          items: [
            for (final id in const [7, 8, 9, 11, 12, 13, 14, 15]) _food(id: id),
          ],
        ),
      );
      await openSheet(tester, surface: const Size(400, 560));
      await enterTextAt(tester, TestKeys.composerSearch, 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, -240));
      await tester.pumpAndSettle();
      // .first = the ListView's OWN Scrollable (it precedes its children in
      // depth-first order); a revealed TextField nests its own Scrollable
      // INSIDE the list, so the unscoped finder would go "Too many elements".
      final position = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(ListView),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      expect(
        position.pixels,
        greaterThan(100),
        reason: 'scrolled down BEFORE revealing',
      );

      await tapFinder(tester, find.byKey(TestKeys.composerDetailsToggle));
      await tester.pumpAndSettle(); // the expandOpen scroll-to-top finishes
      expect(
        position.pixels,
        0.0,
        reason: 'the reveal walked the list back to its top',
      );
      expect(find.byKey(TestKeys.composerName), findsOneWidget);
      expect(
        tester.getRect(find.byKey(TestKeys.composerName)).top,
        greaterThan(0),
        reason: 'the revealed field is actually ONSTAGE',
      );
      // And the PINNED search survived the whole dance.
      expect(
        tester.getRect(find.byKey(TestKeys.composerSearch)).bottom,
        lessThanOrEqualTo(560),
      );
    });

    testWidgets('reduced motion: the mid-scroll reveal JUMPS to the top '
        '(zero-length expandOpen — the motion-table rule, not a new token)', (
      tester,
    ) async {
      useReducedMotion(tester);
      when(
        () => foods.searchWithHistory(any(), limit: any(named: 'limit')),
      ).thenAnswer(
        (_) async => FoodSearchPage(
          total: 8,
          items: [
            for (final id in const [7, 8, 9, 11, 12, 13, 14, 15]) _food(id: id),
          ],
        ),
      );
      await openSheet(tester, surface: const Size(400, 560));
      await enterTextAt(tester, TestKeys.composerSearch, 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, -240));
      await tester.pumpAndSettle();
      // .first for the same reason as the motioned twin above: a revealed
      // field's own Scrollable lives INSIDE this ListView.
      final position = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(ListView),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      expect(position.pixels, greaterThan(100));

      await tapFinder(tester, find.byKey(TestKeys.composerDetailsToggle));
      // ONE frame: no 250 ms animation to wait out — reduced motion makes
      // animateTo a jump.
      await tester.pump();
      expect(position.pixels, 0.0);
      expect(find.byKey(TestKeys.composerName), findsOneWidget);
    });
  });

  group('P9 follow-up: edit mode is NEVER stranded', () {
    testWidgets('removing the LAST item keeps the bar — disabled save + '
        'explaining hint; closing writes nothing', (tester) async {
      final meal = Meal.fromJson({
        'id': 41,
        'date': '2026-12-19',
        'time': '13:42',
        'name': 'Lunch',
        'items': [
          {
            'id': 1,
            'position': 1,
            'label': 'Fruit musli',
            'grams': 120,
            'unit': 'g',
            'food_id': 7,
            'macro_snapshot': {'calories': 360},
            'macros': {'calories': 432},
          },
        ],
        'totals': {'calories': 432},
      });
      await openSheet(
        tester,
        args: ComposerOpenArgs(
          mode: ComposerMode.editMeal,
          date: '2026-12-19',
          meal: meal,
        ),
      );
      expect(find.byKey(TestKeys.composerTotalsBar), findsOneWidget);

      await tapFinder(tester, find.byKey(TestKeys.composerLineRemove('l1')));
      await tester.pumpAndSettle();

      // The signal STAYS (pre-P9 parity): bar present, save present but
      // disabled, and the hint explains WHY instead of silently vanishing.
      expect(
        find.byKey(TestKeys.composerTotalsBar),
        findsOneWidget,
        reason: 'edit mode keeps the bar at zero lines',
      );
      expect(find.byKey(TestKeys.composerEmptyHint), findsOneWidget);
      expect(find.text('Add at least one item to save'), findsOneWidget);
      expect(
        find.byKey(TestKeys.composerMacros),
        findsNothing,
        reason: '"P 0 · C 0 · F 0" is noise; the hint takes its row',
      );
      final save = tester.widget<FilledButton>(
        find.byKey(TestKeys.composerSave),
      );
      expect(save.onPressed, isNull);

      // Undo restores the line AND the normal bar (hint gone, save live).
      await tapFinder(tester, find.text('Undo'));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerEmptyHint), findsNothing);
      expect(find.byKey(TestKeys.composerMacros), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(TestKeys.composerSave))
            .onPressed,
        isNotNull,
      );

      // Leave the removal in place and CLOSE (the X skips the rungs): an
      // edit-mode exit is a DISCARD — no PATCH is fired, and no delete
      // affordance exists (pending owner decision).
      await tapFinder(tester, find.byKey(TestKeys.composerLineRemove('l1')));
      await tester.pumpAndSettle();
      await tapFinder(tester, find.byKey(TestKeys.composerClose));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerSheet), findsNothing);
      verifyNever(() => meals.patchMeal(any(), any()));
      verifyNever(() => meals.deleteMeal(any()));
    });

    testWidgets('templateEdit: removing the last ingredient keeps the bar — '
        'disabled save + explaining hint, and a zero-ingredient save stays '
        'impossible', (tester) async {
      final template = Recipe(
        id: 8,
        name: 'Bowl',
        servings: 1,
        ingredients: const [
          RecipeIngredient(
            foodId: 7,
            foodDescription: 'Fruit musli',
            grams: 100,
            per100g: RecipeMacros(calories: 360),
          ),
        ],
      );
      await pumpScreen(
        // The REAL My-Meal editor shape (template_composer_screen.dart): the
        // embedded ComposerHost behind a back-chevron AppBar — NO close X of
        // its own, which is exactly why a vanished bar strands the edit.
        tester,
        Scaffold(
          appBar: AppBar(),
          body: ComposerHost(
            args: ComposerOpenArgs(
              mode: ComposerMode.templateEdit,
              template: template,
            ),
          ),
        ),
        meals: meals,
        foods: foods,
        recipes: recipes,
      );
      expect(find.text('Edit My Meal'), findsOneWidget);
      expect(find.byKey(TestKeys.composerTotalsBar), findsOneWidget);
      expect(find.byKey(TestKeys.composerEmptyHint), findsNothing);

      await tapFinder(tester, find.byKey(TestKeys.composerLineRemove('l1')));
      await tester.pumpAndSettle();

      // THE RULE: editing an existing STORED thing never loses its decision
      // surface — the bar, the explaining hint and the save button all stay.
      expect(
        find.byKey(TestKeys.composerTotalsBar),
        findsOneWidget,
        reason: 'templateEdit keeps the bar at zero ingredients',
      );
      expect(find.byKey(TestKeys.composerEmptyHint), findsOneWidget);
      expect(find.text('Add at least one item to save'), findsOneWidget);
      expect(find.byKey(TestKeys.composerMacros), findsNothing);
      final save = tester.widget<FilledButton>(
        find.byKey(TestKeys.composerSave),
      );
      expect(
        save.onPressed,
        isNull,
        reason:
            'zero ingredients is NOT a saveable state — the button '
            'stays visible but disabled (no delete-template affordance is '
            'added: pending owner decision)',
      );

      // Drain the "Removed …" snack, then PROVE the impossibility: tapping
      // the dead button writes nothing, and nothing deletes the template.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(TestKeys.composerSave));
      await tester.pumpAndSettle();
      expect(recipes.updatedId, isNull);
      expect(recipes.deleteCalls, 0);
      expect(find.textContaining('Remove meal'), findsNothing);
    });

    testWidgets('templateCreate at zero lines shows NO bar — creating an '
        'empty template stays bar-less (the rule is EDIT-only)', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        Scaffold(
          appBar: AppBar(),
          body: const ComposerHost(
            args: ComposerOpenArgs(mode: ComposerMode.templateCreate),
          ),
        ),
        meals: meals,
        foods: foods,
        recipes: recipes,
      );
      expect(find.text('New My Meal'), findsOneWidget);
      expect(
        find.byKey(TestKeys.composerTotalsBar),
        findsNothing,
        reason:
            'nothing staged, nothing to save — the ~85 dp belong to '
            'the list (intended behaviour, pinned, NOT covered by the '
            'edit-surface rule)',
      );
      expect(
        find.byKey(TestKeys.composerSave, skipOffstage: false),
        findsNothing,
      );
    });
  });

  group('gesture rules', () {
    testWidgets('P6c: the endpoint (not a prior query) paints the chips', (
      tester,
    ) async {
      await openSheet(tester);
      expect(find.byKey(TestKeys.composerRecentRow(0)), findsOneWidget);
      verify(() => foods.fetchHistory()).called(1);
    });

    testWidgets('recent short-tap adds at the last grams with the undo snack', (
      tester,
    ) async {
      await openSheet(tester);
      final cache = ProviderScope.containerOf(
        // skipOffstage: the full-screen composer page OFFSTAGES the host
        // route beneath it (opaque pushed route) — the element lives on,
        // default finders just hide it.
        tester.element(
          find.byKey(const Key('open_composer'), skipOffstage: false),
        ),
      );
      cache
          .read(composerRecentsCacheProvider.notifier)
          .remember(_pageWithHistory(), 'admin');
      await tester.pumpAndSettle();

      await tapFinder(tester, find.byKey(TestKeys.composerRecentRow(0)));
      expect(find.text('1 item ·'), findsOneWidget);
      expect(find.textContaining('Added Oats'), findsOneWidget);
      expect(find.text('80 g · 304 kcal'), findsOneWidget); // last amount used

      await tapFinder(tester, find.text('Undo'));
      await tester.pumpAndSettle();
      // P9: zero lines now — the totals bar (and its save button) is gone,
      // the hint row is deleted, and the space belongs to the list.
      expect(find.byKey(TestKeys.composerTotalsBar), findsNothing);
    });

    testWidgets('P7c: the line VISIBLE ✕ removes it with undo (no hidden '
        'swipe required)', (tester) async {
      await openSheet(tester);
      final cache = ProviderScope.containerOf(
        // skipOffstage: the full-screen page offstages the host (see the
        // recent short-tap test).
        tester.element(
          find.byKey(const Key('open_composer'), skipOffstage: false),
        ),
      );
      cache
          .read(composerRecentsCacheProvider.notifier)
          .remember(_pageWithHistory(), 'admin');
      await tester.pumpAndSettle();
      await tapFinder(tester, find.byKey(TestKeys.composerRecentRow(0)));
      expect(find.text('1 item ·'), findsOneWidget);

      await tapFinder(tester, find.byKey(TestKeys.composerLineRemove('l1')));
      await tester.pump();
      expect(find.textContaining('Removed Oats'), findsOneWidget);
      // P9: zero lines now — the totals bar (and its save button) is gone,
      // the hint row is deleted, and the space belongs to the list.
      expect(find.byKey(TestKeys.composerTotalsBar), findsNothing);

      await tapFinder(tester, find.text('Undo'));
      await tester.pumpAndSettle();
      expect(find.text('1 item ·'), findsOneWidget);
    });

    testWidgets('the accordion: opening one food closes the other', (
      tester,
    ) async {
      await openSheet(tester);
      await enterTextAt(tester, TestKeys.composerSearch, 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tapFinder(tester, find.byKey(TestKeys.composerFoodResult(0)));
      expect(
        find.byKey(TestKeys.composerExpansionGrams('food-7')),
        findsOneWidget,
      );
      // tapping the SAME TILE again collapses (a11y: the tile is the button;
      // the card center would land on the open editor)
      await tapFinder(
        tester,
        find
            .descendant(
              of: find.byKey(TestKeys.composerFoodResult(0)),
              matching: find.byType(ListTile),
            )
            .first,
      );
      expect(
        find.byKey(TestKeys.composerExpansionGrams('food-7')),
        findsNothing,
      );
    });

    testWidgets('add keeps the expansion OPEN; second (+) = SECOND line', (
      tester,
    ) async {
      await openSheet(tester);
      await addMusliLine(tester);
      expect(
        find.byKey(TestKeys.composerExpansionGrams('food-7')),
        findsOneWidget,
      ); // stayed open
      await tapFinder(
        tester,
        find.byKey(TestKeys.composerExpansionAdd('food-7')),
      );
      await tester.pumpAndSettle();
      expect(find.text('2 items ·'), findsOneWidget); // never merged
    });

    testWidgets('item row tap edits grams INLINE; commit updates the totals', (
      tester,
    ) async {
      await openSheet(tester);
      await addMusliLine(tester, grams: '100');
      await tapFinder(tester, find.byKey(TestKeys.composerLine('l1')));
      await enterTextAt(
        tester,
        TestKeys.composerExpansionGrams('line-l1'),
        '200',
      );
      await tapFinder(
        tester,
        find.byKey(TestKeys.composerExpansionAdd('line-l1')),
      );
      await tester.pumpAndSettle();
      expect(find.text('720 kcal'), findsOneWidget); // 360 × 200/100 rolled in
    });

    testWidgets('swipe-delete snackbar UNDO restores the line', (tester) async {
      await openSheet(tester);
      await addMusliLine(tester);
      await tester.drag(
        find.byKey(TestKeys.composerLine('l1')),
        const Offset(-400, 0),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Removed Fruit musli'), findsOneWidget);
      await tapFinder(tester, find.text('Undo'));
      await tester.pumpAndSettle();
      expect(find.text('1 item ·'), findsOneWidget);
    });

    testWidgets('live totals bar reads P/C/F and the count', (tester) async {
      await openSheet(tester);
      await addMusliLine(tester, grams: '100');
      expect(find.byKey(TestKeys.composerTotalsBar), findsOneWidget);
      expect(find.byKey(TestKeys.composerCount), findsOneWidget);
      expect(find.text('360 kcal'), findsOneWidget);
      expect(find.text('P 9 · C 66 · F 6'), findsOneWidget);
    });
  });

  group('back ladder', () {
    testWidgets('keyboard → collapse → DRAFT KEPT, in order, one press each', (
      tester,
    ) async {
      await openSheet(tester);
      // focus a field: rung 1 dismisses the KEYBOARD (unfocus), sheet stays.
      // P9: name/notes hide behind the disclosure in create mode — reveal,
      // then focus the name.
      await tapFinder(tester, find.byKey(TestKeys.composerDetailsToggle));
      await tapFinder(tester, find.byKey(TestKeys.composerName));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
      final nameEditable = find.descendant(
        of: find.byKey(TestKeys.composerName),
        matching: find.byType(EditableText),
      );
      expect(
        tester.widget<EditableText>(nameEditable).focusNode.hasFocus,
        isFalse,
      );

      // open an expansion with typed grams: rung 2 collapses it, keeping the
      // draft value under its key (rung 3 for line rows commits instead).
      await enterTextAt(tester, TestKeys.composerSearch, 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tapFinder(tester, find.byKey(TestKeys.composerFoodResult(0)));
      await enterTextAt(
        tester,
        TestKeys.composerExpansionGrams('food-7'),
        '140',
      );
      await tester.binding
          .handlePopRoute(); // keyboard down first (field held focus)
      await tester.pumpAndSettle();
      expect(
        find.byKey(TestKeys.composerExpansionGrams('food-7')),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute(); // rung 2: collapse
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
      expect(
        find.byKey(TestKeys.composerExpansionGrams('food-7')),
        findsNothing,
      );

      // re-expanding restores the unsaved grams (accordion rule) — the
      // commit-on-collapse rung only applies to LINE rows.
      await tapFinder(tester, find.byKey(TestKeys.composerFoodResult(0)));
      expect(
        fieldValue(tester, TestKeys.composerExpansionGrams('food-7')),
        '140',
      );
      // add the line, then rung 3: unsaved items → keep the device-local draft.
      await tapFinder(
        tester,
        find.byKey(TestKeys.composerExpansionAdd('food-7')),
      );
      await tester.pumpAndSettle();
      // the expansion STAYS open after add — the ladder walks: keyboard →
      // collapse → draft.
      await tester.binding.handlePopRoute(); // rung 1: keyboard
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
      await tester.binding.handlePopRoute(); // rung 2: collapse the expansion
      await tester.pumpAndSettle();
      expect(
        find.byKey(TestKeys.composerExpansionGrams('food-7')),
        findsNothing,
      );
      await tester.binding.handlePopRoute(); // rung 3: keep the draft + pop
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerSheet), findsNothing);
      expect(find.text('Draft kept — reopen'), findsOneWidget);
      final raw = (await SharedPreferences.getInstance()).getString(
        ComposerDraftStore.keyFor('admin', '2026-12-19', ''),
      );
      expect(raw, isNotNull, reason: 'the draft lives on the device');
      expect(jsonDecode(raw!)['lines'], hasLength(1));

      // rung 4: with nothing staged the exit is SILENT (no dialog walls).
      await tapFinder(tester, find.byKey(const Key('open_composer')));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.draftBanner), findsOneWidget);
      expect(find.textContaining('Draft from'), findsOneWidget);
      // The FIRST "Draft kept" snack lives on the root messenger; fake-async
      // pumpAndSettle does not expire plain timers — drain the clock.
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.text('Draft kept — reopen'), findsNothing);
      await tapFinder(tester, find.byKey(TestKeys.draftDiscard));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.draftBanner), findsNothing);
      await tester.binding.handlePopRoute(); // the tapped button held focus
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute(); // nothing staged → silent exit
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerSheet), findsNothing);
      expect(find.text('Draft kept — reopen'), findsNothing);
    });

    testWidgets('the close affordance also keeps the draft', (tester) async {
      await openSheet(tester);
      await addMusliLine(tester);
      await tapFinder(tester, find.byKey(TestKeys.composerClose));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerSheet), findsNothing);
      expect(find.text('Draft kept — reopen'), findsOneWidget);
    });

    testWidgets('a saved sheet closes and NOTHING is kept as draft', (
      tester,
    ) async {
      await openSheet(tester);
      await addMusliLine(tester);
      await tester.ensureVisible(find.byKey(TestKeys.composerSave));
      await tester.pump();
      await tester.tap(find.byKey(TestKeys.composerSave));
      await tester.pump(); // the POST resolves
      // dismiss waits 250 ms (motion table)
      await tester.pump(const Duration(milliseconds: 240));
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 30));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerSheet), findsNothing);
      expect(
        (await SharedPreferences.getInstance()).getString(
          ComposerDraftStore.keyFor('admin', '2026-12-19', ''),
        ),
        isNull,
      );
    });
  });

  group('save-result snackbars', () {
    testWidgets('Meal logged · Undo · Save as My Meal', (tester) async {
      await openSheet(tester);
      await addMusliLine(tester);
      await tapFinder(tester, find.byKey(TestKeys.composerSave));
      await tester.pumpAndSettle();

      expect(find.text('Meal logged'), findsOneWidget);
      expect(find.byKey(TestKeys.loggedUndo), findsOneWidget);
      expect(find.byKey(TestKeys.loggedSaveAsTemplate), findsOneWidget);

      await tapFinder(tester, find.byKey(TestKeys.loggedSaveAsTemplate));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.templateNameSheet), findsOneWidget);
      expect(fieldValue(tester, TestKeys.templateNameField), 'Lunch');
      await tapFinder(tester, find.byKey(TestKeys.templateNameSubmit));
      await tester.pumpAndSettle();
      expect(recipes.created, isNotNull);
      expect(recipes.created!.name, 'Lunch');
      expect(recipes.created!.ingredients.single.foodId, 7);
    });

    testWidgets('the undo button deletes the just-logged meal', (tester) async {
      await openSheet(tester);
      await addMusliLine(tester);
      await tapFinder(tester, find.byKey(TestKeys.composerSave));
      await tester.pumpAndSettle();
      await tapFinder(tester, find.byKey(TestKeys.loggedUndo));
      await tester.pumpAndSettle();
      verify(() => meals.deleteMeal(5)).called(1);
    });

    testWidgets('a meal with free-text lines gets the drop-hint', (
      tester,
    ) async {
      await openSheet(tester);
      await addMusliLine(tester);
      await tapFinder(tester, find.byKey(TestKeys.composerManualAdd));
      await enterTextAt(tester, TestKeys.manualLineLabel, 'Beer');
      await enterTextAt(tester, TestKeys.manualLineCalories, '43');
      await tapFinder(tester, find.byKey(TestKeys.manualLineAdd));
      await tester.pumpAndSettle();
      await tapFinder(tester, find.byKey(TestKeys.composerSave));
      await tester.pumpAndSettle();
      await tapFinder(tester, find.byKey(TestKeys.loggedSaveAsTemplate));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.templateHint), findsOneWidget);
      expect(
        find.text(
          'Templates save catalog items; free-text lines are not saved.',
        ),
        findsOneWidget,
      );
      await tapFinder(tester, find.byKey(TestKeys.templateNameSubmit));
      await tester.pumpAndSettle();
      // catalog lines ONLY reach the template
      expect(recipes.created!.ingredients.map((e) => e.foodId), [7]);
    });
  });

  group('reduced motion', () {
    testWidgets('the whole motion table collapses to zero', (tester) async {
      useReducedMotion(tester);
      late ComposerMotionScale scale;
      await pumpScreen(
        tester,
        Builder(
          builder: (context) {
            scale = ComposerMotion.of(context);
            return const SizedBox();
          },
        ),
      );
      expect(scale.reduced, isTrue);
      expect(scale.dismissAfterSave, Duration.zero);
      expect(scale.totalsRoll, Duration.zero);
      expect(scale.plusPulse, Duration.zero);
      expect(scale.expandOpen, Duration.zero);
      expect(scale.plusPulseScale, 1.0);
    });

    testWidgets('save dismisses instantly and the chips still appear', (
      tester,
    ) async {
      useReducedMotion(tester);
      await openSheet(tester);
      await addMusliLine(tester);
      await tapFinder(tester, find.byKey(TestKeys.composerSave));
      await tester.pump(); // zero-length dismiss — no waiting needed
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerSheet), findsNothing);
      expect(find.text('Meal logged'), findsOneWidget);
    });
  });

  group('draft banner', () {
    testWidgets('Restore re-stages the lines instantly; Discard forgets', (
      tester,
    ) async {
      // pre-seed a draft as if a previous session kept one (prefs mock).
      final draft = ComposerDraft(
        date: '2026-12-19',
        slot: '',
        savedAt: '13:42',
        time: '13:42',
        name: 'Kept lunch',
        lines: const [
          ComposerDraftLine(
            foodId: 7,
            label: 'Fruit musli',
            grams: 120,
            unit: 'g',
          ),
        ],
      );
      await openSheet(
        tester,
        prefs: {
          ComposerDraftStore.keyFor('admin', '2026-12-19', ''): jsonEncode(
            draft,
          ),
        },
      );
      expect(find.byKey(TestKeys.draftBanner), findsOneWidget);
      expect(
        find.text('Draft from Dec 19, 13:42'),
        findsOneWidget,
      ); // F7 day included
      await tapFinder(tester, find.byKey(TestKeys.draftRestore));
      await tester.pump(); // instant — no entrance animation by spec
      expect(find.text('1 item ·'), findsOneWidget);
      expect(find.text('Kept lunch'), findsOneWidget); // name followed too
    });
  });

  group('custom food (inline final rung)', () {
    testWidgets('create adds the product as a primed line', (tester) async {
      when(
        () => foods.createCustom(
          name: any(named: 'name'),
          calories: any(named: 'calories'),
          protein: any(named: 'protein'),
          carbs: any(named: 'carbs'),
          fat: any(named: 'fat'),
          fiber: any(named: 'fiber'),
          sugar: any(named: 'sugar'),
          brand: any(named: 'brand'),
          portionLabel: any(named: 'portionLabel'),
          portionGrams: any(named: 'portionGrams'),
        ),
      ).thenAnswer((_) async => _food(id: 30));
      await openSheet(
        tester,
        args: const ComposerOpenArgs(
          mode: ComposerMode.create,
          date: '2026-12-19',
          prefillCustom: true,
          prefillName: 'Chili crunch',
        ),
      );
      expect(find.byKey(TestKeys.customFoodForm), findsOneWidget);
      expect(fieldValue(tester, TestKeys.customFoodName), 'Chili crunch');
      await enterTextAt(tester, TestKeys.customFoodCalories, '490');
      await tapFinder(tester, find.byKey(TestKeys.customFoodSubmit));
      await tester.pumpAndSettle();
      expect(find.textContaining('Created and added'), findsOneWidget);
      expect(find.text('1 item ·'), findsOneWidget);
      // and it lands at the 100 g default with the LINE editor primed open
      expect(
        find.byKey(TestKeys.composerExpansionGrams('line-l1')),
        findsOneWidget,
      );
      expect(
        fieldValue(tester, TestKeys.composerExpansionGrams('line-l1')),
        '100',
      );
    });

    testWidgets('P7d: undo on the created snack drops the line AND deletes '
        'the product', (tester) async {
      when(
        () => foods.createCustom(
          name: any(named: 'name'),
          calories: any(named: 'calories'),
          protein: any(named: 'protein'),
          carbs: any(named: 'carbs'),
          fat: any(named: 'fat'),
          fiber: any(named: 'fiber'),
          sugar: any(named: 'sugar'),
          brand: any(named: 'brand'),
          portionLabel: any(named: 'portionLabel'),
          portionGrams: any(named: 'portionGrams'),
        ),
      ).thenAnswer((_) async => _food(id: 30));
      when(() => foods.deleteFood(30)).thenAnswer((_) async {});
      await openSheet(
        tester,
        args: const ComposerOpenArgs(
          mode: ComposerMode.create,
          date: '2026-12-19',
          prefillCustom: true,
          prefillName: 'Chili crunch',
        ),
      );
      await enterTextAt(tester, TestKeys.customFoodCalories, '490');
      await tapFinder(tester, find.byKey(TestKeys.customFoodSubmit));
      await tester.pumpAndSettle();
      expect(find.textContaining('Created and added'), findsOneWidget);
      expect(find.text('1 item ·'), findsOneWidget);

      await tapFinder(tester, find.text('Undo'));
      await tester.pumpAndSettle();
      verify(() => foods.deleteFood(30)).called(1);
      // P9: zero lines now — the totals bar (and its save button) is gone,
      // the hint row is deleted, and the space belongs to the list.
      expect(find.byKey(TestKeys.composerTotalsBar), findsNothing);
    });

    testWidgets('P7d: creation-undo failure says so, the line stays gone', (
      tester,
    ) async {
      when(
        () => foods.createCustom(
          name: any(named: 'name'),
          calories: any(named: 'calories'),
          protein: any(named: 'protein'),
          carbs: any(named: 'carbs'),
          fat: any(named: 'fat'),
          fiber: any(named: 'fiber'),
          sugar: any(named: 'sugar'),
          brand: any(named: 'brand'),
          portionLabel: any(named: 'portionLabel'),
          portionGrams: any(named: 'portionGrams'),
        ),
      ).thenAnswer((_) async => _food(id: 30));
      when(() => foods.deleteFood(30)).thenThrow(
        ApiException(
          'Too many requests',
          code: 'rate_limited',
          statusCode: 429,
        ),
      );
      await openSheet(
        tester,
        args: const ComposerOpenArgs(
          mode: ComposerMode.create,
          date: '2026-12-19',
          prefillCustom: true,
          prefillName: 'Chili crunch',
        ),
      );
      await enterTextAt(tester, TestKeys.customFoodCalories, '490');
      await tapFinder(tester, find.byKey(TestKeys.customFoodSubmit));
      await tester.pumpAndSettle();
      await tapFinder(tester, find.text('Undo'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Too many requests'), findsOneWidget);
      // P9: zero lines now — the totals bar (and its save button) is gone,
      // the hint row is deleted, and the space belongs to the list.
      expect(find.byKey(TestKeys.composerTotalsBar), findsNothing);
    });
  });

  group('P7d: custom-food deletion from results', () {
    Future<void> stageResult(WidgetTester tester, {String source = 'custom'}) {
      when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
          .thenAnswer(
            (_) async => FoodSearchPage.fromJson({
              'total': 1,
              'items': [
                {
                  'id': 77,
                  'description': 'My soda',
                  'source': source,
                  'calories': 40.0,
                },
              ],
            }),
          );
      return openSheet(tester);
    }

    Future<void> reachResult(WidgetTester tester) async {
      await enterTextAt(tester, TestKeys.composerSearch, 'soda');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerFoodResult(0)), findsOneWidget);
    }

    testWidgets('long-press a custom row → confirm → the product dies, the '
        'staged line drops, the search reruns', (tester) async {
      await stageResult(tester);
      when(() => foods.deleteFood(77)).thenAnswer((_) async {});
      await reachResult(tester);
      // stage a line bound to the food first
      await tapFinder(tester, find.byKey(TestKeys.composerFoodResult(0)));
      await tapFinder(
        tester,
        find.byKey(TestKeys.composerExpansionAdd('food-77')),
      );
      await tester.pump();
      expect(find.text('1 item ·'), findsOneWidget);

      // press the TILE (the card center is the open expansion by now)
      await tester.longPress(
        find.descendant(
          of: find.byKey(TestKeys.composerFoodResult(0)),
          matching: find.text('My soda'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Delete custom food?'), findsOneWidget);
      await tapFinder(tester, find.byKey(TestKeys.customDeleteConfirm));
      await tester.pumpAndSettle();

      verify(() => foods.deleteFood(77)).called(1);
      expect(find.textContaining('Deleted My soda'), findsOneWidget);
      // P9: zero lines now — the totals bar (and its save button) is gone,
      // the hint row is deleted, and the space belongs to the list.
      expect(find.byKey(TestKeys.composerTotalsBar), findsNothing);
      // the list refreshed (initial search + rerun)
      verify(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
          .called(2);
    });

    testWidgets('a food still used by a My Meal shows the server wording '
        'verbatim and keeps everything', (tester) async {
      await stageResult(tester);
      when(() => foods.deleteFood(77)).thenThrow(
        ApiException(
          'used by your My Meals (#5) — remove it there first',
          code: 'food_in_use',
          statusCode: 409,
        ),
      );
      await reachResult(tester);
      await tester.longPress(
        find.descendant(
          of: find.byKey(TestKeys.composerFoodResult(0)),
          matching: find.text('My soda'),
        ),
      );
      await tester.pumpAndSettle();
      await tapFinder(tester, find.byKey(TestKeys.customDeleteConfirm));
      await tester.pumpAndSettle();

      expect(find.textContaining('used by your My Meals (#5)'), findsOneWidget);
      expect(find.byKey(TestKeys.composerFoodResult(0)), findsOneWidget);
    });

    testWidgets('catalog rows carry NO delete gesture', (tester) async {
      await stageResult(tester, source: 'off');
      await reachResult(tester);
      await tester.longPress(
        find.descendant(
          of: find.byKey(TestKeys.composerFoodResult(0)),
          matching: find.text('My soda'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Delete custom food?'), findsNothing);
    });
  });

  group('scan entry from inside the composer', () {
    testWidgets('the scan action pushes the pick-mode route', (tester) async {
      await openSheet(tester);
      await tapFinder(tester, find.byKey(TestKeys.composerScan));
      await tester.pumpAndSettle();
      // P7a: the stub echoes the full uri — the pick flag itself is now
      // pinned, not just the route.
      expect(find.text('stub:/scan?pick=1'), findsOneWidget);
      // The old bare `findsNothing` here was VACUOUS: the pick round trip
      // needs the composer ALIVE under the scan route, and an opaque pushed
      // route merely OFFSTAGES it. Assert both halves explicitly:
      // not onstage (covered) while still mounted.
      expect(find.byKey(TestKeys.composerSheet), findsNothing);
      expect(
        find.byKey(TestKeys.composerSheet, skipOffstage: false),
        findsOneWidget,
        reason: 'the pick flow pops BACK into this mounted surface',
      );
      // Return WITHOUT a pick (the stub pops a null result — the miss path
      // keeps no line): the composer must come back onstage and intact.
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(find.text('stub:/scan?pick=1'), findsNothing);
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
      // create mode, zero staged lines → no totals bar (nothing to save).
      expect(find.byKey(TestKeys.composerTotalsBar), findsNothing);
    });
  });

  group('F1: production host depth (real shell + FAB)', () {
    testWidgets('the sheet mounts on the ROOT navigator and every button '
        'hit-tests through', (tester) async {
      when(
        () => meals.getDailySummary(any()),
      ).thenAnswer((_) async => DailySummary.fromJson({'date': '2026-12-19'}));
      when(
        () => meals.getWeeklySummary(
          endDate: any(named: 'endDate'),
          days: any(named: 'days'),
        ),
      ).thenAnswer(
        (_) async =>
            WeeklySummary.fromJson({'end_date': '2026-12-19', 'days': 7}),
      );
      // THE production shape: AppShell Scaffold + nested branch Navigator +
      // the slot "+" button. A bare test host cannot catch a sheet mounted
      // under the branch.
      await pumpApp(
        tester,
        meals: meals,
        foods: foods,
        recipes: recipes,
        selectedDate: DateTime(2026, 12, 19),
        surface: const Size(460, 1200),
      );
      await tapFinder(tester, find.byKey(TestKeys.groupAddSlot('lunch')));
      await tester.pumpAndSettle();
      // P9: the phone door pushes a route on the ROOT navigator. A page
      // mounted under the shell's BRANCH navigator would ALSO be onstage and
      // findable here (the branch fills the window above its bar) — the real
      // discriminator is the RECT: only a root push covers the WHOLE surface
      // (top ≈ 0, height ≈ the 1200 dp window), while a branch-mounted page
      // would start under the AppBar and stop at the navigation bar.
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
      final pageRect = tester.getRect(find.byKey(TestKeys.composerSheet));
      expect(pageRect.top, lessThan(1), reason: 'flush with the window top');
      expect(
        pageRect.height,
        greaterThan(1198),
        reason: 'owns the full surface',
      );
      expect(pageRect.width, closeTo(460, 1));

      await addMusliLine(tester); // search → expand → add, all through taps
      expect(find.text('1 item ·'), findsOneWidget);

      // The hit chain at the totals-bar centre must reach the surface's own
      // Scaffold (its buttons), not the shell underneath. (P9: hit-tested
      // AFTER a line exists — at zero lines there is no bar.)
      final center = tester.getCenter(find.byKey(TestKeys.composerTotalsBar));
      final hit = tester.hitTestOnBinding(center);
      final sheetBox = tester.renderObject(find.byKey(TestKeys.composerSheet));
      expect(
        hit.path.map((e) => e.target).any((t) => t == sheetBox),
        isTrue,
        reason: 'F1: the root-mounted sheet receives its own hits',
      );

      await tapFinder(tester, find.byKey(TestKeys.composerSave));
      await tester.pumpAndSettle();
      // exactly one close, one snack, no second surface anywhere
      expect(find.byKey(TestKeys.composerSheet), findsNothing);
      expect(find.text('Meal logged'), findsOneWidget);
      verify(() => meals.createMealV2(any())).called(1);
    });

    testWidgets('the back ladder walks on the shell host too (keyboard → '
        'draft), proving the ladder reads the root-mounted surface', (
      tester,
    ) async {
      when(
        () => meals.getDailySummary(any()),
      ).thenAnswer((_) async => DailySummary.fromJson({'date': '2026-12-19'}));
      when(
        () => meals.getWeeklySummary(
          endDate: any(named: 'endDate'),
          days: any(named: 'days'),
        ),
      ).thenAnswer(
        (_) async =>
            WeeklySummary.fromJson({'end_date': '2026-12-19', 'days': 7}),
      );
      await pumpApp(
        tester,
        meals: meals,
        foods: foods,
        recipes: recipes,
        selectedDate: DateTime(2026, 12, 19),
        surface: const Size(460, 1200),
      );
      await tapFinder(tester, find.byKey(TestKeys.groupAddSlot('lunch')));
      await tester.pumpAndSettle();
      await addMusliLine(tester);
      // P9: reveal the disclosure first — name/notes are hidden by default.
      await tapFinder(tester, find.byKey(TestKeys.composerDetailsToggle));
      await enterTextAt(tester, TestKeys.composerName, 'Shell lunch');
      await tester.binding.handlePopRoute(); // keyboard (the name field)
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
      await tester.binding.handlePopRoute(); // add-button focus / collapse
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute(); // draft rung → pop + snack
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerSheet), findsNothing);
      expect(find.text('Draft kept — reopen'), findsOneWidget);
      final raw = (await SharedPreferences.getInstance()).getString(
        // The sheet was opened from the LUNCH slot — the draft is keyed by
        // the slot it was opened for (H1), not the derived type.
        ComposerDraftStore.keyFor('admin', '2026-12-19', 'lunch'),
      );
      expect(raw, isNotNull);
    });
  });

  group('B3/B4: exit discipline', () {
    testWidgets('B4 on the REAL shell: back during an in-flight POST is '
        'refused, and the diary still refetches when the meal lands', (
      tester,
    ) async {
      final gated = _GatedMeals();
      when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
          .thenAnswer((_) async => FoodSearchPage(total: 1, items: [_food()]));
      await pumpApp(
        tester,
        meals: gated,
        foods: foods,
        recipes: recipes,
        selectedDate: DateTime(2026, 12, 19),
        surface: const Size(460, 1200),
      );
      final readsBefore = gated.dailyReads;

      await tapFinder(tester, find.byKey(TestKeys.groupAddSlot('lunch')));
      await tester.pumpAndSettle();
      await enterTextAt(tester, TestKeys.composerSearch, 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tapFinder(tester, find.byKey(TestKeys.composerFoodResult(0)));
      await tapFinder(
        tester,
        find.byKey(TestKeys.composerExpansionAdd('food-7')),
      );
      await tester.pumpAndSettle();

      gated.createGate = Completer<Meal>();
      await tester.ensureVisible(find.byKey(TestKeys.composerSave));
      await tester.pump();
      await tester.tap(find.byKey(TestKeys.composerSave));
      await tester.pump();
      await tester.binding.handlePopRoute(); // BACK mid-POST
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget); // refused

      gated.createGate!.complete(
        Meal.fromJson({'id': 5, 'date': '2026-12-19'}),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300)); // dismiss delay
      await tester.pump(const Duration(milliseconds: 600)); // route exit
      await tester.pump();
      expect(find.byKey(TestKeys.composerSheet), findsNothing);
      expect(find.text('Meal logged'), findsOneWidget); // no orphan
      expect(
        gated.dailyReads,
        greaterThan(readsBefore),
        reason: 'the diary refetch belongs to the save, not the sheet',
      );
    });

    testWidgets('two back presses in the SAME frame produce ONE pop (F4)', (
      tester,
    ) async {
      await openSheet(tester);
      // recent short-tap stages a line WITHOUT an open expansion, so both
      // presses reach the draft rung (the ladder's own rungs are pinned by
      // the walk test above).
      ProviderScope.containerOf(
            tester.element(
              // skipOffstage: the full-screen page offstages the host (see
              // the recent short-tap test).
              find.byKey(const Key('open_composer'), skipOffstage: false),
            ),
          )
          .read(composerRecentsCacheProvider.notifier)
          .remember(_pageWithHistory(), 'admin');
      await tester.pumpAndSettle();
      await tapFinder(tester, find.byKey(TestKeys.composerRecentRow(0)));
      await tester.pumpAndSettle(); // the snack drains, focus releases
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.binding.handlePopRoute(); // re-entrant: same frame
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerSheet), findsNothing);
      expect(find.text('Draft kept — reopen'), findsOneWidget);
      // ONE pop consumed exactly one route: the host screen survives
      expect(find.byKey(const Key('open_composer')), findsOneWidget);
    });

    testWidgets('back during a save-in-flight is refused; the snack still '
        'gets out when the POST lands (B4)', (tester) async {
      final gate = Completer<Meal>();
      when(() => meals.createMealV2(any())).thenAnswer((_) => gate.future);
      await openSheet(tester);
      await addMusliLine(tester);
      await tester.ensureVisible(find.byKey(TestKeys.composerSave));
      await tester.pump();
      await tester.tap(find.byKey(TestKeys.composerSave));
      await tester.pump(); // the POST is now in flight (busy)
      // NOTE: finite pumps only — the busy spinner (CircularProgressIndicator)
      // animates forever, pumpAndSettle would never return while refused.
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget); // refused

      gate.complete(
        Meal.fromJson({'id': 5, 'date': '2026-12-19', 'name': 'Lunch'}),
      );
      await tester.pump(); // save resolves: saved+busy (snack armed by pop)
      await tester.pump(const Duration(milliseconds: 300)); // past the dismiss
      await tester.pump(const Duration(milliseconds: 600)); // sheet exit anim
      await tester.pump();
      expect(find.byKey(TestKeys.composerSheet), findsNothing);
      expect(find.text('Meal logged'), findsOneWidget); // no orphan
    });
  });

  group('F6: identity scoping at the UI edge', () {
    testWidgets('account B sees no draft and no recents from account A', (
      tester,
    ) async {
      final draft = ComposerDraft(
        date: '2026-12-19',
        slot: '',
        savedAt: '13:42',
        savedOn: '2026-12-19',
        name: 'Alice lunch',
        lines: const [
          ComposerDraftLine(label: 'Secret oats', grams: 80, unit: 'g'),
        ],
      );
      // bob's OWN history is empty — the endpoint answers per user (the F6
      // client parity is the CACHE gate; the server enforces tenancy).
      when(() => foods.fetchHistory())
          .thenAnswer((_) async => const FoodHistory());
      await pumpScreen(
        tester,
        _Host(
          args: const ComposerOpenArgs(
            mode: ComposerMode.create,
            date: '2026-12-19',
          ),
        ),
        meals: meals,
        foods: foods,
        recipes: recipes,
        authState: const AuthState(
          baseUrl: 'http://test.local',
          token: 'jwt-token',
          username: 'bob',
          role: 'user',
        ),
        prefs: {
          ComposerDraftStore.keyFor('alice', '2026-12-19', ''): jsonEncode(
            draft,
          ),
        },
      );
      final root = ProviderScope.containerOf(
        tester.element(find.byKey(const Key('open_composer'))),
      );
      root
          .read(composerRecentsCacheProvider.notifier)
          .remember(_pageWithHistory(), 'alice');

      await tapFinder(tester, find.byKey(const Key('open_composer')));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.draftBanner), findsNothing);
      expect(find.textContaining('Secret oats'), findsNothing);
      expect(find.byKey(TestKeys.composerRecentRow(0)), findsNothing);
    });
  });

  group('motion wiring (spec core, all via the resolver)', () {
    testWidgets('the expansion reveals through a SizeTransition and settles '
        'fully open', (tester) async {
      await openSheet(tester);
      await enterTextAt(tester, TestKeys.composerSearch, 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      final tile = find
          .descendant(
            of: find.byKey(TestKeys.composerFoodResult(0)),
            matching: find.byType(ListTile),
          )
          .first;
      await tester.tap(tile);
      await tester.pump(); // MID-flight: the size animation is running
      expect(
        find.descendant(
          of: find.byKey(TestKeys.composerSheet),
          matching: find.byType(SizeTransition),
        ),
        findsWidgets,
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(TestKeys.composerExpansionGrams('food-7')),
        findsOneWidget,
      );
    });

    testWidgets('a new line slides+fades in; its pulse flag is CONSUMED', (
      tester,
    ) async {
      await openSheet(tester);
      await enterTextAt(tester, TestKeys.composerSearch, 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tapFinder(
        tester,
        find
            .descendant(
              of: find.byKey(TestKeys.composerFoodResult(0)),
              matching: find.byType(ListTile),
            )
            .first,
      );
      await tapFinder(
        tester,
        find.byKey(TestKeys.composerExpansionAdd('food-7')),
      );
      await tester.pump(); // entrance animation in flight
      expect(
        find.ancestor(
          of: find.byKey(TestKeys.composerLine('l1')),
          matching: find.byType(FadeTransition),
        ),
        findsWidgets,
      );
      await tester.pumpAndSettle();
      // fully painted AND the one-shot pulse flag was consumed
      final fade = tester
          .widgetList<FadeTransition>(
            find.ancestor(
              of: find.byKey(TestKeys.composerLine('l1')),
              matching: find.byType(FadeTransition),
            ),
          )
          .last;
      expect(fade.opacity.value, 1.0);
      final sheetScope = ProviderScope.containerOf(
        tester.element(find.byKey(TestKeys.composerSheet)),
      );
      expect(sheetScope.read(composerControllerProvider).pulseLineKey, isNull);
    });

    testWidgets('query changes crossfade: the old section list survives a '
        'frame (AnimatedSwitcher)', (tester) async {
      await openSheet(tester);
      await enterTextAt(tester, TestKeys.composerSearch, 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      bool sectionColumns(Widget w) =>
          w is Column &&
          w.key is ValueKey<String> &&
          (w.key as ValueKey<String>).value.startsWith('sections-');
      await tester.enterText(find.byKey(TestKeys.composerSearch), 'muesli');
      await tester.pump(); // first frame of the crossfade: both alive
      expect(
        find
            .descendant(
              of: find.byKey(TestKeys.composerSheet),
              matching: find.byWidgetPredicate(sectionColumns),
            )
            .evaluate()
            .length,
        2,
      );
      await tester.pumpAndSettle();
    });

    testWidgets('reduced motion: the same interactions land with NO running '
        'size animation to wait for', (tester) async {
      useReducedMotion(tester);
      await openSheet(tester);
      await enterTextAt(tester, TestKeys.composerSearch, 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tapFinder(
        tester,
        find
            .descendant(
              of: find.byKey(TestKeys.composerFoodResult(0)),
              matching: find.byType(ListTile),
            )
            .first,
      );
      await tester.pump(); // zero-duration: one pump is final
      expect(
        find.byKey(TestKeys.composerExpansionGrams('food-7')),
        findsOneWidget,
      );
      await tapFinder(
        tester,
        find.byKey(TestKeys.composerExpansionAdd('food-7')),
      );
      await tester.pump();
      expect(find.text('1 item ·'), findsOneWidget);
    });
  });

  group('restored aspects', () {
    testWidgets('the merged chip names the day it logs to (dropped in P6b, '
        'folded into ONE row in P9)', (tester) async {
      await openSheet(tester);
      final chip = tester.widget<ActionChip>(
        find.byKey(TestKeys.composerTimeChip),
      );
      final label = (chip.label as Text).data ?? '';
      // The day reading survives INSIDE the merged day·time·type label.
      expect(label, contains('Dec 19'));
      expect(find.text('Logging to Dec 19'), findsNothing);
    });

    testWidgets('food rows carry the thumbnail placeholder and the weight '
        'identity piece (no URL = no broken image)', (tester) async {
      await openSheet(tester);
      await enterTextAt(tester, TestKeys.composerSearch, 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(
        find.byKey(TestKeys.composerFoodImagePlaceholder(0)),
        findsOneWidget,
      );
      expect(find.textContaining('Kofita · 900 g'), findsOneWidget);
    });
  });
}
