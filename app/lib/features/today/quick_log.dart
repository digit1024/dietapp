import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../core/utils/date_format.dart';
import '../../core/utils/search_gate.dart';
import '../../data/repositories/food_repository.dart';
import '../../data/repositories/meal_repository.dart';
import '../../domain/models/food.dart';
import '../../domain/models/food_history.dart';
import '../../domain/models/meal.dart';
import '../../domain/models/meal_item.dart';
import '../composer/composer_common.dart';
import '../composer/composer_controller.dart';
import '../trends/trends_provider.dart';
import 'today_provider.dart';

/// P7c quick-log: the inline per-slot panel on Today. One panel open at a
/// time (a family would let two slots fight for the keyboard); the panel
/// LOGS INSTANTLY (plan R1) — a chip/result tap POSTs a single-line v2 meal
/// and the caller shows the 4 s "· Undo" snack. Name/notes/composite stay
/// the sheet's business.
class QuickLogState {
  const QuickLogState({
    this.openSlot,
    this.query = '',
    this.results,
    this.searching = false,
    this.error,
    this.inFlight = 0,
  });

  final String? openSlot;
  final String query;
  final FoodSearchPage? results;
  final bool searching;
  final String? error;

  /// Adds currently POSTing (the panel dims its chips while > 0).
  final int inFlight;

  bool get isOpen => openSlot != null;

  QuickLogState copyWith({
    String? openSlot,
    bool clearSlot = false,
    String? query,
    FoodSearchPage? results,
    bool clearResults = false,
    bool? searching,
    String? error,
    bool clearError = false,
    int? inFlight,
  }) => QuickLogState(
    openSlot: clearSlot ? null : (openSlot ?? this.openSlot),
    query: query ?? this.query,
    results: clearResults ? null : (results ?? this.results),
    searching: searching ?? this.searching,
    error: clearError ? null : (error ?? this.error),
    inFlight: inFlight ?? this.inFlight,
  );
}

class QuickLogController extends Notifier<QuickLogState> {
  QuickLogController({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  Timer? _debounce;
  int _generation = 0;

  @override
  QuickLogState build() {
    ref.onDispose(() => _debounce?.cancel());
    return const QuickLogState();
  }

  /// Tap the slot's "+": open (and warm the recall cache once); tap again or
  /// another slot's "+": move/close.
  void toggleSlot(String slot) {
    if (state.openSlot == slot) {
      _close();
      return;
    }
    _debounce?.cancel();
    _generation++;
    state = QuickLogState(openSlot: slot);
    unawaited(_ensureRecents());
  }

  void _close() {
    _debounce?.cancel();
    _generation++;
    state = const QuickLogState();
  }

  /// The chips read the same account-owned cache the composer paints (the
  /// per-surface controller there is not reachable from the day list), so a
  /// cold cache is filled once from the query-free history endpoint. A
  /// failure is silent: the panel still offers search and scan.
  Future<void> _ensureRecents() async {
    final cached = ref.read(composerRecentsProvider);
    if (cached != null && !cached.isEmpty) return;
    try {
      final history = await ref.read(foodRepositoryProvider).fetchHistory();
      if (!ref.mounted) return;
      ref
          .read(composerRecentsCacheProvider.notifier)
          .adopt(history, ref.read(authStateProvider).username);
    } on Object {
      // chips are a convenience; search and scan never depend on this
    }
  }

  void queryChanged(String value) {
    _debounce?.cancel();
    state = state.copyWith(query: value);
    if (value.trim().isEmpty || !isSearchable(value)) {
      _generation++;
      state = state.copyWith(
        clearResults: true,
        clearError: true,
        searching: false,
      );
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 300), runSearch);
  }

  Future<void> runSearch() async {
    final query = state.query.trim();
    if (query.isEmpty || !isSearchable(query)) return;
    final generation = ++_generation;
    state = state.copyWith(searching: true, clearError: true);
    FoodSearchPage? page;
    String? failure;
    try {
      page = await ref
          .read(foodRepositoryProvider)
          .searchWithHistory(query, limit: 10);
    } on ApiException catch (e) {
      failure = e.message;
    } on Object {
      failure = 'Search failed — check the connection.';
    }
    if (!ref.mounted || generation != _generation) {
      return;
    }
    if (page != null && page.hasHistory) {
      ref
          .read(composerRecentsCacheProvider.notifier)
          .remember(page, ref.read(authStateProvider).username);
    }
    state = state.copyWith(
      searching: false,
      results: page,
      clearResults: page == null,
      error: failure,
      clearError: failure == null,
    );
  }

  /// The slot's log time (plan R5): NOW while the slot is the live band (so
  /// "lunch at lunch" stamps the real minute), else the slot's canonical
  /// time — logging breakfast at 11:00 must still land under Breakfast.
  String timeForSlot(String slot) {
    final at = _now();
    final clock = formatClock(at);
    if (mealTypeForTimePreview(clock) == slot) return clock;
    return Meal.defaultTimeForType[slot] ?? clock;
  }

  /// Quick-add a catalog product at its default portion.
  Future<Meal?> addFood(Food food) {
    final grams = ComposerController.defaultGramsFor(food);
    return _post(
      ComposerLineBody.catalog(foodId: food.id, grams: grams, unit: 'g'),
    );
  }

  /// Quick-add a recent item at its last amount — catalog or free-text
  /// (the snapshot macros ride the freeText wire, per STACK §4).
  Future<Meal?> addRecent(RecentItem item) {
    final grams = item.lastGrams;
    if (grams <= 0) return Future.value(null);
    final foodId = item.foodId;
    final body = foodId != null
        ? ComposerLineBody.catalog(
            foodId: foodId,
            grams: grams,
            unit: item.unit == 'ml' ? 'ml' : 'g',
          )
        : ComposerLineBody.freeText(
            label: item.label,
            grams: grams,
            unit: item.unit,
            calories: item.per100['calories'] ?? 0,
            protein: item.per100['protein'],
            carbs: item.per100['carbs'],
            fat: item.per100['fat'],
            fiber: item.per100['fiber'],
            sugar: item.per100['sugar'],
          );
    return _post(body);
  }

  Future<Meal?> _post(Map<String, dynamic> line) async {
    final slot = state.openSlot;
    if (slot == null) return null;
    final date = ref.read(selectedDateIsoProvider);
    state = state.copyWith(inFlight: state.inFlight + 1, clearError: true);
    try {
      final meal = await ref.read(mealRepositoryProvider).createMealV2({
        'date': date,
        'time': timeForSlot(slot),
        'items': [line],
      });
      if (!ref.mounted) return meal;
      _invalidateDiary(date);
      state = state.copyWith(
        inFlight: state.inFlight - 1,
        query: '',
        clearResults: true,
        searching: false,
      );
      return meal;
    } on Object catch (e) {
      if (!ref.mounted) return null;
      state = state.copyWith(inFlight: state.inFlight - 1, error: e.toString());
      return null;
    }
  }

  /// Undo for the quick-log snack: the meal vanishes, the diary refreshes.
  Future<void> undoMeal(Meal meal) async {
    try {
      await ref.read(mealRepositoryProvider).deleteMeal(meal.id);
    } on Object {
      // a failed undo leaves the meal visible; Today can delete it
    }
    if (!ref.mounted) return;
    _invalidateDiary(meal.date);
  }

  void _invalidateDiary(String date) {
    ref.invalidate(dailySummaryProvider(date));
    ref.invalidate(weeklySummaryProvider);
  }

  void clearError() {
    if (state.error != null) state = state.copyWith(clearError: true);
  }
}

final quickLogProvider = NotifierProvider<QuickLogController, QuickLogState>(
  QuickLogController.new,
);
