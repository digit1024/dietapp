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
import 'widgets/food_picker_sheet.dart';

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
/// The ADMIN shared-library editor (P6c: the user-mode branch is gone — the
/// user surfaces are the composer template modes and the My Meals tab; this
/// screen only curates the global library).
class RecipeEditorScreen extends ConsumerWidget {
  const RecipeEditorScreen({
    super.key,
    this.recipeId,
    this.initialRecipe,
    this.invalidId = false,
  });

  /// Null → create a new global meal; otherwise the recipe to load/edit.
  final int? recipeId;

  /// The global recipe supplied by the admin list.
  final Recipe? initialRecipe;

  /// The route's id was not an integer (`/recipes/abc`): show a load error
  /// instead of degrading to the "new recipe" form.
  final bool invalidId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (invalidId) {
      return _errorScaffold(
        title: 'Meal not found',
        message: 'This shared-meal link is invalid.',
      );
    }
    final provided = initialRecipe;
    if (provided != null) {
      return _RecipeForm(
        key: ValueKey('admin-recipe-${provided.id}'),
        recipe: provided,
        isNew: false,
      );
    }
    final id = recipeId;
    if (id == null) {
      return const _RecipeForm(
        key: ValueKey('admin-new-recipe'),
        recipe: Recipe(id: 0, name: '', servings: 1),
        isNew: true,
      );
    }
    return ref
        .watch(adminRecipeByIdProvider(id))
        .when(
          loading: _loadingScaffold,
          error: (error, _) => _errorScaffold(
            title: 'Cannot load this shared meal',
            message: error is ApiException ? error.message : '$error',
            onRetry: () => ref.invalidate(adminRecipeByIdProvider(id)),
          ),
          data: (recipe) => _RecipeForm(
            key: ValueKey('admin-recipe-${recipe.id}'),
            recipe: recipe,
            isNew: false,
          ),
        );
  }

  Widget _loadingScaffold() => Scaffold(
    key: TestKeys.recipeEditor,
    appBar: AppBar(title: const Text('Shared meal')),
    body: const Center(child: CircularProgressIndicator(key: TestKeys.loading)),
  );

  Widget _errorScaffold({
    required String title,
    required String message,
    VoidCallback? onRetry,
  }) => Scaffold(
    key: TestKeys.recipeEditor,
    appBar: AppBar(title: const Text('Shared meal')),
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
  const _RecipeForm({super.key, required this.recipe, required this.isNew});

  final Recipe recipe;
  final bool isNew;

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

  String? get _providerError => ref.read(adminActionsProvider).error;

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final saved = widget.isNew
        ? await ref.read(adminActionsProvider.notifier).createRecipe(_draft())
        : await ref
              .read(adminActionsProvider.notifier)
              .updateRecipe(widget.recipe.id, _draft());
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = saved == null ? (_providerError ?? 'Could not save') : null;
    });
    if (saved != null) {
      showAppSnackBar(
        context,
        widget.isNew ? 'Shared meal created' : 'Shared meal saved',
      );
      if (context.canPop()) context.pop();
    } else {
      showAppSnackBar(context, _error!, isError: true);
    }
  }

  Future<void> _delete() async {
    final confirmed = await confirmDialog(
      context,
      title: 'Delete shared meal?',
      message: '“${widget.recipe.name}” will be removed.',
      confirmLabel: 'Delete',
      confirmKey: TestKeys.deleteConfirm,
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final deleted = await ref
        .read(adminActionsProvider.notifier)
        .deleteRecipe(widget.recipe.id);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = deleted ? null : (_providerError ?? 'Could not delete');
    });
    if (deleted) {
      showAppSnackBar(context, 'Shared meal deleted');
      if (context.canPop()) context.pop();
    } else {
      showAppSnackBar(context, _error!, isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _busy;
    final error = _error;
    final title = widget.isNew ? 'New shared meal' : 'Edit shared meal';

    return Scaffold(
      key: TestKeys.recipeEditor,
      appBar: AppBar(title: Text(title)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          TextField(
            key: TestKeys.recipeName,
            controller: _name,
            readOnly: false,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Name'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          TextField(
            key: TestKeys.recipeDescription,
            controller: _description,
            readOnly: false,
            maxLines: 3,
            minLines: 1,
            decoration: const InputDecoration(labelText: 'Description'),
          ),
          const SizedBox(height: 12),
          TextField(
            key: TestKeys.recipeServings,
            controller: _servings,
            readOnly: false,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Servings'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 20),
          SectionTitle(
            'Ingredients',
            trailing: TextButton.icon(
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
                  readOnly: false,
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
          FilledButton(
            key: TestKeys.recipeSave,
            onPressed: busy || !_canSave ? null : _save,
            child: busy
                ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(widget.isNew ? 'Create shared meal' : 'Save changes'),
          ),
          if (!widget.isNew) ...[
            const SizedBox(height: 4),
            TextButton.icon(
              key: TestKeys.recipeDelete,
              onPressed: busy ? null : _delete,
              icon: Icon(
                Icons.delete_outline,
                color: Theme.of(context).colorScheme.error,
              ),
              label: Text(
                'Delete shared meal',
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
