import 'package:flutter/material.dart';

import '../theme.dart';
import 'common.dart';

/// The day's headline number is what is LEFT to the goal (P7b, owner
/// reference): big remaining kcal, "kcal left" — over goal the ring and the
/// number turn to the scheme's error colour and read "+N / kcal over". The
/// arc still tracks consumed/goal, so the fill keeps telling the whole story.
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
    final left = goal - consumed;
    final over = left < 0;
    final color = over ? scheme.error : scheme.primary;

    return Semantics(
      label: goal > 0
          ? 'Calories ${consumed.round()} of $goal, '
                '${left.abs().round()} ${over ? 'over' : 'left'}'
          : 'Calories ${consumed.round()}',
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
                if (goal > 0) ...[
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (over)
                        Text(
                          '+',
                          style: AppText.display(size: 30, color: color),
                        ),
                      AnimatedCount(
                        left.abs(),
                        style: AppText.display(size: 30, color: color),
                      ),
                    ],
                  ),
                  Text(
                    over ? 'kcal over' : 'kcal left',
                    style: AppText.ui(
                      size: 12,
                      weight: FontWeight.w600,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    'of $goal goal',
                    style: AppText.ui(size: 11, color: scheme.outline),
                  ),
                ] else ...[
                  AnimatedCount(consumed, style: AppText.display(size: 30)),
                  Text(
                    'kcal',
                    style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
