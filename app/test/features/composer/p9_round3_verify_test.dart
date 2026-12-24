/// ROUND-3 independent verification (tester-owned, written fresh so the
/// evidence is not mixed with the implementation rounds' edits to
/// p9_independent_verify_test.dart).
///
/// B — small-window overflow degrades instead of breaking (pinned stack is
///     title row + chip + disclosure + search ONLY)
/// C — the new ScrollController: both branches of the reveal-to-top behaviour,
///     no use-after-dispose, no zero-duration animateTo
/// D — typed values survive the fields being disposed by the lazy list, and
///     still reach the wire
/// E/F/G — template edit surface, dead-code-removal fallout, P9 headline
library;

import 'dart:convert';

import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/domain/models/food_history.dart';
import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/domain/models/recipe.dart';
import 'package:dietapp/domain/models/recipe_macros.dart';
import 'package:dietapp/domain/models/weekly_summary.dart';
import 'package:dietapp/features/composer/composer_controller.dart';
import 'package:dietapp/features/composer/composer_draft.dart';
import 'package:dietapp/features/composer/composer_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/recipes_fakes.dart';

FoodSearchPage _page({int ids = 1}) => FoodSearchPage.fromJson({
  'items': [
    for (final id in const [7, 8, 9, 11, 12, 13, 14, 15].take(ids))
      {
        'id': id,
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
  'total': ids,
}, history: true);

Meal _oneItemMeal() => Meal.fromJson({
  'id': 41,
  'date': '2026-12-19',
  'time': '13:42',
  'meal_name': 'Lunch',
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

Recipe _oneLineTemplate() => Recipe(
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

class _Host extends StatelessWidget {
  const _Host({required this.args});

  final ComposerOpenArgs args;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('HOST_MARKER')),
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
  late List<Map<String, dynamic>> posted;

  setUpAll(() {
    registerFallbacks();
    registerFallbackValue(<String, dynamic>{});
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    meals = MockMealRepository();
    foods = MockFoodRepository();
    recipes = FakeRecipesRepository();
    posted = [];
    when(() => meals.deleteMeal(any())).thenAnswer((_) async {});
    when(() => meals.getDailySummary(any()))
        .thenAnswer((_) async => DailySummary.fromJson({'date': '2026-12-19'}));
    when(
      () => meals.getWeeklySummary(
        endDate: any(named: 'endDate'),
        days: any(named: 'days'),
      ),
    ).thenAnswer(
      (_) async =>
          WeeklySummary.fromJson({'end_date': '2026-12-19', 'days': 7}),
    );
    when(() => meals.createMealV2(any())).thenAnswer((body) {
      posted.add(Map<String, dynamic>.from(body.positionalArguments.first));
      return Future.value(Meal.fromJson({'id': 5, 'date': '2026-12-19'}));
    });
    when(() => meals.patchMeal(any(), any())).thenAnswer((body) {
      posted.add(Map<String, dynamic>.from(body.positionalArguments[1]));
      return Future.value(_oneItemMeal());
    });
    when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
        .thenAnswer((_) async => _page());
    when(() => foods.fetchHistory())
        .thenAnswer((_) async => FoodHistory(recentItems: _page().recentItems));
  });

  Future<void> open(
    WidgetTester tester, {
    ComposerOpenArgs? args,
    Size surface = const Size(460, 1200),
    double keyboard = 0,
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
    );
    await tapFinder(tester, find.byKey(const Key('open_composer')));
    if (keyboard > 0) {
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      addTearDown(tester.view.resetViewInsets);
    }
    await tester.pumpAndSettle();
  }

  Future<void> typeQuery(WidgetTester tester, {int rows = 8}) async {
    when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
        .thenAnswer((_) async => _page(ids: rows));
    await enterTextAt(tester, TestKeys.composerSearch, 'musli');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
  }

  /// The LIST's own scrollable — `.first` matters: once a text field is
  /// revealed INSIDE the list it owns a nested Scrollable too, and an
  /// unqualified `descendant` finder throws 'Too many elements'.
  ScrollPosition listPosition(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position;

  // =========================================================================
  // B — the small window must DEGRADE, not overflow
  // =========================================================================
  group('B: small-window overflow', () {
    testWidgets('400x420 + a 200 dp keyboard with the disclosure EXPANDED: '
        'no RenderFlex overflow, the revealed pair are LIST children, the '
        'pinned stack stays inside the band', (tester) async {
      await open(tester, surface: const Size(400, 420), keyboard: 200);
      await typeQuery(tester, rows: 4);

      await tester.tap(find.byKey(TestKeys.composerDetailsToggle));
      await tester.pumpAndSettle();

      expect(
        tester.takeException(),
        isNull,
        reason: 'a 220 dp band must degrade to a scroll, never overflow',
      );
      expect(
        find.descendant(
          of: find.byType(ListView),
          matching: find.byKey(TestKeys.composerName),
        ),
        findsOneWidget,
        reason: 'the revealed name is a list child',
      );
      // notes sit further down: they arrive with a scroll, not with overflow
      await tester.drag(find.byType(ListView), const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(ListView),
          matching: find.byKey(const Key('composer_notes')),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      // the pinned stack never leaves the band
      expect(
        find.ancestor(
          of: find.byKey(TestKeys.composerSearch),
          matching: find.byType(ListView),
        ),
        findsNothing,
        reason: 'the search field stays PINNED',
      );
      for (final key in [
        TestKeys.composerTitle,
        TestKeys.composerTimeChip,
        TestKeys.composerDetailsToggle,
        TestKeys.composerSearch,
      ]) {
        expect(
          tester.getRect(find.byKey(key)).bottom,
          lessThanOrEqualTo(220),
          reason: '$key must stay above the keyboard',
        );
      }
    });

    testWidgets(
      'template mode (embedded ComposerHost) at 400x420 + a 200 dp keyboard: '
      'no overflow, the trio are LIST children, no close X, search pinned',
      (tester) async {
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
          surface: const Size(400, 420),
        );
        tester.view.viewInsets = const FakeViewPadding(bottom: 200);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byKey(TestKeys.composerClose), findsNothing);
        expect(find.byKey(TestKeys.composerDetailsToggle), findsNothing);

        // The trio are ALWAYS visible in template mode — but as LIST children,
        // so a squeezed body scrolls them instead of overflowing.
        expect(
          find.descendant(
            of: find.byType(ListView),
            matching: find.byKey(TestKeys.composerName),
          ),
          findsOneWidget,
        );
        await tester.drag(find.byType(ListView), const Offset(0, -120));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(ListView),
            matching: find.byKey(TestKeys.composerServings),
          ),
          findsOneWidget,
        );
        expect(find.byKey(TestKeys.composerDescription), findsOneWidget);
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
        );
        expect(tester.takeException(), isNull, reason: 'after the scroll too');
      },
    );
  });

  // =========================================================================
  // C — the ScrollController
  // =========================================================================
  group('C: ScrollController', () {
    testWidgets(
      'a mid-scroll reveal ANIMATES the list to 0 (normal motion): mid-way it '
      'is strictly between, settled it is exactly 0',
      (tester) async {
        await open(tester, surface: const Size(400, 560));
        await typeQuery(tester);
        await tester.drag(find.byType(ListView), const Offset(0, -240));
        await tester.pumpAndSettle();
        final position = listPosition(tester);
        expect(position.pixels, greaterThan(100));

        await tester.tap(find.byKey(TestKeys.composerDetailsToggle));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        // ignore: avoid_print
        print('reveal-to-top mid-animation pixels=${position.pixels}');
        expect(
          position.pixels,
          greaterThan(0),
          reason: 'with motion the walk back is animated, not a jump',
        );
        await tester.pumpAndSettle();
        expect(position.pixels, 0.0);
        expect(find.byKey(TestKeys.composerName), findsOneWidget);
      },
    );

    testWidgets(
      'REDUCED MOTION: the same reveal is a JUMP — position 0 after ONE '
      'frame, and no assert fires from a zero-duration animateTo',
      (tester) async {
        useReducedMotion(tester);
        await open(tester, surface: const Size(400, 560));
        await typeQuery(tester);
        await tester.drag(find.byType(ListView), const Offset(0, -240));
        await tester.pumpAndSettle();
        final position = listPosition(tester);
        expect(position.pixels, greaterThan(100));

        await tester.tap(find.byKey(TestKeys.composerDetailsToggle));
        await tester.pump(); // one frame — an animation would still be running
        // ignore: avoid_print
        print('reduced-motion reveal pixels after one pump=${position.pixels}');
        expect(
          position.pixels,
          0.0,
          reason: 'must be a jump, not an animation',
        );
        expect(tester.takeException(), isNull);
        expect(find.byKey(TestKeys.composerName), findsOneWidget);
      },
    );

    testWidgets(
      'the controller does not outlive the route: closing the page leaves no '
      'use-after-dispose error and the host is back',
      (tester) async {
        await open(tester, surface: const Size(400, 560));
        await typeQuery(tester);
        await tester.tap(find.byKey(TestKeys.composerDetailsToggle));
        await tester.pumpAndSettle();
        final position = listPosition(tester);
        await tester.drag(find.byType(ListView), const Offset(0, -200));
        await tester.pumpAndSettle();

        await tapFinder(tester, find.byKey(TestKeys.composerClose));
        await tester.pumpAndSettle();
        expect(find.byKey(TestKeys.composerSheet), findsNothing);
        expect(tester.takeException(), isNull);
        expect(find.text('HOST_MARKER'), findsOneWidget);
        // the whole subtree is GONE (not merely offstage), so the state — and
        // with it _list.dispose() at composer_view.dart:109 — ran cleanly
        expect(
          find.byKey(TestKeys.composerSheet, skipOffstage: false),
          findsNothing,
        );
        expect(find.byType(ListView, skipOffstage: false), findsNothing);
        expect(position.outOfRange, isA<bool>());
      },
    );

    testWidgets(
      'reveal when the list is ALREADY at the top does nothing silly (no '
      'scroll, fields onstage, no exception)',
      (tester) async {
        await open(tester, surface: const Size(460, 1200));
        final position = listPosition(tester);
        expect(position.pixels, 0.0);
        await tester.tap(find.byKey(TestKeys.composerDetailsToggle));
        await tester.pumpAndSettle();
        expect(position.pixels, 0.0);
        expect(tester.takeException(), isNull);
        expect(find.byKey(TestKeys.composerName), findsOneWidget);
      },
    );
  });

  // =========================================================================
  // D — values survive disposal of the field element, and reach the wire
  // =========================================================================
  group('D: lazy-disposal value survival', () {
    testWidgets('typed name survives the field being UNBUILT by the lazy list, and the '
        'name reaches the POST body', (tester) async {
      await open(tester, surface: const Size(400, 560));
      await typeQuery(tester);
      await tapFinder(tester, find.byKey(TestKeys.composerDetailsToggle));
      await enterTextAt(tester, TestKeys.composerName, 'Sunday reset');
      expect(fieldValue(tester, TestKeys.composerName), 'Sunday reset');

      // push the field well past the cache area and PROVE it is gone
      await tester.drag(find.byType(ListView), const Offset(0, -900));
      await tester.pumpAndSettle();
      // ignore: avoid_print
      print(
        'DISPOSAL pixels=${listPosition(tester).pixels} '
        'nameBuilt=${find.byKey(TestKeys.composerName).evaluate().isNotEmpty} '
        'editable=${find.byType(EditableText).evaluate().length} '
        'rowsBuilt=${find.byKey(TestKeys.composerFoodResult(0)).evaluate().length}',
      );
      expect(
        find.byKey(TestKeys.composerName),
        findsNothing,
        reason: 'the EditableText element must really be disposed',
      );
      expect(
        find.byType(EditableText).evaluate().length,
        1,
        reason: 'only the pinned search field is built now',
      );
      // the disclosure latch lives in the state, not the field
      expect(find.text('Hide name & notes'), findsOneWidget);

      // scroll back: the rebuilt field carries the value
      await tester.drag(find.byType(ListView), const Offset(0, 900));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerName), findsOneWidget);
      expect(fieldValue(tester, TestKeys.composerName), 'Sunday reset');

      // and the name is in the controller state → the wire body
      await tapFinder(tester, find.byKey(TestKeys.composerFoodResult(0)));
      await tapFinder(
        tester,
        find.byKey(TestKeys.composerExpansionAdd('food-7')),
      );
      await tester.pumpAndSettle();
      await tapFinder(tester, find.byKey(TestKeys.composerSave));
      await tester.pumpAndSettle();
      expect(posted, hasLength(1));
      // ignore: avoid_print
      print('POST body name=${posted.single['name']}');
      expect(posted.single['name'], 'Sunday reset');
      expect(posted.single['items'], hasLength(1));
    });

    testWidgets(
      'hiding the fields again keeps the typed value too (controllers own it)',
      (tester) async {
        await open(tester, surface: const Size(460, 1200));
        await tapFinder(tester, find.byKey(TestKeys.composerDetailsToggle));
        await enterTextAt(tester, TestKeys.composerName, 'Kept while hidden');
        await tapFinder(tester, find.byKey(TestKeys.composerDetailsToggle));
        expect(find.byKey(TestKeys.composerName), findsNothing);
        await tapFinder(tester, find.byKey(TestKeys.composerDetailsToggle));
        expect(fieldValue(tester, TestKeys.composerName), 'Kept while hidden');
      },
    );

    testWidgets(
      'an edit-mode save PATCHes with the value that survived a scroll trip',
      (tester) async {
        await open(
          tester,
          surface: const Size(400, 560),
          args: ComposerOpenArgs(
            mode: ComposerMode.editMeal,
            date: '2026-12-19',
            meal: _oneItemMeal(),
          ),
        );
        // long content so the scroll outruns the cache extent
        await typeQuery(tester);
        // auto-revealed; scroll the field OUT of the built tree and back
        for (
          var i = 0;
          i < 8 && find.byKey(TestKeys.composerName).evaluate().isNotEmpty;
          i++
        ) {
          await tester.drag(find.byType(ListView), const Offset(0, -300));
          await tester.pumpAndSettle();
        }
        expect(
          find.byKey(TestKeys.composerName),
          findsNothing,
          reason: 'the edit-mode field must really be disposed by the scroll',
        );
        expect(
          listPosition(tester).pixels,
          greaterThan(0),
          reason: 'and the list did scroll',
        );
        for (
          var i = 0;
          i < 8 && find.byKey(TestKeys.composerName).evaluate().isEmpty;
          i++
        ) {
          await tester.drag(find.byType(ListView), const Offset(0, 300));
          await tester.pumpAndSettle();
        }
        expect(fieldValue(tester, TestKeys.composerName), 'Lunch');
        await enterTextAt(tester, TestKeys.composerName, 'Reset bowl');
        await tapFinder(tester, find.byKey(TestKeys.composerSave));
        await tester.pumpAndSettle();
        verify(() => meals.patchMeal(41, any())).called(1);
        expect(posted.single['name'], 'Reset bowl');
        // the draft is NOT how an edit escapes, and nothing was left behind
        final raw = (await SharedPreferences.getInstance()).getString(
          ComposerDraftStore.keyFor('admin', '2026-12-19', ''),
        );
        expect(raw, isNull);
        // catalog lines send ONLY food_id + grams (snapshot-not-trusted),
        // so the stored label must NOT be re-sent
        expect(
          jsonEncode(posted.single['items']),
          '[{"food_id":7,"grams":120.0}]',
        );
      },
    );
  });

  // =========================================================================
  // E — the bar rule across all four modes
  // =========================================================================
  group('E: bar rule per mode', () {
    testWidgets('templateEdit at zero lines: bar + hint + disabled save', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        Scaffold(
          appBar: AppBar(),
          body: ComposerHost(
            args: ComposerOpenArgs(
              mode: ComposerMode.templateEdit,
              template: _oneLineTemplate(),
            ),
          ),
        ),
        meals: meals,
        foods: foods,
        recipes: recipes,
      );
      expect(find.byKey(TestKeys.composerTotalsBar), findsOneWidget);
      expect(find.byKey(TestKeys.composerEmptyHint), findsNothing);
      await tapFinder(tester, find.byKey(TestKeys.composerLineRemove('l1')));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerTotalsBar), findsOneWidget);
      expect(find.byKey(TestKeys.composerEmptyHint), findsOneWidget);
      expect(find.byKey(TestKeys.composerMacros), findsNothing);
      final save = tester.widget<FilledButton>(
        find.byKey(TestKeys.composerSave),
      );
      expect(
        save.onPressed,
        isNull,
        reason: 'a 0-ingredient template is a 422',
      );
      expect(find.byKey(TestKeys.composerClose), findsNothing);
      expect(recipes.updatedId, isNull);
      expect(recipes.deleteCalls, 0);
    });

    testWidgets('templateCreate at zero lines: still NO bar (unchanged)', (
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
      expect(find.byKey(TestKeys.composerTotalsBar), findsNothing);
      expect(
        find.byKey(TestKeys.composerSave, skipOffstage: false),
        findsNothing,
      );
    });

    testWidgets('create (phone page) at zero lines: still NO bar', (
      tester,
    ) async {
      await open(tester);
      expect(find.byKey(TestKeys.composerTotalsBar), findsNothing);
      expect(find.byKey(TestKeys.composerEmptyHint), findsNothing);
    });
  });

  // =========================================================================
  // F/G — dead-code fallout + the P9 headline
  // =========================================================================
  group('F+G: host chrome and headline', () {
    testWidgets('B(iii): the 400x560 budget holds with NO ensureVisible and '
        'NO scrolling helper at all (raw enterText, raw rects)', (
      tester,
    ) async {
      await open(tester, surface: const Size(400, 560));
      await typeQuery(tester, rows: 4);
      final search = tester.getRect(find.byKey(TestKeys.composerSearch));
      var full = 0;
      for (var i = 0; i < 4; i++) {
        final r = tester.getRect(find.byKey(TestKeys.composerFoodResult(i)));
        if (r.top >= 0 && r.bottom <= 560) full++;
      }
      // ignore: avoid_print
      print('RAW rects 400x560: search=$search fullyVisibleRows=$full');
      expect(search.top, greaterThanOrEqualTo(0));
      expect(search.bottom, lessThanOrEqualTo(560));
      expect(full, greaterThanOrEqualTo(3));
      // and the search is provably OUTSIDE the scroll area
      expect(
        find.ancestor(
          of: find.byKey(TestKeys.composerSearch),
          matching: find.byType(ListView),
        ),
        findsNothing,
      );
    });

    testWidgets(
      'the WIDE dialog path still renders after the args-field removal (and '
      'keeps its close X + transparent host scaffold)',
      (tester) async {
        await open(tester, surface: const Size(1200, 900));
        expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
        expect(find.byType(BottomSheet), findsNothing);
        expect(find.byKey(TestKeys.composerClose), findsOneWidget);
        // the args STILL reach the controller through the overrides: the
        // date-only seed proves `composerArgsProvider` is fed correctly
        expect(
          (tester
                          .widget<ActionChip>(
                            find.byKey(TestKeys.composerTimeChip),
                          )
                          .label
                      as Text)
                  .data ??
              '',
          contains('Dec 19'),
        );
        // the host is NOT offstaged by a dialog
        expect(find.text('HOST_MARKER'), findsOneWidget);
        final dialogRect = tester.getRect(find.byKey(TestKeys.composerSheet));
        expect(dialogRect.width, lessThan(1200));
      },
    );

    testWidgets(
      'args seeding through the widget-free path: editMeal keeps the stored '
      'time + item after the _ComposerSheet.args removal',
      (tester) async {
        await open(
          tester,
          args: ComposerOpenArgs(
            mode: ComposerMode.editMeal,
            date: '2026-12-19',
            meal: _oneItemMeal(),
          ),
        );
        expect(find.text('Edit meal'), findsOneWidget);
        expect(find.text('1 item ·'), findsOneWidget);
        final label =
            (tester
                        .widget<ActionChip>(
                          find.byKey(TestKeys.composerTimeChip),
                        )
                        .label
                    as Text)
                .data ??
            '';
        expect(label, contains('13:42'));
        expect(label, contains('Lunch'));
        expect(find.text('Add at least one item to save'), findsNothing);
      },
    );

    testWidgets(
      'G: 412x915 + a 300 dp keyboard — my own measurement of the headline',
      (tester) async {
        await open(tester, surface: const Size(412, 915), keyboard: 300);
        await typeQuery(tester);
        const band = 915.0 - 300.0;
        final search = tester.getRect(find.byKey(TestKeys.composerSearch));
        var full = 0;
        for (var i = 0; i < 8; i++) {
          final r = tester.getRect(find.byKey(TestKeys.composerFoodResult(i)));
          if (r.top >= 0 && r.bottom <= band) full++;
        }
        // ignore: avoid_print
        print(
          'ROUND3 HEADLINE 412x915+300: search=$search fullyVisibleRows=$full '
          '(pre-P9 baseline measured in round 1: 2)',
        );
        expect(search.bottom, lessThanOrEqualTo(band));
        expect(full, greaterThanOrEqualTo(3));
      },
    );
  });
}
