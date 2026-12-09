import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
/// needs at least two characters before it queries the server.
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
      showAppSnackBar(
        context,
        'Could not load that food: $error',
        isError: true,
      );
    }
  }

  /// Per-100 g values scaled to the chosen portion and quantity. A nutrient the
  /// food record does not carry stays null instead of becoming a fake zero.
  _ScaledMacros get _macros {
    final food = _selected;
    final portion = _portion;
    if (food == null || portion == null) return const _ScaledMacros();
    final factor = (portion.gramWeight * _quantity) / 100;
    return _ScaledMacros(
      calories: food.calories == null ? null : food.calories! * factor,
      protein: food.protein == null ? null : food.protein! * factor,
      carbs: food.carbs == null ? null : food.carbs! * factor,
      fat: food.fat == null ? null : food.fat! * factor,
    );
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
                title: Text(
                  entry.value.description,
                  style: AppText.ui(size: 14, weight: FontWeight.w600),
                ),
                subtitle: Text(
                  entry.value.subtitle,
                  style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _select(entry.value),
              ),
            ),
          ),
        ],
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

class _ScaledMacros {
  const _ScaledMacros({this.calories, this.protein, this.carbs, this.fat});

  final double? calories;
  final double? protein;
  final double? carbs;
  final double? fat;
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
  final _ScaledMacros macros;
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
