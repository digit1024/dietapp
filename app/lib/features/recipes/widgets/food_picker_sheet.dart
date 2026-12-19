import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/test_keys.dart';
import '../../../domain/models/food.dart';
import '../../../theme.dart';
import '../../../widgets/common.dart';
import '../../log_meal/log_meal_provider.dart';

/// Opens the existing debounced food search as a bottom sheet and returns the
/// picked food (or null when dismissed). Reuses the log-meal search provider so
/// the ingredient picker behaves exactly like the food log.
Future<Food?> showFoodPickerSheet(BuildContext context) {
  return showModalBottomSheet<Food>(
    context: context,
    isScrollControlled: true,
    builder: (_) => const _FoodPickerSheet(),
  );
}

class _FoodPickerSheet extends ConsumerStatefulWidget {
  const _FoodPickerSheet();

  @override
  ConsumerState<_FoodPickerSheet> createState() => _FoodPickerSheetState();
}

class _FoodPickerSheetState extends ConsumerState<_FoodPickerSheet> {
  final _controller = TextEditingController();

  @override
  void initState() {
    super.initState();
    // Clear any results left over from a previous food log. A provider may not
    // be modified during a widget life-cycle, so defer to after the first
    // frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(foodSearchProvider.notifier).reset();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final search = ref.watch(foodSearchProvider);
    final scheme = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 8, 16, 16 + bottomInset),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Add ingredient', style: AppText.display(size: 20)),
          const SizedBox(height: 12),
          SearchBar(
            key: TestKeys.recipeFoodSearch,
            controller: _controller,
            hintText: 'Search foods…',
            leading: const Icon(Icons.search),
            onChanged: (value) =>
                ref.read(foodSearchProvider.notifier).queryChanged(value),
          ),
          const SizedBox(height: 8),
          if (search.belowMinLength && !search.loading && search.error == null)
            const SearchMinLengthNotice(),
          if (search.loading)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            ),
          if (search.error != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                search.error!,
                style: AppText.ui(size: 13, color: scheme.error),
              ),
            ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final (index, food) in search.results.indexed)
                  ListTile(
                    key: TestKeys.recipeFoodResult(index),
                    title: Text(
                      food.description,
                      style: AppText.ui(size: 14, weight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      food.subtitle,
                      style: AppText.ui(
                        size: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    onTap: () => Navigator.of(context).pop(food),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Asks for an ingredient weight in grams. Returns null when cancelled or the
/// value is not a positive number.
Future<double?> askGramsDialog(
  BuildContext context, {
  required String foodDescription,
  double initial = 100,
}) {
  return showDialog<double>(
    context: context,
    builder: (dialogContext) =>
        _GramsDialog(foodDescription: foodDescription, initial: initial),
  );
}

class _GramsDialog extends StatefulWidget {
  const _GramsDialog({required this.foodDescription, required this.initial});

  final String foodDescription;
  final double initial;

  @override
  State<_GramsDialog> createState() => _GramsDialogState();
}

class _GramsDialogState extends State<_GramsDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: _format(widget.initial),
  );
  String? _error;

  static String _format(double value) =>
      value == value.roundToDouble() ? value.toInt().toString() : '$value';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final grams = double.tryParse(_controller.text.trim());
    if (grams == null || grams <= 0) {
      setState(() => _error = 'Enter a weight greater than 0');
      return;
    }
    Navigator.of(context).pop(grams);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text('Grams', style: AppText.display(size: 20)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.foodDescription,
            style: AppText.ui(size: 13, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          TextField(
            key: TestKeys.recipeGrams,
            controller: _controller,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Weight (g)'),
            onSubmitted: (_) => _submit(),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _error!,
                style: AppText.ui(size: 12, color: scheme.error),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: TestKeys.recipeGramsSave,
          onPressed: _submit,
          child: const Text('Add'),
        ),
      ],
    );
  }
}
