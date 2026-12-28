import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_exception.dart';
import '../../core/config/test_keys.dart';
import '../../theme.dart';
import '../../data/repositories/meal_repository.dart';
import '../../domain/models/meal_item.dart';
import '../../widgets/meal_form.dart';
import '../composer/composer_common.dart';
import '../composer/composer_controller.dart';
import '../composer/composer_sheet.dart';
import '../today/today_provider.dart';
import '../trends/trends_provider.dart';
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
  bool _saving = false;

  @override
  void dispose() {
    _form.dispose();
    super.dispose();
  }

  /// P6b: the miss path saves through the v2 composite endpoint as ONE
  /// free-text line. The form still works in per-MEAL macros (that is what
  /// people hold in their hands), so the client converts to the wire's
  /// per-100 basis: `per100 = flat * 100 / quantity` — the exact inverse of
  /// the server's line math, which then reproduces the typed totals (this is
  /// the free-text contract, NOT catalog snapshot math: docs/STACK.md §4 B2).
  Map<String, dynamic> _v2Body() {
    final quantity = double.tryParse(_form.quantity.text.trim()) ?? 0;
    final unit = _form.unit.text.trim().isEmpty
        ? 'serving'
        : _form.unit.text.trim();
    double? flat(TextEditingController c) => double.tryParse(c.text.trim());
    double? per100(double? value) =>
        value == null || quantity <= 0 ? null : value * 100 / quantity;
    return {
      'date': ref.read(selectedDateIsoProvider),
      'time': _form.time.text.trim(),
      'name': _form.name.text.trim(),
      'items': [
        ComposerLineBody.freeText(
          label: _form.name.text.trim(),
          grams: quantity,
          unit: unit,
          calories: per100(flat(_form.calories)) ?? 0,
          protein: per100(flat(_form.protein)),
          carbs: per100(flat(_form.carbs)),
          fat: per100(flat(_form.fat)),
        ),
      ],
    };
  }

  Future<void> _submit() async {
    final problem = _form.validate();
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _error = null;
      _saving = true;
    });
    final repository = ref.read(mealRepositoryProvider);
    try {
      final meal = await repository.createMealV2(_v2Body());
      if (!mounted) return;
      ref.invalidate(dailySummaryProvider(meal.date));
      ref.invalidate(weeklySummaryProvider);
      showActionSnackBar(
        context,
        'Logged ${meal.displayName}',
        undoLabel: 'Undo',
        onUndo: () async {
          await repository.deleteMeal(meal.id);
          ref.invalidate(dailySummaryProvider(meal.date));
          ref.invalidate(weeklySummaryProvider);
        },
      );
      context.go('/today');
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e is ApiException ? e.message : 'Could not save the meal';
      });
    }
  }

  /// New final rung of the ladder (P6b): the product the database lacks can
  /// become the user's own custom food. In pick mode (composer underneath)
  /// it pops a ComposerMissCustom so the inline form opens THERE; standalone
  /// it opens the composer sheet with the form pre-expanded.
  void _createCustom() {
    final name = _form.name.text.trim();
    if (widget.payload.pick) {
      Navigator.of(context).pop(ComposerMissCustom(name: name));
      return;
    }
    unawaited(
      openComposerSheet(
        context,
        args: ComposerOpenArgs(
          mode: ComposerMode.create,
          date: ref.read(selectedDateIsoProvider),
          prefillCustom: true,
          prefillName: name,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final saving = _saving;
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
              color: scheme.tertiaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.help_outline,
                  size: 16,
                  color: scheme.onTertiaryContainer,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'This product is not in our database (code '
                    '${widget.payload.code}), so nothing could be prefilled.',
                    style: AppText.ui(
                      size: 12,
                      color: scheme.onTertiaryContainer,
                    ),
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
          const SizedBox(height: 8),
          // P6b final rung: unknown product → make it YOURS (private custom
          // food via POST /foods), then it logs like any catalog line.
          TextButton.icon(
            key: TestKeys.composerCustomEntry,
            onPressed: _createCustom,
            icon: const Icon(Icons.add_moderator_outlined),
            label: const Text('Create custom food'),
          ),
        ],
      ),
    );
  }
}
