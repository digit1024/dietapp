import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/test_keys.dart';
import '../../data/repositories/goals_repository.dart';
import '../../widgets/common.dart';

/// Daily targets, stored locally (never sent to the server).
class GoalsScreen extends ConsumerStatefulWidget {
  const GoalsScreen({super.key});

  @override
  ConsumerState<GoalsScreen> createState() => _GoalsScreenState();
}

class _GoalsScreenState extends ConsumerState<GoalsScreen> {
  late final TextEditingController _calories;
  late final TextEditingController _protein;
  late final TextEditingController _carbs;
  late final TextEditingController _fat;

  @override
  void initState() {
    super.initState();
    final goals = ref.read(goalsProvider);
    _calories = TextEditingController(text: '${goals.calorieGoal}');
    _protein = TextEditingController(text: _whole(goals.proteinGoal));
    _carbs = TextEditingController(text: _whole(goals.carbsGoal));
    _fat = TextEditingController(text: _whole(goals.fatGoal));
  }

  @override
  void dispose() {
    _calories.dispose();
    _protein.dispose();
    _carbs.dispose();
    _fat.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final goals = ref
        .read(goalsProvider)
        .copyWith(
          calorieGoal: int.tryParse(_calories.text.trim()) ?? 2000,
          proteinGoal: double.tryParse(_protein.text.trim()) ?? 150,
          carbsGoal: double.tryParse(_carbs.text.trim()) ?? 200,
          fatGoal: double.tryParse(_fat.text.trim()) ?? 65,
        );
    await ref.read(goalsProvider.notifier).update(goals);
    if (!mounted) return;
    showAppSnackBar(context, 'Goals saved');
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Goals')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            key: TestKeys.goalsCalories,
            controller: _calories,
            decoration: const InputDecoration(
              labelText: 'Daily calories (kcal)',
            ),
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: 12),
          TextField(
            key: TestKeys.goalsProtein,
            controller: _protein,
            decoration: const InputDecoration(labelText: 'Protein (g)'),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
          ),
          const SizedBox(height: 12),
          TextField(
            key: TestKeys.goalsCarbs,
            controller: _carbs,
            decoration: const InputDecoration(labelText: 'Carbs (g)'),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
          ),
          const SizedBox(height: 12),
          TextField(
            key: TestKeys.goalsFat,
            controller: _fat,
            decoration: const InputDecoration(labelText: 'Fat (g)'),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
          ),
          const SizedBox(height: 24),
          FilledButton(
            key: TestKeys.goalsSave,
            onPressed: _save,
            child: const Text('Save goals'),
          ),
        ],
      ),
    );
  }

  String _whole(double value) =>
      value == value.roundToDouble() ? value.toInt().toString() : '$value';
}
