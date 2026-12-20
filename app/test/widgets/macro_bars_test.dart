import 'package:dietapp/widgets/macro_bars.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The P7b bar render bug the owner's screenshot caught: a Stack +
/// FractionallySizedBox fill collapsed to a tick under loose constraints.
/// The flex-based fill must render PROPORTIONALLY at real widths.
void main() {
  Future<void> pump(
    WidgetTester tester, {
    required double protein,
    required double proteinGoal,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 360,
              child: MacroBars(
                protein: protein,
                carbs: 0,
                fat: 0,
                proteinGoal: proteinGoal,
                carbsGoal: 1,
                fatGoal: 1,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The protein row is the FIRST two ColoredBoxes (fill, remainder).
  /// (The Scaffold paints its own background ColoredBox — keep only the
  /// 6px-tall bar boxes.)
  List<double> barWidths(WidgetTester tester) => tester
      .widgetList<ColoredBox>(find.byType(ColoredBox))
      .map((w) => tester.getSize(find.byWidget(w)))
      .where((s) => s.height <= 6)
      .map((s) => s.width)
      .toList();

  testWidgets('the protein fill spans ~83% of the track (125 of 150)', (
    tester,
  ) async {
    await pump(tester, protein: 125, proteinGoal: 150);
    final widths = barWidths(tester);
    // bar order: carbs remainder (0%), protein fill, protein remainder, fat
    // remainder — the protein pair is what the goal math must hit.
    final ratio = widths[1] / (widths[1] + widths[2]);
    expect(ratio, closeTo(125 / 150, 0.01));
    // the fill is NOT a tick: at 360dp the track is ~190px wide
    expect(widths[1], greaterThan(100));
  });

  testWidgets('over goal fills the whole track (no remainder sliver)', (
    tester,
  ) async {
    await pump(tester, protein: 200, proteinGoal: 150);
    final widths = barWidths(tester);
    // protein row = ONE box spanning the full track (no remainder box)
    expect(widths.length, 3);
    expect(widths[1], greaterThan(100));
    expect(widths[1], closeTo(widths[0], 0.5)); // == the empty-track width
  });

  testWidgets('zero consumed renders an empty track', (tester) async {
    await pump(tester, protein: 0, proteinGoal: 150);
    final widths = barWidths(tester);
    // protein row = ONE box (the remainder only — no zero-width fill)
    expect(widths.length, 3);
    expect(widths[1], greaterThan(100));
  });
}
