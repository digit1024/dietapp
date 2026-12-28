import 'package:flutter/foundation.dart';

/// Widget keys for widget, host and on-device e2e tests.
abstract final class TestKeys {
  /// The loading state of a screen. Distinct from the calorie ring, which is
  /// also a CircularProgressIndicator.
  static const loading = Key('screen_loading');

  // Shell navigation
  static const navToday = Key('nav_today');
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
  static const loginForgotPassword = Key('login_forgot_password');

  // Forgotten password (public flow).
  static const resetScreen = Key('reset_screen');
  static const resetEmail = Key('reset_email');
  static const resetCode = Key('reset_code');
  static const resetPassword = Key('reset_password');
  static const resetSubmit = Key('reset_submit');
  static const resetAgain = Key('reset_again');
  static const resetError = Key('reset_error');
  static const resetBack = Key('reset_back');

  // The code from the sign-up email.
  static const confirmEmailScreen = Key('confirm_email_screen');
  static const confirmEmailCode = Key('confirm_email_code');
  static const confirmEmailSubmit = Key('confirm_email_submit');
  static const confirmEmailResend = Key('confirm_email_resend');
  static const confirmEmailError = Key('confirm_email_error');
  static const confirmEmailBack = Key('confirm_email_back');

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
  static const registerNotes = Key('register_notes');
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
  static const onboardingSafetyUndisclosed = Key(
    'onboarding_safety_undisclosed',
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
  static const onboardingHealthNote = Key('onboarding_health_note');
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
  static const todayMealCount = Key('today_meal_count');
  static const todayCalorieRing = Key('today_calorie_ring');

  // P7b: the week strip (goal dots) and the remaining-first macro bars.
  static const weekStrip = Key('week_strip');
  static const weekStripPick = Key('week_strip_pick');
  static Key weekDay(String iso) => Key('week_day_$iso');
  static Key weekDayDot(String iso) => Key('week_day_dot_$iso');
  static const todayMacroBars = Key('today_macro_bars');
  static const deleteConfirm = Key('delete_confirm');

  static Key mealTile(int id) => Key('meal_tile_$id');
  static Key mealDismissible(int id) => Key('meal_dismissible_$id');

  // Edit meal sheet. The field keys are shared with the manual form because
  // both render the same `MealForm`, and only one of them is ever on screen.
  // ---------------------------------------------------------------------
  // P6b composer (full-screen page / wide dialog / embedded host share every
  // key below — P9 retired the modal sheet)
  // ---------------------------------------------------------------------
  static const composerSheet = Key('composer_sheet');
  static const composerClose = Key('composer_close');

  /// P9: the ONE merged day·time·type chip (tap → time picker). The old
  /// separate `composerDayHint` / `composerTypeChip` rows are gone — three
  /// chrome rows became one so the keyboard no longer eats the results.
  static const composerTimeChip = Key('composer_time_chip');

  /// P9: the "Add name & notes" disclosure — the optional fields hide by
  /// default so search results stay visible on a keyboard-squeezed surface.
  static const composerDetailsToggle = Key('composer_details_toggle');
  static const composerName = Key('composer_name');
  static const composerSearch = Key('composer_search');
  static const composerScan = Key('composer_scan');

  /// The composer's own header title (P7a): the single source of the screen
  /// name, so hosts cannot double it with an AppBar title.
  static const composerTitle = Key('composer_title');
  static const composerTotalsBar = Key('composer_totals_bar');

  /// P9 follow-up #1: the edit-mode bar at zero lines explains the DISABLED
  /// save ("that meal would become nothing — add an item"), so removing the
  /// last item is a visible state, not a dead end.
  static const composerEmptyHint = Key('composer_empty_hint');
  static const composerKcal = Key('composer_kcal');
  static const composerCount = Key('composer_count');
  static const composerMacros = Key('composer_macros');
  static const composerSave = Key('composer_save');
  static const composerError = Key('composer_error');
  static const composerServings = Key('composer_servings');
  static const composerDescription = Key('composer_description');
  static const composerManualAdd = Key('composer_manual_add');
  static const composerCustomEntry = Key('composer_custom_entry');

  static Key composerLine(String key) => Key('composer_line_$key');

  static Key composerExpansionGrams(String tag) =>
      Key('composer_expansion_grams_$tag');
  static Key composerExpansionAdd(String tag) =>
      Key('composer_expansion_add_$tag');
  static Key composerExpansionPreview(String tag) =>
      Key('composer_expansion_preview_$tag');
  static Key composerPortionChip(String option) =>
      Key('composer_portion_$option');
  static Key composerFoodResult(int index) => Key('composer_food_$index');
  static Key composerFoodImage(int index) => Key('composer_food_image_$index');
  static Key composerFoodImagePlaceholder(int index) =>
      Key('composer_food_image_placeholder_$index');
  static Key composerRecentRow(int index) => Key('composer_recent_$index');
  static Key composerPastMealRow(int index) => Key('composer_pastmeal_$index');
  static Key composerPastMealRelog(int index) =>
      Key('composer_pastmeal_relog_$index');
  static Key composerTemplateRow(int index) => Key('composer_template_$index');
  static Key composerTemplateLog(int index) =>
      Key('composer_template_log_$index');

  // manual free-text line form
  static const manualLineForm = Key('manual_line_form');
  static const manualLineLabel = Key('manual_line_label');
  static const manualLineGrams = Key('manual_line_grams');
  static const manualLineUnit = Key('manual_line_unit');
  static const manualLineCalories = Key('manual_line_calories');
  static const manualLineProtein = Key('manual_line_protein');
  static const manualLineCarbs = Key('manual_line_carbs');
  static const manualLineFat = Key('manual_line_fat');
  static const manualLineAdd = Key('manual_line_add');

  // custom-food inline form (POST /foods)
  static const customFoodForm = Key('custom_food_form');
  static const customFoodName = Key('custom_food_name');
  static const customFoodCalories = Key('custom_food_calories');
  static const customFoodProtein = Key('custom_food_protein');
  static const customFoodCarbs = Key('custom_food_carbs');
  static const customFoodFat = Key('custom_food_fat');
  static const customFoodFiber = Key('custom_food_fiber');
  static const customFoodSugar = Key('custom_food_sugar');
  static const customFoodBrand = Key('custom_food_brand');
  static const customFoodPortionLabel = Key('custom_food_portion_label');
  static const customFoodPortionGrams = Key('custom_food_portion_grams');
  static const customFoodSubmit = Key('custom_food_submit');

  // drafts
  static const draftBanner = Key('draft_banner');
  static const draftRestore = Key('draft_restore');
  static const draftDiscard = Key('draft_discard');

  // save-result snackbar + name sheet
  static const loggedUndo = Key('logged_undo');
  static const loggedSaveAsTemplate = Key('logged_save_as_template');
  static const templateNameSheet = Key('template_name_sheet');
  static const templateNameField = Key('template_name_field');
  static const templateNameSubmit = Key('template_name_submit');
  static const templateHint = Key('template_hint');

  // re-log / edit affordances on Today's expanded meal card
  static Key mealRelog(int id) => Key('meal_relog_$id');
  static Key mealEdit(int id) => Key('meal_edit_$id');
  static Key mealItemsPanel(int id) => Key('meal_items_$id');
  static Key groupAddSlot(String type) => Key('group_add_$type');

  // P7c: slot cards (always-visible day checklist) and the VISIBLE
  // delete affordances.
  static Key slotCard(String type) => Key('slot_card_$type');
  static Key slotHeader(String type) => Key('slot_header_$type');
  static Key mealRow(int id) => Key('meal_row_$id');
  static Key mealRemove(int id) => Key('meal_remove_$id');
  static Key itemRemove(int mealId, int itemId) =>
      Key('item_remove_${mealId}_$itemId');
  static Key composerLineRemove(String key) => Key('composer_line_remove_$key');
  static const customDeleteConfirm = Key('custom_delete_confirm');

  // Inline P5 gate notice: the query is below the trigram floor, so the
  // client does NOT search (server contract, docs/STACK.md §4).
  static const searchMinLengthHint = Key('search_min_length_hint');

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

  // My Meals tab (renamed Recipes tab, P6b): one-time totals hint (N1).
  static const recipesDataHint = Key('recipes_data_hint');
  static const recipesDataHintDismiss = Key('recipes_data_hint_dismiss');

  // Settings → About: ODbL attribution + data vintage (legal requirement).
  static const settingsAttribution = Key('settings_attribution');
  static const settingsAttributionOff = Key('settings_attribution_off');
  static const settingsAttributionOdbl = Key('settings_attribution_odbl');
  static const settingsAttributionImages = Key('settings_attribution_images');
  static const settingsDataVintage = Key('settings_data_vintage');

  static const manualName = Key('manual_meal_name');
  static const manualCalories = Key('manual_meal_calories');
  static const manualProtein = Key('manual_meal_protein');
  static const manualCarbs = Key('manual_meal_carbs');
  static const manualFat = Key('manual_meal_fat');
  static const manualQuantity = Key('manual_meal_quantity');
  static const manualTime = Key('manual_meal_time');
  static const manualSubmit = Key('manual_meal_submit');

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
  // P6b My Meals card expansion (tap → totals + Log / Edit / Delete)
  static Key recipeLogButton(int id) => Key('recipe_log_$id');
  static Key recipeEditButton(int id) => Key('recipe_edit_$id');
  static Key recipeDeleteButton(int id) => Key('recipe_delete_$id');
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
  static const recipeError = Key('recipe_error');

  // P6b template composer (My Meals editor page)
  static const templateComposer = Key('template_composer');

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
  static const appearanceScreen = Key('appearance_screen');
  static const appearanceMode = Key('appearance_mode');
  static const appearancePureBlack = Key('appearance_pure_black');
  static Key appearanceTheme(String name) => Key('appearance_theme_$name');
  static const settingsLanguage = Key('settings_language');
  static const settingsUsername = Key('settings_username');
  static const settingsRole = Key('settings_role');
  static const settingsLogout = Key('settings_logout');
  static const settingsTokens = Key('settings_tokens');
  static const settingsEmail = Key('settings_email');
  static const emailDialog = Key('email_dialog');
  static const emailDialogAddress = Key('email_dialog_address');
  static const emailDialogPassword = Key('email_dialog_password');
  static const emailDialogCode = Key('email_dialog_code');
  static const emailDialogSubmit = Key('email_dialog_submit');
  static const emailDialogError = Key('email_dialog_error');
  static const settingsDeleteAccount = Key('settings_delete_account');
  static const settingsHealthNote = Key('settings_health_note');
  static const settingsServerConfirm = Key('settings_server_confirm');

  /// The account menu on the gate and first-run setup screens.
  static const accountMenu = Key('account_menu');
  static const accountMenuLogout = Key('account_menu_logout');
  static const accountMenuDelete = Key('account_menu_delete');
  static const deleteAccountDialog = Key('delete_account_dialog');
  static const deleteAccountPassword = Key('delete_account_password');
  static const deleteAccountSubmit = Key('delete_account_submit');
  static const deleteAccountError = Key('delete_account_error');

  // Consent to storing health data
  static const healthConsent = Key('health_consent');
  static const healthConsentCheckbox = Key('health_consent_checkbox');
  static const healthConsentAgree = Key('health_consent_agree');
  static const healthConsentDecline = Key('health_consent_decline');
  static const healthConsentError = Key('health_consent_error');
  static const healthConsentWithdraw = Key('health_consent_withdraw');
  static const healthConsentWithdrawConfirm = Key(
    'health_consent_withdraw_confirm',
  );
  static const todayConsentCard = Key('today_consent_card');
  static const todayConsentReview = Key('today_consent_review');
  static const todayConsentLater = Key('today_consent_later');
  static const settingsHealthData = Key('settings_health_data');

  /// Shared by Settings → About, the registration form and the consent.
  static const privacyPolicyLink = Key('privacy_policy_link');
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
  static const adminMailCard = Key('admin_mail_card');
  static const adminMailTest = Key('admin_mail_test');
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
  static const adminRegistrationApproval = Key('admin_registration_approval');
  static const adminRegistrationApprovalConfirm = Key(
    'admin_registration_approval_confirm',
  );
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
