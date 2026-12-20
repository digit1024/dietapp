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
    testWidgets('phones get a ~92% modal sheet — the day stays hinted', (
      tester,
    ) async {
      await openSheet(tester);
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
      final top = tester.getTopLeft(find.byType(BottomSheet)).dy;
      // 1200 * 8% = 96 px of Today visible above; never full screen, never
      // below the "large" band.
      expect(top, inInclusiveRange(60.0, 130.0));
    });

    testWidgets('web-wide opens a centered dialog instead', (tester) async {
      await openSheet(tester, surface: const Size(1280, 900));
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
    });

    testWidgets('empty state names all three doors AND shows recent chips', (
      tester,
    ) async {
      await openSheet(tester);
      expect(
        find.text('Add items — search, scan, or start with your recent.'),
        findsOneWidget,
      );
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
        tester.element(find.byKey(const Key('open_composer'))),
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
      expect(
        find.text('Add items — search, scan, or start with your recent.'),
        findsOneWidget,
      );
    });

    testWidgets('P7c: the line VISIBLE ✕ removes it with undo (no hidden '
        'swipe required)', (tester) async {
      await openSheet(tester);
      final cache = ProviderScope.containerOf(
        tester.element(find.byKey(const Key('open_composer'))),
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
      expect(
        find.text('Add items — search, scan, or start with your recent.'),
        findsOneWidget,
      );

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
      expect(
        find.text('Add items — search, scan, or start with your recent.'),
        findsOneWidget,
      );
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
      expect(
        find.text('Add items — search, scan, or start with your recent.'),
        findsOneWidget,
      );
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
      expect(
        find.text('Add items — search, scan, or start with your recent.'),
        findsOneWidget,
      );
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
      expect(find.byKey(TestKeys.composerSheet), findsNothing);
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
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget);

      // The hit chain at the totals-bar centre must reach the sheet's own
      // Scaffold (its buttons), not the shell underneath.
      final center = tester.getCenter(find.byKey(TestKeys.composerTotalsBar));
      final hit = tester.hitTestOnBinding(center);
      final sheetBox = tester.renderObject(find.byKey(TestKeys.composerSheet));
      expect(
        hit.path.map((e) => e.target).any((t) => t == sheetBox),
        isTrue,
        reason: 'F1: the root-mounted sheet receives its own hits',
      );

      await addMusliLine(tester); // search → expand → add, all through taps
      expect(find.text('1 item ·'), findsOneWidget);

      await tapFinder(tester, find.byKey(TestKeys.composerSave));
      await tester.pumpAndSettle();
      // exactly one close, one snack, no second sheet anywhere
      expect(find.byType(BottomSheet), findsNothing);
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
      expect(find.byType(BottomSheet), findsOneWidget); // refused

      gated.createGate!.complete(
        Meal.fromJson({'id': 5, 'date': '2026-12-19'}),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300)); // dismiss delay
      await tester.pump(const Duration(milliseconds: 600)); // sheet exit
      await tester.pump();
      expect(find.byType(BottomSheet), findsNothing);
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
            tester.element(find.byKey(const Key('open_composer'))),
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
    testWidgets('the header names the day it logs to (dropped in P6b)', (
      tester,
    ) async {
      await openSheet(tester);
      expect(find.byKey(TestKeys.composerDayHint), findsOneWidget);
      expect(find.text('Logging to Dec 19'), findsOneWidget);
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
