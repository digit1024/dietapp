import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/test_keys.dart';
import '../../../domain/models/recipe.dart';
import '../../../theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/pager.dart';
import '../admin_providers.dart';
import 'admin_error_view.dart';

/// The Shared recipes tab: the global (owner-less) library. Create/edit/delete
/// happen in the reused [RecipeEditorScreen] in admin mode, which talks to the
/// `/admin/recipes` endpoints.
class AdminRecipesTab extends ConsumerStatefulWidget {
  const AdminRecipesTab({super.key});

  @override
  ConsumerState<AdminRecipesTab> createState() => _AdminRecipesTabState();
}

class _AdminRecipesTabState extends ConsumerState<AdminRecipesTab> {
  static const _limit = 20;
  int _page = 1;

  Future<void> _refresh() async {
    ref.invalidate(adminRecipesProvider(_page));
    await ref.read(adminRecipesProvider(_page).future);
  }

  @override
  Widget build(BuildContext context) {
    final recipesAsync = ref.watch(adminRecipesProvider(_page));
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Row(
            children: [
              Text(
                'Shared library',
                style: AppText.ui(size: 14, weight: FontWeight.w700),
              ),
              const Spacer(),
              // SHORT label on purpose: the header Row is fixed-width on
              // phones ('Shared library' + Spacer + button) — the tooltip
              // carries the full wording.
              Tooltip(
                message: 'Create a shared meal',
                child: FilledButton.tonalIcon(
                  key: TestKeys.adminRecipesAdd,
                  onPressed: () => context.push('/admin/recipes/new'),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('New meal'),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: recipesAsync.when(
            loading: () => const Center(
              child: CircularProgressIndicator(key: TestKeys.loading),
            ),
            error: (error, _) => AdminErrorView(
              error: error,
              title: 'Cannot load shared meals',
              onRetry: () => ref.invalidate(adminRecipesProvider(_page)),
            ),
            data: (page) => RefreshIndicator(
              onRefresh: _refresh,
              child: page.items.isEmpty
                  ? ListView(
                      padding: const EdgeInsets.all(16),
                      children: const [
                        EmptyState(
                          key: TestKeys.adminRecipesEmpty,
                          title: 'No shared meals yet',
                          icon: Icons.menu_book_outlined,
                          message: 'Add one to the global library.',
                        ),
                      ],
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      itemCount: page.items.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (_, index) =>
                          _AdminRecipeCard(recipe: page.items[index]),
                    ),
            ),
          ),
        ),
        if (recipesAsync.hasValue)
          Pager(
            page: _page,
            total: recipesAsync.value!.total,
            limit: _limit,
            onPageChanged: (page) => setState(() => _page = page),
          ),
      ],
    );
  }
}

class _AdminRecipeCard extends StatelessWidget {
  const _AdminRecipeCard({required this.recipe});

  final Recipe recipe;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AppCard(
      key: TestKeys.adminRecipeCard(recipe.id),
      onTap: () => context.push('/admin/recipes/${recipe.id}', extra: recipe),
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
              Icon(Icons.edit_outlined, size: 18, color: scheme.primary),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${recipe.perServing.calories.toStringAsFixed(0)} kcal / serving · '
            '${recipe.ingredients.length} '
            '${recipe.ingredients.length == 1 ? 'ingredient' : 'ingredients'}',
            style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
