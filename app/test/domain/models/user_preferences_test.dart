import 'package:dietapp/domain/models/user_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('UserPreferences', () {
    test('defaults match the server canonical defaults', () {
      const prefs = UserPreferences();
      expect(prefs.language, 'en');
      expect(prefs.themeMode, 'system');
      expect(prefs.units, 'metric');
      expect(prefs.weekStartDay, 1);
    });

    test('round-trips through JSON', () {
      const prefs = UserPreferences(
        language: 'pl',
        themeMode: 'dark',
        units: 'imperial',
        weekStartDay: 7,
      );
      final restored = UserPreferences.fromJson(prefs.toJson());
      expect(restored.language, 'pl');
      expect(restored.themeMode, 'dark');
      expect(restored.units, 'imperial');
      expect(restored.weekStartDay, 7);
    });

    test('emits snake_case keys', () {
      expect(const UserPreferences().toJson().keys, [
        'language',
        'theme_mode',
        'units',
        'week_start_day',
      ]);
    });

    test('survives missing keys, nulls and wrong types', () {
      final prefs = UserPreferences.fromJson({
        'language': null,
        'theme_mode': 42,
        'units': <String>[],
        'week_start_day': 'monday',
      });
      expect(prefs.language, 'en');
      expect(prefs.themeMode, 'system');
      expect(prefs.units, 'metric');
      expect(prefs.weekStartDay, 1);
    });

    test('rejects values outside the server enumerations', () {
      final prefs = UserPreferences.fromJson({
        'language': 'de',
        'theme_mode': 'midnight',
        'units': 'cubic',
      });
      expect(prefs.language, 'en');
      expect(prefs.themeMode, 'system');
      expect(prefs.units, 'metric');
    });

    test('keeps the look as sent and omits what the server did not send', () {
      final prefs = UserPreferences.fromJson({
        'color_theme': 'from-a-newer-app',
        'pure_black': true,
      });
      expect(prefs.colorTheme, 'from-a-newer-app');
      expect(prefs.toJson()['pure_black'], true);
      final old = UserPreferences.fromJson({'color_theme': 7, 'pure_black': 1});
      expect(old.colorTheme, isNull);
      expect(old.pureBlack, isNull);
      expect(old.toJson().keys, isNot(contains('color_theme')));
    });

    test('clamps a week_start_day outside ISO 1..7', () {
      expect(UserPreferences.fromJson({'week_start_day': 0}).weekStartDay, 1);
      expect(UserPreferences.fromJson({'week_start_day': 8}).weekStartDay, 1);
      // An int on the wire may arrive as a double.
      expect(UserPreferences.fromJson({'week_start_day': 5.0}).weekStartDay, 5);
    });

    test('copyWith keeps the untouched preferences', () {
      const prefs = UserPreferences();
      final updated = prefs.copyWith(themeMode: 'dark');
      expect(updated.themeMode, 'dark');
      expect(updated.language, prefs.language);
      expect(updated.units, prefs.units);
      expect(updated.weekStartDay, prefs.weekStartDay);
    });
  });
}
