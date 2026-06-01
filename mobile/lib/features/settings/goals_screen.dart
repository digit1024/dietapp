import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/goals_repository.dart';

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
    _protein = TextEditingController(text: '${goals.proteinGoal.round()}');
    _carbs = TextEditingController(text: '${goals.carbsGoal.round()}');
    _fat = TextEditingController(text: '${goals.fatGoal.round()}');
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
    final goals = ref.read(goalsProvider).copyWith(
          calorieGoal: int.tryParse(_calories.text) ?? 2000,
          proteinGoal: double.tryParse(_protein.text) ?? 150,
          carbsGoal: double.tryParse(_carbs.text) ?? 200,
          fatGoal: double.tryParse(_fat.text) ?? 65,
        );
    await ref.read(goalsProvider.notifier).update(goals);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Goals saved')),
      );
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Goals')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _calories,
            decoration: const InputDecoration(labelText: 'Daily calories (kcal)'),
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _protein,
            decoration: const InputDecoration(labelText: 'Protein (g)'),
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _carbs,
            decoration: const InputDecoration(labelText: 'Carbs (g)'),
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _fat,
            decoration: const InputDecoration(labelText: 'Fat (g)'),
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: 24),
          FilledButton(onPressed: _save, child: const Text('Save goals')),
        ],
      ),
    );
  }
}
