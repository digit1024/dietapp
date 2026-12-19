import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/test_keys.dart';
import '../../../data/repositories/meal_repository.dart';
import '../../../domain/models/food.dart';
import '../../../domain/models/food_history.dart';
import '../../../domain/models/meal.dart';
import '../../../domain/models/meal_item.dart';
import '../../../theme.dart';
import '../../../widgets/common.dart';
import '../../composer/composer_common.dart';
import '../../composer/composer_controller.dart';
import '../../composer/composer_sheet.dart';
import '../../trends/trends_provider.dart';
import '../quick_log.dart';
import '../today_provider.dart';

/// P7c: one DAY SLOT (breakfast/lunch/snack/dinner/other), always visible —
/// the day is a checklist, not a record. The header's "+" opens the INLINE
/// quick-log panel (chip/result tap logs instantly, plan R1); meals list
/// under it with a VISIBLE ✕ (delete + recreate-undo), expandable to items
/// each with their own ✕ (PATCH minus that line; the last one deletes the
/// meal). Composite editing stays the sheet's job, reachable from the panel.
class SlotCard extends ConsumerWidget {
  const SlotCard({
    super.key,
    required this.type,
    required this.meals,
    required this.date,
    this.fitsHint,
  });

  final String type;
  final List<Meal> meals;
  final String date;

  /// "≈ 600 kcal fits" — only for unlogged slots on today (P7 plan R3).
  final String? fitsHint;

  static const _icons = {
    'breakfast': Icons.free_breakfast_outlined,
    'lunch': Icons.lunch_dining_outlined,
    'snack': Icons.cookie_outlined,
    'dinner': Icons.dinner_dining_outlined,
    'other': Icons.local_cafe_outlined,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final total = meals.fold<double>(0, (sum, m) => sum + m.calories);
    final quick = ref.watch(quickLogProvider);
    final panelOpen = quick.openSlot == type;
    return Card(
      key: TestKeys.slotCard(type),
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            dense: true,
            key: TestKeys.slotHeader(type),
            leading: Icon(
              _icons[type] ?? Icons.restaurant_outlined,
              color: scheme.primary,
            ),
            title: Text(
              meals.isEmpty
                  ? mealTypeLabel(type)
                  : '${mealTypeLabel(type)} · ${total.round()} kcal',
              style: AppText.ui(size: 15, weight: FontWeight.w600),
            ),
            subtitle: fitsHint == null
                ? null
                : Text(
                    fitsHint!,
                    style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                  ),
            trailing: IconButton(
              key: TestKeys.groupAddSlot(type),
              tooltip: 'Add to $type',
              icon: Icon(
                panelOpen
                    ? Icons.remove_circle_outline
                    : Icons.add_circle_outline,
                color: scheme.primary,
              ),
              onPressed: () =>
                  ref.read(quickLogProvider.notifier).toggleSlot(type),
            ),
          ),
          for (final meal in meals) _MealRow(meal: meal, date: date),
          if (panelOpen) const _QuickPanel(),
        ],
      ),
    );
  }
}

/// The slot's quick-log panel: scan, search, and the account's recent chips.
/// Every add POSTs a single-line meal instantly; the snack undoes it.
class _QuickPanel extends ConsumerWidget {
  const _QuickPanel();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final quick = ref.watch(quickLogProvider);
    final controller = ref.read(quickLogProvider.notifier);
    final slot = quick.openSlot!;
    final scheme = Theme.of(context).colorScheme;
    final recents = ref.watch(composerRecentsProvider);
    final query = quick.query.trim();

    return Padding(
      key: TestKeys.quickPanel(slot),
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconButton(
                key: TestKeys.quickScan,
                tooltip: 'Scan barcode',
                icon: const Icon(Icons.qr_code_scanner),
                onPressed: () => _scan(context, ref, slot),
              ),
              Expanded(
                child: TextField(
                  key: TestKeys.quickSearchField,
                  onChanged: controller.queryChanged,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Search to add…',
                    prefixIcon: const Icon(Icons.search, size: 20),
                  ),
                ),
              ),
            ],
          ),
          if (quick.error != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                quick.error!,
                key: TestKeys.quickError,
                style: AppText.ui(size: 13, color: scheme.error),
              ),
            ),
          if (query.isEmpty) ..._recentChips(context, ref, recents, quick),
          if (query.isNotEmpty) ..._results(context, ref, quick),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: TestKeys.quickMore,
              onPressed: () {
                controller.toggleSlot(slot);
                openComposerSheet(
                  context,
                  args: ComposerOpenArgs(
                    mode: ComposerMode.create,
                    date: ref.read(selectedDateIsoProvider),
                    slot: slot,
                  ),
                );
              },
              icon: const Icon(Icons.tune, size: 18),
              label: const Text('Name, notes, more items…'),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _recentChips(
    BuildContext context,
    WidgetRef ref,
    ComposerRecents? recents,
    QuickLogState quick,
  ) {
    final items = recents?.recentItems ?? const <RecentItem>[];
    if (items.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text(
            'Nothing recent yet — search or scan, or use the full editor.',
            style: AppText.ui(
              size: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ];
    }
    final scheme = Theme.of(context).colorScheme;
    return [
      Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 2),
        child: Text(
          'Tap to log instantly',
          style: AppText.ui(size: 11, color: scheme.outline),
        ),
      ),
      Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          for (var i = 0; i < items.length && i < 6; i++)
            ActionChip(
              key: TestKeys.quickRecentChip(i),
              avatar: const Icon(Icons.bolt_outlined, size: 18),
              label: Text(items[i].label),
              onPressed: quick.inFlight > 0
                  ? null
                  : () => _add(
                      context,
                      ref,
                      () => ref
                          .read(quickLogProvider.notifier)
                          .addRecent(items[i]),
                    ),
            ),
        ],
      ),
    ];
  }

  List<Widget> _results(BuildContext context, WidgetRef ref, QuickLogState q) {
    if (q.searching) {
      return const [
        Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      ];
    }
    final page = q.results;
    if (page == null) return const [];
    final scheme = Theme.of(context).colorScheme;
    return [
      for (var i = 0; i < page.items.length; i++)
        ListTile(
          key: TestKeys.quickResult(i),
          dense: true,
          title: Text(
            page.items[i].description,
            style: AppText.ui(size: 14, weight: FontWeight.w600),
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            page.items[i].subtitle,
            style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
          ),
          trailing: const Icon(Icons.add_circle_outline),
          onTap: () => _add(
            context,
            ref,
            () => ref.read(quickLogProvider.notifier).addFood(page.items[i]),
          ),
        ),
      if (page.items.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text(
            'No product found — use the full editor to add it by hand or as '
            'a custom food.',
            style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
          ),
        ),
    ];
  }

  /// One add path for chips and results: POST, snack, undo.
  Future<void> _add(
    BuildContext context,
    WidgetRef ref,
    Future<Meal?> Function() action,
  ) async {
    final meal = await action();
    if (meal == null || !context.mounted) return;
    showActionSnackBar(
      context,
      'Logged ${meal.displayName}',
      undoLabel: 'Undo',
      onUndo: () => ref.read(quickLogProvider.notifier).undoMeal(meal),
    );
  }

  Future<void> _scan(BuildContext context, WidgetRef ref, String slot) async {
    final result = await context.push<Object?>('/scan?pick=1');
    if (!context.mounted || result == null) return;
    if (result is Food) {
      await _add(
        context,
        ref,
        () => ref.read(quickLogProvider.notifier).addFood(result),
      );
    } else if (result is ComposerMissCustom) {
      // Creating a custom food needs the form — hand over to the sheet.
      ref.read(quickLogProvider.notifier).toggleSlot(slot);
      openComposerSheet(
        context,
        args: ComposerOpenArgs(
          mode: ComposerMode.create,
          date: ref.read(selectedDateIsoProvider),
          slot: slot,
          prefillCustom: true,
          prefillName: result.name,
        ),
      );
    }
  }
}

/// One logged meal under its slot: label/time/kcal, a VISIBLE ✕ (delete with
/// a recreate-undo), and a tap-to-expand items panel where EACH line has its
/// own ✕ (PATCH minus that line; the last line deletes the meal).
class _MealRow extends ConsumerStatefulWidget {
  const _MealRow({required this.meal, required this.date});

  final Meal meal;
  final String date;

  @override
  ConsumerState<_MealRow> createState() => _MealRowState();
}

class _MealRowState extends ConsumerState<_MealRow> {
  bool _expanded = false;

  Meal get meal => widget.meal;

  void _invalidateDiary() {
    ref.invalidate(dailySummaryProvider(widget.date));
    ref.invalidate(weeklySummaryProvider);
  }

  /// The v2 body that rebuilds this meal exactly (undo of a delete). Empty
  /// items (legacy single-item rows) cannot be re-POSTed — no undo offered.
  static Map<String, dynamic> bodyFromMeal(Meal m) => {
    'date': m.date,
    'time': m.time,
    if (m.mealName.trim().isNotEmpty) 'name': m.mealName.trim(),
    if ((m.notes ?? '').isNotEmpty) 'notes': m.notes,
    'items': [for (final item in m.items) lineBody(item)],
  };

  /// Rebuild one stored line's wire body from its snapshot.
  static Map<String, dynamic> lineBody(MealItem item) => item.foodId != null
      ? ComposerLineBody.catalog(
          foodId: item.foodId!,
          grams: item.grams,
          unit: item.unit == 'ml' ? 'ml' : 'g',
        )
      : ComposerLineBody.freeText(
          label: item.label,
          grams: item.grams,
          unit: item.unit,
          calories: item.per100['calories'] ?? 0,
          protein: item.per100['protein'],
          carbs: item.per100['carbs'],
          fat: item.per100['fat'],
          fiber: item.per100['fiber'],
          sugar: item.per100['sugar'],
        );

  Future<void> _deleteMeal() async {
    final repo = ref.read(mealRepositoryProvider);
    final messenger = ScaffoldMessenger.of(context);
    final snapshot = meal;
    try {
      await repo.deleteMeal(snapshot.id);
    } on Object catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Delete failed: $e')));
      return;
    }
    if (!mounted) return;
    _invalidateDiary();
    if (snapshot.items.isEmpty) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Meal deleted')));
      return;
    }
    showActionSnackBar(
      context,
      'Deleted ${snapshot.displayName}',
      undoLabel: 'Undo',
      onUndo: () async {
        await repo.createMealV2(bodyFromMeal(snapshot));
        if (!mounted) return;
        _invalidateDiary();
      },
    );
  }

  /// Remove ONE line: PATCH the remainder; the last line deletes the meal.
  Future<void> _removeItem(MealItem gone) async {
    final repo = ref.read(mealRepositoryProvider);
    final remaining = [
      for (final it in meal.items)
        if (it.id != gone.id) it,
    ];
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (remaining.isEmpty) {
        await repo.deleteMeal(meal.id);
      } else {
        await repo.patchMeal(meal.id, {
          'items': [for (final it in remaining) lineBody(it)],
        });
      }
    } on Object catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Remove failed: $e')));
      return;
    }
    if (!mounted) return;
    _invalidateDiary();
    if (remaining.isEmpty) {
      // Hide first: the messenger QUEUES a second snack behind the live
      // "Removed …" one — this message must replace it, not wait 4 s.
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('Last item — meal deleted')),
        );
      return;
    }
    showActionSnackBar(
      context,
      'Removed ${gone.label}',
      undoLabel: 'Undo',
      onUndo: () async {
        await repo.patchMeal(meal.id, {
          'items': [for (final it in meal.items) lineBody(it)],
        });
        if (!mounted) return;
        _invalidateDiary();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final macros = <String>[
      if (meal.protein != null) 'P ${meal.protein!.round()}g',
      if (meal.carbs != null) 'C ${meal.carbs!.round()}g',
      if (meal.fat != null) 'F ${meal.fat!.round()}g',
    ];
    return Column(
      key: TestKeys.mealRow(meal.id),
      children: [
        ListTile(
          key: TestKeys.mealTile(meal.id),
          dense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          onTap: () => setState(() => _expanded = !_expanded),
          title: Semantics(
            label: '${meal.displayName}, ${meal.calories.round()} kilocalories',
            child: Text(
              meal.displayName,
              style: AppText.ui(size: 14, weight: FontWeight.w600),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          subtitle: Text(
            [meal.time, ...macros].join(' · '),
            style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                key: TestKeys.mealRemove(meal.id),
                tooltip: 'Delete meal',
                iconSize: 20,
                icon: Icon(Icons.close, color: scheme.error),
                onPressed: _deleteMeal,
              ),
              Text(
                '${meal.calories.round()} kcal',
                style: AppText.display(size: 15, color: scheme.primary),
              ),
            ],
          ),
        ),
        if (_expanded)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: Column(
              key: TestKeys.mealItemsPanel(meal.id),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (meal.items.isEmpty)
                  Text(
                    'Single-item meal logged by an older version — tap '
                    'Edit to give it items.',
                    style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                  )
                else
                  for (final item in meal.items)
                    Row(
                      children: [
                        Expanded(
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
                        IconButton(
                          key: TestKeys.itemRemove(meal.id, item.id),
                          tooltip: 'Remove item',
                          visualDensity: VisualDensity.compact,
                          iconSize: 18,
                          icon: Icon(Icons.close, color: scheme.error),
                          onPressed: () => _removeItem(item),
                        ),
                      ],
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
    );
  }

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
}

String _quantity(double value) => value == value.roundToDouble()
    ? value.toInt().toString()
    : value.toStringAsFixed(2);
