import 'package:flutter/foundation.dart';

/// Widget keys for integration / widget tests.
abstract final class TestKeys {
  static const todayPrevDay = Key('today_prev_day');
  static const todayNextDay = Key('today_next_day');
  static const todayEmpty = Key('today_empty');
  static const todayMealCount = Key('today_meal_count');

  static Key mealTile(int id) => Key('meal_tile_$id');
  static Key mealDismissible(int id) => Key('meal_dismissible_$id');

  static const logSearch = Key('log_search');
  static const logSaveMeal = Key('log_save_meal');
  static Key foodResult(int index) => Key('food_result_$index');

  static const weekScreen = Key('week_screen');
  static const navToday = Key('nav_today');
  static const navLog = Key('nav_log');
  static const navWeek = Key('nav_week');

  static const editMealName = Key('edit_meal_name');
  static const editMealCalories = Key('edit_meal_calories');
  static const editMealSave = Key('edit_meal_save');
  static const deleteConfirm = Key('delete_confirm');

  static const pairingContinue = Key('pairing_continue');
  static const pairingTestConnection = Key('pairing_test_connection');
}
