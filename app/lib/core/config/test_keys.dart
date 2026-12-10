import 'package:flutter/foundation.dart';

/// Widget keys for widget, host and on-device e2e tests.
abstract final class TestKeys {
  /// The loading state of a screen. Distinct from the calorie ring, which is
  /// also a CircularProgressIndicator.
  static const loading = Key('screen_loading');

  // Shell navigation
  static const navToday = Key('nav_today');
  static const navLog = Key('nav_log');
  static const navRecipes = Key('nav_recipes');
  static const navWeek = Key('nav_week');
  static const navSettings = Key('nav_settings');

  // Login
  static const loginScreen = Key('login_screen');
  static const loginUsername = Key('login_username');
  static const loginPassword = Key('login_password');
  static const loginSubmit = Key('login_submit');
  static const loginError = Key('login_error');

  /// "Why the server ended your session" banner (e.g. account suspended).
  static const loginNotice = Key('login_notice');
  static const loginServer = Key('login_server');
  static const loginTestConnection = Key('login_test_connection');

  // Today
  static const todayScreen = Key('today_screen');
  static const todayPrevDay = Key('today_prev_day');
  static const todayNextDay = Key('today_next_day');
  static const todayEmpty = Key('today_empty');
  static const todayMealCount = Key('today_meal_count');
  static const todayCalorieRing = Key('today_calorie_ring');
  static const todayMacroChips = Key('today_macro_chips');
  static const todayUserBadge = Key('today_user_badge');
  static const deleteConfirm = Key('delete_confirm');

  static Key mealTile(int id) => Key('meal_tile_$id');
  static Key mealDismissible(int id) => Key('meal_dismissible_$id');

  // Edit meal sheet. The field keys are shared with the manual form because
  // both render the same `MealForm`, and only one of them is ever on screen.
  static const editMealSheet = Key('edit_meal_sheet');
  static const editMealSave = Key('edit_meal_save');
  static const editMealError = Key('edit_meal_error');

  // Log meal (food search)
  static const logScreen = Key('log_screen');
  static const logSearch = Key('log_search');
  static const logSaveMeal = Key('log_save_meal');
  static const logPortion = Key('log_portion');
  static const logQuantity = Key('log_quantity');
  static const logPreview = Key('log_preview');

  static Key foodResult(int index) => Key('food_result_$index');

  // Log meal (manual entry)
  static const manualForm = Key('manual_meal_form');
  static const manualName = Key('manual_meal_name');
  static const manualCalories = Key('manual_meal_calories');
  static const manualProtein = Key('manual_meal_protein');
  static const manualCarbs = Key('manual_meal_carbs');
  static const manualFat = Key('manual_meal_fat');
  static const manualQuantity = Key('manual_meal_quantity');
  static const manualTime = Key('manual_meal_time');
  static const manualSubmit = Key('manual_meal_submit');
  static const manualError = Key('manual_meal_error');

  /// Meal-type choice chip, shared by the manual form and the edit sheet.
  static Key mealType(String type) => Key('meal_type_$type');

  // Recipes (list)
  static const recipesScreen = Key('recipes_screen');
  static const recipesScope = Key('recipes_scope');
  static const recipesSearch = Key('recipes_search');
  static const recipesRefresh = Key('recipes_refresh');
  static const recipesAdd = Key('recipes_add');
  static const recipesEmpty = Key('recipes_empty');
  static const recipesPagePrev = Key('recipes_page_prev');
  static const recipesPageNext = Key('recipes_page_next');

  static Key recipeCard(int id) => Key('recipe_card_$id');
  static Key recipeSharedBadge(int id) => Key('recipe_shared_badge_$id');

  // Recipe editor / detail
  static const recipeEditor = Key('recipe_editor');
  static const recipeName = Key('recipe_name');
  static const recipeDescription = Key('recipe_description');
  static const recipeServings = Key('recipe_servings');
  static const recipeAddIngredient = Key('recipe_add_ingredient');
  static const recipeTotalsPreview = Key('recipe_totals_preview');
  static const recipeSave = Key('recipe_save');
  static const recipeDelete = Key('recipe_delete');
  static const recipeLog = Key('recipe_log');
  static const recipeError = Key('recipe_error');
  static const recipeReadOnly = Key('recipe_read_only');

  static Key recipeIngredient(int index) => Key('recipe_ingredient_$index');
  static Key recipeIngredientRemove(int index) =>
      Key('recipe_ingredient_remove_$index');

  // Ingredient food picker sheet + grams dialog
  static const recipeFoodSearch = Key('recipe_food_search');
  static const recipeGrams = Key('recipe_grams');
  static const recipeGramsSave = Key('recipe_grams_save');

  static Key recipeFoodResult(int index) => Key('recipe_food_result_$index');

  // Log-recipe dialog
  static const recipeLogDate = Key('recipe_log_date');
  static const recipeLogTime = Key('recipe_log_time');
  static const recipeLogServings = Key('recipe_log_servings');
  static const recipeLogConfirm = Key('recipe_log_confirm');

  // Week / trends
  static const weekScreen = Key('week_screen');
  static const weekPrev = Key('week_prev');
  static const weekNext = Key('week_next');
  static const weekChart = Key('week_chart');
  static const weekAverages = Key('week_averages');

  // Settings
  static const settingsScreen = Key('settings_screen');
  static const settingsServerUrl = Key('settings_server_url');
  static const settingsServerSave = Key('settings_server_save');
  static const settingsTestConnection = Key('settings_test_connection');
  static const settingsGoals = Key('settings_goals');
  static const settingsTheme = Key('settings_theme');
  static const settingsUsername = Key('settings_username');
  static const settingsRole = Key('settings_role');
  static const settingsLogout = Key('settings_logout');
  static const settingsTokens = Key('settings_tokens');
  static const goalsCalories = Key('goals_calories');
  static const goalsProtein = Key('goals_protein');
  static const goalsCarbs = Key('goals_carbs');
  static const goalsFat = Key('goals_fat');
  static const goalsSave = Key('goals_save');

  /// Non-blocking "these values come from the cache" hint on the goals form.
  static const goalsOffline = Key('goals_offline');

  /// Save/parse failure message on the goals form.
  static const goalsError = Key('goals_error');

  // Admin panel
  static const settingsAdmin = Key('settings_admin');
  static const adminScreen = Key('admin_screen');
  static const adminAccessDenied = Key('admin_access_denied');
  static const adminUsersTab = Key('admin_users_tab');
  static const adminRecipesTab = Key('admin_recipes_tab');
  static const adminAuditTab = Key('admin_audit_tab');
  static const adminUsersCreate = Key('admin_users_create');
  static const adminUsersEmpty = Key('admin_users_empty');
  static const adminUsersError = Key('admin_users_error');
  static const adminAuditEmpty = Key('admin_audit_empty');
  static const adminRecipesEmpty = Key('admin_recipes_empty');
  static const adminRecipesAdd = Key('admin_recipes_add');
  static const adminPagePrev = Key('admin_page_prev');
  static const adminPageNext = Key('admin_page_next');
  static const adminUserNewUsername = Key('admin_user_new_username');
  static const adminUserNewPassword = Key('admin_user_new_password');
  static const adminUserNewEmail = Key('admin_user_new_email');
  static const adminUserNewSubmit = Key('admin_user_new_submit');
  static const adminSuspendReason = Key('admin_suspend_reason');
  static const adminSuspendSubmit = Key('admin_suspend_submit');
  static const adminQuotaValue = Key('admin_quota_value');
  static const adminQuotaClear = Key('admin_quota_clear');
  static const adminQuotaSubmit = Key('admin_quota_submit');
  static const adminPasswordValue = Key('admin_password_value');
  static const adminPasswordSubmit = Key('admin_password_submit');
  static const adminRoleUser = Key('admin_role_user');
  static const adminRoleAdmin = Key('admin_role_admin');
  static const adminRoleSubmit = Key('admin_role_submit');

  // API tokens (personal access tokens, B8b)
  static const tokensScreen = Key('tokens_screen');
  static const tokensAdd = Key('tokens_add');
  static const tokensRefresh = Key('tokens_refresh');
  static const tokensRevokeAll = Key('tokens_revoke_all');
  static const tokensEmpty = Key('tokens_empty');
  static const tokensPagePrev = Key('tokens_page_prev');
  static const tokensPageNext = Key('tokens_page_next');
  static const tokensCreateName = Key('tokens_create_name');
  static const tokensCreatePassword = Key('tokens_create_password');
  static const tokensCreateSubmit = Key('tokens_create_submit');
  static const tokensCreateError = Key('tokens_create_error');
  static const tokensShowOnce = Key('tokens_show_once');
  static const tokensShowOnceToken = Key('tokens_show_once_token');
  static const tokensCopy = Key('tokens_copy');
  static const tokensRevokeConfirm = Key('tokens_revoke_confirm');
  static const tokensRevokeAllConfirm = Key('tokens_revoke_all_confirm');

  static Key tokenCard(int id) => Key('token_card_$id');
  static Key tokenStatus(int id) => Key('token_status_$id');
  static Key tokenRevoke(int id) => Key('token_revoke_$id');

  static Key adminUserMenu(int id) => Key('admin_user_menu_$id');
  static Key adminUserStatus(int id) => Key('admin_user_status_$id');
  static Key adminUserApprove(int id) => Key('admin_user_approve_$id');
  static Key adminUserSuspend(int id) => Key('admin_user_suspend_$id');
  static Key adminUserReactivate(int id) => Key('admin_user_reactivate_$id');
  static Key adminUserRole(int id) => Key('admin_user_role_$id');
  static Key adminUserQuota(int id) => Key('admin_user_quota_$id');
  static Key adminUserPassword(int id) => Key('admin_user_password_$id');
  static Key adminRecipeCard(int id) => Key('admin_recipe_card_$id');
  static Key adminAuditRow(int id) => Key('admin_audit_row_$id');
}
