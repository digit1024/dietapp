import 'package:flutter/material.dart';

import '../theme.dart';

/// Protein / carbs / fat as REMAINING bars (P7b): label, a thin goal-fill bar
/// and the deficit — `44g left`, or `8g over` in the error colour. The
/// consumed-vs-goal chips (`MacroChips`) stay for the review/trends surfaces;
/// the day headline answers "what is still open", not "what happened".
class MacroBars extends StatelessWidget {
  const MacroBars({
    super.key,
    required this.protein,
    required this.carbs,
    required this.fat,
    this.proteinGoal,
    this.carbsGoal,
    this.fatGoal,
  });

  /// The track is 6 logical px tall; the fill and remainder boxes stretch to
  /// exactly this height (see the STRETCH note in [_bar]).
  static const double _trackHeight = 6;

  final double protein;
  final double carbs;
  final double fat;
  final double? proteinGoal;
  final double? carbsGoal;
  final double? fatGoal;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _bar(context, 'CARBS', carbs, carbsGoal, AppColors.carbs),
        const SizedBox(height: 8),
        _bar(context, 'PROTEIN', protein, proteinGoal, AppColors.protein),
        const SizedBox(height: 8),
        _bar(context, 'FAT', fat, fatGoal, AppColors.fat),
      ],
    );
  }

  Widget _bar(
    BuildContext context,
    String label,
    double value,
    double? goal,
    Color color,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final over = goal != null && value > goal;
    final fill = goal == null || goal <= 0
        ? (value > 0 ? 1.0 : 0.0)
        : (value / goal).clamp(0.0, 1.0);
    final left = goal == null ? null : goal - value;
    // Flex-based fill: a Stack + FractionallySizedBox collapses to a tick
    // under loose constraints (the P7b rendering bug the owner's screenshot
    // caught). Expanded flexes are always laid out against the bounded row.
    final fillFlex = (fill * 1000).round();
    return Row(
      children: [
        SizedBox(
          width: 64,
          child: Text(
            label,
            style: AppText.ui(
              size: 11,
              weight: FontWeight.w700,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          child: Semantics(
            label:
                '$label ${value.round()} of ${goal == null ? 'no set' : goal.round()} gram goal',
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: SizedBox(
                height: _trackHeight,
                child: Row(
                  // STRETCH is the whole fix: a Row lays children out with
                  // unconstrained height by default (center), so a ColoredBox
                  // — which has no intrinsic size — collapses to 0px and
                  // paints nothing. That, not the width, is why the owner's
                  // bars were invisible.
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (fillFlex > 0)
                      Expanded(
                        flex: fillFlex,
                        child: ColoredBox(color: over ? scheme.error : color),
                      ),
                    if (fillFlex < 1000)
                      Expanded(
                        flex: 1000 - fillFlex,
                        child: ColoredBox(
                          color: scheme.surfaceContainerHighest,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 76,
          child: Text(
            left == null
                ? '${value.round()}g'
                : left >= 0
                ? '${left.round()}g left'
                : '${(-left).round()}g over',
            textAlign: TextAlign.end,
            style: AppText.ui(
              size: 12,
              weight: FontWeight.w600,
              color: over ? scheme.error : scheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}
