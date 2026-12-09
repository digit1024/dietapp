import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/config/test_keys.dart';
import '../core/utils/date_format.dart';
import '../domain/models/meal.dart';
import 'common.dart';

/// Owns the text controllers behind a [MealForm] and turns them back into a
/// [Meal]. Shared by the manual entry form and the edit sheet.
class MealFormController {
  MealFormController.blank({DateTime? now})
    : this._(seed: null, now: now ?? DateTime.now());

  MealFormController.fromMeal(Meal meal) : this._(seed: meal);

  MealFormController._({Meal? seed, DateTime? now})
    : name = TextEditingController(text: seed?.mealName ?? ''),
      time = TextEditingController(
        text: seed?.time ?? formatClock(now ?? DateTime.now()),
      ),
      quantity = TextEditingController(text: _number(seed?.quantity) ?? '1'),
      unit = TextEditingController(text: seed?.unit ?? 'serving'),
      calories = TextEditingController(text: _number(seed?.calories) ?? ''),
      protein = TextEditingController(text: _number(seed?.protein)),
      carbs = TextEditingController(text: _number(seed?.carbs)),
      fat = TextEditingController(text: _number(seed?.fat)),
      notes = TextEditingController(text: seed?.notes ?? ''),
      mealType = ValueNotifier<String?>(seed?.mealType),
      _fiber = seed?.fiber,
      _sugar = seed?.sugar,
      _createdAt = seed?.createdAt;

  final TextEditingController name;
  final TextEditingController time;
  final TextEditingController quantity;
  final TextEditingController unit;
  final TextEditingController calories;
  final TextEditingController protein;
  final TextEditingController carbs;
  final TextEditingController fat;
  final TextEditingController notes;

  /// Null until the user picks one: the type is derived by the server from the
  /// time, so a blank selection simply means "keep the time as it is".
  final ValueNotifier<String?> mealType;

  /// Columns the form does not edit but must not drop: an update sends the whole
  /// object, so anything not carried over here would be silently erased.
  final double? _fiber;
  final double? _sugar;
  final String? _createdAt;

  static String? _number(double? value) {
    if (value == null) return null;
    return value == value.roundToDouble()
        ? value.toInt().toString()
        : value.toString();
  }

  /// First validation problem, or null when the form can be submitted.
  String? validate() {
    if (name.text.trim().isEmpty) return 'Enter a meal name';
    if (!_timePattern.hasMatch(time.text.trim())) {
      return 'Time must be 24-hour HH:MM';
    }
    final kcal = num.tryParse(calories.text.trim());
    if (kcal == null || kcal < 0) return 'Enter the calories';
    final amount = num.tryParse(quantity.text.trim());
    if (amount == null || amount <= 0) return 'Quantity must be greater than 0';
    for (final field in [
      (protein, 'Protein'),
      (carbs, 'Carbs'),
      (fat, 'Fat'),
    ]) {
      final text = field.$1.text.trim();
      if (text.isEmpty) continue;
      final value = num.tryParse(text);
      if (value == null || value < 0) return '${field.$2} must be 0 or more';
    }
    return null;
  }

  Meal buildMeal({required String date, int id = 0}) => Meal(
    id: id,
    date: date,
    time: time.text.trim(),
    mealName: name.text.trim(),
    quantity: double.tryParse(quantity.text.trim()) ?? 1,
    unit: unit.text.trim().isEmpty ? 'serving' : unit.text.trim(),
    calories: double.tryParse(calories.text.trim()) ?? 0,
    protein: _optional(protein),
    carbs: _optional(carbs),
    fat: _optional(fat),
    fiber: _fiber,
    sugar: _sugar,
    notes: notes.text.trim().isEmpty ? null : notes.text.trim(),
    mealType: mealType.value,
    createdAt: _createdAt,
  );

  static double? _optional(TextEditingController controller) =>
      double.tryParse(controller.text.trim());

  /// Clears every field back to the blank state (used after a successful save
  /// so several meals can be logged in a row).
  void reset({DateTime? now}) {
    final moment = now ?? DateTime.now();
    for (final controller in [name, calories, protein, carbs, fat, notes]) {
      controller.clear();
    }
    quantity.text = '1';
    unit.text = 'serving';
    time.text = formatClock(moment);
    mealType.value = null;
  }

  void dispose() {
    for (final controller in [
      name,
      time,
      quantity,
      unit,
      calories,
      protein,
      carbs,
      fat,
      notes,
    ]) {
      controller.dispose();
    }
    mealType.dispose();
  }

  static final RegExp _timePattern = RegExp(r'^([01]?\d|2[0-3]):[0-5]\d$');
}

/// The meal fields: name, type, time, amount, calories, macros and notes.
class MealForm extends StatelessWidget {
  const MealForm({super.key, required this.controller});

  final MealFormController controller;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          key: TestKeys.manualName,
          controller: controller.name,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Meal name'),
        ),
        const SizedBox(height: 16),
        SectionTitle('Meal type'),
        ValueListenableBuilder<String?>(
          valueListenable: controller.mealType,
          builder: (context, selected, _) => MealTypeSelector(
            selected: selected ?? '',
            onChanged: (type) {
              controller.mealType.value = type;
              // Picking a type moves the time into that type's band; the server
              // is still what maps the time back to a type on read.
              final suggested = Meal.defaultTimeForType[type];
              if (suggested != null) controller.time.text = suggested;
            },
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(child: _TimeField(controller: controller.time)),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                key: TestKeys.manualQuantity,
                controller: controller.quantity,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Quantity'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: controller.unit,
                decoration: const InputDecoration(labelText: 'Unit'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: TestKeys.manualCalories,
                controller: controller.calories,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Calories'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                key: TestKeys.manualProtein,
                controller: controller.protein,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Protein (g)'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: TestKeys.manualCarbs,
                controller: controller.carbs,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Carbs (g)'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                key: TestKeys.manualFat,
                controller: controller.fat,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Fat (g)'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        TextField(
          controller: controller.notes,
          maxLines: 2,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Notes (optional)'),
        ),
      ],
    );
  }
}

class _TimeField extends StatelessWidget {
  const _TimeField({required this.controller});

  final TextEditingController controller;

  Future<void> _pick(BuildContext context) async {
    final parts = controller.text.split(':');
    final initial = TimeOfDay(
      hour: int.tryParse(parts.first) ?? 12,
      minute: parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0,
    );
    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked != null) {
      controller.text =
          '${picked.hour.toString().padLeft(2, '0')}:'
          '${picked.minute.toString().padLeft(2, '0')}';
    }
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      key: TestKeys.manualTime,
      controller: controller,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[\d:]'))],
      decoration: InputDecoration(
        labelText: 'Time',
        suffixIcon: IconButton(
          tooltip: 'Pick a time',
          icon: const Icon(Icons.schedule_outlined),
          onPressed: () => _pick(context),
        ),
      ),
    );
  }
}
