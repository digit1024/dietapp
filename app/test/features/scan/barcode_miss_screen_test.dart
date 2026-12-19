import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/features/scan/barcode_miss_screen.dart';
import 'package:dietapp/features/scan/scan_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

/// D2: a barcode miss lands HERE — a real form that ends in a logged meal,
/// never a dead toast.
void main() {
  late MockMealRepository meals;

  setUpAll(registerFallbacks);

  setUp(() {
    meals = MockMealRepository();
    when(() => meals.createMeal(any()))
        .thenAnswer((_) async => Meal.fromJson({'id': 11}));
  });

  Future<void> pumpMiss(WidgetTester tester, ScanMissPayload payload) =>
      pumpScreen(
        tester,
        BarcodeMissScreen(payload: payload),
        meals: meals,
        selectedDate: DateTime(2026, 12, 17),
      );

  testWidgets('shows the not-in-database note with the scanned code', (
    tester,
  ) async {
    await pumpMiss(tester, const ScanMissPayload('4001234500008'));
    expect(find.byKey(TestKeys.missNote), findsOneWidget);
    expect(find.textContaining('not in our database'), findsOneWidget);
    expect(find.textContaining('4001234500008'), findsOneWidget);
  });

  testWidgets('a camera miss starts with an EMPTY name — nothing invented', (
    tester,
  ) async {
    await pumpMiss(tester, const ScanMissPayload('4001234500008'));
    expect(fieldValue(tester, TestKeys.manualName), isEmpty);
    // unit/quantity stay free-form exactly as the manual form has them.
    expect(fieldValue(tester, TestKeys.manualQuantity), '1');
    expect(fieldValue(tester, TestKeys.manualTime), isNotEmpty);
  });

  testWidgets('a keyboard-typed name seeds the meal name field', (
    tester,
  ) async {
    await pumpMiss(
      tester,
      const ScanMissPayload('4001234500008', typedName: 'Oat crunch'),
    );
    expect(fieldValue(tester, TestKeys.manualName), 'Oat crunch');
  });

  testWidgets('submitting logs the meal and routes to the day', (tester) async {
    await pumpMiss(tester, const ScanMissPayload('4001234500008'));
    await enterTextAt(tester, TestKeys.manualName, 'Oat crunch');
    await enterTextAt(tester, TestKeys.manualCalories, '210');
    await tapFinder(tester, find.byKey(TestKeys.missSubmit));
    await tester.pumpAndSettle();

    final meal =
        verify(() => meals.createMeal(captureAny())).captured.single as Meal;
    expect(meal.mealName, 'Oat crunch');
    expect(meal.calories, 210);
    expect(meal.date, '2026-12-17');
    expect(find.text('stub:/today'), findsOneWidget);
  });

  testWidgets('validation keeps the user on the form (no silent failure)', (
    tester,
  ) async {
    await pumpMiss(tester, const ScanMissPayload('4001234500008'));
    await tapFinder(tester, find.byKey(TestKeys.missSubmit));
    await tester.pumpAndSettle();
    verifyNever(() => meals.createMeal(any()));
    expect(find.text('Enter a meal name'), findsOneWidget);
  });
}
