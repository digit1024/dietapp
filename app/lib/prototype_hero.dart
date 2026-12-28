import 'package:dietapp/core/theme/color_theme.dart';
import 'package:dietapp/theme.dart';
import 'package:dietapp/widgets/calorie_ring.dart';
import 'package:dietapp/widgets/macro_bars.dart';
import 'package:flutter/material.dart';

/// PROTOTYPE ONLY — not wired into the app. Run with:
///   cd app && flutter -d `<device|linux>` -t lib/prototype_hero.dart
/// Renders four candidate "main counter" treatments side by side on one
/// scrollable page, all fed the SAME numbers so the difference is purely the
/// design. Nothing here is committed to the shipped screen until the owner
/// picks a direction.
class HeroPrototype extends StatelessWidget {
  const HeroPrototype({super.key});

  static const _consumed = 2126.0;
  static const _goal = 2480;
  static const _protein = 125.0;
  static const _proteinGoal = 150.0;
  static const _carbs = 182.0;
  static const _carbsGoal = 250.0;
  static const _fat = 62.0;
  static const _fatGoal = 70.0;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: themeData(brightness: Brightness.light),
      home: Scaffold(
        backgroundColor: ColorTheme.fallback
            .scheme(Brightness.light)
            .surfaceDim,
        appBar: AppBar(title: const Text('Counter prototypes')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const _Note(
              'Same numbers everywhere: 354 kcal left of 2480, protein 125/150, '
              'carbs 182/250, fat 62/70.',
            ),
            const SizedBox(height: 12),
            _Variant(tag: 'A · TODAY (baseline)', child: _BaselineCard()),
            _Variant(tag: 'B · RING-LEFT', child: _RingLeft()),
            _Variant(tag: 'C · STACKED ARC', child: _StackedArc()),
            _Variant(tag: 'D · BATTERY', child: _Battery()),
            const SizedBox(height: 40),
          ],
        ),
      ),
    );
  }
}

class _BaselineCard extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            const CalorieRing(
              consumed: HeroPrototype._consumed,
              goal: HeroPrototype._goal,
              size: 132,
            ),
            const SizedBox(width: 20),
            Expanded(
              child: MacroBars(
                protein: HeroPrototype._protein,
                carbs: HeroPrototype._carbs,
                fat: HeroPrototype._fat,
                proteinGoal: HeroPrototype._proteinGoal,
                carbsGoal: HeroPrototype._carbsGoal,
                fatGoal: HeroPrototype._fatGoal,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// B: the ring IS the hero — full width, big number, the three macros as
/// small rings beneath it. Reads as one instrument, not a chart.
class _RingLeft extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
        child: Column(
          children: [
            const CalorieRing(
              consumed: HeroPrototype._consumed,
              goal: HeroPrototype._goal,
              size: 190,
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _MiniRing(
                  label: 'PROTEIN',
                  value: HeroPrototype._protein,
                  goal: HeroPrototype._proteinGoal,
                  color: Theme.of(context).colorScheme.protein,
                ),
                _MiniRing(
                  label: 'CARBS',
                  value: HeroPrototype._carbs,
                  goal: HeroPrototype._carbsGoal,
                  color: Theme.of(context).colorScheme.carbs,
                ),
                _MiniRing(
                  label: 'FAT',
                  value: HeroPrototype._fat,
                  goal: HeroPrototype._fatGoal,
                  color: Theme.of(context).colorScheme.fat,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              '${(HeroPrototype._goal - HeroPrototype._consumed).round()} kcal '
              'left · ${(HeroPrototype._consumed / HeroPrototype._goal * 100).round()}% of goal',
              style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniRing extends StatelessWidget {
  const _MiniRing({
    required this.label,
    required this.value,
    required this.goal,
    required this.color,
  });

  final String label;
  final double value;
  final double goal;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ratio = goal > 0 ? (value / goal).clamp(0.0, 1.0) : 0.0;
    return Column(
      children: [
        SizedBox(
          width: 58,
          height: 58,
          child: Stack(
            alignment: Alignment.center,
            children: [
              SizedBox(
                width: 58,
                height: 58,
                child: CircularProgressIndicator(
                  value: ratio,
                  strokeWidth: 6,
                  strokeCap: StrokeCap.round,
                  backgroundColor: scheme.surfaceContainerHighest,
                  color: value > goal ? scheme.error : color,
                ),
              ),
              Text(
                '${value.round()}',
                style: AppText.ui(size: 15, weight: FontWeight.w700),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Text(
          label,
          style: AppText.ui(
            size: 10,
            weight: FontWeight.w700,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// C: one thick arc carrying all three macros as segments, kcal as the
/// number. Dense, but tells the whole day's story in one shape.
class _StackedArc extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const kcalPct = HeroPrototype._consumed / HeroPrototype._goal;
    final macroTotal =
        HeroPrototype._protein + HeroPrototype._carbs + HeroPrototype._fat;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Row(
          children: [
            SizedBox(
              width: 132,
              height: 132,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  SizedBox(
                    width: 132,
                    height: 132,
                    child: CircularProgressIndicator(
                      value: kcalPct.clamp(0.0, 1.0),
                      strokeWidth: 14,
                      strokeCap: StrokeCap.butt,
                      backgroundColor: scheme.surfaceContainerHighest,
                      color: scheme.primary,
                    ),
                  ),
                  SizedBox(
                    width: 104,
                    height: 104,
                    child: CircularProgressIndicator(
                      value: (HeroPrototype._protein / macroTotal),
                      strokeWidth: 8,
                      backgroundColor: Colors.transparent,
                      color: Theme.of(context).colorScheme.protein,
                    ),
                  ),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '${(HeroPrototype._goal - HeroPrototype._consumed).round()}',
                        style: AppText.display(size: 34, color: scheme.primary),
                      ),
                      Text(
                        'kcal left',
                        style: AppText.ui(
                          size: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 18),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _Legend(
                    color: Theme.of(context).colorScheme.protein,
                    label: 'Protein',
                    value: HeroPrototype._protein,
                    goal: HeroPrototype._proteinGoal,
                  ),
                  _Legend(
                    color: Theme.of(context).colorScheme.carbs,
                    label: 'Carbs',
                    value: HeroPrototype._carbs,
                    goal: HeroPrototype._carbsGoal,
                  ),
                  _Legend(
                    color: Theme.of(context).colorScheme.fat,
                    label: 'Fat',
                    value: HeroPrototype._fat,
                    goal: HeroPrototype._fatGoal,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend({
    required this.color,
    required this.label,
    required this.value,
    required this.goal,
  });

  final Color color;
  final String label;
  final double value;
  final double goal;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: AppText.ui(size: 13, weight: FontWeight.w600),
            ),
          ),
          Text(
            '${value.round()} / ${goal.round()}g',
            style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// D: the day as a single horizontal meter — the most legible at a glance,
/// with the macros as ticks on the same line. Deliberately not a ring.
class _Battery extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final pct = (HeroPrototype._consumed / HeroPrototype._goal).clamp(0.0, 1.0);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  '${(HeroPrototype._goal - HeroPrototype._consumed).round()}',
                  style: AppText.display(size: 46, color: scheme.primary),
                ),
                const SizedBox(width: 6),
                Padding(
                  padding: const EdgeInsets.only(bottom: 9),
                  child: Text(
                    'kcal left',
                    style: AppText.ui(
                      size: 13,
                      weight: FontWeight.w600,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const Spacer(),
                Text(
                  '${HeroPrototype._consumed.round()} eaten',
                  style: AppText.ui(size: 12, color: scheme.outline),
                ),
              ],
            ),
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                height: 16,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: ColoredBox(color: scheme.surfaceContainerHighest),
                    ),
                    Positioned.fill(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        widthFactor: pct,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                scheme.primary,
                                scheme.primary.withValues(alpha: 0.72),
                              ],
                            ),
                          ),
                          child: const SizedBox(width: 1, height: 16),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                _Chip(
                  label: 'P',
                  pct: HeroPrototype._protein / HeroPrototype._proteinGoal,
                  color: Theme.of(context).colorScheme.protein,
                ),
                _Chip(
                  label: 'C',
                  pct: HeroPrototype._carbs / HeroPrototype._carbsGoal,
                  color: Theme.of(context).colorScheme.carbs,
                ),
                _Chip(
                  label: 'F',
                  pct: HeroPrototype._fat / HeroPrototype._fatGoal,
                  color: Theme.of(context).colorScheme.fat,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.pct, required this.color});

  final String label;
  final double pct;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final clamped = pct.clamp(0.0, 1.0);
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$label ${(pct * 100).round()}%',
              style: AppText.ui(
                size: 11,
                weight: FontWeight.w700,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: SizedBox(
                height: 5,
                child: Row(
                  children: [
                    Expanded(
                      flex: (clamped * 100).round(),
                      child: ColoredBox(color: color),
                    ),
                    Expanded(
                      flex: 100 - (clamped * 100).round(),
                      child: ColoredBox(color: scheme.surfaceContainerHighest),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Variant extends StatelessWidget {
  const _Variant({required this.tag, required this.child});

  final String tag;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 6),
            child: Text(
              tag,
              style: AppText.ui(
                size: 12,
                weight: FontWeight.w700,
                color: scheme.primary,
              ),
            ),
          ),
          child,
        ],
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Text(
      text,
      style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
    );
  }
}

void main() => runApp(const HeroPrototype());
