/// INDEPENDENT verification of the P9 composer rework (written by the tester
/// agent, not by the implementer). Nothing here edits lib/: these are probes
/// that either prove a claimed behaviour or document a defect.
///
/// Groups as shipped:
///   A               — zero lines (the edit-mode decision surface)
///   A2              — the TEMPLATE modes at zero lines
///   C               — the opaque pushed route offstages the host
///   D               — back ladder on a pushed route
///   E               — save end-to-end (caller-scope snackbar + Undo)
///   P9 structure    — the B/F rect budget + embedded host chrome
library;

import 'dart:async';
import 'dart:convert';

import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/domain/models/food.dart';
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
import '../../../integration_test/helpers/test_app.dart' show reveal;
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

FoodSearchPage _page() => FoodSearchPage.fromJson({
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

/// A stored meal with EXACTLY ONE item (the A-suspect shape).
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
  'totals': {'calories': 432, 'protein': 11, 'carbs': 79, 'fat': 7},
});

class _Host extends StatelessWidget {
  const _Host({required this.args});

  final ComposerOpenArgs args;

  @override
  Widget build(BuildContext context) => Scaffold(
    // unique host marker used by the offstage probes (item C)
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
        ],
        'totals': {'calories': 432},
      }),
    );
    when(() => meals.patchMeal(any(), any()))
        .thenAnswer((_) async => _oneItemMeal());
    when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
        .thenAnswer((_) async => _page());
    when(() => foods.fetchHistory())
        .thenAnswer((_) async => FoodHistory(recentItems: _page().recentItems));
  });

  Future<void> open(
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

  /// Stages one catalog line through the real UI (search → tap → add).
  Future<void> addLine(WidgetTester tester, {String grams = '120'}) async {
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

  /// Taps save WITHOUT pumpAndSettle so the 250 ms dismiss window is visible.
  Future<void> tapSave(WidgetTester tester) async {
    await tester.ensureVisible(find.byKey(TestKeys.composerSave));
    await tester.pump();
    await tester.tap(find.byKey(TestKeys.composerSave));
    await tester.pump(); // the POST resolves
  }

  // =========================================================================
  // A — zero lines
  // =========================================================================
  group('A: zero lines', () {
    // P9 follow-up #1 fixed the dead end this probe used to reproduce: edit
    // mode now KEEPS the totals bar at zero lines, explains the disabled save
    // and never lets the last removal become an un-signalable state. The
    // assertions below are the GUARANTEE, and they still have teeth: they fail
    // if the bar vanishes again OR if the save button goes live with no lines.
    testWidgets('EDIT mode keeps the bar, explains the disabled save, and '
        'writes nothing on close', (tester) async {
      await open(
        tester,
        args: ComposerOpenArgs(
          mode: ComposerMode.editMeal,
          date: '2026-12-19',
          meal: _oneItemMeal(),
        ),
      );

      // claim 2 half: edit mode AUTO-REVEALS the stored name, no tap needed.
      expect(find.byKey(TestKeys.composerName), findsOneWidget);
      expect(find.byKey(TestKeys.composerLine('l1')), findsOneWidget);
      expect(find.byKey(TestKeys.composerTotalsBar), findsOneWidget);
      expect(find.byKey(TestKeys.composerMacros), findsOneWidget);
      expect(find.byKey(TestKeys.composerEmptyHint), findsNothing);
      expect(
        tester
            .widget<FilledButton>(find.byKey(TestKeys.composerSave))
            .onPressed,
        isNotNull,
        reason: 'one line staged → the save is live',
      );

      await tapFinder(tester, find.byKey(TestKeys.composerLineRemove('l1')));
      await tester.pumpAndSettle();

      // THE GUARANTEE: the decision surface survives the last removal.
      expect(
        find.byKey(TestKeys.composerTotalsBar),
        findsOneWidget,
        reason: 'P9 follow-up #1: edit mode keeps the bar at zero lines',
      );
      expect(find.byKey(TestKeys.composerEmptyHint), findsOneWidget);
      expect(find.text('Add at least one item to save'), findsOneWidget);
      expect(
        find.byKey(TestKeys.composerMacros),
        findsNothing,
        reason: 'no "P 0 · C 0 · F 0" noise row',
      );
      final save = tester.widget<FilledButton>(
        find.byKey(TestKeys.composerSave),
      );
      expect(
        save.onPressed,
        isNull,
        reason:
            'zero items is NOT a saveable state (wire 422) — the button '
            'must stay visible but disabled, never live',
      );
      // the hint replaces the strip INSIDE the bar, and the bar is onstage
      expect(
        find.descendant(
          of: find.byKey(TestKeys.composerTotalsBar),
          matching: find.byKey(TestKeys.composerEmptyHint),
        ),
        findsOneWidget,
      );
      // still no delete-meal affordance in the composer (pending owner call)
      expect(find.textContaining('Remove meal'), findsNothing);
      expect(find.byTooltip('Delete meal'), findsNothing);
      expect(find.byKey(TestKeys.composerClose), findsOneWidget);
      expect(find.textContaining('Removed Fruit musli'), findsOneWidget);

      // Undo restores the line AND the live bar (hint gone, save enabled).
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

      // Leaving with the last item removed still writes NOTHING: the visible
      // disabled save is a signal, not a back door into an empty meal.
      await tapFinder(tester, find.byKey(TestKeys.composerLineRemove('l1')));
      await tester.pumpAndSettle();
      await tapFinder(tester, find.byKey(TestKeys.composerClose));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerSheet), findsNothing);
      verifyNever(() => meals.patchMeal(any(), any()));
      verifyNever(() => meals.deleteMeal(any()));
      final raw = (await SharedPreferences.getInstance()).getString(
        ComposerDraftStore.keyFor('admin', '2026-12-19', ''),
      );
      expect(raw, isNull, reason: 'edit mode cancel = discard');
    });

    testWidgets(
      'CREATE mode: zero lines offers no save (intended); the bar returns '
      'with the first line',
      (tester) async {
        await open(tester);
        expect(find.byKey(TestKeys.composerTotalsBar), findsNothing);
        expect(
          find.byKey(TestKeys.composerSave, skipOffstage: false),
          findsNothing,
        );
        await addLine(tester);
        expect(find.byKey(TestKeys.composerTotalsBar), findsOneWidget);
        expect(find.byKey(TestKeys.composerSave), findsOneWidget);
      },
    );

    testWidgets(
      'the disclosure AUTO-REVEALS on a restored draft that carries a name',
      (tester) async {
        final draft = ComposerDraft(
          date: '2026-12-19',
          slot: '',
          savedAt: '13:42',
          savedOn: '2026-12-19',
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
        await open(
          tester,
          prefs: {
            ComposerDraftStore.keyFor('admin', '2026-12-19', ''): jsonEncode(
              draft,
            ),
          },
        );
        expect(find.byKey(TestKeys.composerName), findsNothing);
        await tapFinder(tester, find.byKey(TestKeys.draftRestore));
        await tester.pumpAndSettle();
        expect(find.byKey(TestKeys.composerName), findsOneWidget);
        expect(fieldValue(tester, TestKeys.composerName), 'Kept lunch');
      },
    );
  });

  // =========================================================================
  // A2 — do the TEMPLATE modes strand the same way? They DID, and follow-up
  // #1 CLOSED the gap: the bar rule is `lines.isNotEmpty || mode == editMeal
  // || mode == templateEdit` — editing a STORED thing never loses its
  // decision surface. `templateCreate` deliberately stays bar-less at zero
  // lines (nothing staged, nothing to save).
  // =========================================================================
  group('A2: template modes', () {
    final oneLineTemplate = Recipe(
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

    Future<void> openTemplate(
      WidgetTester tester, {
      required ComposerMode mode,
      Recipe? template,
    }) => pumpScreen(
      // mirrors TemplateComposerScreen._host (template_composer_screen.dart
      // :75-88): a Scaffold + back-chevron AppBar around the embedded host.
      // The Scaffold is REQUIRED — the composer's undo snackbars call
      // ScaffoldMessenger.of(context) and need a descendant Scaffold.
      tester,
      Scaffold(
        appBar: AppBar(),
        body: ComposerHost(
          args: ComposerOpenArgs(mode: mode, template: template),
        ),
      ),
      meals: meals,
      foods: foods,
      recipes: recipes,
    );

    testWidgets('templateEdit with ONE line: removing it KEEPS the decision '
        'surface — bar, explaining hint, disabled save (the stranding this '
        'probe once documented is FIXED, follow-up #1 covers templateEdit)', (
      tester,
    ) async {
      await openTemplate(
        tester,
        mode: ComposerMode.templateEdit,
        template: oneLineTemplate,
      );
      expect(find.byKey(TestKeys.composerTitle), findsOneWidget);
      expect(find.text('Edit My Meal'), findsOneWidget);
      expect(find.byKey(TestKeys.composerLine('l1')), findsOneWidget);
      expect(find.byKey(TestKeys.composerTotalsBar), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(TestKeys.composerSave))
            .onPressed,
        isNotNull,
      );

      await tapFinder(tester, find.byKey(TestKeys.composerLineRemove('l1')));
      await tester.pumpAndSettle();

      // THE ANSWER (post-fix): the edit-surface rule covers templateEdit.
      expect(
        find.byKey(TestKeys.composerTotalsBar),
        findsOneWidget,
        reason: 'a stored My Meal keeps its bar at zero ingredients',
      );
      expect(find.byKey(TestKeys.composerEmptyHint), findsOneWidget);
      expect(find.byKey(TestKeys.composerMacros), findsNothing);
      expect(
        tester
            .widget<FilledButton>(find.byKey(TestKeys.composerSave))
            .onPressed,
        isNull,
        reason:
            'zero ingredients is not saveable — the disabled button IS '
            'the signal (no delete-template affordance added: the owner '
            'decision is still pending)',
      );
      expect(find.textContaining('Remove meal'), findsNothing);
      expect(
        find.byKey(TestKeys.composerClose),
        findsNothing,
        reason: 'the embedded host has no X (P7a) — the page back chevron is its exit',
      );

      // and the stranded state writes nothing
      expect(recipes.updatedId, isNull);
      expect(recipes.deleteCalls, 0);
    });

    testWidgets('templateCreate: zero lines shows no bar (INTENDED — creating '
        'an empty template has nothing to decide; the edit-surface rule '
        'deliberately does NOT extend here); the bar returns with the first '
        'line', (tester) async {
      await openTemplate(tester, mode: ComposerMode.templateCreate);
      expect(find.byKey(TestKeys.composerTotalsBar), findsNothing);
      expect(
        find.byKey(TestKeys.composerSave, skipOffstage: false),
        findsNothing,
      );
      await enterTextAt(tester, TestKeys.composerSearch, 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tapFinder(tester, find.byKey(TestKeys.composerFoodResult(0)));
      await tapFinder(
        tester,
        find.byKey(TestKeys.composerExpansionAdd('food-7')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerTotalsBar), findsOneWidget);
      expect(find.byKey(TestKeys.composerSave), findsOneWidget);
      // and removing it returns to the intended bar-less CREATE state (this
      // is NOT the stranded-edit bug: nothing was ever stored here)
      await tapFinder(tester, find.byKey(TestKeys.composerLineRemove('l1')));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerTotalsBar), findsNothing);
    });
  });

  // =========================================================================
  // C — offstaged host route
  // =========================================================================
  group('C: offstage host', () {
    testWidgets(
      'the opaque pushed route OFFSTAGES the host (host findsNothing while '
      'the composer is open — the vacuity hazard is real)',
      (tester) async {
        await open(tester);
        expect(find.text('HOST_MARKER'), findsNothing);
        expect(find.text('HOST_MARKER', skipOffstage: false), findsOneWidget);
        expect(find.byKey(const Key('open_composer')), findsNothing);
        expect(
          find.byKey(const Key('open_composer'), skipOffstage: false),
          findsOneWidget,
        );
        // after the pop the host is onstage again → post-pop host assertions
        // (e.g. the logged-meal snack, the refreshed tile) stay honest.
        await tapFinder(tester, find.byKey(TestKeys.composerClose));
        await tester.pumpAndSettle();
        expect(find.text('HOST_MARKER'), findsOneWidget);
      },
    );

    testWidgets('the wide dialog path does NOT offstage the host (asymmetry)', (
      tester,
    ) async {
      await open(tester, surface: const Size(1200, 900));
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
      expect(find.text('HOST_MARKER'), findsOneWidget);
    });
  });

  // =========================================================================
  // D — ladder
  // =========================================================================
  group('D: ladder on a pushed route', () {
    testWidgets(
      'the close X skips the intermediate rungs and KEEPS the draft',
      (tester) async {
        await open(tester);
        await addLine(tester);
        // open the LINE expansion so the X has an intermediate rung to skip
        await tapFinder(
          tester,
          find.descendant(
            of: find.byKey(TestKeys.composerLine('l1')),
            matching: find.byType(ListTile),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(TestKeys.composerExpansionGrams('line-l1')),
          findsOneWidget,
        );
        await tapFinder(tester, find.byKey(TestKeys.composerClose));
        await tester.pumpAndSettle();
        expect(find.byKey(TestKeys.composerSheet), findsNothing);
        expect(find.text('Draft kept — reopen'), findsOneWidget);
        final raw = (await SharedPreferences.getInstance()).getString(
          ComposerDraftStore.keyFor('admin', '2026-12-19', ''),
        );
        expect(raw, isNotNull);
        expect(jsonDecode(raw!)['lines'], hasLength(1));
      },
    );

    testWidgets('rung 1 still dismisses the KEYBOARD first (page stays)', (
      tester,
    ) async {
      await open(tester);
      await tapFinder(tester, find.byKey(TestKeys.composerDetailsToggle));
      await tapFinder(tester, find.byKey(TestKeys.composerName));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
      final editable = tester.widget<EditableText>(
        find.descendant(
          of: find.byKey(TestKeys.composerName),
          matching: find.byType(EditableText),
        ),
      );
      expect(editable.focusNode.hasFocus, isFalse);
    });

    testWidgets(
      'two back presses in one frame = ONE pop; the host survives, one snack',
      (tester) async {
        await open(tester);
        await addLine(tester);
        // addLine leaves NO expansion open (the search expansion is cleared by
        // the add), so the only thing standing between the presses and the
        // draft rung is focus — release it.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        expect(
          find.byKey(TestKeys.composerExpansionGrams('line-l1')),
          findsNothing,
        );

        await tester.binding.handlePopRoute();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byKey(TestKeys.composerSheet), findsNothing);
        expect(find.text('Draft kept — reopen'), findsOneWidget);
        // exactly one route consumed: the host is back onstage
        expect(find.byKey(const Key('open_composer')), findsOneWidget);
        expect(find.text('HOST_MARKER'), findsOneWidget);
      },
    );

    testWidgets('back during an in-flight save is refused (busy gate)', (
      tester,
    ) async {
      final gate = Completer<Meal>();
      when(() => meals.createMealV2(any())).thenAnswer((_) => gate.future);
      await open(tester);
      await addLine(tester);
      await tapSave(tester); // the POST is in flight (busy)
      // NOTE finite pumps only: the busy spinner never settles.
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 120));
      expect(
        find.byKey(TestKeys.composerSheet),
        findsOneWidget,
        reason: 'F4/B4: back during a save-in-flight is refused',
      );
      gate.complete(
        Meal.fromJson({'id': 5, 'date': '2026-12-19', 'name': 'Lunch'}),
      );
      // (the pop was refused while busy; now the POST lands)
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(find.byKey(TestKeys.composerSheet), findsNothing);
      expect(find.text('Meal logged'), findsOneWidget);
    });
  });

  // =========================================================================
  // E — save end-to-end through the pushed route
  // =========================================================================
  group('E: save flow', () {
    testWidgets(
      'add → bar appears → save: 250 ms dismiss window, pop, CALLER-scope '
      'snackbar, Undo deletes the meal',
      (tester) async {
        await open(tester);
        await addLine(tester);
        expect(find.byKey(TestKeys.composerTotalsBar), findsOneWidget);
        expect(find.text('1 item ·'), findsOneWidget);

        await tapSave(tester);
        await tester.pump(const Duration(milliseconds: 240));
        expect(
          find.byKey(TestKeys.composerSheet),
          findsOneWidget,
          reason: 'dismissAfterSave is 250 ms — still on the page at 240',
        );
        await tester.pump(const Duration(milliseconds: 30));
        await tester.pumpAndSettle();

        // page gone, HOST onstage, snack rendered by the caller's messenger
        expect(find.byKey(TestKeys.composerSheet), findsNothing);
        expect(find.text('HOST_MARKER'), findsOneWidget);
        expect(find.text('Meal logged'), findsOneWidget);
        expect(find.byKey(TestKeys.loggedUndo), findsOneWidget);
        expect(find.byKey(TestKeys.loggedSaveAsTemplate), findsOneWidget);
        verify(() => meals.createMealV2(any())).called(1);

        await tapFinder(tester, find.byKey(TestKeys.loggedUndo));
        await tester.pumpAndSettle();
        verify(() => meals.deleteMeal(5)).called(1);
      },
    );

    testWidgets('EDIT mode save PATCHes and the caller shows "Meal updated"', (
      tester,
    ) async {
      await open(
        tester,
        args: ComposerOpenArgs(
          mode: ComposerMode.editMeal,
          date: '2026-12-19',
          meal: _oneItemMeal(),
        ),
      );
      await tapFinder(tester, find.byKey(TestKeys.composerManualAdd));
      await enterTextAt(tester, TestKeys.manualLineLabel, 'Beans');
      await enterTextAt(tester, TestKeys.manualLineCalories, '123');
      await tapFinder(tester, find.byKey(TestKeys.manualLineAdd));
      await tester.pumpAndSettle();
      expect(find.text('2 items ·'), findsOneWidget);
      await tapFinder(tester, find.byKey(TestKeys.composerSave));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerSheet), findsNothing);
      verify(() => meals.patchMeal(41, any())).called(1);
      expect(find.text('Meal updated'), findsOneWidget);
    });
  });

  // =========================================================================
  // B / F — rect budget + embedded host chrome
  // =========================================================================
  group('P9 structure', () {
    testWidgets(
      '400x560: full-screen rect, search PINNED outside the list, 3 full '
      'result rows onstage without scrolling',
      (tester) async {
        when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
            .thenAnswer(
              (_) async => FoodSearchPage(
                total: 4,
                items: [
                  for (final id in const [7, 8, 9, 11]) _food(id: id),
                ],
              ),
            );
        await open(tester, surface: const Size(400, 560));

        // (1) the surface owns the WHOLE viewport (pushed route, no sheet)
        expect(find.byType(BottomSheet), findsNothing);
        expect(
          tester.getRect(find.byKey(TestKeys.composerSheet)),
          const Rect.fromLTRB(0, 0, 400, 560),
        );

        // (2) optional fields + zero-line totals bar absent
        expect(find.byKey(TestKeys.composerName), findsNothing);
        expect(find.byKey(const Key('composer_notes')), findsNothing);
        expect(find.byKey(TestKeys.composerTotalsBar), findsNothing);

        await enterTextAt(tester, TestKeys.composerSearch, 'musli');
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        // (3) the search field is PINNED: not a descendant of any ListView
        expect(
          find.ancestor(
            of: find.byKey(TestKeys.composerSearch),
            matching: find.byType(ListView),
          ),
          findsNothing,
          reason: 'P9 claim 5: the search sits OUTSIDE the ListView',
        );
        final search = tester.getRect(find.byKey(TestKeys.composerSearch));
        expect(search.top, greaterThanOrEqualTo(0));
        expect(search.bottom, lessThanOrEqualTo(560));

        // (4) RECT containment for result rows — no ensureVisible involved
        var full = 0;
        for (var i = 0; i < 4; i++) {
          final r = tester.getRect(find.byKey(TestKeys.composerFoodResult(i)));
          if (r.top >= 0 && r.bottom <= 560) full++;
        }
        expect(full, greaterThanOrEqualTo(3), reason: 'P9 claim: results fit');
      },
    );

    testWidgets(
      'KEYBOARD probe (not covered by the suite): with a simulated 300 dp '
      'soft keyboard on a 400x560 page, how much of the list survives?',
      (tester) async {
        when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
            .thenAnswer(
              (_) async => FoodSearchPage(
                total: 4,
                items: [
                  for (final id in const [7, 8, 9, 11]) _food(id: id),
                ],
              ),
            );
        await open(tester, surface: const Size(400, 560));
        // the owner's actual condition: a soft keyboard eating the bottom band
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();

        await enterTextAt(tester, TestKeys.composerSearch, 'musli');
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        final aboveKeyboard = 560.0 - 300.0; // the band the user can see
        final search = tester.getRect(find.byKey(TestKeys.composerSearch));
        final tops = <double>[];
        for (var i = 0; i < 4; i++) {
          final r = tester.getRect(find.byKey(TestKeys.composerFoodResult(i)));
          tops.add(r.top);
        }
        // The PINNED search must stay reachable (this is what the sheet could
        // not guarantee: it lived inside the scroll view).
        expect(search.bottom, lessThanOrEqualTo(aboveKeyboard));
        // The list keeps a NON-ZERO viewport above the keyboard (the sheet had
        // none), and the first row starts inside it.
        final list = tester.getRect(
          find
              .descendant(
                of: find.byKey(TestKeys.composerSheet),
                matching: find.byType(Scrollable),
              )
              .last,
        );
        expect(
          list.height,
          greaterThan(0),
          reason: 'the results area survived the keyboard',
        );
        expect(
          tops.first,
          lessThan(aboveKeyboard),
          reason: 'row 0 begins above the keyboard',
        );

        // Same measurement on a REALISTIC phone height (412x915, the owner's
        // band was ~340 dp inside the old 92 % sheet).
        tester.view.viewInsets = const FakeViewPadding(bottom: 0);
        await tester.pumpAndSettle();
        tester.view.physicalSize = const Size(412, 915);
        await tester.pumpAndSettle();
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pumpAndSettle();
        const band915 = 915.0 - 300.0;
        var full915 = 0;
        for (var i = 0; i < 4; i++) {
          final r = tester.getRect(find.byKey(TestKeys.composerFoodResult(i)));
          if (r.top >= 0 && r.bottom <= band915) full915++;
        }
        expect(full915, greaterThanOrEqualTo(3));
      },
    );

    testWidgets(
      'ONE header row holds X + title; ONE merged chip holds day·time·type; '
      'the old rows are gone',
      (tester) async {
        await open(tester);
        final row = find.ancestor(
          of: find.byKey(TestKeys.composerClose),
          matching: find.byType(Row),
        );
        expect(
          find.descendant(
            of: row,
            matching: find.byKey(TestKeys.composerTitle),
          ),
          findsOneWidget,
          reason: 'P9 claim 4: the X shares the header row',
        );
        final chip = tester.widget<ActionChip>(
          find.byKey(TestKeys.composerTimeChip),
        );
        final label = (chip.label as Text).data ?? '';
        // create mode with NO slot seeds the live clock, so the time/type
        // pieces are asserted by SHAPE, not by a fixed value ('Other' is the
        // type outside the meal bands, e.g. after 21:00).
        expect(
          label,
          matches(
            RegExp(
              r'^Dec 19 · \d{2}:\d{2} · (Breakfast|Lunch|Snack|Dinner|Other)$',
            ),
          ),
          reason: 'the ONE chip carries day + time + type',
        );
        expect(find.text('Logging to Dec 19'), findsNothing);
        expect(find.byKey(TestKeys.composerDetailsToggle), findsOneWidget);
      },
    );

    testWidgets('B(iii): the same 400x560 budget holds with NO ensureVisible '
        'anywhere (raw enterText, raw rects)', (tester) async {
      when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
          .thenAnswer(
            (_) async => FoodSearchPage(
              total: 4,
              items: [
                for (final id in const [7, 8, 9, 11]) _food(id: id),
              ],
            ),
          );
      await open(tester, surface: const Size(400, 560));
      // raw: no ensureVisible, no tapFinder, no scrolling helper of any kind
      await tester.enterText(find.byKey(TestKeys.composerSearch), 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      final search = tester.getRect(find.byKey(TestKeys.composerSearch));
      var full = 0;
      for (var i = 0; i < 4; i++) {
        final r = tester.getRect(find.byKey(TestKeys.composerFoodResult(i)));
        if (r.top >= 0 && r.bottom <= 560) full++;
      }
      expect(search.top, greaterThanOrEqualTo(0));
      expect(search.bottom, lessThanOrEqualTo(560));
      expect(full, greaterThanOrEqualTo(3));
    });

    testWidgets('e2e helper CONTRACT with the search pinned above the list: '
        'reveal() reaches a result row that starts below the fold', (
      tester,
    ) async {
      // This probe used to pin a FRAMEWORK INTERNAL — that the FIRST onstage
      // Scrollable is the SearchBar's own text scrollable — as the reason
      // reveal() needs its ListView selector. A Flutter upgrade can reorder
      // internal scrollables while the helper still works, so the permanent
      // pin is the BEHAVIOUR: at the smallest e2e surface, reveal() must
      // bring a below-fold composer row onstage.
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
      await open(tester, surface: const Size(400, 420));
      await enterTextAt(tester, TestKeys.composerSearch, 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      final deep = find.byKey(TestKeys.composerFoodResult(7));
      expect(
        tester.getRect(deep).bottom,
        greaterThan(420),
        reason: 'the target genuinely starts below the fold',
      );
      await reveal(tester, deep);
      expect(
        tester.getRect(deep).bottom,
        lessThanOrEqualTo(420),
        reason:
            'reveal() reaches a below-fold composer row while the search '
            'field is pinned above the list — the e2e contract',
      );
    });

    testWidgets('reveal() follow-up #4 verdict: composer rows are Column '
        'children (never lazily unbuilt), so the selector swap is DEFENSIVE, '
        'and the shipped helper still scrolls a below-fold row into view', (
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
      await open(tester, surface: const Size(400, 420));
      await enterTextAt(tester, TestKeys.composerSearch, 'musli');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();

      // (1) NOTHING in the composer is lazily unbuilt: the sections are
      // Column children of one ListView item, so all 8 rows exist immediately.
      final built = [
        for (var i = 0; i < 8; i++)
          find.byKey(TestKeys.composerFoodResult(i)).evaluate().length,
      ];
      final belowFold = [
        for (var i = 0; i < 8; i++)
          if (tester
                  .getRect(find.byKey(TestKeys.composerFoodResult(i)))
                  .bottom >
              420)
            i,
      ];
      // (2) the RETIRED selector, called on a BUILT target: dragUntilVisible
      // only drags `while (maxIteration > 0 && finder.evaluate().isEmpty)` and
      // then ALWAYS calls Scrollable.ensureVisible — so the `scrollable:`
      // argument is inert here and the row comes on stage anyway.
      final row7 = find.byKey(TestKeys.composerFoodResult(7));
      final beforeRetired = tester.getRect(row7);
      await tester.scrollUntilVisible(
        row7,
        200,
        maxScrolls: 20,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle(); // ensureVisible needs a frame to show
      final afterRetired = tester.getRect(row7);

      // (3) the SHIPPED helper is then a safety net, not a behaviour change.
      await reveal(tester, row7);
      final afterReveal = tester.getRect(row7);
      expect(built.every((n) => n == 1), isTrue);
      expect(belowFold, isNotEmpty, reason: 'row 7 starts below the fold');
      expect(
        beforeRetired.bottom,
        greaterThan(420),
        reason: 'the deep row genuinely starts off-screen',
      );
      expect(
        afterRetired.bottom,
        lessThanOrEqualTo(420),
        reason:
            'a BUILT target is revealed by Scrollable.ensureVisible, so '
            'the retired selector could not have broken reveal() today',
      );
      expect(afterReveal.bottom, lessThanOrEqualTo(420));
    });
    testWidgets(
      'e2e reveal() (fixed helper: last onstage ListView) still reaches the '
      'composer doors at both e2e surfaces',
      (tester) async {
        for (final surface in const [Size(500, 1400), Size(400, 560)]) {
          await open(tester, surface: surface);
          await enterTextAt(tester, TestKeys.composerSearch, 'musli');
          await tester.pump(const Duration(milliseconds: 350));
          await tester.pumpAndSettle();
          final door = find.byKey(TestKeys.composerManualAdd);
          Object? err;
          try {
            await reveal(tester, door);
          } on Object catch (e) {
            err = e;
          }
          expect(
            err,
            isNull,
            reason: 'the e2e helper must reach the manual door at $surface',
          );
          expect(
            tester.getRect(door).bottom,
            lessThanOrEqualTo(surface.height + 1),
            reason: 'after reveal() the door is onstage at $surface',
          );
          await tapFinder(tester, find.byKey(TestKeys.composerClose));
          await tester.pumpAndSettle();
        }
      },
    );

    testWidgets('vacuity probe: a route pushed ABOVE the composer leaves it '
        'mounted but offstage', (tester) async {
      await open(tester);
      await tapFinder(tester, find.byKey(TestKeys.composerScan));
      await tester.pumpAndSettle();
      final onstage = find.byKey(TestKeys.composerSheet).evaluate().length;
      final mounted = find
          .byKey(TestKeys.composerSheet, skipOffstage: false)
          .evaluate()
          .length;
      expect(find.text('stub:/scan?pick=1'), findsOneWidget);
      expect(
        mounted,
        1,
        reason:
            'the composer survives under the scan route, so the suite\'s '
            '`composerSheet findsNothing` proves only "not onstage"',
      );
      expect(onstage, 0);
    });

    testWidgets('F: an embedded ComposerHost shows no X, no disclosure, keeps '
        'name/servings/description and drops the time chip', (tester) async {
      await pumpScreen(
        tester,
        const ComposerHost(
          args: ComposerOpenArgs(
            mode: ComposerMode.templateCreate,
            date: '2026-12-19',
          ),
        ),
        meals: meals,
        foods: foods,
        recipes: recipes,
      );
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
      expect(find.byKey(TestKeys.composerClose), findsNothing);
      expect(find.byKey(TestKeys.composerDetailsToggle), findsNothing);
      expect(find.byKey(TestKeys.composerName), findsOneWidget);
      expect(find.byKey(TestKeys.composerServings), findsOneWidget);
      expect(find.byKey(TestKeys.composerDescription), findsOneWidget);
      expect(find.byKey(TestKeys.composerTimeChip), findsNothing);
      // DISAMBIGUATION (follow-up #1 closure): this bar-less zero-line state
      // is the PINNED templateCREATE contract — the edit-surface rule keeps
      // the bar at zero lines only for stored things (editMeal, templateEdit).
      expect(find.byKey(TestKeys.composerTotalsBar), findsNothing);
    });
  });
}
