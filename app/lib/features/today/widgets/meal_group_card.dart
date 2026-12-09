import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/test_keys.dart';
import '../../../data/repositories/meal_repository.dart';
import '../../../domain/models/meal.dart';
import '../../../theme.dart';
import '../../../widgets/common.dart';
import '../edit_meal_sheet.dart';
import '../today_provider.dart';

/// One meal-type section of the day: a collapsible card listing its meals with
/// swipe-to-delete and tap-to-edit.
class MealGroupCard extends StatelessWidget {
  const MealGroupCard({super.key, required this.type, required this.meals});

  final String type;
  final List<Meal> meals;

  @override
  Widget build(BuildContext context) {
    final total = meals.fold<double>(0, (sum, meal) => sum + meal.calories);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        initiallyExpanded: true,
        title: Text(
          '${mealTypeLabel(type)} · ${total.round()} kcal',
          style: AppText.ui(size: 15, weight: FontWeight.w600),
        ),
        children: [for (final meal in meals) _MealTile(meal: meal)],
      ),
    );
  }
}

class _MealTile extends ConsumerWidget {
  const _MealTile({required this.meal});

  final Meal meal;

  Future<bool> _confirmDelete(BuildContext context) => confirmDialog(
    context,
    title: 'Delete meal?',
    message: '${meal.mealName} will be removed from ${meal.date}.',
    confirmLabel: 'Delete',
    confirmKey: TestKeys.deleteConfirm,
  );

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    // Captured up front: `context` must not be used after the await.
    final messenger = ScaffoldMessenger.of(context);
    final errorColor = Theme.of(context).colorScheme.error;
    try {
      await ref.read(mealRepositoryProvider).deleteMeal(meal.id);
      // invalidate (not refresh) so the list keeps its previous values while
      // the new ones load instead of flashing back to a spinner.
      ref.invalidate(dailySummaryProvider(meal.date));
      if (!kIsWeb) HapticFeedback.lightImpact();
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Meal deleted'),
          duration: Duration(seconds: 3),
        ),
      );
    } on Object catch (error) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Delete failed: $error'),
          duration: const Duration(seconds: 3),
          backgroundColor: errorColor,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final macros = <String>[
      if (meal.protein != null) 'P ${meal.protein!.round()}g',
      if (meal.carbs != null) 'C ${meal.carbs!.round()}g',
      if (meal.fat != null) 'F ${meal.fat!.round()}g',
    ];

    return Dismissible(
      key: TestKeys.mealDismissible(meal.id),
      direction: DismissDirection.endToStart,
      background: Container(
        color: scheme.error,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        child: Icon(Icons.delete_outline, color: scheme.onError),
      ),
      confirmDismiss: (_) => _confirmDelete(context),
      onDismissed: (_) => _delete(context, ref),
      child: ListTile(
        key: TestKeys.mealTile(meal.id),
        title: Text(
          meal.mealName,
          style: AppText.ui(size: 15, weight: FontWeight.w600),
        ),
        subtitle: Text(
          [
            meal.time,
            '${_quantity(meal.quantity)} ${meal.unit}'.trim(),
            ...macros,
          ].join(' · '),
          style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
        ),
        trailing: Text(
          '${meal.calories.round()} kcal',
          style: AppText.display(size: 16, color: scheme.primary),
        ),
        onTap: () => showEditMealSheet(context: context, meal: meal),
      ),
    );
  }
}

String _quantity(double value) => value == value.roundToDouble()
    ? value.toInt().toString()
    : value.toStringAsFixed(2);
