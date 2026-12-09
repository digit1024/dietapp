import 'package:dietapp/domain/models/meal.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Meal.fromJson', () {
    test('reads the snake_case wire keys', () {
      final meal = Meal.fromJson({
        'id': 7,
        'date': '2026-12-09',
        'time': '12:30',
        'meal_name': 'Chicken salad',
        'quantity': 1.5,
        'unit': 'cup',
        'calories': 420.0,
        'protein': 32.5,
        'carbs': 12,
        'fat': 18.25,
        'fiber': 4,
        'sugar': 2.5,
        'notes': 'dressing on the side',
        'created_at': '2026-12-09T11:30:00',
        'meal_type': 'lunch',
      });

      expect(meal.id, 7);
      expect(meal.date, '2026-12-09');
      expect(meal.time, '12:30');
      expect(meal.mealName, 'Chicken salad');
      expect(meal.quantity, 1.5);
      expect(meal.unit, 'cup');
      expect(meal.calories, 420.0);
      expect(meal.protein, 32.5);
      expect(meal.carbs, 12.0); // int on the wire, double in Dart
      expect(meal.fat, 18.25);
      expect(meal.fiber, 4.0);
      expect(meal.sugar, 2.5);
      expect(meal.notes, 'dressing on the side');
      expect(meal.createdAt, '2026-12-09T11:30:00');
    });

    test('truncates HH:MM:SS to the HH:MM the API accepts', () {
      expect(Meal.fromJson({'time': '07:05:00'}).time, '07:05');
      expect(Meal.fromJson({'time': '07:05'}).time, '07:05');
      expect(Meal.fromJson({'time': '7:05'}).time, '7:05');
      expect(Meal.fromJson({}).time, '');
    });

    test('passes meal_type through without recomputing it', () {
      // 23:00 is "other" on the server; a stale/odd value must survive as-is
      // because the server is the only source of truth for the bands.
      expect(
        Meal.fromJson({'time': '23:00', 'meal_type': 'other'}).mealType,
        'other',
      );
      expect(
        Meal.fromJson({'time': '09:00', 'meal_type': 'breakfast'}).mealType,
        'breakfast',
      );
      expect(Meal.fromJson({'time': '09:00'}).mealType, isNull);
    });

    test('keeps nullable macros null and never throws on an empty body', () {
      final meal = Meal.fromJson({});
      expect(meal.id, 0);
      expect(meal.mealName, '');
      expect(meal.calories, 0);
      expect(meal.quantity, 0);
      expect(meal.protein, isNull);
      expect(meal.carbs, isNull);
      expect(meal.fat, isNull);
      expect(meal.fiber, isNull);
      expect(meal.sugar, isNull);
      expect(meal.notes, isNull);
    });

    test('survives nulls in the numeric columns', () {
      final meal = Meal.fromJson({
        'id': null,
        'calories': null,
        'protein': null,
        'quantity': null,
        'meal_name': null,
      });
      expect(meal.id, 0);
      expect(meal.calories, 0);
      expect(meal.protein, isNull);
      expect(meal.quantity, 0);
      expect(meal.mealName, '');
    });
  });

  group('Meal payloads', () {
    const meal = Meal(
      id: 3,
      date: '2026-12-09',
      time: '09:15',
      mealName: 'Porridge',
      quantity: 1,
      unit: 'bowl',
      calories: 300,
      protein: 10,
      notes: 'with berries',
    );

    test('toCreateJson emits snake_case and omits absent macros', () {
      final body = meal.toCreateJson();
      expect(body['meal_name'], 'Porridge');
      expect(body.containsKey('mealName'), isFalse);
      expect(body, {
        'date': '2026-12-09',
        'time': '09:15',
        'meal_name': 'Porridge',
        'quantity': 1.0,
        'unit': 'bowl',
        'calories': 300.0,
        'protein': 10.0,
        'notes': 'with berries',
      });
      // Derived and server-owned fields are never posted back.
      expect(body.containsKey('meal_type'), isFalse);
      expect(body.containsKey('id'), isFalse);
      expect(body.containsKey('created_at'), isFalse);
    });

    test('toUpdateJson keeps nullable columns so they can be cleared', () {
      final body = meal.toUpdateJson();
      expect(body['meal_name'], 'Porridge');
      expect(body.containsKey('carbs'), isTrue);
      expect(body['carbs'], isNull);
      expect(body.containsKey('fat'), isTrue);
      expect(body.containsKey('notes'), isTrue);
      expect(body['notes'], 'with berries');
    });

    test('copyWith changes only what is given', () {
      final updated = meal.copyWith(calories: 350, protein: 14);
      expect(updated.calories, 350);
      expect(updated.protein, 14);
      expect(updated.mealName, 'Porridge');
      expect(updated.notes, 'with berries');
      expect(updated.id, 3);
    });
  });

  test('defaultTimeForType suggestions land inside the server bands', () {
    // The server derives breakfast 06:00-10:59, lunch 11:00-13:59,
    // snack 14:00-16:59, dinner 17:00-20:59, other otherwise.
    final bands = {
      'breakfast': (6, 11),
      'lunch': (11, 14),
      'snack': (14, 17),
      'dinner': (17, 21),
    };
    Meal.defaultTimeForType.forEach((type, time) {
      final hour = int.parse(time.split(':').first);
      final band = bands[type];
      if (band == null) {
        expect(hour >= 21 || hour < 6, isTrue, reason: '$type -> $time');
      } else {
        expect(
          hour >= band.$1 && hour < band.$2,
          isTrue,
          reason: '$type -> $time',
        );
      }
    });
  });
}
