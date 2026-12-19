import 'package:dietapp/widgets/date_navigator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// P3a close-out drive-by: the date label is the only stretchable part of
/// the pill, so the Row can no longer RenderFlex-overflow (baseline proved
/// 3.0 px over at a 460 dp surface on the Today header).
void main() {
  Future<void> pumpNav(
    WidgetTester tester, {
    required DateScope scope,
    required DateTime value,
    required Size size,
    ValueChanged<DateTime>? onChanged,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            // The header shape from the Today/Trends screens.
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: DateNavigator(
                scope: scope,
                value: value,
                onChanged: onChanged ?? (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('the day pill fits the exact baseline surface that overflowed '
      '(460 dp)', (tester) async {
    await pumpNav(
      tester,
      scope: DateScope.day,
      value: DateTime(2026, 12, 17),
      size: const Size(460, 1200),
    );
    expect(tester.takeException(), isNull);
    expect(find.textContaining('17 Dec 2026'), findsOneWidget);
  });

  testWidgets('the week pill survives a much narrower phone without overflow', (
    tester,
  ) async {
    await pumpNav(
      tester,
      scope: DateScope.week,
      value: DateTime(2026, 12, 17),
      size: const Size(320, 640),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the arrows keep working at the narrow width', (tester) async {
    DateTime? shifted;
    await pumpNav(
      tester,
      scope: DateScope.day,
      value: DateTime(2026, 12, 17),
      size: const Size(320, 640),
      onChanged: (date) => shifted = date,
    );
    await tester.tap(find.byIcon(Icons.chevron_left));
    await tester.pumpAndSettle();
    expect(shifted, DateTime(2026, 12, 16));
    expect(tester.takeException(), isNull);
  });
}
