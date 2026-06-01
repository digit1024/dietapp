import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/config/test_keys.dart';
import '../../data/repositories/food_repository.dart';
import '../../data/repositories/meal_repository.dart';
import '../../domain/models/food.dart';
import '../today/today_provider.dart';

class LogMealScreen extends ConsumerStatefulWidget {
  const LogMealScreen({super.key});

  @override
  ConsumerState<LogMealScreen> createState() => _LogMealScreenState();
}

class _LogMealScreenState extends ConsumerState<LogMealScreen> {
  final _searchController = TextEditingController();
  Timer? _debounce;
  List<FoodSearchItem> _results = [];
  bool _searching = false;
  String? _searchError;

  FoodDetail? _selected;
  FoodPortion? _portion;
  double _quantity = 1;
  bool _saving = false;

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    if (value.trim().length < 2) {
      setState(() {
        _results = [];
        _searchError = null;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 400), () async {
      setState(() {
        _searching = true;
        _searchError = null;
      });
      try {
        final items =
            await ref.read(foodRepositoryProvider).search(value.trim());
        if (mounted) {
          setState(() {
            _results = items;
            _searching = false;
          });
        }
      } catch (e) {
        if (mounted) {
          setState(() {
            _searching = false;
            _searchError = e.toString();
          });
        }
      }
    });
  }

  Future<void> _selectFood(FoodSearchItem item) async {
    setState(() => _searching = true);
    try {
      final detail = await ref.read(foodRepositoryProvider).getById(item.id);
      setState(() {
        _selected = detail;
        _portion = detail.portions.isNotEmpty
            ? detail.portions.first
            : FoodPortion(id: 0, amount: 1, gramWeight: 100);
        _quantity = 1;
        _results = [];
        _searchController.clear();
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to load food: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Map<String, num> _computedMacros() {
    final food = _selected!;
    final portion = _portion!;
    final grams = portion.gramWeight * _quantity;
    final factor = grams / 100;
    return {
      'calories': ((food.calories ?? 0) * factor).round(),
      'protein': ((food.protein ?? 0) * factor),
      'carbs': ((food.carbs ?? 0) * factor),
      'fat': ((food.fat ?? 0) * factor),
    };
  }

  Future<void> _save() async {
    final food = _selected;
    final portion = _portion;
    if (food == null || portion == null) return;

    setState(() => _saving = true);
    final macros = _computedMacros();
    final now = DateTime.now();
    final date = formatDate(now);
    final time =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    try {
      await ref.read(mealRepositoryProvider).createMeal({
        'date': date,
        'time': time,
        'mealName': food.description,
        'quantity': _quantity,
        'unit': portion.modifier ?? 'serving',
        'calories': macros['calories'],
        'protein': macros['protein'],
        'carbs': macros['carbs'],
        'fat': macros['fat'],
      });
      ref.invalidate(dailySummaryProvider(date));
      HapticFeedback.lightImpact();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Meal logged')),
        );
        context.go('/today');
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Save failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final macros = _selected != null ? _computedMacros() : null;

    return Scaffold(
      appBar: AppBar(title: const Text('Log meal')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SearchBar(
            key: TestKeys.logSearch,
            controller: _searchController,
            hintText: 'Search foods…',
            onChanged: _onSearchChanged,
            leading: const Icon(Icons.search),
          ),
          if (_searching)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            ),
          if (_searchError != null)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(_searchError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          ..._results.asMap().entries.map(
            (entry) => ListTile(
              key: TestKeys.foodResult(entry.key),
              title: Text(entry.value.description),
              subtitle: Text(
                entry.value.calories != null
                    ? '${entry.value.calories!.round()} kcal / 100g'
                    : entry.value.foodCategory ?? '',
              ),
              onTap: () => _selectFood(entry.value),
            ),
          ),
          if (_selected != null) ...[
            const Divider(height: 32),
            Text(
              _selected!.description,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            if (_selected!.portions.isNotEmpty)
              DropdownButtonFormField<FoodPortion>(
                initialValue: _portion,
                decoration: const InputDecoration(labelText: 'Portion'),
                items: _selected!.portions
                    .map(
                      (p) => DropdownMenuItem(
                        value: p,
                        child: Text(p.label),
                      ),
                    )
                    .toList(),
                onChanged: (p) => setState(() => _portion = p),
              )
            else
              Text('Portion: ${(_portion?.gramWeight ?? 100).round()}g per serving'),
            const SizedBox(height: 8),
            Text('Quantity: ${_quantity.toStringAsFixed(1)}'),
            Slider(
              value: _quantity,
              min: 0.25,
              max: 5,
              divisions: 19,
              label: _quantity.toStringAsFixed(2),
              onChanged: (v) => setState(() => _quantity = v),
            ),
            if (macros != null)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    'Preview: ${macros['calories']} kcal · '
                    'P ${(macros['protein'] as double).toStringAsFixed(0)}g · '
                    'C ${(macros['carbs'] as double).toStringAsFixed(0)}g · '
                    'F ${(macros['fat'] as double).toStringAsFixed(0)}g',
                  ),
                ),
              ),
            const SizedBox(height: 16),
            FilledButton(
              key: TestKeys.logSaveMeal,
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Save meal'),
            ),
          ],
        ],
      ),
    );
  }
}
