import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../data/repositories/food_repository.dart';
import '../../data/repositories/meal_repository.dart';
import '../../domain/models/food.dart';
import '../../domain/models/meal.dart';
import '../today/today_provider.dart';
import '../trends/trends_provider.dart';

class FoodSearchState {
  const FoodSearchState({
    this.query = '',
    this.results = const [],
    this.total = 0,
    this.loading = false,
    this.error,
  });

  final String query;
  final List<Food> results;
  final int total;
  final bool loading;
  final String? error;

  bool get hasResults => results.isNotEmpty;

  /// P5 min-3 gate: NON-EMPTY input that the controller must not send (the
  /// server answers it with ([], 0) without querying — P4b short-circuit
  /// contract, docs/STACK.md §4). True for both shapes: shorter than three
  /// letters and trigram-less ('---': three chars, no matchable run). The
  /// panels show [SearchMinLengthNotice] instead of firing.
  bool get belowMinLength =>
      query.trim().isNotEmpty && !FoodSearchController.isSearchable(query);

  FoodSearchState copyWith({
    String? query,
    List<Food>? results,
    int? total,
    bool? loading,
    String? error,
  }) => FoodSearchState(
    query: query ?? this.query,
    results: results ?? this.results,
    total: total ?? this.total,
    loading: loading ?? this.loading,
    error: error,
  );
}

/// Riverpod 3: `StateProvider` was removed; use Notifier-based providers.
/// Debounced full-text food search — 400 ms after typing stops. The server
/// trigram contract (docs/STACK.md §4, P4b) answers sub-3-letter AND
/// trigram-less queries ('---') with ([], 0) WITHOUT querying, so
/// `isSearchable` mirrors both shapes client-side: firing them would be a
/// wasted round trip whose empty answer then renders a misleading "Nothing
/// found". The panels show [SearchMinLengthNotice] instead (P5 client gate,
/// test-pinned).
class FoodSearchController extends Notifier<FoodSearchState> {
  static const debounce = Duration(milliseconds: 400);
  static const minQueryLength = 3;

  // The client-side mirror of the server's trigram floor: at least three
  // LETTERS OR DIGITS in one run. Accented text passes here and passes the
  // server too (fold() strips the accents before its [a-z0-9]{3,} check —
  // 'żółw' folds to a matching run), while '---'/'...' have no run at all.
  static final RegExp _trigramRun = RegExp(r'[\p{L}\p{N}]{3}', unicode: true);

  /// Whether a raw input may hit the network at all (P5 gate).
  static bool isSearchable(String value) {
    final trimmed = value.trim();
    return trimmed.length >= minQueryLength &&
        _trigramRun.hasMatch(trimmed.toLowerCase());
  }

  Timer? _timer;
  int _sequence = 0;

  @override
  FoodSearchState build() {
    ref.onDispose(() => _timer?.cancel());
    return const FoodSearchState();
  }

  void queryChanged(String value) {
    _timer?.cancel();
    if (!isSearchable(value)) {
      // Bump the sequence: an already-in-flight longer query must not land
      // its results under the now-too-short input.
      _sequence++;
      state = FoodSearchState(query: value);
      return;
    }
    state = state.copyWith(query: value, loading: true);
    _timer = Timer(debounce, () => _search(value.trim(), ++_sequence));
  }

  void reset() {
    _timer?.cancel();
    _sequence++;
    state = const FoodSearchState();
  }

  Future<void> _search(String query, int sequence) async {
    try {
      final result = await ref.read(foodRepositoryProvider).search(query);
      // A newer keystroke already started another search; drop this one.
      if (sequence != _sequence) return;
      state = FoodSearchState(
        query: query,
        results: result.items,
        total: result.total,
      );
    } on ApiException catch (e) {
      if (sequence != _sequence) return;
      state = FoodSearchState(query: query, error: e.message);
    }
  }
}

final foodSearchProvider =
    NotifierProvider.autoDispose<FoodSearchController, FoodSearchState>(
      FoodSearchController.new,
    );

class MealSaveState {
  const MealSaveState({this.busy = false, this.error});

  final bool busy;
  final String? error;
}

/// Creates a meal and invalidates every cache that shows it.
class MealSaveController extends Notifier<MealSaveState> {
  @override
  MealSaveState build() => const MealSaveState();

  /// True when the meal was stored. `invalidate` (not `refresh`) keeps the
  /// previous totals on screen so the ring does not re-animate from zero.
  Future<bool> save(Meal meal) async {
    state = const MealSaveState(busy: true);
    try {
      await ref.read(mealRepositoryProvider).createMeal(meal);
      ref.invalidate(dailySummaryProvider(meal.date));
      ref.invalidate(weeklySummaryProvider);
      state = const MealSaveState();
      return true;
    } on ApiException catch (e) {
      state = MealSaveState(error: e.message);
      return false;
    }
  }
}

final mealSaveProvider = NotifierProvider<MealSaveController, MealSaveState>(
  MealSaveController.new,
);
