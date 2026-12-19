import 'dart:async';
import 'dart:convert';

import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/data/repositories/food_repository.dart';
import 'package:dietapp/data/repositories/meal_repository.dart';
import 'package:dietapp/data/repositories/recipes_repository.dart';
import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/domain/models/food_history.dart';
import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/domain/models/meal_item.dart';
import 'package:dietapp/domain/models/recipe.dart';
import 'package:dietapp/features/composer/composer_common.dart';
import 'package:dietapp/features/composer/composer_controller.dart';
import 'package:dietapp/features/composer/composer_draft.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/recipes_fakes.dart';

Food _food({int id = 7, double? serving}) => Food.fromJson({
  'id': id,
  'description': 'Fruit musli',
  'calories': 360.0,
  'protein': 9.0,
  'carbs': 66.0,
  'fat': 6.0,
  if (serving != null)
    'portion_options': [
      {'key': 'serving', 'grams': serving},
    ],
});

FoodSearchPage _page({
  List<Food> items = const [],
  int total = 0,
  List<Map<String, dynamic>> recent = const [],
}) => FoodSearchPage.fromJson({
  'items': [
    for (final f in items)
      {
        'id': f.id,
        'description': f.description,
        'calories': f.calories,
        'protein': f.protein,
        'carbs': f.carbs,
        'fat': f.fat,
      },
  ],
  'total': total,
  if (recent.isNotEmpty) 'history': {'recent_items': recent},
}, history: true); // searchWithHistory always parses with the flag on

void main() {
  late MockFoodRepository foods;
  late MockMealRepository meals;
  late FakeRecipesRepository recipes;

  setUpAll(() {
    registerFallbacks();
    registerFallbackValue(<String, dynamic>{});
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    foods = MockFoodRepository();
    meals = MockMealRepository();
    recipes = FakeRecipesRepository();
    when(() => meals.deleteMeal(any())).thenAnswer((_) async {});
    when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
        .thenAnswer((_) async => _page());
  });

  ProviderContainer container({
    ComposerOpenArgs args = const ComposerOpenArgs(
      mode: ComposerMode.create,
      date: '2026-12-19',
    ),
    DateTime Function()? now,
  }) {
    final c = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith(
          () => AuthNotifier(
            const AuthState(
              baseUrl: 'http://test.local',
              token: 'jwt-token',
              username: 'alice',
              role: 'user',
            ),
          ),
        ),
        composerArgsProvider.overrideWithValue(args),
        composerControllerProvider.overrideWith(
          () => ComposerController(
            now: now ?? (() => DateTime(2026, 12, 19, 13, 42)),
          ),
        ),
        foodRepositoryProvider.overrideWithValue(foods),
        mealRepositoryProvider.overrideWithValue(meals),
        recipesRepositoryProvider.overrideWithValue(recipes),
      ],
    );
    // The real sheets WATCH the controller; mirror that here, or the
    // autoDispose element would be reclaimed between reads.
    final sub = c.listen(composerControllerProvider, (_, _) {});
    addTearDown(c.dispose);
    addTearDown(sub.close); // runs FIRST (LIFO): close before dispose
    return c;
  }

  ComposerController controller(ProviderContainer c) =>
      c.read(composerControllerProvider.notifier);

  group('header / time', () {
    test('slot seeds the default time; clock fills the rest', () {
      final c = container(
        args: const ComposerOpenArgs(
          mode: ComposerMode.create,
          date: '2026-12-19',
          slot: 'dinner',
        ),
      );
      expect(c.read(composerControllerProvider).time, '19:00');
      final plain = container();
      expect(plain.read(composerControllerProvider).time, '13:42');
    });

    test('setTime re-derives the type and suggests the name until typed', () {
      final c = container();
      final ctl = controller(c);
      ctl.setTime('08:00');
      var s = c.read(composerControllerProvider);
      expect(s.slot, 'breakfast');
      expect(s.name, 'Breakfast'); // untouched name follows the suggestion
      ctl.setName('My bowl');
      ctl.setTime('13:00');
      s = c.read(composerControllerProvider);
      expect(s.slot, 'lunch');
      expect(s.name, 'My bowl'); // the user's name is theirs now
    });

    test('a malformed time never overwrites the valid one', () {
      final c = container();
      controller(c).setTime('25:99');
      expect(c.read(composerControllerProvider).slot, isNot('lunch'));
    });
  });

  group('search', () {
    test(
      'the min-3 gate keeps the network out; the debounce fires once',
      () async {
        final c = container();
        final ctl = controller(c);
        ctl.queryChanged('mu');
        await Future<void>.delayed(const Duration(milliseconds: 350));
        verifyNever(
          () => foods.searchWithHistory(any(), limit: any(named: 'limit')),
        );
        ctl.queryChanged('musli');
        // not before the 300 ms window closes
        verifyNever(
          () => foods.searchWithHistory(any(), limit: any(named: 'limit')),
        );
        await Future<void>.delayed(const Duration(milliseconds: 350));
        verify(() => foods.searchWithHistory('musli', limit: 20)).called(1);
      },
    );

    test(
      'one round trip carries items AND history into the recents cache',
      () async {
        when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
            .thenAnswer(
              (_) async => _page(
                items: [_food()],
                total: 1,
                recent: [
                  {
                    'label': 'Oats',
                    'unit': 'g',
                    'grams': 80,
                    'uses': 4,
                    'snapshot': {'calories': 380},
                  },
                ],
              ),
            );
        final c = container();
        final ctl = controller(c);
        ctl.queryChanged('musli');
        await Future<void>.delayed(const Duration(milliseconds: 350));
        final state = c.read(composerControllerProvider);
        expect(state.results?.items.single.id, 7);
        expect(state.results?.recentItems.single.label, 'Oats');
        final cached = c.read(composerRecentsCacheProvider);
        expect(cached?.recentItems.single.label, 'Oats');
      },
    );

    test(
      'every keystroke RESTARTS the debounce — one request, the last text',
      () async {
        final c = container();
        final ctl = controller(c);
        ctl.queryChanged('mus');
        await Future<void>.delayed(const Duration(milliseconds: 150));
        ctl.queryChanged('muss'); // still typing: the pending fire is replaced
        await Future<void>.delayed(const Duration(milliseconds: 150));
        ctl.queryChanged('musli');
        verifyNever(
          () => foods.searchWithHistory(any(), limit: any(named: 'limit')),
        );
        await Future<void>.delayed(const Duration(milliseconds: 350));
        verify(() => foods.searchWithHistory('musli', limit: 20))
            .called(1); // exactly one, for the final text
      },
    );

    test(
      'trigram-less input never hits the network, whatever the length',
      () async {
        final c = container();
        final ctl = controller(c);
        ctl.queryChanged('---');
        await Future<void>.delayed(const Duration(milliseconds: 400));
        ctl.queryChanged(
          'ab.+-',
        ); // long enough, but no 3-char alphanumeric run
        await Future<void>.delayed(const Duration(milliseconds: 400));
        verifyNever(
          () => foods.searchWithHistory(any(), limit: any(named: 'limit')),
        );
      },
    );

    test(
      'F-3: a successful /foods/history ALWAYS replaces the coat '
      '(different content AND the empty answer), a failure keeps it',
      () async {
        final c = container();
        // coat from a search fusion (alice)
        c
            .read(composerRecentsCacheProvider.notifier)
            .remember(
              _page(
                recent: const [
                  {
                    'label': 'Coated oats',
                    'unit': 'g',
                    'grams': 80,
                    'uses': 2,
                    'snapshot': {'calories': 380},
                  },
                ],
              ),
              'alice',
            );

        // 1) endpoint answers DIFFERENT content -> replaces
        when(() => foods.fetchHistory()).thenAnswer(
          (_) async => const FoodHistory(
            recentItems: [
              RecentItem(
                label: 'Fresh kefir',
                unit: 'g',
                grams: 200,
                uses: 7,
                per100: {'calories': 40},
              ),
            ],
          ),
        );
        await controller(c).loadRecents();
        expect(
          c.read(composerRecentsCacheProvider)?.recentItems.single.label,
          'Fresh kefir',
        );

        // 2) endpoint answers EMPTY -> the coat is gone (server authoritative)
        when(() => foods.fetchHistory())
            .thenAnswer((_) async => const FoodHistory());
        await controller(c).loadRecents();
        expect(c.read(composerRecentsCacheProvider), isNull);

        // 3) fetch FAILS after a fresh coat -> coat survives untouched
        c
            .read(composerRecentsCacheProvider.notifier)
            .remember(
              _page(
                recent: const [
                  {'label': 'Kept rice', 'unit': 'g', 'grams': 150, 'uses': 1},
                ],
              ),
              'alice',
            );
        when(() => foods.fetchHistory()).thenThrow(ApiException('offline'));
        await controller(c).loadRecents();
        expect(
          c.read(composerRecentsCacheProvider)?.recentItems.single.label,
          'Kept rice',
        );
      },
    );

    test(
      'submit cancels the pending debounce and searches exactly once',
      () async {
        final c = container();
        final ctl = controller(c);
        ctl.queryChanged('musli');
        await Future<void>.delayed(const Duration(milliseconds: 100));
        ctl.submitSearch('musli');
        await Future<void>.delayed(const Duration(milliseconds: 400));
        verify(() => foods.searchWithHistory('musli', limit: 20))
            .called(1); // not twice: the armed timer was cancelled
      },
    );

    test(
      'a stale answer never overwrites a newer one (generation guard)',
      () async {
        final first = Completer<FoodSearchPage>();
        final second = Completer<FoodSearchPage>();
        var calls = 0;
        when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
            .thenAnswer((_) async {
              calls++;
              return calls == 1 ? first.future : second.future;
            });
        final c = container();
        final ctl = controller(c);
        ctl.queryChanged('aaaa');
        await Future<void>.delayed(const Duration(milliseconds: 320));
        ctl.queryChanged('bbbb');
        await Future<void>.delayed(const Duration(milliseconds: 320));
        second.complete(_page(items: [_food(id: 2)], total: 1));
        await tester_settle();
        first.complete(_page(items: [_food(id: 1)], total: 1));
        await tester_settle();
        final state = c.read(composerControllerProvider);
        expect(state.results?.items.single.id, 2);
        expect(state.searching, isFalse);
      },
    );

    test('a failing search surfaces a message, not a crash', () async {
      when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
          .thenThrow(ApiException('Network down'));
      final c = container();
      final ctl = controller(c);
      ctl.queryChanged('musli');
      await Future<void>.delayed(const Duration(milliseconds: 350));
      final state = c.read(composerControllerProvider);
      expect(state.searchError, contains('Network down'));
    });
  });

  group('accordion + adds', () {
    test('exactly one expansion; re-expanding restores the unsaved grams', () {
      final c = container();
      final ctl = controller(c);
      ctl.toggleExpand('food:7', seedGrams: '100');
      ctl.setGramsDraft('food:7', '135');
      ctl.toggleExpand('recent:0', seedGrams: '80');
      var s = c.read(composerControllerProvider);
      expect(s.expanded, 'recent:0');
      ctl.toggleExpand('food:7');
      s = c.read(composerControllerProvider);
      expect(s.expanded, 'food:7');
      expect(s.gramsDrafts['food:7'], '135');
    });

    test('add keeps the expansion open; a second (+) is a SECOND line', () {
      final c = container();
      final ctl = controller(c);
      ctl.toggleExpand('food:7', seedGrams: '100');
      expect(ctl.addFoodLine(_food(), '100'), isTrue);
      expect(ctl.addFoodLine(_food(), '50'), isTrue);
      final s = c.read(composerControllerProvider);
      expect(s.lines.length, 2);
      expect(s.lines.map((l) => l.grams), [100, 50]);
      expect(s.expanded, 'food:7'); // stays open
      expect(s.pulseLineKey, s.lines.last.key);
    });

    test('bad grams are refused and the editor keeps its text', () {
      final c = container();
      final ctl = controller(c);
      ctl.toggleExpand('food:7', seedGrams: '100');
      expect(ctl.addFoodLine(_food(), '0'), isFalse);
      expect(ctl.addFoodLine(_food(), 'abc'), isFalse);
      expect(ctl.addFoodLine(_food(), '6000'), isFalse); // > 5000 wire bound
      expect(c.read(composerControllerProvider).lines, isEmpty);
    });

    test(
      'prefillFromFood (scan re-route) adds at the default portion primed',
      () {
        final c = container();
        controller(c).prefillFromFood(_food(serving: 40));
        final s = c.read(composerControllerProvider);
        expect(s.lines.single.grams, 40); // serving wins over 100 g
        expect(s.expanded, 'line:l1'); // the ROW editor opens, grams ready
        expect(s.gramsDrafts['line:l1'], '40');
      },
    );

    test('recent short-tap adds at the LAST grams; undo drops it again', () {
      final c = container();
      final ctl = controller(c);
      final recent = RecentItem.fromJson({
        'label': 'Oats',
        'unit': 'g',
        'grams': 80,
        'uses': 4,
        'food_id': 10,
      });
      expect(ctl.addRecentLine(recent), isTrue);
      expect(c.read(composerControllerProvider).lines.single.grams, 80);
      ctl.undoLastAdd();
      expect(c.read(composerControllerProvider).lines, isEmpty);
    });

    test('manual lines keep ANY unit; catalog lines only g|ml (B2)', () {
      final c = container();
      final ctl = controller(c);
      ctl.addManualLine(
        label: 'Soup',
        gramsText: '250',
        unit: 'ml',
        caloriesText: '80',
      );
      ctl.addFoodLine(_food(), '100');
      final body = ctl.buildWireBody();
      final items = body['items'] as List;
      final manual = items.firstWhere((e) => (e as Map).containsKey('label'));
      final catalog = items.firstWhere(
        (e) => (e as Map).containsKey('food_id'),
      );
      expect(manual['unit'], 'ml');
      expect(catalog.containsKey('unit'), isFalse); // g default is omitted
      ctl.setLineUnit(c.read(composerControllerProvider).lines.last.key, 'ml');
      final after = ctl.buildWireBody();
      final mlLine = (after['items'] as List).cast<Map>().firstWhere(
        (e) => e.containsKey('food_id'),
      );
      expect(mlLine['unit'], 'ml');
    });
  });

  group('editing / removing', () {
    test('commit updates grams and closes; bad input stays open', () {
      final c = container();
      final ctl = controller(c);
      ctl.addFoodLine(_food(), '100');
      final key = c.read(composerControllerProvider).lines.single.key;
      ctl.toggleExpand('line:$key', seedGrams: '100');
      expect(ctl.commitLineGrams(key, '150'), isTrue);
      var s = c.read(composerControllerProvider);
      expect(s.lines.single.grams, 150);
      expect(s.expanded, isNull);
      ctl.toggleExpand('line:$key', seedGrams: '150');
      expect(ctl.commitLineGrams(key, 'oops'), isFalse);
      s = c.read(composerControllerProvider);
      expect(s.expanded, 'line:$key'); // still in edit mode
    });

    test('swipe-delete restores IN POSITION via undo', () {
      final c = container();
      final ctl = controller(c);
      ctl.addFoodLine(_food(id: 1), '10');
      ctl.addFoodLine(_food(id: 2), '20');
      ctl.addFoodLine(_food(id: 3), '30');
      final middle = c.read(composerControllerProvider).lines[1];
      ctl.removeLine(middle.key);
      expect(c.read(composerControllerProvider).lines.map((l) => l.grams), [
        10,
        30,
      ]);
      expect(ctl.undoRemove(), isTrue);
      expect(c.read(composerControllerProvider).lines.map((l) => l.grams), [
        10,
        20,
        30,
      ]);
    });
  });

  group('wire body (docs/STACK.md §4)', () {
    test('catalog lines send ONLY food_id+grams; free-text their per-100', () {
      final c = container(
        args: const ComposerOpenArgs(
          mode: ComposerMode.create,
          date: '2026-12-19',
        ),
      );
      final ctl = controller(c);
      ctl.addFoodLine(_food(), '100');
      ctl.addManualLine(
        label: 'Soup',
        gramsText: '250',
        unit: 'g',
        caloriesText: '80',
        protein: '5',
      );
      final body = ctl.buildWireBody();
      final items = (body['items'] as List).cast<Map>();
      final catalog = items.first;
      expect(catalog.keys.toSet(), {'food_id', 'grams'});
      final free = items.last;
      expect(free['label'], 'Soup');
      expect(free['calories'], 80);
      expect(free['protein'], 5);
      expect(free.containsKey('carbs'), isFalse); // unset stays absent
      expect(free.containsKey('food_id'), isFalse);
    });

    test('empty name/notes are OMITTED, never sent empty or null', () {
      final c = container();
      controller(c).setName('   ');
      controller(c).setNotes('');
      final body = controller(c).buildWireBody();
      expect(body.containsKey('name'), isFalse);
      expect(body.containsKey('notes'), isFalse);
    });
  });

  group('save', () {
    test(
      'save with zero items is refused with a message (button gate)',
      () async {
        final c = container();
        expect(await controller(c).save(), isFalse);
        expect(
          c.read(composerControllerProvider).error,
          contains('at least one item'),
        );
      },
    );

    test('create POSTs v2; edit PATCHes items-replace', () async {
      final c = container();
      when(
        () => meals.createMealV2(any()),
      ).thenAnswer((_) async => Meal.fromJson({'id': 5, 'date': '2026-12-19'}));
      controller(c).addFoodLine(_food(), '100');
      expect(await controller(c).save(), isTrue);
      var s = c.read(composerControllerProvider);
      expect(s.savedMeal?.id, 5);
      verify(() => meals.createMealV2(any())).called(1);
      verifyNever(() => meals.patchMeal(any(), any()));

      final edit = ProviderContainer(
        overrides: [
          composerArgsProvider.overrideWithValue(
            ComposerOpenArgs(
              mode: ComposerMode.editMeal,
              meal: Meal(
                id: 9,
                date: '2026-12-18',
                time: '09:00',
                mealName: 'Old',
                quantity: 1,
                unit: 'serving',
                calories: 10,
                items: const [],
              ),
            ),
          ),
          composerControllerProvider.overrideWith(ComposerController.new),
          mealRepositoryProvider.overrideWithValue(meals),
          foodRepositoryProvider.overrideWithValue(foods),
        ],
      );
      final editSub = edit.listen(composerControllerProvider, (_, _) {});
      addTearDown(edit.dispose);
      addTearDown(editSub.close);
      when(
        () => meals.patchMeal(any(), any()),
      ).thenAnswer((_) async => Meal.fromJson({'id': 9, 'date': '2026-12-18'}));
      final ec = edit.read(composerControllerProvider.notifier);
      ec.addFoodLine(_food(), '120');
      expect(await ec.save(), isTrue);
      final patch =
          verify(() => meals.patchMeal(9, captureAny())).captured.single
              as Map<String, dynamic>;
      expect((patch['items'] as List).single, {'food_id': 7, 'grams': 120.0});
    });

    test('a server refusal keeps the sheet alive with the message', () async {
      when(() => meals.createMealV2(any()))
          .thenThrow(ApiException('Only 50 items per meal'));
      final c = container();
      controller(c).addFoodLine(_food(), '100');
      expect(await controller(c).save(), isFalse);
      final s = c.read(composerControllerProvider);
      expect(s.error, 'Only 50 items per meal');
      expect(s.saved, isFalse);
    });

    test('undo of the logged meal DELETEs it', () async {
      when(
        () => meals.createMealV2(any()),
      ).thenAnswer((_) async => Meal.fromJson({'id': 5, 'date': '2026-12-19'}));
      final c = container();
      final ctl = controller(c);
      ctl.addFoodLine(_food(), '100');
      await ctl.save();
      await ctl.undoSavedMeal();
      verify(() => meals.deleteMeal(5)).called(1);
    });
  });

  group('templates (date-less wire)', () {
    test('buildTemplate keeps catalog lines ONLY', () {
      final c = container(
        args: const ComposerOpenArgs(mode: ComposerMode.templateCreate),
      );
      final ctl = controller(c);
      ctl.addFoodLine(_food(), '100');
      ctl.addManualLine(
        label: 'Soup',
        gramsText: '250',
        unit: 'g',
        caloriesText: '80',
      );
      final t = ctl.buildTemplate('Weekday lunch');
      expect(t, isNotNull);
      expect(t!.ingredients.length, 1);
      expect(t.ingredients.single.foodId, 7);
      expect(t.ingredients.single.grams, 100);
    });

    test('template save routes to the templates repository', () async {
      final c = container(
        args: const ComposerOpenArgs(mode: ComposerMode.templateCreate),
      );
      final ctl = controller(c);
      ctl.setName('Weekday lunch');
      ctl.addFoodLine(_food(), '100');
      expect(await ctl.save(), isTrue);
      expect(recipes.created?.name, 'Weekday lunch');
      expect(c.read(composerControllerProvider).savedTemplate?.id, 99);
    });

    test(
      'an unnamed template (or catalog-less lines) refuses with the hint',
      () async {
        final c = container(
          args: const ComposerOpenArgs(mode: ComposerMode.templateCreate),
        );
        final ctl = controller(c);
        ctl.addManualLine(
          label: 'Soup',
          gramsText: '250',
          unit: 'g',
          caloriesText: '80',
        );
        expect(await ctl.save(), isFalse);
        expect(
          c.read(composerControllerProvider).error,
          contains('catalog items'),
        );
      },
    );

    test(
      'editing a template seeds lines + servings and PATCHes via PUT wire',
      () async {
        final template = Recipe(
          id: 4,
          name: 'Bowl',
          servings: 2,
          ingredients: [
            const RecipeIngredient(
              foodId: 11,
              grams: 60,
              position: 1,
              foodDescription: 'Rye',
            ),
          ],
        );
        final c = container(
          args: ComposerOpenArgs(
            mode: ComposerMode.templateEdit,
            template: template,
          ),
        );
        final s0 = c.read(composerControllerProvider);
        expect(s0.lines.single.foodId, 11);
        expect(s0.servings, '2');
        expect(s0.name, 'Bowl');
        expect(s0.nameEdited, isTrue);
        expect(await controller(c).save(), isTrue);
        expect(recipes.updatedId, 4);
      },
    );
  });

  group('drafts (device-local, per date+slot)', () {
    test(
      'keep → load banner → restore re-stages lines; key holds date+slot',
      () async {
        final c = container(
          args: const ComposerOpenArgs(
            mode: ComposerMode.create,
            date: '2026-12-19',
            slot: 'lunch',
          ),
        );
        final ctl = controller(c);
        ctl.addFoodLine(_food(), '100');
        expect(await ctl.keepDraft(), isTrue);
        final raw = (await SharedPreferences.getInstance()).getString(
          ComposerDraftStore.keyFor('alice', '2026-12-19', 'lunch'),
        );
        expect(raw, isNotNull);
        expect(jsonDecode(raw!)['lines'], hasLength(1));
        expect(jsonDecode(raw)['saved_on'], '2026-12-19');

        // fresh sheet, same day+slot → pending banner
        final c2 = container(
          args: const ComposerOpenArgs(
            mode: ComposerMode.create,
            date: '2026-12-19',
            slot: 'lunch',
          ),
        );
        await controller(c2).loadPendingDraft();
        var s = c2.read(composerControllerProvider);
        expect(s.pendingDraft, isNotNull);
        expect(s.pendingDraft!.savedAt, '13:42');
        controller(c2).restoreDraft();
        s = c2.read(composerControllerProvider);
        expect(s.lines.single.foodId, 7);
        expect(s.pendingDraft, isNull);

        // a DIFFERENT slot finds nothing (per date+slot scoping)
        final c3 = container(
          args: const ComposerOpenArgs(
            mode: ComposerMode.create,
            date: '2026-12-19',
            slot: 'dinner',
          ),
        );
        await controller(c3).loadPendingDraft();
        expect(c3.read(composerControllerProvider).pendingDraft, isNull);
      },
    );

    test('discard removes the stored draft; save clears it too', () async {
      final c = container(
        args: const ComposerOpenArgs(
          mode: ComposerMode.create,
          date: '2026-12-19',
        ),
      );
      final ctl = controller(c);
      ctl.addFoodLine(_food(), '100');
      await ctl.keepDraft();
      await ctl.discardDraft();
      expect(
        (await SharedPreferences.getInstance()).getString(
          ComposerDraftStore.keyFor('alice', '2026-12-19', ''),
        ),
        isNull,
      );

      when(
        () => meals.createMealV2(any()),
      ).thenAnswer((_) async => Meal.fromJson({'id': 6, 'date': '2026-12-19'}));
      await ctl.keepDraft();
      await ctl.save();
      expect(
        (await SharedPreferences.getInstance()).getString(
          ComposerDraftStore.keyFor('alice', '2026-12-19', ''),
        ),
        isNull,
        reason: 'a saved meal must not leave a draft behind',
      );
    });

    test('H1: the key is the OPEN slot, never the time-derived type', () async {
      final c = container(
        args: const ComposerOpenArgs(
          mode: ComposerMode.create,
          date: '2026-12-19',
          slot: 'lunch',
        ),
      );
      final ctl = controller(c);
      ctl.addFoodLine(_food(), '100');
      ctl.setTime('19:00'); // the live slot flips to dinner…
      expect(c.read(composerControllerProvider).slot, 'dinner');
      expect(await ctl.keepDraft(), isTrue);
      // …but the draft keeps the slot the sheet was OPENED with, so the
      // reopen-via-FAB strand reads the same key back.
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString(
          ComposerDraftStore.keyFor('alice', '2026-12-19', 'lunch'),
        ),
        isNotNull,
      );
      expect(
        prefs.getString(
          ComposerDraftStore.keyFor('alice', '2026-12-19', 'dinner'),
        ),
        isNull,
      );
      final c2 = container(
        args: const ComposerOpenArgs(
          mode: ComposerMode.create,
          date: '2026-12-19',
          slot: 'lunch',
        ),
      );
      await controller(c2).loadPendingDraft();
      expect(c2.read(composerControllerProvider).pendingDraft, isNotNull);
    });

    test('F6: a session change purges foreign drafts (store level)', () async {
      final store = const ComposerDraftStore();
      final draft = ComposerDraft(
        date: '2026-12-19',
        slot: '',
        savedAt: '13:42',
        savedOn: '2026-12-19',
        lines: const [ComposerDraftLine(label: 'Oats', grams: 80, unit: 'g')],
      );
      await store.save('alice', draft);
      await store.save('bob', draft);
      await store.purge(keepUser: 'bob');
      expect(await store.load('alice', '2026-12-19', ''), isNull);
      expect(await store.load('bob', '2026-12-19', ''), isNotNull);
      await store.purge(); // signed out: everything dies
      expect(await store.load('bob', '2026-12-19', ''), isNull);
    });

    test('F7: the app-start sweep ages drafts past 14 days', () async {
      final store = const ComposerDraftStore();
      final fresh = ComposerDraft(
        date: '2026-12-19',
        slot: '',
        savedAt: '13:42',
        savedOn: '2026-12-17',
        lines: const [ComposerDraftLine(label: 'Oats', grams: 80, unit: 'g')],
      );
      final stale = ComposerDraft(
        date: '2026-11-30',
        slot: '',
        savedAt: '09:00',
        savedOn: '2026-11-30',
        lines: const [
          ComposerDraftLine(label: 'Ancient', grams: 10, unit: 'g'),
        ],
      );
      await store.save('alice', fresh);
      await store.save('alice', stale);
      await store.sweepExpired(now: DateTime(2026, 12, 19));
      expect(await store.load('alice', '2026-12-19', ''), isNotNull);
      expect(await store.load('alice', '2026-11-30', ''), isNull);
    });

    test('edit mode NEVER keeps a draft, and the banner never loads there '
        '(H3: cancel means discard)', () async {
      final store = const ComposerDraftStore();
      await store.save(
        'alice',
        ComposerDraft(
          date: '2026-12-19',
          slot: '',
          savedAt: '13:42',
          savedOn: '2026-12-19',
          lines: const [ComposerDraftLine(label: 'Oats', grams: 80, unit: 'g')],
        ),
      );
      final c = container(
        args: ComposerOpenArgs(
          mode: ComposerMode.editMeal,
          meal: Meal(
            id: 9,
            date: '2026-12-19',
            time: '09:00',
            mealName: 'Old',
            quantity: 1,
            unit: 'serving',
            calories: 10,
          ),
        ),
      );
      final ctl = controller(c);
      ctl.addFoodLine(_food(), '100');
      expect(await ctl.keepDraft(), isFalse);
      await ctl.loadPendingDraft();
      expect(c.read(composerControllerProvider).pendingDraft, isNull);
    });

    test('H2: an edit seeds display macros from the snapshot — totals bar is '
        'right at open, not 0 kcal', () {
      final c = container(
        args: ComposerOpenArgs(
          mode: ComposerMode.editMeal,
          meal: Meal(
            id: 9,
            date: '2026-12-18',
            time: '09:00',
            mealName: 'Composite',
            quantity: 1,
            unit: 'serving',
            calories: 660,
            items: [
              const MealItem(
                id: 1,
                position: 1,
                label: 'Tortilla',
                grams: 120,
                unit: 'g',
                foodId: 4,
                per100: {'calories': 300, 'protein': 9},
                lineMacros: MealTotals(calories: 360, protein: 10.8),
              ),
              const MealItem(
                id: 2,
                position: 2,
                label: 'Yogurt',
                grams: 150,
                unit: 'g',
                foodId: 8,
                per100: {'calories': 60, 'protein': 3.5},
                lineMacros: MealTotals(calories: 90, protein: 5.3),
              ),
            ],
            totals: MealTotals(calories: 450, protein: 16.1),
          ),
        ),
      );
      final s = c.read(composerControllerProvider);
      // line previews use the STORED snapshots (the same per-100 × grams
      // math the server ran: 300×1.2 + 60×1.5; the response stays
      // authoritative after save)
      expect(s.previewKcal, closeTo(450, 0.01));
      expect(s.previewMacro('protein'), closeTo(16.05, 0.05)); // 10.8 + 5.25
    });

    test(
      'free-text lines persist their per-100; catalog lines store NO macros',
      () async {
        final c = container();
        final ctl = controller(c);
        ctl.addFoodLine(_food(), '100');
        ctl.addManualLine(
          label: 'Soup',
          gramsText: '250',
          unit: 'g',
          caloriesText: '80',
        );
        await ctl.keepDraft();
        final draft = await const ComposerDraftStore().load(
          'alice',
          '2026-12-19',
          '',
        );
        final catalog = draft!.lines.firstWhere((l) => !l.manual);
        final manual = draft.lines.firstWhere((l) => l.manual);
        expect(catalog.per100, isEmpty); // re-resolved server-side
        expect(manual.per100['calories'], 80);
      },
    );

    test('the session-change guard (probe ported from the P6b review) clears '
        'the recents cache and purges drafts on sign-out', () async {
      final notifier = AuthNotifier(
        const AuthState(
          baseUrl: 'http://test.local',
          token: 'jwt-token',
          username: 'alice',
          role: 'user',
        ),
      );
      final c = ProviderContainer(
        overrides: [
          authStateProvider.overrideWith(() => notifier),
          authStorageProvider.overrideWithValue(
            MemoryAuthStorage(baseUrl: 'http://test.local', token: 'jwt-token'),
          ),
          composerArgsProvider.overrideWithValue(
            const ComposerOpenArgs(
              mode: ComposerMode.create,
              date: '2026-12-19',
            ),
          ),
          composerControllerProvider.overrideWith(ComposerController.new),
          foodRepositoryProvider.overrideWithValue(foods),
          mealRepositoryProvider.overrideWithValue(meals),
        ],
      );
      addTearDown(c.dispose);
      // DietApp keeps the guard alive; mirror that listener here. NOT
      // overridden: this is exactly the wiring being pinned.
      final sub = c.listen(composerSessionGuardProvider, (_, _) {});
      addTearDown(sub.close);

      // prime BOTH account leftovers while signed in
      c
          .read(composerRecentsCacheProvider.notifier)
          .remember(_page(recent: const [{}]), 'alice');
      final ctl = c.read(composerControllerProvider.notifier);
      ctl.addFoodLine(_food(), '100');
      await ctl.keepDraft();
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString(ComposerDraftStore.keyFor('alice', '2026-12-19', '')),
        isNotNull,
      );
      expect(c.read(composerRecentsCacheProvider), isNotNull);

      // sign out: the guard rebuilds, defers to a microtask, then sweeps
      await notifier.signOut();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(c.read(composerRecentsCacheProvider), isNull);
      expect(
        prefs.getString(ComposerDraftStore.keyFor('alice', '2026-12-19', '')),
        isNull,
        reason: 'drafts die with the session (P5 parity)',
      );
    });

    test('keepDraft is a no-op without items or in template mode', () async {
      expect(await controller(container()).keepDraft(), isFalse);
      final t = container(
        args: const ComposerOpenArgs(mode: ComposerMode.templateCreate),
      );
      controller(t).addFoodLine(_food(), '100');
      expect(await controller(t).keepDraft(), isFalse);
    });
  });

  group('custom food (POST /foods)', () {
    test('validation happens before the network', () async {
      final c = container();
      final food = await controller(c)
          .createCustomFood(name: '', caloriesText: 'x');
      expect(food, isNull);
      expect(
        c.read(composerControllerProvider).error,
        contains('name and calories'),
      );
      verifyNever(
        () => foods.createCustom(
          name: any(named: 'name'),
          calories: any(named: 'calories'),
        ),
      );
    });

    test('success closes the form and returns the product', () async {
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
      final c = container();
      final ctl = controller(c);
      ctl.openCustomForm(prefillName: 'Chili crunch');
      expect(c.read(composerControllerProvider).customFormOpen, isTrue);
      final food = await ctl.createCustomFood(
        name: 'Chili crunch',
        caloriesText: '490',
        fiber: '8', // N9: not echoed by the wire — kept locally
      );
      expect(food?.id, 30);
      expect(c.read(composerControllerProvider).customFormOpen, isFalse);
    });

    test('a quota refusal reaches the user verbatim', () async {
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
      ).thenThrow(
        ApiException('Custom food limit reached', code: 'quota_exceeded'),
      );
      final c = container();
      final food = await controller(c)
          .createCustomFood(name: 'X', caloriesText: '1');
      expect(food, isNull);
      expect(
        c.read(composerControllerProvider).error,
        'Custom food limit reached',
      );
    });
  });
}

Future<void> tester_settle() => Future<void>.delayed(Duration.zero);
