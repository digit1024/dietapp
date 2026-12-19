import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/test_keys.dart';
import '../../../data/repositories/meal_repository.dart';
import '../../../domain/models/meal.dart';
import '../../../features/composer/composer_common.dart';
import '../../../features/composer/composer_controller.dart';
import '../../../features/composer/composer_sheet.dart';
import '../../../theme.dart';
import '../../../widgets/common.dart';
import '../today_provider.dart';
import '../../trends/trends_provider.dart';

/// One meal-type section of the day: a collapsible card listing its meals with
/// swipe-to-delete and tap-to-expand (items read-only + Edit / Re-log). The
/// slot "+" in the header opens the composer primed for this type (P6b spec:
/// FAB/+ on day AND meal-slot).
class MealGroupCard extends StatelessWidget {
  const MealGroupCard({
    super.key,
    required this.type,
    required this.meals,
    this.date,
  });

  final String type;
  final List<Meal> meals;

  /// The day the group belongs to — the slot "+" primes the composer with it
  /// even when the group is empty and [meals] carries no date.
  final String? date;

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
        trailing: IconButton(
          key: TestKeys.groupAddSlot(type),
          tooltip: 'Add a $type',
          icon: const Icon(Icons.add),
          onPressed: () => openComposerSheet(
            context,
            args: ComposerOpenArgs(
              mode: ComposerMode.create,
              date: date ?? _dateOf(meals),
              slot: type,
            ),
          ),
        ),
        children: [for (final meal in meals) _MealTile(meal: meal)],
      ),
    );
  }

  static String _dateOf(List<Meal> meals) =>
      meals.isEmpty ? '' : meals.first.date;
}

class _MealTile extends ConsumerStatefulWidget {
  const _MealTile({required this.meal});

  final Meal meal;

  @override
  ConsumerState<_MealTile> createState() => _MealTileState();
}

class _MealTileState extends ConsumerState<_MealTile> {
  Meal get meal => widget.meal;
  bool _expanded = false;

  Future<bool> _confirmDelete(BuildContext context) => confirmDialog(
    context,
    title: 'Delete meal?',
    message: '${meal.mealName} will be removed from ${meal.date}.',
    confirmLabel: 'Delete',
    confirmKey: TestKeys.deleteConfirm,
  );

  Future<void> _relog() async {
    final repository = ref.read(mealRepositoryProvider);
    try {
      final copy = await repository.relogMeal(meal.id);
      ref.invalidate(dailySummaryProvider(copy.date));
      ref.invalidate(weeklySummaryProvider);
      if (!mounted) return;
      showActionSnackBar(
        context,
        'Re-logged ${copy.displayName}',
        undoLabel: 'Undo',
        onUndo: () async {
          await repository.deleteMeal(copy.id);
          ref.invalidate(dailySummaryProvider(copy.date));
          ref.invalidate(weeklySummaryProvider);
        },
      );
    } on Object catch (e) {
      if (!mounted) return;
      showAppSnackBar(context, 'Re-log failed: $e', isError: true);
    }
  }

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
  Widget build(BuildContext context) {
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
      child: Column(
        children: [
          // a11y: name → amount → macros → kcal in one semantic label.
          ListTile(
            key: TestKeys.mealTile(meal.id),
            title: Semantics(
              label:
                  '${meal.displayName}, ${_quantity(meal.quantity)} '
                  '${meal.unit}, ${meal.calories.round()} kilocalories',
              child: Text(
                meal.displayName,
                style: AppText.ui(size: 15, weight: FontWeight.w600),
              ),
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
            // tap = expand items panel (P6b); Edit/Re-log live inside it.
            onTap: () => setState(() => _expanded = !_expanded),
          ),
          if (_expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Column(
                key: TestKeys.mealItemsPanel(meal.id),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (meal.items.isEmpty)
                    Text(
                      'Single-item meal logged by an older version — tap '
                      'Edit to give it items.',
                      style: AppText.ui(
                        size: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    )
                  else
                    for (final item in meal.items)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Text(
                          '${item.label} · ${_quantity(item.grams)} '
                          '${item.unit} · ${item.lineMacros.calories.round()} '
                          'kcal',
                          style: AppText.ui(
                            size: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      OutlinedButton.icon(
                        key: TestKeys.mealEdit(meal.id),
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        label: const Text('Edit'),
                        onPressed: () => openComposerSheet(
                          context,
                          args: ComposerOpenArgs(
                            mode: ComposerMode.editMeal,
                            meal: meal,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      OutlinedButton.icon(
                        key: TestKeys.mealRelog(meal.id),
                        icon: const Icon(Icons.replay, size: 18),
                        label: const Text('Re-log'),
                        onPressed: _relog,
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

String _quantity(double value) => value == value.roundToDouble()
    ? value.toInt().toString()
    : value.toStringAsFixed(2);
