import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/utils/search_gate.dart';
import '../../data/repositories/food_repository.dart';
import '../../domain/models/food.dart';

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
  bool get belowMinLength => query.trim().isNotEmpty && !isSearchable(query);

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

  // The trigram floor lives in ONE place now (core/utils/search_gate.dart —
  // the P6b claim finally made true); this panel just consumes it.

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
