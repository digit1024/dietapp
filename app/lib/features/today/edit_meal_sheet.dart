import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/config/test_keys.dart';
import '../../data/repositories/meal_repository.dart';
import '../../domain/models/meal.dart';
import '../../theme.dart';
import '../../widgets/meal_form.dart';
import 'today_provider.dart';

/// Opens the edit sheet for [meal]. The sheet is a route under the app's
/// [ProviderScope], so it gets its own `ref`.
Future<void> showEditMealSheet({
  required BuildContext context,
  required Meal meal,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => EditMealSheet(meal: meal),
  );
}

/// Full meal editor: name, type/time, amount, calories, all three macros and
/// notes. The pre-migration sheet only edited name, calories and quantity.
class EditMealSheet extends ConsumerStatefulWidget {
  const EditMealSheet({super.key, required this.meal});

  final Meal meal;

  @override
  ConsumerState<EditMealSheet> createState() => _EditMealSheetState();
}

class _EditMealSheetState extends ConsumerState<EditMealSheet> {
  late final MealFormController _form = MealFormController.fromMeal(widget.meal);
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _form.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final problem = _form.validate();
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    // Captured before the pop: the sheet's own context is gone afterwards.
    final messenger = ScaffoldMessenger.of(context);
    final updated = _form.buildMeal(
      date: widget.meal.date,
      id: widget.meal.id,
    );

    try {
      await ref.read(mealRepositoryProvider).updateMeal(updated);
      // invalidate (not refresh): the day keeps showing its previous totals
      // while the new ones load instead of flashing back to a spinner.
      ref.invalidate(dailySummaryProvider(updated.date));
      if (mounted) Navigator.pop(context);
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Meal updated'),
          duration: Duration(seconds: 3),
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error is ApiException ? error.message : '$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        bottom: MediaQuery.viewInsetsOf(context).bottom + 16,
      ),
      child: SingleChildScrollView(
        child: Column(
          key: TestKeys.editMealSheet,
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Edit meal', style: AppText.display(size: 22)),
            const SizedBox(height: 4),
            Text(
              widget.meal.date,
              style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            MealForm(controller: _form),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  _error!,
                  key: TestKeys.editMealError,
                  style: AppText.ui(size: 13, color: scheme.error),
                ),
              ),
            const SizedBox(height: 20),
            FilledButton(
              key: TestKeys.editMealSave,
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Save changes'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
