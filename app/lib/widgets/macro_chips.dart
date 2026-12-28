import 'package:flutter/material.dart';

import '../theme.dart';

/// Protein / carbs / fat chips. Pass the matching goals to render
/// `120 / 150g` instead of a bare total.
class MacroChips extends StatelessWidget {
  const MacroChips({
    super.key,
    required this.protein,
    required this.carbs,
    required this.fat,
    this.proteinGoal,
    this.carbsGoal,
    this.fatGoal,
  });

  final double protein;
  final double carbs;
  final double fat;
  final double? proteinGoal;
  final double? carbsGoal;
  final double? fatGoal;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _chip(context, 'P', protein, proteinGoal, scheme.protein),
        _chip(context, 'C', carbs, carbsGoal, scheme.carbs),
        _chip(context, 'F', fat, fatGoal, scheme.fat),
      ],
    );
  }

  Widget _chip(
    BuildContext context,
    String label,
    double value,
    double? goal,
    Color color,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: AppText.ui(size: 12, weight: FontWeight.w700, color: color),
          ),
          const SizedBox(width: 6),
          Text(
            goal == null
                ? '${value.round()}g'
                : '${value.round()} / ${goal.round()}g',
            style: AppText.ui(size: 13, weight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}
