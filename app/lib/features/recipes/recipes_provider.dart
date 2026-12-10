import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/recipes_repository.dart';

/// How many recipes a list page holds. The screen's pager uses the same value
/// so `page * limit` matches what the server returned.
const recipesPageSize = 20;

/// The list filter: which scope (`private` = "My", `global` = "Shared"), the
/// applied name search and the current page. A record gives the family
/// provider structural equality for free.
typedef RecipeQuery = ({String scope, String query, int page});

/// Owns the list's scope/search/pagination UI state.
///
/// Riverpod 3: a `Notifier`, never `StateProvider`. Typing is debounced 300 ms
/// so a search query does not hit the server on every keystroke; an empty
/// query means "no filter" and is sent as no `q` at all. Changing the scope or
/// the applied search resets to page 1, so a page from an old result set is
/// never shown against a new one.
class RecipeFilterController extends Notifier<RecipeQuery> {
  static const debounceDuration = Duration(milliseconds: 300);

  Timer? _timer;

  @override
  RecipeQuery build() {
    ref.onDispose(() => _timer?.cancel());
    return (scope: 'private', query: '', page: 1);
  }

  void setScope(String scope) {
    state = (scope: scope, query: state.query, page: 1);
  }

  /// Debounces the name search; the family list provider refetches when the
  /// applied query settles, and the page resets to the first one.
  void queryChanged(String value) {
    _timer?.cancel();
    _timer = Timer(debounceDuration, () {
      state = (scope: state.scope, query: value.trim(), page: 1);
    });
  }

  void clearQuery() {
    _timer?.cancel();
    state = (scope: state.scope, query: '', page: 1);
  }

  void setPage(int page) {
    if (page < 1 || page == state.page) return;
    state = (scope: state.scope, query: state.query, page: page);
  }
}

final recipeFilterProvider =
    NotifierProvider<RecipeFilterController, RecipeQuery>(
      RecipeFilterController.new,
    );

/// The recipe list for a filter/page. `autoDispose.family` keeps per-filter
/// state from accumulating; refresh with `ref.invalidate(recipesListProvider)`.
final recipesListProvider = FutureProvider.autoDispose
    .family<RecipeListResult, RecipeQuery>((ref, query) {
      return ref
          .watch(recipesRepositoryProvider)
          .list(
            scope: query.scope,
            q: query.query,
            page: query.page,
            limit: recipesPageSize,
          );
    });
