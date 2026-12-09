import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/test_keys.dart';
import '../../../theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/meal_form.dart';
import '../../today/today_provider.dart';
import '../log_meal_provider.dart';

/// Hand-entered meal — the React client's "Add Meal" form. The food search
/// cannot express a home-cooked plate, so this path takes the numbers directly.
class ManualMealForm extends ConsumerStatefulWidget {
  const ManualMealForm({super.key});

  @override
  ConsumerState<ManualMealForm> createState() => _ManualMealFormState();
}

class _ManualMealFormState extends ConsumerState<ManualMealForm> {
  late final MealFormController _form = MealFormController.blank();
  String? _error;

  @override
  void dispose() {
    _form.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final problem = _form.validate();
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }

    final meal = _form.buildMeal(date: ref.read(selectedDateIsoProvider));
    final saved = await ref.read(mealSaveProvider.notifier).save(meal);
    if (!mounted) return;

    if (!saved) {
      setState(
        () => _error =
            ref.read(mealSaveProvider).error ?? 'Could not save the meal',
      );
      return;
    }

    // Stay on the form (and clear it) so several meals can be logged at once;
    // the food-search path navigates to Today instead, since that flow logs one
    // item at a time.
    setState(() => _error = null);
    _form.reset();
    showAppSnackBar(context, 'Logged ${meal.mealName}');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final saving = ref.watch(mealSaveProvider).busy;

    return ListView(
      key: TestKeys.manualForm,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Text(
          'Logging to ${ref.watch(selectedDateIsoProvider)}',
          style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 16),
        MealForm(controller: _form),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              _error!,
              key: TestKeys.manualError,
              style: AppText.ui(size: 13, color: scheme.error),
            ),
          ),
        const SizedBox(height: 20),
        FilledButton.icon(
          key: TestKeys.manualSubmit,
          onPressed: saving ? null : _submit,
          icon: saving
              ? const SizedBox(
                  height: 18,
                  width: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.add),
          label: const Text('Add meal'),
        ),
      ],
    );
  }
}
