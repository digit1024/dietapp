import 'package:flutter/material.dart';

import '../theme.dart';
import 'common.dart';

/// Calories consumed against the daily goal. Over goal the ring turns to the
/// scheme's error colour and keeps reporting the real percentage.
class CalorieRing extends StatelessWidget {
  const CalorieRing({
    super.key,
    required this.consumed,
    required this.goal,
    this.size = 148,
  });

  final double consumed;
  final int goal;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ratio = goal > 0 ? consumed / goal : 0.0;
    final over = ratio > 1;
    final color = over ? scheme.error : scheme.primary;

    return Semantics(
      label: 'Calories ${consumed.round()} of $goal',
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          alignment: Alignment.center,
          children: [
            SizedBox(
              width: size,
              height: size,
              child: CircularProgressIndicator(
                value: ratio.clamp(0.0, 1.0),
                strokeWidth: 12,
                strokeCap: StrokeCap.round,
                backgroundColor: scheme.surfaceContainerHighest,
                color: color,
              ),
            ),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${(ratio * 100).round()}%',
                  style: AppText.display(size: 26, color: color),
                ),
                AnimatedCount(
                  consumed,
                  style: AppText.ui(size: 15, weight: FontWeight.w600),
                ),
                Text(
                  'of $goal kcal',
                  style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
