import 'package:flutter/material.dart';

import '../../../core/config/test_keys.dart';

/// Field values of the inline custom-food form (POST /foods).
class CustomFoodValues {
  const CustomFoodValues({
    required this.name,
    required this.calories,
    this.protein,
    this.carbs,
    this.fat,
    this.fiber,
    this.sugar,
    this.brand,
    this.portionLabel,
    this.portionGrams,
  });

  final String name;
  final String calories;
  final String? protein;
  final String? carbs;
  final String? fat;

  /// N9: fiber/sugar are accepted by the server but NOT echoed by the frozen
  /// food wire — the form keeps them locally (and they reach history through
  /// meal-item snapshots).
  final String? fiber;
  final String? sugar;
  final String? brand;
  final String? portionLabel;
  final String? portionGrams;

  bool get valid =>
      name.trim().isNotEmpty &&
      double.tryParse(calories.trim().replaceAll(',', '.')) != null;
}

/// The "Create custom food" expansion (NOT a route — P6b spec: the miss
/// ladder's final rung and the search-empty rung are inline). Submitting
/// POSTs /foods and the parent adds the returned product as a primed line.
class CustomFoodForm extends StatefulWidget {
  const CustomFoodForm({
    super.key,
    required this.onSubmit,
    required this.onCancel,
    this.prefillName,
    this.busy = false,
  });

  final Future<void> Function(CustomFoodValues values) onSubmit;
  final VoidCallback onCancel;
  final String? prefillName;
  final bool busy;

  @override
  State<CustomFoodForm> createState() => _CustomFoodFormState();
}

class _CustomFoodFormState extends State<CustomFoodForm> {
  late final TextEditingController _name = TextEditingController(
    text: widget.prefillName ?? '',
  );
  final _calories = TextEditingController();
  final _protein = TextEditingController();
  final _carbs = TextEditingController();
  final _fat = TextEditingController();
  final _fiber = TextEditingController();
  final _sugar = TextEditingController();
  final _brand = TextEditingController();
  final _portionLabel = TextEditingController();
  final _portionGrams = TextEditingController();
  bool _advanced = false;

  @override
  void didUpdateWidget(CustomFoodForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.prefillName != oldWidget.prefillName &&
        widget.prefillName != null &&
        _name.text.isEmpty) {
      _name.text = widget.prefillName!;
    }
  }

  @override
  void dispose() {
    for (final c in [
      _name,
      _calories,
      _protein,
      _carbs,
      _fat,
      _fiber,
      _sugar,
      _brand,
      _portionLabel,
      _portionGrams,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (!mounted) return;
    await widget.onSubmit(
      CustomFoodValues(
        name: _name.text,
        calories: _calories.text,
        protein: _blank(_protein),
        carbs: _blank(_carbs),
        fat: _blank(_fat),
        fiber: _blank(_fiber),
        sugar: _blank(_sugar),
        brand: _blank(_brand),
        portionLabel: _blank(_portionLabel),
        portionGrams: _blank(_portionGrams),
      ),
    );
  }

  static String? _blank(TextEditingController c) =>
      c.text.trim().isEmpty ? null : c.text.trim();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      key: TestKeys.customFoodForm,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Create custom food',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 4),
            Text(
              'Your own product, private to you (docs/STACK.md §4). Macros are '
              'per 100 g.',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            TextField(
              key: TestKeys.customFoodName,
              controller: _name,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Name *'),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: TestKeys.customFoodCalories,
                    controller: _calories,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(labelText: 'kcal *'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    key: TestKeys.customFoodProtein,
                    controller: _protein,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(labelText: 'Protein'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    key: TestKeys.customFoodCarbs,
                    controller: _carbs,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(labelText: 'Carbs'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    key: TestKeys.customFoodFat,
                    controller: _fat,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(labelText: 'Fat'),
                  ),
                ),
              ],
            ),
            TextButton(
              key: const Key('custom_food_advanced_toggle'),
              onPressed: () => setState(() => _advanced = !_advanced),
              child: Text(_advanced ? 'Fewer fields' : 'More fields'),
            ),
            if (_advanced) ...[
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: TestKeys.customFoodFiber,
                      controller: _fiber,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(labelText: 'Fiber'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      key: TestKeys.customFoodSugar,
                      controller: _sugar,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(labelText: 'Sugar'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      key: TestKeys.customFoodBrand,
                      controller: _brand,
                      decoration: const InputDecoration(labelText: 'Brand'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: TextField(
                      key: TestKeys.customFoodPortionLabel,
                      controller: _portionLabel,
                      decoration: const InputDecoration(
                        labelText: 'Portion label',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      key: TestKeys.customFoodPortionGrams,
                      controller: _portionGrams,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(labelText: 'Portion g'),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                TextButton(
                  key: const Key('custom_food_cancel'),
                  onPressed: widget.onCancel,
                  child: const Text('Cancel'),
                ),
                const Spacer(),
                FilledButton(
                  key: TestKeys.customFoodSubmit,
                  onPressed: widget.busy ? null : _submit,
                  child: widget.busy
                      ? const SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Create & add'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
