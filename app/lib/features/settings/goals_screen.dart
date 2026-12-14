import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/test_keys.dart';
import '../../domain/models/goals.dart';
import '../../features/onboarding/onboarding_provider.dart';
import '../../features/onboarding/profile_provider.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import 'settings_provider.dart';

/// Daily targets, stored on the server (`PUT /api/v1/me/settings`) with the
/// device cache as an offline fallback.
///
/// A save is only reported as saved when the server confirmed it: on failure
/// the screen stays open, shows the error, and the previously known values
/// are kept — nothing here pretends a failed save succeeded.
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

  /// Set once the user types: incoming syncs must not overwrite editing.
  bool _edited = false;

  /// Local parse complaint, shown in the same place as a server error.
  String? _inputError;

  @override
  void initState() {
    super.initState();
    _adopt(ref.read(goalsProvider));
  }

  void _adopt(Goals goals) {
    _calories = TextEditingController(text: '${goals.calorieGoal}');
    _protein = TextEditingController(text: _whole(goals.proteinGoal));
    _carbs = TextEditingController(text: _whole(goals.carbsGoal));
    _fat = TextEditingController(text: _whole(goals.fatGoal));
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
    if ((ref.read(profileBundleProvider)?.hasSafetyFlags ?? false)) return;
    setState(() => _inputError = null);
    final calories = int.tryParse(_calories.text.trim());
    final protein = parseDecimal(_protein.text);
    final carbs = parseDecimal(_carbs.text);
    final fat = parseDecimal(_fat.text);
    if (calories == null || protein == null || carbs == null || fat == null) {
      // Garbage input is reported, never silently replaced by a default.
      setState(() => _inputError = 'Enter a number for every goal');
      return;
    }
    final saved = await ref
        .read(settingsProvider.notifier)
        .save(
          goals: ref
              .read(goalsProvider)
              .copyWith(
                calorieGoal: calories,
                proteinGoal: protein,
                carbsGoal: carbs,
                fatGoal: fat,
              ),
        );
    if (!mounted || !saved) return; // the provider's error renders in place
    // The manual save succeeded. Refresh the profile bundle so Settings and a
    // later "Update plan" see the new custom targets/source instead of the
    // pre-edit calculated plan. Best-effort: the goals write already succeeded.
    try {
      await ref.read(profileProvider.notifier).retry();
    } catch (_) {
      // The save succeeded; a failed refresh must not turn it into an error.
    }
    if (!mounted) return;
    showAppSnackBar(context, 'Goals saved');
    Navigator.pop(context);
  }

  void _onEdit(String _) => _edited = true;

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final flagged = ref.watch(profileBundleProvider)?.hasSafetyFlags ?? false;
    final scheme = Theme.of(context).colorScheme;
    // A sync landing while the screen is open refreshes the fields — unless
    // the user is already editing, in which case their input wins.
    ref.listen(goalsProvider, (previous, next) {
      if (_edited || previous == next) return;
      _calories.text = '${next.calorieGoal}';
      _protein.text = _whole(next.proteinGoal);
      _carbs.text = _whole(next.carbsGoal);
      _fat.text = _whole(next.fatGoal);
    });
    final error = settings.error ?? _inputError;

    return Scaffold(
      appBar: AppBar(title: const Text('Goals')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (flagged)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Container(
                key: TestKeys.goalsSafetyBanner,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.shield_outlined,
                      size: 18,
                      color: scheme.onSecondaryContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Targets are managed by your maintenance plan.',
                        style: AppText.ui(
                          size: 13,
                          color: scheme.onSecondaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (settings.offline)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                key: TestKeys.goalsOffline,
                children: [
                  Icon(Icons.cloud_off, size: 16, color: scheme.error),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Offline — showing the last saved goals',
                      style: AppText.ui(size: 12, color: scheme.error),
                    ),
                  ),
                ],
              ),
            ),
          TextField(
            key: TestKeys.goalsCalories,
            controller: _calories,
            enabled: !flagged,
            onChanged: _onEdit,
            decoration: const InputDecoration(
              labelText: 'Daily calories (kcal)',
            ),
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: 12),
          TextField(
            key: TestKeys.goalsProtein,
            controller: _protein,
            enabled: !flagged,
            onChanged: _onEdit,
            decoration: const InputDecoration(labelText: 'Protein (g)'),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
          ),
          const SizedBox(height: 12),
          TextField(
            key: TestKeys.goalsCarbs,
            controller: _carbs,
            enabled: !flagged,
            onChanged: _onEdit,
            decoration: const InputDecoration(labelText: 'Carbs (g)'),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
          ),
          const SizedBox(height: 12),
          TextField(
            key: TestKeys.goalsFat,
            controller: _fat,
            enabled: !flagged,
            onChanged: _onEdit,
            decoration: const InputDecoration(labelText: 'Fat (g)'),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                error,
                key: TestKeys.goalsError,
                style: AppText.ui(size: 13, color: scheme.error),
              ),
            ),
          const SizedBox(height: 24),
          FilledButton(
            key: TestKeys.goalsSave,
            onPressed: settings.saving || flagged ? null : _save,
            child: settings.saving
                ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Save goals'),
          ),
        ],
      ),
    );
  }

  String _whole(double value) =>
      value == value.roundToDouble() ? value.toInt().toString() : '$value';
}
