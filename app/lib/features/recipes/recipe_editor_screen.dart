import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_exception.dart';
import '../../core/config/test_keys.dart';
import '../../domain/models/recipe.dart';
import '../../domain/models/recipe_macros.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../admin/admin_providers.dart';
import 'recipe_actions_provider.dart';
import 'widgets/food_picker_sheet.dart';
import 'widgets/log_recipe_dialog.dart';

/// The recipe editor/detail.
///
/// A private recipe is editable; a shared (global) recipe is read-only for a
/// normal user — it can still be logged to the diary. When [recipeId] is null
/// the screen creates a new private recipe. Live macros are computed
/// client-side from each ingredient's per-100 g values; the server's totals
/// are authoritative after a save.
///
/// [adminGlobal] switches the SAME form into the admin/global mode: it calls the
/// `/admin/recipes` endpoints through [adminActionsProvider] and treats the
/// global recipe as editable. The admin list already carries the full recipe,
/// so it is passed as [initialRecipe] when navigating from the list. A deep
/// link or web reload loses `extra`, so a set [recipeId] without an
/// [initialRecipe] is loaded from the admin list (there is no single-recipe
/// admin GET) — never silently turned into a create form. [invalidId] marks a
/// non-numeric id in the route and renders a load error.
class RecipeEditorScreen extends ConsumerWidget {
  const RecipeEditorScreen({
    super.key,
    this.recipeId,
    this.adminGlobal = false,
    this.initialRecipe,
    this.invalidId = false,
  });

  /// Null → create a new recipe; otherwise the recipe to load/edit.
  final int? recipeId;

  /// Manage the shared/global library via the admin endpoints.
  final bool adminGlobal;

  /// The global recipe supplied by the admin list; used when [adminGlobal].
  final Recipe? initialRecipe;

  /// The route's id was not an integer (`/recipes/abc`): show a load error
  /// instead of degrading to the "new recipe" form.
  final bool invalidId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (invalidId) {
      return _errorScaffold(
        title: 'Recipe not found',
        message: 'This recipe link is invalid.',
      );
    }

    if (adminGlobal) {
      final provided = initialRecipe;
      if (provided != null) {
        return _RecipeForm(
          key: ValueKey('admin-recipe-${provided.id}'),
          recipe: provided,
          isNew: false,
          adminGlobal: true,
        );
      }
      final id = recipeId;
      if (id == null) {
        return const _RecipeForm(
          key: ValueKey('admin-new-recipe'),
          recipe: Recipe(id: 0, name: '', servings: 1),
          isNew: true,
          adminGlobal: true,
        );
      }
      return ref
          .watch(adminRecipeByIdProvider(id))
          .when(
            loading: _loadingScaffold,
            error: (error, _) => _errorScaffold(
              title: 'Cannot load this shared recipe',
              message: error is ApiException ? error.message : '$error',
              onRetry: () => ref.invalidate(adminRecipeByIdProvider(id)),
            ),
            data: (recipe) => _RecipeForm(
              key: ValueKey('admin-recipe-${recipe.id}'),
              recipe: recipe,
              isNew: false,
              adminGlobal: true,
            ),
          );
    }

    final id = recipeId;
    if (id == null) {
      return const _RecipeForm(
        key: ValueKey('new-recipe'),
        recipe: Recipe(id: 0, name: '', servings: 1),
        isNew: true,
      );
    }

    return ref
        .watch(recipeDetailProvider(id))
        .when(
          loading: _loadingScaffold,
          error: (error, _) => _errorScaffold(
            title: 'Cannot load this recipe',
            message: error is ApiException ? error.message : '$error',
            onRetry: () => ref.invalidate(recipeDetailProvider(id)),
          ),
          data: (recipe) => _RecipeForm(
            key: ValueKey('recipe-${recipe.id}'),
            recipe: recipe,
            isNew: false,
          ),
        );
  }

  Widget _loadingScaffold() => Scaffold(
    key: TestKeys.recipeEditor,
    appBar: AppBar(title: const Text('Recipe')),
    body: const Center(child: CircularProgressIndicator(key: TestKeys.loading)),
  );

  Widget _errorScaffold({
    required String title,
    required String message,
    VoidCallback? onRetry,
  }) => Scaffold(
    key: TestKeys.recipeEditor,
    appBar: AppBar(title: const Text('Recipe')),
    body: ErrorView(title: title, message: message, onRetry: onRetry),
  );
}

/// A mutable ingredient line while the form is open.
class _DraftIngredient {
  const _DraftIngredient({
    required this.localId,
    required this.foodId,
    required this.foodDescription,
    required this.grams,
    required this.per100g,
  });

  final int localId;
  final int foodId;
  final String foodDescription;
  final double grams;
  final RecipeMacros per100g;

  RecipeMacros get macros => per100g.scaled(grams / 100);
}

class _RecipeForm extends ConsumerStatefulWidget {
  const _RecipeForm({
    super.key,
    required this.recipe,
    required this.isNew,
    this.adminGlobal = false,
  });

  final Recipe recipe;
  final bool isNew;
  final bool adminGlobal;

  @override
  ConsumerState<_RecipeForm> createState() => _RecipeFormState();
}

class _RecipeFormState extends ConsumerState<_RecipeForm> {
  late final TextEditingController _name;
  late final TextEditingController _description;
  late final TextEditingController _servings;
  final List<_DraftIngredient> _ingredients = [];

  int _nextLocalId = 1;

  // Mutation display state is local to this form, so reopening the editor for
  // a different recipe starts clean even though the action notifiers are
  // app-scoped (their state would otherwise outlive the screen).
  bool _busy = false;
  String? _error;

  // A shared recipe is read-only for a normal user, but the admin/global mode
  // is exactly the place where the shared library is edited.
  bool get _readOnly => !widget.adminGlobal && widget.recipe.isGlobal;

  @override
  void initState() {
    super.initState();
    final recipe = widget.recipe;
    _name = TextEditingController(text: recipe.name);
    _description = TextEditingController(text: recipe.description ?? '');
    _servings = TextEditingController(text: _format(recipe.servings));
    for (final ingredient in recipe.ingredients) {
      _ingredients.add(
        _DraftIngredient(
          localId: _nextLocalId++,
          foodId: ingredient.foodId,
          foodDescription: ingredient.foodDescription,
          grams: ingredient.grams,
          per100g: ingredient.per100g,
        ),
      );
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _servings.dispose();
    super.dispose();
  }

  double get _servingsValue => double.tryParse(_servings.text.trim()) ?? 0;

  RecipeMacros get _totals =>
      _ingredients.fold(RecipeMacros.zero, (sum, line) => sum + line.macros);

  RecipeMacros get _perServing {
    final servings = _servingsValue;
    if (servings <= 0) return RecipeMacros.zero;
    return _totals.scaled(1 / servings);
  }

  bool get _canSave =>
      _name.text.trim().isNotEmpty &&
      _ingredients.isNotEmpty &&
      _servingsValue > 0;

  Future<void> _addIngredient() async {
    final food = await showFoodPickerSheet(context);
    if (food == null || !mounted) return;
    final grams = await askGramsDialog(
      context,
      foodDescription: food.description,
    );
    if (grams == null || !mounted) return;
    setState(() {
      _ingredients.add(
        _DraftIngredient(
          localId: _nextLocalId++,
          foodId: food.id,
          foodDescription: food.description,
          grams: grams,
          per100g: RecipeMacros(
            calories: food.calories ?? 0,
            protein: food.protein ?? 0,
            carbs: food.carbs ?? 0,
            fat: food.fat ?? 0,
          ),
        ),
      );
    });
  }

  void _removeIngredient(int localId) {
    setState(() => _ingredients.removeWhere((line) => line.localId == localId));
  }

  Recipe _draft() => Recipe(
    id: widget.recipe.id,
    name: _name.text.trim(),
    description: _description.text.trim().isEmpty
        ? null
        : _description.text.trim(),
    servings: _servingsValue,
    ingredients: [
      for (final (index, line) in _ingredients.indexed)
        RecipeIngredient(
          foodId: line.foodId,
          foodDescription: line.foodDescription,
          grams: line.grams,
          position: index,
          per100g: line.per100g,
          macros: line.macros,
        ),
    ],
  );

  String? get _providerError => widget.adminGlobal
      ? ref.read(adminActionsProvider).error
      : ref.read(recipeActionsProvider).error;

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final saved = widget.adminGlobal
        ? await (widget.isNew
              ? ref.read(adminActionsProvider.notifier).createRecipe(_draft())
              : ref
                    .read(adminActionsProvider.notifier)
                    .updateRecipe(widget.recipe.id, _draft()))
        : await (widget.isNew
              ? ref.read(recipeActionsProvider.notifier).create(_draft())
              : ref
                    .read(recipeActionsProvider.notifier)
                    .update(widget.recipe.id, _draft()));
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = saved == null ? (_providerError ?? 'Could not save') : null;
    });
    if (saved != null) {
      showAppSnackBar(
        context,
        widget.isNew ? 'Recipe created' : 'Recipe saved',
      );
      if (context.canPop()) context.pop();
    } else {
      showAppSnackBar(context, _error!, isError: true);
    }
  }

  Future<void> _delete() async {
    final confirmed = await confirmDialog(
      context,
      title: 'Delete recipe?',
      message: '“${widget.recipe.name}” will be removed.',
      confirmLabel: 'Delete',
      confirmKey: TestKeys.deleteConfirm,
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final deleted = widget.adminGlobal
        ? await ref
              .read(adminActionsProvider.notifier)
              .deleteRecipe(widget.recipe.id)
        : await ref
              .read(recipeActionsProvider.notifier)
              .delete(widget.recipe.id);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = deleted ? null : (_providerError ?? 'Could not delete');
    });
    if (deleted) {
      showAppSnackBar(context, 'Recipe deleted');
      if (context.canPop()) context.pop();
    } else {
      showAppSnackBar(context, _error!, isError: true);
    }
  }

  Future<void> _log() async {
    final input = await showRecipeLogDialog(
      context,
      recipeName: widget.recipe.name,
    );
    if (input == null || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final meal = await ref
        .read(recipeActionsProvider.notifier)
        .log(
          widget.recipe.id,
          date: input.date,
          time: input.time,
          servings: input.servings,
        );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = meal == null
          ? (ref.read(recipeActionsProvider).error ?? 'Could not log')
          : null;
    });
    if (meal != null) {
      showAppSnackBar(context, 'Logged ${widget.recipe.name}');
    } else {
      showAppSnackBar(context, _error!, isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _busy;
    final error = _error;
    final title = widget.adminGlobal
        ? (widget.isNew ? 'New shared recipe' : 'Edit shared recipe')
        : widget.isNew
        ? 'New recipe'
        : (_readOnly ? 'Shared recipe' : 'Edit recipe');

    return Scaffold(
      key: TestKeys.recipeEditor,
      appBar: AppBar(title: Text(title)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (_readOnly) const _ReadOnlyBanner(),
          TextField(
            key: TestKeys.recipeName,
            controller: _name,
            readOnly: _readOnly,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Name'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          TextField(
            key: TestKeys.recipeDescription,
            controller: _description,
            readOnly: _readOnly,
            maxLines: 3,
            minLines: 1,
            decoration: const InputDecoration(labelText: 'Description'),
          ),
          const SizedBox(height: 12),
          TextField(
            key: TestKeys.recipeServings,
            controller: _servings,
            readOnly: _readOnly,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Servings'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 20),
          SectionTitle(
            'Ingredients',
            trailing: _readOnly
                ? null
                : TextButton.icon(
                    key: TestKeys.recipeAddIngredient,
                    onPressed: _addIngredient,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Add'),
                  ),
          ),
          if (_ingredients.isEmpty)
            Text(
              'No ingredients yet.',
              style: AppText.ui(
                size: 13,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            )
          else
            for (final (index, line) in _ingredients.indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _IngredientRow(
                  key: TestKeys.recipeIngredient(index),
                  index: index,
                  line: line,
                  readOnly: _readOnly,
                  onRemove: () => _removeIngredient(line.localId),
                ),
              ),
          const SizedBox(height: 12),
          _MacroPreview(totals: _totals, perServing: _perServing),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                error,
                key: TestKeys.recipeError,
                style: AppText.ui(
                  size: 13,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          const SizedBox(height: 20),
          if (!_readOnly)
            FilledButton(
              key: TestKeys.recipeSave,
              onPressed: busy || !_canSave ? null : _save,
              child: busy
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      widget.adminGlobal
                          ? (widget.isNew
                                ? 'Create shared recipe'
                                : 'Save changes')
                          : (widget.isNew ? 'Create recipe' : 'Save changes'),
                    ),
            ),
          // Logging a recipe to *your own* diary is not part of curating the
          // shared library, so admin mode omits it.
          if (!widget.isNew && !widget.adminGlobal) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              key: TestKeys.recipeLog,
              onPressed: busy ? null : _log,
              icon: const Icon(Icons.playlist_add_check),
              label: const Text('Log to diary'),
            ),
          ],
          if (!widget.isNew && !_readOnly) ...[
            const SizedBox(height: 4),
            TextButton.icon(
              key: TestKeys.recipeDelete,
              onPressed: busy ? null : _delete,
              icon: Icon(
                Icons.delete_outline,
                color: Theme.of(context).colorScheme.error,
              ),
              label: Text(
                'Delete recipe',
                style: AppText.ui(
                  size: 14,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _format(double value) =>
      value == value.roundToDouble() ? value.toInt().toString() : '$value';
}

class _ReadOnlyBanner extends StatelessWidget {
  const _ReadOnlyBanner();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      key: TestKeys.recipeReadOnly,
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        children: [
          Icon(Icons.lock_outline, size: 16, color: scheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'Shared recipe — read only. You can still log it to your diary.',
              style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}

class _IngredientRow extends StatelessWidget {
  const _IngredientRow({
    super.key,
    required this.index,
    required this.line,
    required this.readOnly,
    required this.onRemove,
  });

  final int index;
  final _DraftIngredient line;
  final bool readOnly;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final macros = line.macros;
    return Card(
      child: ListTile(
        title: Text(
          line.foodDescription,
          style: AppText.ui(size: 14, weight: FontWeight.w600),
        ),
        subtitle: Text(
          '${_format(line.grams)} g · '
          '${macros.calories.toStringAsFixed(2)} kcal · '
          'P ${macros.protein.toStringAsFixed(2)} · '
          'C ${macros.carbs.toStringAsFixed(2)} · '
          'F ${macros.fat.toStringAsFixed(2)}',
          style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
        ),
        trailing: readOnly
            ? null
            : IconButton(
                key: TestKeys.recipeIngredientRemove(index),
                tooltip: 'Remove ingredient',
                icon: const Icon(Icons.close),
                onPressed: onRemove,
              ),
      ),
    );
  }

  String _format(double value) =>
      value == value.roundToDouble() ? value.toInt().toString() : '$value';
}

class _MacroPreview extends StatelessWidget {
  const _MacroPreview({required this.totals, required this.perServing});

  final RecipeMacros totals;
  final RecipeMacros perServing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AppCard(
      key: TestKeys.recipeTotalsPreview,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Totals', style: AppText.ui(size: 12, weight: FontWeight.w700)),
          const SizedBox(height: 4),
          _line(totals),
          const SizedBox(height: 12),
          Text(
            'Per serving',
            style: AppText.ui(size: 12, weight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          _line(perServing),
          const SizedBox(height: 8),
          Text(
            'Live estimate — the server recomputes on save.',
            style: AppText.ui(size: 11, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _line(RecipeMacros macros) {
    return Text(
      '${macros.calories.toStringAsFixed(2)} kcal · '
      'P ${macros.protein.toStringAsFixed(2)} g · '
      'C ${macros.carbs.toStringAsFixed(2)} g · '
      'F ${macros.fat.toStringAsFixed(2)} g',
      style: AppText.ui(size: 14, weight: FontWeight.w600),
    );
  }
}
