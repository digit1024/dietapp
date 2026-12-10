import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_exception.dart';
import '../../core/config/test_keys.dart';
import '../../domain/models/recipe.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../../widgets/pager.dart';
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
        title: const Text('Recipes'),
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
        label: const Text('New recipe'),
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
                                ? 'No shared recipes yet'
                                : 'No recipes yet',
                            icon: Icons.menu_book_outlined,
                            message: query.scope == 'global'
                                ? 'Shared recipes are curated by an admin.'
                                : 'Create one with “New recipe”.',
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

class _RecipeCard extends StatelessWidget {
  const _RecipeCard({required this.recipe});

  final Recipe recipe;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ingredients = recipe.ingredients.length;
    return AppCard(
      key: TestKeys.recipeCard(recipe.id),
      onTap: () => context.push('/recipes/${recipe.id}'),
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
        ],
      ),
    );
  }

  String _servings(double value) =>
      value == value.roundToDouble() ? value.toInt().toString() : '$value';
}
