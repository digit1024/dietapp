import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/test_keys.dart';
import '../../../widgets/common.dart';
import '../composer_controller.dart';

/// The macro-only quick line (replaces the old "Log manually" screen mode):
/// label + grams + unit + per-100 macros → a free-text composer line.
class ManualLineForm extends ConsumerStatefulWidget {
  const ManualLineForm({super.key});

  @override
  ConsumerState<ManualLineForm> createState() => _ManualLineFormState();
}

class _ManualLineFormState extends ConsumerState<ManualLineForm> {
  final _label = TextEditingController();
  final _grams = TextEditingController(text: '100');
  final _unit = TextEditingController(text: 'g');
  final _calories = TextEditingController();
  final _protein = TextEditingController();
  final _carbs = TextEditingController();
  final _fat = TextEditingController();

  @override
  void dispose() {
    for (final c in [
      _label,
      _grams,
      _unit,
      _calories,
      _protein,
      _carbs,
      _fat,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _add() {
    final ok = ref
        .read(composerControllerProvider.notifier)
        .addManualLine(
          label: _label.text,
          gramsText: _grams.text,
          unit: _unit.text,
          caloriesText: _calories.text,
          protein: _protein.text,
          carbs: _carbs.text,
          fat: _fat.text,
        );
    if (!ok) return;
    // Stay-open rule (same as catalog expansions): clear values for the next.
    _label.clear();
    _calories.clear();
    _protein.clear();
    _carbs.clear();
    _fat.clear();
    _grams.text = '100';
    _unit.text = 'g';
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      key: TestKeys.manualLineForm,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionTitle('Add by hand'),
        TextField(
          key: TestKeys.manualLineLabel,
          controller: _label,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Item name'),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: TestKeys.manualLineGrams,
                controller: _grams,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Amount'),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 90,
              child: TextField(
                key: TestKeys.manualLineUnit,
                controller: _unit,
                decoration: const InputDecoration(labelText: 'Unit'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                key: TestKeys.manualLineCalories,
                controller: _calories,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'kcal / 100'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: TestKeys.manualLineProtein,
                controller: _protein,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Protein / 100'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                key: TestKeys.manualLineCarbs,
                controller: _carbs,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Carbs / 100'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                key: TestKeys.manualLineFat,
                controller: _fat,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Fat / 100'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            key: TestKeys.manualLineAdd,
            onPressed: _add,
            icon: const Icon(Icons.add),
            label: const Text('Add line'),
          ),
        ),
      ],
    );
  }
}
