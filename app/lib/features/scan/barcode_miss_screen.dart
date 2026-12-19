import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/config/test_keys.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../../widgets/meal_form.dart';
import '../log_meal/log_meal_provider.dart';
import '../today/today_provider.dart';
import 'scan_screen.dart';

/// Barcode-miss landing page (journey step "Manual-prefill", D2).
///
/// The 404 `unknown_barcode` is a *fact about the database*, not about the
/// food: the user holds the product, so the meal is entered by hand and the
/// note chip states why nothing was prefilled. Every field stays free exactly
/// as in the manual flow; the invariant "every path ends in a logged meal"
/// means this screen — never a dead toast — is where a miss lands.
class BarcodeMissScreen extends ConsumerStatefulWidget {
  const BarcodeMissScreen({super.key, required this.payload});

  final ScanMissPayload payload;

  @override
  ConsumerState<BarcodeMissScreen> createState() => _BarcodeMissScreenState();
}

class _BarcodeMissScreenState extends ConsumerState<BarcodeMissScreen> {
  /// Blank form + the one honest seed the journey carries: the name the user
  /// typed next to the code (unit/quantity stay free exactly as today).
  late final MealFormController _form = MealFormController.blank()
    ..name.text = widget.payload.typedName ?? '';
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
    showAppSnackBar(context, 'Logged ${meal.mealName}');
    context.go('/today');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final saving = ref.watch(mealSaveProvider).busy;
    return Scaffold(
      key: TestKeys.missPrefillScreen,
      appBar: AppBar(title: const Text('Add by hand')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          // The note chip: short, honest, no invented product data.
          Container(
            key: TestKeys.missNote,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: scheme.tertiaryContainer.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Icon(Icons.help_outline, size: 16, color: scheme.onSurface),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'This product is not in our database (code '
                    '${widget.payload.code}), so nothing could be prefilled.',
                    style: AppText.ui(size: 12),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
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
                style: AppText.ui(size: 13, color: scheme.error),
              ),
            ),
          const SizedBox(height: 20),
          FilledButton.icon(
            key: TestKeys.missSubmit,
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
      ),
    );
  }
}
