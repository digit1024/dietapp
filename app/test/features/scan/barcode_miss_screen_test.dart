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

  setUpAll(() {
    registerFallbacks();
    registerFallbackValue(<String, dynamic>{});
  });

  setUp(() {
    meals = MockMealRepository();
    when(() => meals.createMealV2(any()))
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

  testWidgets('P6b: submitting POSTS a v2 ONE-line free-text body, converting '
      'the typed per-MEAL macros to the per-100 wire basis', (tester) async {
    await pumpMiss(tester, const ScanMissPayload('4001234500008'));
    await enterTextAt(tester, TestKeys.manualName, 'Oat crunch');
    await enterTextAt(tester, TestKeys.manualQuantity, '70');
    await enterTextAt(tester, TestKeys.manualCalories, '280');
    await tapFinder(tester, find.byKey(TestKeys.missSubmit));
    await tester.pumpAndSettle();

    final body =
        verify(() => meals.createMealV2(captureAny())).captured.single
            as Map<String, dynamic>;
    expect(body['date'], '2026-12-17');
    expect(body['name'], 'Oat crunch');
    final item = (body['items'] as List).single as Map;
    expect(item['label'], 'Oat crunch');
    expect(item['grams'], 70);
    expect(item['unit'], 'serving'); // the blank form unit rides along
    expect(item['calories'], closeTo(400, 0.01)); // 280 × 100 / 70
    expect(item.containsKey('food_id'), isFalse); // manual line, no catalog id
    expect(find.text('stub:/today'), findsOneWidget);
  });

  testWidgets('the ladder keeps its final rung: Create custom food', (
    tester,
  ) async {
    await pumpMiss(tester, const ScanMissPayload('4001234500008'));
    expect(find.byKey(TestKeys.composerCustomEntry), findsOneWidget);
  });

  testWidgets('validation keeps the user on the form (no silent failure)', (
    tester,
  ) async {
    await pumpMiss(tester, const ScanMissPayload('4001234500008'));
    await tapFinder(tester, find.byKey(TestKeys.missSubmit));
    await tester.pumpAndSettle();
    verifyNever(() => meals.createMealV2(any()));
    expect(find.text('Enter a meal name'), findsOneWidget);
  });
}
