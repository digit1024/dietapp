import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../config.dart';
import '../../core/api/api_exception.dart';
import '../../core/config/test_keys.dart';
import '../../data/repositories/auth_repository.dart';
import '../../domain/models/recipe.dart';
import '../../features/scan/scan_provider.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../../widgets/pager.dart';
import 'recipe_actions_provider.dart';
import 'widgets/log_recipe_dialog.dart';
import 'recipes_provider.dart';

/// The recipes tab: a My / Shared segment, a debounced name search and the
/// resulting cards. A shared recipe is badged and is never edited here.
class RecipesScreen extends ConsumerStatefulWidget {
  const RecipesScreen({super.key});

  @override
  ConsumerState<RecipesScreen> createState() => _RecipesScreenState();
}

class _RecipesScreenState extends ConsumerState<RecipesScreen> {
  final _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _refresh(RecipeQuery query) async {
    ref.invalidate(recipesListProvider(query));
    await ref.read(recipesListProvider(query).future);
  }

  @override
  Widget build(BuildContext context) {
    final query = ref.watch(recipeFilterProvider);
    final recipesAsync = ref.watch(recipesListProvider(query));

    return Scaffold(
      key: TestKeys.recipesScreen,
      appBar: AppBar(
        title: const Text('My Meals'),
        actions: [
          IconButton(
            key: TestKeys.recipesRefresh,
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () => _refresh(query),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: TestKeys.recipesAdd,
        onPressed: () => context.push('/recipes/new'),
        icon: const Icon(Icons.add),
        label: const Text('New My Meal'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: SegmentedButton<String>(
                key: TestKeys.recipesScope,
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: 'private', label: Text('My')),
                  ButtonSegment(value: 'global', label: Text('Shared')),
                ],
                selected: {query.scope},
                onSelectionChanged: (selection) => ref
                    .read(recipeFilterProvider.notifier)
                    .setScope(selection.first),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: SearchBar(
              key: TestKeys.recipesSearch,
              controller: _searchController,
              hintText: 'Search recipes…',
              leading: const Icon(Icons.search),
              onChanged: (value) =>
                  ref.read(recipeFilterProvider.notifier).queryChanged(value),
            ),
          ),
          const _RecipesDataHint(),
          Expanded(
            child: recipesAsync.when(
              loading: () => const Center(
                child: CircularProgressIndicator(key: TestKeys.loading),
              ),
              error: (error, _) => ErrorView(
                title: 'Cannot load recipes',
                message: error is ApiException ? error.message : '$error',
                onRetry: () => ref.invalidate(recipesListProvider(query)),
              ),
              data: (result) => RefreshIndicator(
                onRefresh: () => _refresh(query),
                child: result.items.isEmpty
                    ? ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          EmptyState(
                            key: TestKeys.recipesEmpty,
                            title: query.scope == 'global'
                                ? 'No shared meals yet'
                                : 'No My Meals yet',
                            icon: Icons.menu_book_outlined,
                            message: query.scope == 'global'
                                ? 'Shared meals are curated by an admin.'
                                : 'Create one with “New My Meal”, or save a '
                                      'logged meal from Today.',
                          ),
                        ],
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
                        itemCount: result.items.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (_, index) =>
                            _RecipeCard(recipe: result.items[index]),
                      ),
              ),
            ),
          ),
          if (recipesAsync.hasValue && !recipesAsync.hasError)
            // Keep the pager clear of the floating "New recipe" button, which
            // occupies the bottom-right corner.
            Padding(
              padding: const EdgeInsets.only(bottom: 72),
              child: Pager(
                page: query.page,
                total: recipesAsync.value!.total,
                limit: recipesPageSize,
                prevKey: TestKeys.recipesPagePrev,
                nextKey: TestKeys.recipesPageNext,
                onPageChanged: (page) =>
                    ref.read(recipeFilterProvider.notifier).setPage(page),
              ),
            ),
        ],
      ),
    );
  }
}

class _RecipeCard extends ConsumerStatefulWidget {
  const _RecipeCard({required this.recipe});

  final Recipe recipe;

  @override
  ConsumerState<_RecipeCard> createState() => _RecipeCardState();
}

class _RecipeCardState extends ConsumerState<_RecipeCard> {
  bool _expanded = false;
  bool _busy = false;

  Recipe get recipe => widget.recipe;

  /// Log = the server's composite log (POST /templates/{id}/log lands a
  /// meal with frozen per-ingredient snapshots) after the date/time/
  /// servings dialog the editor already uses.
  Future<void> _log() async {
    final input = await showRecipeLogDialog(context, recipeName: recipe.name);
    if (input == null || !mounted) return;
    setState(() => _busy = true);
    final meal = await ref
        .read(recipeActionsProvider.notifier)
        .log(
          recipe.id,
          date: input.date,
          time: input.time,
          servings: input.servings,
        );
    if (!mounted) return;
    setState(() => _busy = false);
    if (meal == null) {
      showAppSnackBar(
        context,
        ref.read(recipeActionsProvider).error ?? 'Could not log this meal',
        isError: true,
      );
      return;
    }
    showAppSnackBar(context, 'Logged ${meal.displayName}');
  }

  Future<void> _delete() async {
    final ok = await confirmDialog(
      context,
      title: 'Delete My Meal?',
      message:
          '“${recipe.name}” will be removed. Logged meals keep their own '
          'history.',
      confirmLabel: 'Delete',
      confirmKey: TestKeys.deleteConfirm,
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    final done = await ref
        .read(recipeActionsProvider.notifier)
        .delete(recipe.id);
    if (!mounted) return;
    setState(() => _busy = false);
    if (!done) {
      showAppSnackBar(
        context,
        ref.read(recipeActionsProvider).error ?? 'Could not delete',
        isError: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ingredients = recipe.ingredients.length;
    return AppCard(
      key: TestKeys.recipeCard(recipe.id),
      // P6b: card TAP expands (totals + item count + Log / Edit), it no
      // longer jumps straight into the editor.
      onTap: () => setState(() => _expanded = !_expanded),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  recipe.name,
                  style: AppText.ui(size: 16, weight: FontWeight.w700),
                ),
              ),
              if (recipe.isGlobal)
                Container(
                  key: TestKeys.recipeSharedBadge(recipe.id),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    'Shared',
                    style: AppText.ui(
                      size: 11,
                      weight: FontWeight.w700,
                      color: scheme.onSecondaryContainer,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 2,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.local_fire_department,
                    size: 16,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '${recipe.perServing.calories.toStringAsFixed(0)} '
                    'kcal / serving',
                    style: AppText.ui(size: 13, weight: FontWeight.w600),
                  ),
                ],
              ),
              Text(
                '${_servings(recipe.servings)} '
                '${recipe.servings == 1 ? 'serving' : 'servings'}',
                style: AppText.ui(size: 13, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            '$ingredients ${ingredients == 1 ? 'ingredient' : 'ingredients'}',
            style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
          ),
          if (_expanded)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(
                children: [
                  FilledButton.icon(
                    key: TestKeys.recipeLogButton(recipe.id),
                    onPressed: _busy ? null : _log,
                    icon: const Icon(Icons.play_arrow, size: 18),
                    label: const Text('Log'),
                  ),
                  if (!recipe.isGlobal) ...[
                    const SizedBox(width: 10),
                    OutlinedButton.icon(
                      key: TestKeys.recipeEditButton(recipe.id),
                      onPressed: () => context.push('/recipes/${recipe.id}'),
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      label: const Text('Edit'),
                    ),
                    const SizedBox(width: 10),
                    IconButton(
                      key: TestKeys.recipeDeleteButton(recipe.id),
                      tooltip: 'Delete',
                      onPressed: _busy ? null : _delete,
                      icon: Icon(Icons.delete_outline, color: scheme.error),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _servings(double value) =>
      value == value.roundToDouble() ? value.toInt().toString() : '$value';
}

/// One-time "product data updated" hint (N1).
///
/// When the recipes list first sees a `/foods/meta` batch the user has not
/// acknowledged, the chip explains that recipe totals were recalculated from
/// fresh product data; the batch is then stored per user, so it appears once
/// per import, not on every visit. A dismiss hides it immediately. Like every
/// other `shared_preferences` use here this is a cache: losing it only shows
/// the honest chip once more.
class _RecipesDataHint extends ConsumerStatefulWidget {
  const _RecipesDataHint();

  @override
  ConsumerState<_RecipesDataHint> createState() => _RecipesDataHintState();
}

class _RecipesDataHintState extends ConsumerState<_RecipesDataHint> {
  String? _identity;
  bool _cacheLoaded = false;
  String? _acknowledged; // last-seen batch from the cache (null = none yet)
  bool? _show; // null until the cache read and the meta answer have both landed

  String _key(String username) => '${AppConfig.kOffBatch}.$username';

  Future<void> _load(String username) async {
    String? cached;
    try {
      final prefs = await SharedPreferences.getInstance();
      cached = prefs.getString(_key(username));
    } catch (_) {
      cached = null;
    }
    if (!mounted || _identity != username) return;
    setState(() {
      _acknowledged = cached;
      _cacheLoaded = true;
    });
    _recheck();
  }

  /// Decide ONCE per session mount: a batch the user has not acknowledged
  /// shows the chip (and is immediately stored, so "one-time" holds across
  /// visits); no data or nothing new stays silent.
  void _recheck() {
    if (!_cacheLoaded || _show != null) return;
    final batch = ref.read(foodMetaProvider).asData?.value.importBatch;
    if (batch == null) return; // unanswered (or empty) — never nag
    final next = batch != _acknowledged;
    if (next) unawaited(_store(batch));
    setState(() => _show = next);
  }

  Future<void> _store(String batch) async {
    final username = _identity;
    if (username == null) return;
    setState(() => _acknowledged = batch);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key(username), batch);
    } catch (_) {
      // Cache write is best-effort (see class doc).
    }
  }

  @override
  Widget build(BuildContext context) {
    final username = ref.watch(currentUsernameProvider).asData?.value ?? '';
    if (username.isEmpty) return const SizedBox.shrink();
    if (_identity != username) {
      _identity = username;
      _show = null;
      _cacheLoaded = false;
      _acknowledged = null;
      _load(username);
    }
    // Keep the batch answer observed: the re-check runs when it lands.
    if (_show == null && ref.watch(foodMetaProvider).hasValue) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _recheck();
      });
    }
    if (_show != true) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: AppCard(
        key: TestKeys.recipesDataHint,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Icon(Icons.auto_awesome, size: 18, color: scheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Product data updated — recipe totals recalculated',
                style: AppText.ui(size: 13, weight: FontWeight.w600),
              ),
            ),
            IconButton(
              key: TestKeys.recipesDataHintDismiss,
              tooltip: 'Dismiss',
              onPressed: () => setState(() => _show = false),
              icon: const Icon(Icons.close, size: 18),
            ),
          ],
        ),
      ),
    );
  }
}
