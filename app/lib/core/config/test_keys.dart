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

  /// The secondary "Create account" action on the login screen.
  static const loginCreateAccount = Key('login_create_account');

  // Self-registration (public flow). The admin registration card keys above are
  // a different surface and stay untouched.
  static const registerScreen = Key('register_screen');
  static const registerStatusLoading = Key('register_status_loading');
  static const registerDisabled = Key('register_disabled');
  static const registerStatusError = Key('register_status_error');
  static const registerStatusRetry = Key('register_status_retry');
  static const registerUsername = Key('register_username');
  static const registerEmail = Key('register_email');
  static const registerPassword = Key('register_password');
  static const registerConfirmPassword = Key('register_confirm_password');
  static const registerSubmit = Key('register_submit');
  static const registerError = Key('register_error');
  static const registerBackToLogin = Key('register_back_to_login');

  // Approval pending (after registering or after a correct-password login on a
  // pending account).
  static const pendingScreen = Key('pending_screen');
  static const pendingBackToLogin = Key('pending_back_to_login');
  static const pendingHero = Key('pending_hero');

  // Onboarding gate
  static const gateScreen = Key('gate_screen');
  static const gateSplash = Key('gate_splash');
  static const gateError = Key('gate_error');
  static const gateRetry = Key('gate_retry');

  // Onboarding wizard
  static const onboardingScreen = Key('onboarding_screen');
  static const onboardingProgress = Key('onboarding_progress');
  static const onboardingProgressBar = Key('onboarding_progress_bar');
  static const onboardingHero = Key('onboarding_hero');
  static const onboardingConfetti = Key('onboarding_confetti');
  static const onboardingNext = Key('onboarding_next');
  static const onboardingBack = Key('onboarding_back');
  static const onboardingError = Key('onboarding_error');
  static const onboardingUnitsMetric = Key('onboarding_units_metric');
  static const onboardingUnitsImperial = Key('onboarding_units_imperial');
  static const onboardingGoalLose = Key('onboarding_goal_lose');
  static const onboardingGoalMaintain = Key('onboarding_goal_maintain');
  static const onboardingGoalGain = Key('onboarding_goal_gain');
  static const onboardingSexFemale = Key('onboarding_sex_female');
  static const onboardingSexMale = Key('onboarding_sex_male');
  static const onboardingAge = Key('onboarding_age');
  static const onboardingSafetyPregnancy = Key('onboarding_safety_pregnancy');
  static const onboardingSafetyEatingDisorder = Key(
    'onboarding_safety_eating_disorder',
  );
  static const onboardingSafetyNone = Key('onboarding_safety_none');
  static const onboardingSafetyOverrideNote = Key(
    'onboarding_safety_override_note',
  );
  static const onboardingHeight = Key('onboarding_height');
  static const onboardingHeightFeet = Key('onboarding_height_feet');
  static const onboardingHeightInches = Key('onboarding_height_inches');
  static const onboardingWeight = Key('onboarding_weight');
  static const onboardingWeightSlider = Key('onboarding_weight_slider');
  static const onboardingWeightDecrease = Key('onboarding_weight_decrease');
  static const onboardingWeightIncrease = Key('onboarding_weight_increase');
  static const onboardingGoalWeight = Key('onboarding_goal_weight');
  static const onboardingGoalWeightSlider = Key(
    'onboarding_goal_weight_slider',
  );
  static const onboardingGoalWeightDecrease = Key(
    'onboarding_goal_weight_decrease',
  );
  static const onboardingGoalWeightIncrease = Key(
    'onboarding_goal_weight_increase',
  );
  static const onboardingHealthyRange = Key('onboarding_healthy_range');
  static const onboardingPace025 = Key('onboarding_pace_025');
  static const onboardingPace05 = Key('onboarding_pace_05');
  static const onboardingPace075 = Key('onboarding_pace_075');
  static const onboardingActivitySedentary = Key(
    'onboarding_activity_sedentary',
  );
  static const onboardingActivityLight = Key('onboarding_activity_light');
  static const onboardingActivityModerate = Key('onboarding_activity_moderate');
  static const onboardingActivityActive = Key('onboarding_activity_active');
  static const onboardingActivityVeryActive = Key(
    'onboarding_activity_very_active',
  );
  static const onboardingDietBalanced = Key('onboarding_diet_balanced');
  static const onboardingDietHighProtein = Key('onboarding_diet_high_protein');
  static const onboardingDietLowerCarb = Key('onboarding_diet_lower_carb');
  static const onboardingDietVegetarian = Key('onboarding_diet_vegetarian');
  static const onboardingDietVegan = Key('onboarding_diet_vegan');
  static const onboardingReveal = Key('onboarding_reveal');
  static const onboardingRevealCalories = Key('onboarding_reveal_calories');
  static const onboardingPreviewLoading = Key('onboarding_preview_loading');
  static const onboardingPreviewError = Key('onboarding_preview_error');
  static const onboardingPreviewRetry = Key('onboarding_preview_retry');
  static const onboardingHowCalculated = Key('onboarding_how_calculated');
  static const onboardingAdjustTargets = Key('onboarding_adjust_targets');
  static const onboardingAdjustCalories = Key('onboarding_adjust_calories');
  static const onboardingAdjustProtein = Key('onboarding_adjust_protein');
  static const onboardingAdjustCarbs = Key('onboarding_adjust_carbs');
  static const onboardingAdjustFat = Key('onboarding_adjust_fat');
  static const onboardingAdjustApply = Key('onboarding_adjust_apply');
  static const onboardingAdjustCancel = Key('onboarding_adjust_cancel');
  static const onboardingAdjustError = Key('onboarding_adjust_error');
  static const onboardingStartTracking = Key('onboarding_start_tracking');

  // Today
  static const todayScreen = Key('today_screen');
  static const todayPersonalizeCard = Key('today_personalize_card');
  static const todayPersonalizeDismiss = Key('today_personalize_dismiss');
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
  static const logScanAction = Key('log_scan_action');

  /// Scan entry action, placed on the Today and Log app bars (never on both
  /// screens at once, so one key is fine — named for the Today placement too).
  static const todayScanAction = Key('today_scan_action');
  static const logSaveMeal = Key('log_save_meal');
  static const logPortion = Key('log_portion');
  static const logQuantity = Key('log_quantity');
  static const logPreview = Key('log_preview');

  /// Inline P5 gate notice: the query is below the trigram floor, so the
  /// client does NOT search (server contract, docs/STACK.md §4).
  static const searchMinLengthHint = Key('search_min_length_hint');

  static Key foodResult(int index) => Key('food_result_$index');

  /// Enriched empty state of the food search (P3): scan shortcut included.
  static const searchEmpty = Key('search_empty');
  static const searchEmptyScan = Key('search_empty_scan');

  /// Result-row leading thumbnail / its placeholder (P3).
  static Key foodResultImage(int index) => Key('food_result_image_$index');
  static Key foodResultImagePlaceholder(int index) =>
      Key('food_result_image_ph_$index');

  // Scan journey (P3). The camera host itself (mobile_scanner) is exercised
  // by the `e2e` suites on a device; these keys cover the state machine UI
  // that must also work keyboard-only.
  static const scanScreen = Key('scan_screen');
  static const scanTorch = Key('scan_torch');
  static const scanDenied = Key('scan_denied');
  static const scanSettings = Key('scan_settings');
  static const scanOpenKeyboard = Key('scan_open_keyboard');
  static const scanCodeField = Key('scan_code_field');
  static const scanNameField = Key('scan_name_field');
  static const scanSubmit = Key('scan_submit');
  static const scanDecoding = Key('scan_decoding');
  static const scanError = Key('scan_error');
  static const scanRetry = Key('scan_retry');
  static const scanInvalid = Key('scan_invalid');

  // Review product card (barcode hit → pre-log step).
  static const reviewScreen = Key('review_screen');
  static const reviewImage = Key('review_image');
  static const reviewImagePlaceholder = Key('review_image_placeholder');
  static const reviewName = Key('review_name');
  static const reviewBrand = Key('review_brand');
  static const reviewQuantity = Key('review_quantity');
  static const reviewNutri = Key('review_nutri');
  static const reviewNova = Key('review_nova');
  static const reviewLangFallback = Key('review_lang_fallback');
  static const reviewProvenance = Key('review_provenance');
  static const reviewOffLink = Key('review_off_link');
  static const reviewGramsField = Key('review_grams_field');
  static const reviewSave = Key('review_save');

  static Key reviewPortionChip(String option) => Key('review_portion_$option');

  // Barcode-miss → manual prefill (D2: never a dead toast).
  static const missPrefillScreen = Key('miss_prefill_screen');
  static const missNote = Key('miss_note');
  static const missSubmit = Key('miss_submit');

  // Recipes tab: one-time "totals recalculated" hint (N1).
  static const recipesDataHint = Key('recipes_data_hint');
  static const recipesDataHintDismiss = Key('recipes_data_hint_dismiss');

  // Settings → About: ODbL attribution + data vintage (legal requirement).
  static const settingsAttribution = Key('settings_attribution');
  static const settingsAttributionOff = Key('settings_attribution_off');
  static const settingsAttributionOdbl = Key('settings_attribution_odbl');
  static const settingsDataVintage = Key('settings_data_vintage');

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
  static const settingsPlan = Key('settings_plan');
  static const settingsPlanLoading = Key('settings_plan_loading');
  static const settingsPlanSummary = Key('settings_plan_summary');
  static const settingsPlanSafety = Key('settings_plan_safety');
  static const settingsPlanUpdate = Key('settings_plan_update');
  static const settingsPlanReset = Key('settings_plan_reset');
  static const settingsPlanResetConfirm = Key('settings_plan_reset_confirm');
  static const settingsPlanOffline = Key('settings_plan_offline');
  static const settingsPlanUnavailable = Key('settings_plan_unavailable');
  static const goalsCalories = Key('goals_calories');
  static const goalsProtein = Key('goals_protein');
  static const goalsCarbs = Key('goals_carbs');
  static const goalsFat = Key('goals_fat');
  static const goalsSave = Key('goals_save');
  static const goalsSafetyBanner = Key('goals_safety_banner');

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

  /// The self-registration card above the admin tabs, its switch, and the
  /// confirmation each direction requires.
  static const adminRegistrationCard = Key('admin_registration_card');
  static const adminRegistrationSwitch = Key('admin_registration_switch');
  static const adminRegistrationError = Key('admin_registration_error');
  static const adminRegistrationRetry = Key('admin_registration_retry');
  static const adminRegistrationEnableConfirm = Key(
    'admin_registration_enable_confirm',
  );
  static const adminRegistrationDisableConfirm = Key(
    'admin_registration_disable_confirm',
  );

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
  static Key adminUserSetup(int id) => Key('admin_user_setup_$id');
  static Key adminUserApprove(int id) => Key('admin_user_approve_$id');
  static Key adminUserSuspend(int id) => Key('admin_user_suspend_$id');
  static Key adminUserReactivate(int id) => Key('admin_user_reactivate_$id');
  static Key adminUserRole(int id) => Key('admin_user_role_$id');
  static Key adminUserQuota(int id) => Key('admin_user_quota_$id');
  static Key adminUserPassword(int id) => Key('admin_user_password_$id');
  static Key adminRecipeCard(int id) => Key('admin_recipe_card_$id');
  static Key adminAuditRow(int id) => Key('admin_audit_row_$id');
}
