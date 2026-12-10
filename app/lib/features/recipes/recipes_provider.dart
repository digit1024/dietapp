import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/recipes_repository.dart';

/// The list filter: which scope (`private` = "My", `global` = "Shared") and
/// the applied name search. A record gives the family provider structural
/// equality for free.
typedef RecipeQuery = ({String scope, String query});

/// Owns the list's scope/search UI state.
///
/// Riverpod 3: a `Notifier`, never `StateProvider`. Typing is debounced 300 ms
/// so a search query does not hit the server on every keystroke; an empty
/// query means "no filter" and is sent as no `q` at all.
class RecipeFilterController extends Notifier<RecipeQuery> {
  static const debounceDuration = Duration(milliseconds: 300);

  Timer? _timer;

  @override
  RecipeQuery build() {
    ref.onDispose(() => _timer?.cancel());
    return (scope: 'private', query: '');
  }

  void setScope(String scope) {
    state = (scope: scope, query: state.query);
  }

  /// Debounces the name search; the family list provider refetches when the
  /// applied query settles.
  void queryChanged(String value) {
    _timer?.cancel();
    _timer = Timer(debounceDuration, () {
      state = (scope: state.scope, query: value.trim());
    });
  }

  void clearQuery() {
    _timer?.cancel();
    state = (scope: state.scope, query: '');
  }
}

final recipeFilterProvider =
    NotifierProvider<RecipeFilterController, RecipeQuery>(
      RecipeFilterController.new,
    );

/// The recipe list for a filter. `autoDispose.family` keeps per-filter state
/// from accumulating; refresh with `ref.invalidate(recipesListProvider(query))`.
final recipesListProvider = FutureProvider.autoDispose
    .family<RecipeListResult, RecipeQuery>((ref, query) {
      return ref
          .watch(recipesRepositoryProvider)
          .list(scope: query.scope, q: query.query);
    });
