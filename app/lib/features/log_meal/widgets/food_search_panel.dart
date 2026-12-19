import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/config/test_keys.dart';
import '../../../core/utils/date_format.dart';
import '../../../data/repositories/food_repository.dart';
import '../../../domain/models/food.dart';
import '../../../domain/models/meal.dart';
import '../../../theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/macro_chips.dart';
import '../../today/today_provider.dart';
import '../log_meal_provider.dart';

/// Food search → portion → quantity → save. The search debounces 400 ms and
/// needs at least THREE letters (P5 gate, docs/STACK.md §4): below it nothing
/// is queried and [SearchMinLengthNotice] explains why instead.
class FoodSearchPanel extends ConsumerStatefulWidget {
  const FoodSearchPanel({super.key});

  @override
  ConsumerState<FoodSearchPanel> createState() => _FoodSearchPanelState();
}

class _FoodSearchPanelState extends ConsumerState<FoodSearchPanel> {
  final _searchController = TextEditingController();

  Food? _selected;
  FoodPortion? _portion;
  double _quantity = 1;
  bool _loadingFood = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _select(Food item) async {
    setState(() => _loadingFood = true);
    try {
      final food = await ref.read(foodRepositoryProvider).getById(item.id);
      if (!mounted) return;
      setState(() {
        _selected = food;
        _portion = food.portions.isEmpty
            ? const FoodPortion(amount: 1, gramWeight: 100)
            : food.portions.first;
        _quantity = 1;
        _loadingFood = false;
      });
      ref.read(foodSearchProvider.notifier).reset();
      _searchController.clear();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _loadingFood = false);
      // P3b (N5 class): the snackbar is user-facing copy. The repository edge
      // raises ApiException (whose message is the server envelope's human
      // text — safe to show); anything else is raw runtime detail (a type
      // name, a SocketException dump) and must NEVER be interpolated.
      final detail = error is ApiException
          ? error.message
          : 'Something unexpected went wrong. Retry, or search for the '
                'food again.';
      showAppSnackBar(
        context,
        'Could not load that food: $detail',
        isError: true,
      );
    }
  }

  /// Per-100 g values scaled to the chosen portion and quantity through the
  /// ONE shared [Food.scaledMacros] (P3a N1) — the barcode review card logs
  /// byte-identical math, so the two paths structurally cannot diverge.
  ScaledMacros get _macros {
    final food = _selected;
    final portion = _portion;
    if (food == null || portion == null) return emptyScaledMacros;
    return food.scaledMacros(portion.gramWeight * _quantity);
  }

  Future<void> _save() async {
    final food = _selected;
    final portion = _portion;
    if (food == null || portion == null) return;

    final macros = _macros;
    final date = ref.read(selectedDateIsoProvider);
    final meal = Meal(
      id: 0,
      date: date,
      time: formatClock(DateTime.now()),
      mealName: food.description,
      quantity: _quantity,
      unit: portion.modifier ?? 'serving',
      calories: macros.calories ?? 0,
      protein: macros.protein,
      carbs: macros.carbs,
      fat: macros.fat,
    );

    final saved = await ref.read(mealSaveProvider.notifier).save(meal);
    if (!mounted) return;
    final error = ref.read(mealSaveProvider).error;
    if (saved) {
      showAppSnackBar(context, 'Logged ${meal.mealName}');
      setState(() {
        _selected = null;
        _portion = null;
        _quantity = 1;
      });
    } else {
      showAppSnackBar(
        context,
        'Save failed: ${error ?? 'unknown error'}',
        isError: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final search = ref.watch(foodSearchProvider);
    final saving = ref.watch(mealSaveProvider).busy;
    final scheme = Theme.of(context).colorScheme;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        SearchBar(
          key: TestKeys.logSearch,
          controller: _searchController,
          hintText: 'Search foods…',
          leading: const Icon(Icons.search),
          onChanged: (value) =>
              ref.read(foodSearchProvider.notifier).queryChanged(value),
        ),
        const SizedBox(height: 8),
        Text(
          'Logging to ${ref.watch(selectedDateIsoProvider)} · ${formatClock(DateTime.now())}',
          style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
        ),
        if (_selected == null &&
            search.belowMinLength &&
            !search.loading &&
            search.error == null)
          const SearchMinLengthNotice(),
        if (search.loading || _loadingFood)
          const Padding(
            padding: EdgeInsets.all(20),
            child: Center(child: CircularProgressIndicator()),
          ),
        if (search.error != null)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: ErrorView(
              title: 'Search failed',
              message: search.error!,
              onRetry: () => ref
                  .read(foodSearchProvider.notifier)
                  .queryChanged(_searchController.text),
            ),
          ),
        if (_selected == null && search.hasResults) ...[
          const SizedBox(height: 8),
          SectionTitle(
            search.total > search.results.length
                ? '${search.results.length} of ${search.total} matches'
                : '${search.total} ${search.total == 1 ? 'match' : 'matches'}',
          ),
          ...search.results.asMap().entries.map(
            (entry) => Card(
              margin: const EdgeInsets.only(bottom: 6),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                key: TestKeys.foodResult(entry.key),
                leading: _ResultThumb(food: entry.value, index: entry.key),
                title: Text(
                  entry.value.description,
                  style: AppText.ui(size: 14, weight: FontWeight.w600),
                ),
                subtitle: _ResultSubtitle(food: entry.value),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _select(entry.value),
              ),
            ),
          ),
        ],
        if (_selected == null &&
            !search.loading &&
            search.error == null &&
            // P5 gate: "Nothing found" may only appear after a REAL search.
            // Below the floor (short or trigram-less) the notice explains —
            // the empty state here would lie about a query that never fired.
            search.query.trim().isNotEmpty &&
            !search.belowMinLength &&
            !search.hasResults)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: EmptyState(
              key: TestKeys.searchEmpty,
              title: 'Nothing found',
              icon: Icons.qr_code_scanner,
              message: 'Try scanning or a different word.',
              action: OutlinedButton.icon(
                key: TestKeys.searchEmptyScan,
                onPressed: () => context.push('/scan'),
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Scan barcode'),
              ),
            ),
          ),
        if (_selected != null) ...[
          const SizedBox(height: 8),
          _SelectedFoodCard(
            food: _selected!,
            portion: _portion,
            quantity: _quantity,
            macros: _macros,
            saving: saving,
            onPortionChanged: (portion) => setState(() => _portion = portion),
            onQuantityChanged: (value) => setState(() => _quantity = value),
            onCancel: () => setState(() {
              _selected = null;
              _portion = null;
            }),
            onSave: _save,
          ),
        ],
      ],
    );
  }
}

/// Result-row thumbnail from the server-resolved render (P3 search polish).
/// No URL or a failing fetch degrades to the same food glyph the pre-P3 rows
/// effectively had — the row never renders a broken image.
class _ResultThumb extends StatelessWidget {
  const _ResultThumb({required this.food, required this.index});

  final Food food;
  final int index;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final placeholder = Container(
      key: TestKeys.foodResultImagePlaceholder(index),
      width: 44,
      height: 44,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(
        Icons.restaurant_outlined,
        size: 20,
        color: scheme.onSurfaceVariant,
      ),
    );
    final url = food.frontImageUrl;
    if (url == null) return placeholder;
    return SizedBox(
      width: 44,
      height: 44,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Image.network(
          url,
          key: TestKeys.foodResultImage(index),
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => placeholder,
          loadingBuilder: (context, child, progress) =>
              progress == null ? child : placeholder,
        ),
      ),
    );
  }
}

/// Secondary line: brand · weight, plus the existing per-100 kcal readout.
/// Legacy FDC rows (no brand/weight fields) keep showing just the kcal line.
class _ResultSubtitle extends StatelessWidget {
  const _ResultSubtitle({required this.food});

  final Food food;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final identity = [
      if (food.brandLine != null) food.brandLine!,
      if (food.quantityLabel != null) food.quantityLabel!,
    ].join(' · ');
    final style = AppText.ui(size: 12, color: scheme.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (identity.isNotEmpty)
          Text(identity, overflow: TextOverflow.ellipsis, style: style),
        Text(food.subtitle, overflow: TextOverflow.ellipsis, style: style),
      ],
    );
  }
}

class _SelectedFoodCard extends StatelessWidget {
  const _SelectedFoodCard({
    required this.food,
    required this.portion,
    required this.quantity,
    required this.macros,
    required this.saving,
    required this.onPortionChanged,
    required this.onQuantityChanged,
    required this.onCancel,
    required this.onSave,
  });

  final Food food;
  final FoodPortion? portion;
  final double quantity;
  final ScaledMacros macros;
  final bool saving;
  final ValueChanged<FoodPortion?> onPortionChanged;
  final ValueChanged<double> onQuantityChanged;
  final VoidCallback onCancel;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final portions = food.portions;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            food.description,
            style: AppText.ui(size: 16, weight: FontWeight.w700),
          ),
          if (food.foodCategory != null)
            Text(
              food.foodCategory!,
              style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
            ),
          const SizedBox(height: 16),
          if (portions.isNotEmpty)
            DropdownButtonFormField<FoodPortion>(
              key: TestKeys.logPortion,
              initialValue: portion ?? portions.first,
              decoration: const InputDecoration(labelText: 'Portion'),
              isExpanded: true,
              items: [
                for (final option in portions)
                  DropdownMenuItem(value: option, child: Text(option.label)),
              ],
              onChanged: onPortionChanged,
            )
          else
            Text(
              'Portion: ${(portion?.gramWeight ?? 100).round()}g per serving',
              style: AppText.ui(size: 13, color: scheme.onSurfaceVariant),
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text(
                'Quantity',
                style: AppText.ui(size: 13, color: scheme.onSurfaceVariant),
              ),
              const Spacer(),
              Text(
                quantity.toStringAsFixed(2),
                style: AppText.ui(size: 14, weight: FontWeight.w700),
              ),
            ],
          ),
          Slider(
            key: TestKeys.logQuantity,
            value: quantity.clamp(0.25, 5),
            min: 0.25,
            max: 5,
            divisions: 19,
            label: quantity.toStringAsFixed(2),
            onChanged: onQuantityChanged,
          ),
          const SizedBox(height: 4),
          AppCard(
            key: TestKeys.logPreview,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Text(
                  '${(macros.calories ?? 0).round()} kcal',
                  style: AppText.display(size: 20, color: scheme.primary),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: MacroChips(
                    protein: macros.protein ?? 0,
                    carbs: macros.carbs ?? 0,
                    fat: macros.fat ?? 0,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: onCancel,
                  child: const Text('Cancel'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: FilledButton(
                  key: TestKeys.logSaveMeal,
                  onPressed: saving ? null : onSave,
                  child: saving
                      ? const SizedBox(
                          height: 20,
                          width: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Save meal'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
