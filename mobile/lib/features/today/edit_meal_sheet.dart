import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/test_keys.dart';
import '../../data/repositories/meal_repository.dart';
import '../../domain/models/meal.dart';
import 'today_provider.dart';

Future<void> showEditMealSheet({
  required BuildContext context,
  required WidgetRef ref,
  required Meal meal,
  required String dateStr,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => _EditMealSheet(
      ref: ref,
      meal: meal,
      dateStr: dateStr,
      parentContext: context,
    ),
  );
}

class _EditMealSheet extends StatefulWidget {
  const _EditMealSheet({
    required this.ref,
    required this.meal,
    required this.dateStr,
    required this.parentContext,
  });

  final WidgetRef ref;
  final Meal meal;
  final String dateStr;
  final BuildContext parentContext;

  @override
  State<_EditMealSheet> createState() => _EditMealSheetState();
}

class _EditMealSheetState extends State<_EditMealSheet> {
  late final TextEditingController _nameController;
  late final TextEditingController _caloriesController;
  late final TextEditingController _quantityController;

  @override
  void initState() {
    super.initState();
    final meal = widget.meal;
    _nameController = TextEditingController(text: meal.mealName);
    _caloriesController = TextEditingController(text: '${meal.calories}');
    _quantityController = TextEditingController(text: '${meal.quantity}');
  }

  @override
  void dispose() {
    _nameController.dispose();
    _caloriesController.dispose();
    _quantityController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final meal = widget.meal;
    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 16,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Edit meal', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 16),
            TextField(
              key: TestKeys.editMealName,
              controller: _nameController,
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            const SizedBox(height: 12),
            TextField(
              key: TestKeys.editMealCalories,
              controller: _caloriesController,
              decoration: const InputDecoration(labelText: 'Calories'),
              keyboardType: TextInputType.number,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _quantityController,
              decoration: InputDecoration(labelText: 'Quantity (${meal.unit})'),
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
            ),
            const SizedBox(height: 16),
            FilledButton(
              key: TestKeys.editMealSave,
              onPressed: _save,
              child: const Text('Save changes'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _save() async {
    final calories = int.tryParse(_caloriesController.text.trim());
    final quantity = double.tryParse(_quantityController.text.trim());
    if (calories == null || quantity == null) return;

    final meal = widget.meal;
    try {
      await widget.ref.read(mealRepositoryProvider).updateMeal(
            meal.id,
            {
              'mealName': _nameController.text.trim(),
              'date': meal.date,
              'time': meal.time,
              'quantity': quantity,
              'unit': meal.unit,
              'calories': calories,
              if (meal.protein != null) 'protein': meal.protein,
              if (meal.carbs != null) 'carbs': meal.carbs,
              if (meal.fat != null) 'fat': meal.fat,
            },
          );
      widget.ref.invalidate(dailySummaryProvider(widget.dateStr));
      if (!mounted) return;
      Navigator.pop(context);
      if (widget.parentContext.mounted) {
        ScaffoldMessenger.of(widget.parentContext).showSnackBar(
          const SnackBar(content: Text('Meal updated')),
        );
      }
    } catch (e) {
      if (widget.parentContext.mounted) {
        ScaffoldMessenger.of(widget.parentContext).showSnackBar(
          SnackBar(content: Text('Update failed: $e')),
        );
      }
    }
  }
}
