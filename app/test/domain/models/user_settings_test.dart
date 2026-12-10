import 'package:dietapp/domain/models/user_settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('UserSettings', () {
    test('parses the full server payload', () {
      final settings = UserSettings.fromJson({
        'goals': {
          'calorie_goal': 2400,
          'protein_goal': 120,
          'carbs_goal': 210.5,
          'fat_goal': 70,
          // The server also stores fiber/sugar goals; the client model
          // deliberately ignores what it does not surface.
          'fiber_goal': 28,
          'sugar_goal': 50,
        },
        'preferences': {
          'language': 'pl',
          'theme_mode': 'dark',
          'units': 'metric',
          'week_start_day': 7,
        },
        'updated_at': '2026-12-10T08:30:00',
      });
      expect(settings.goals.calorieGoal, 2400);
      expect(settings.goals.proteinGoal, 120);
      expect(settings.goals.carbsGoal, 210.5);
      expect(settings.goals.fatGoal, 70);
      expect(settings.preferences.themeMode, 'dark');
      expect(settings.preferences.language, 'pl');
      expect(settings.preferences.weekStartDay, 7);
      expect(settings.updatedAt, '2026-12-10T08:30:00');
    });

    test(
      'a missing or wrong-typed section degrades to that section default',
      () {
        final empty = UserSettings.fromJson(const {});
        expect(empty.goals.calorieGoal, 2000);
        expect(empty.preferences.themeMode, 'system');
        expect(empty.updatedAt, isNull);

        final junk = UserSettings.fromJson({
          'goals': 'not-a-map',
          'preferences': 42,
          'updated_at': 7,
        });
        expect(junk.goals.proteinGoal, 150);
        expect(junk.preferences.units, 'metric');
        // updatedAt is genuinely informational: any scalar stringifies.
        expect(junk.updatedAt, '7');
      },
    );

    test('defaults equal a fresh server row (2000/150/200/65 + system)', () {
      const settings = UserSettings();
      expect(settings.goals.calorieGoal, 2000);
      expect(settings.goals.proteinGoal, 150);
      expect(settings.goals.carbsGoal, 200);
      expect(settings.goals.fatGoal, 65);
      expect(settings.preferences.themeMode, 'system');
    });
  });
}
