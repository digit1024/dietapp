import 'goals.dart';

/// The onboarding completion metadata from `GET /api/v1/me/profile`.
///
/// The gate keys on completion, never on the version: legacy accounts (a
/// timestamp with version 0) are completed, just before the v1 questions.
class OnboardingInfo {
  const OnboardingInfo({
    this.completedAt,
    this.version = 0,
    this.required = false,
    this.setup = '',
  });

  /// The server's `%Y-%m-%dT%H:%M:%S` timestamp, or null when never completed.
  final String? completedAt;

  /// 0 = no v1 completion (never, reset or legacy); 1 = completed v1.
  final int version;

  /// Mirrors the operator's ONBOARDING_REQUIRED flag.
  final bool required;

  /// Derived by the server: `pending` | `done` | `legacy`. Kept as a plain
  /// string so a future value renders rather than crashing.
  final String setup;

  bool get isCompleted =>
      (completedAt != null && completedAt!.isNotEmpty) ||
      setup == 'done' ||
      setup == 'legacy';

  bool get isLegacy => setup == 'legacy';

  factory OnboardingInfo.fromJson(Map<String, dynamic> j) => OnboardingInfo(
    completedAt: j['completed_at']?.toString(),
    version: _toInt(j['version']),
    // A section present without the key is treated as required (fail closed);
    // preview payloads have no section at all and are handled by
    // ProfileBundle.hasOnboarding instead.
    required: j['required'] is bool ? j['required'] as bool : true,
    setup: j['setup']?.toString() ?? '',
  );
}

/// The state of the explicit consent to storing health data.
class HealthConsent {
  const HealthConsent({this.granted = false, this.grantedAt});

  /// False also after the server moved to a newer consent text.
  final bool granted;
  final String? grantedAt;

  factory HealthConsent.fromJson(Map<String, dynamic> j) => HealthConsent(
    granted: j['granted'] == true,
    grantedAt: j['granted_at']?.toString(),
  );
}

/// The stored body profile from `GET /api/v1/me/profile`. Geometry is canonical
/// metric on the wire; imperial conversion is a client-only display concern.
class UserProfile {
  const UserProfile({
    this.sex = '',
    this.birthYear = 0,
    this.heightCm = 0,
    this.weightKg = 0,
    this.activityLevel = '',
    this.goalType = '',
    this.planMode = '',
    this.goalWeightKg,
    this.goalRateKgPerWeek,
    this.dietStyle = '',
    this.safetyFlags = const [],
    this.planFormulaVersion = 0,
  });

  final String sex;
  final int birthYear;
  final double heightCm;
  final double weightKg;
  final String activityLevel;

  /// The user's stated intent: `lose` | `maintain` | `gain`.
  final String goalType;

  /// The effective mode; equals `maintain` when a safety/age override applies.
  final String planMode;

  final double? goalWeightKg;
  final double? goalRateKgPerWeek;
  final String dietStyle;
  final List<String> safetyFlags;
  final int planFormulaVersion;

  bool get hasSafetyFlags => safetyFlags.isNotEmpty;

  /// The age implied by the stored birth year, or null when no profile exists.
  int? ageAt(DateTime now) => birthYear > 0 ? now.year - birthYear : null;

  factory UserProfile.fromJson(Map<String, dynamic> j) {
    final rawFlags = j['safety_flags'];
    return UserProfile(
      sex: j['sex']?.toString() ?? '',
      birthYear: _toInt(j['birth_year']),
      heightCm: _toDouble(j['height_cm']),
      weightKg: _toDouble(j['weight_kg']),
      activityLevel: j['activity_level']?.toString() ?? '',
      goalType: j['goal_type']?.toString() ?? '',
      planMode: j['plan_mode']?.toString() ?? '',
      goalWeightKg: _toNullableDouble(j['goal_weight_kg']),
      goalRateKgPerWeek: _toNullableDouble(j['goal_rate_kg_per_week']),
      dietStyle: j['diet_style']?.toString() ?? '',
      safetyFlags: rawFlags is List
          ? rawFlags
                .map((value) => value?.toString() ?? '')
                .where((value) => value.isNotEmpty)
                .toList(growable: false)
          : const [],
      planFormulaVersion: _toInt(j['plan_formula_version']),
    );
  }
}

/// The plan's target values. Distinct from [Goals] because the reveal also
/// shows the fiber and sugar targets the server calculates.
class PlanGoals {
  const PlanGoals({
    this.calorieGoal = 0,
    this.proteinGoal = 0,
    this.carbsGoal = 0,
    this.fatGoal = 0,
    this.fiberGoal = 0,
    this.sugarGoal = 0,
  });

  final int calorieGoal;
  final double proteinGoal;
  final double carbsGoal;
  final double fatGoal;
  final double fiberGoal;
  final double sugarGoal;

  /// The four editable fields the manual targets form (and the onboarding
  /// "Adjust targets" dialog) exposes.
  Goals toGoals() => Goals(
    calorieGoal: calorieGoal,
    proteinGoal: proteinGoal,
    carbsGoal: carbsGoal,
    fatGoal: fatGoal,
  );

  factory PlanGoals.fromJson(Map<String, dynamic> j) => PlanGoals(
    calorieGoal: _toInt(j['calorie_goal']),
    proteinGoal: _toDouble(j['protein_goal']),
    carbsGoal: _toDouble(j['carbs_goal']),
    fatGoal: _toDouble(j['fat_goal']),
    fiberGoal: _toDouble(j['fiber_goal']),
    sugarGoal: _toDouble(j['sugar_goal']),
  );
}

/// The calculated plan side of the bundle.
class PlanInfo {
  const PlanInfo({
    this.goals = const PlanGoals(),
    this.source = '',
    this.effectiveRateKgPerWeek,
    this.projectedDate,
    this.bmr,
    this.tdee,
  });

  final PlanGoals goals;

  /// `calculated` | `custom` | `default`.
  final String source;

  final double? effectiveRateKgPerWeek;

  /// `YYYY-MM-DD`, or null for maintenance / an overridden plan.
  final String? projectedDate;

  final int? bmr;
  final int? tdee;

  factory PlanInfo.fromJson(Map<String, dynamic> j) {
    final rawGoals = j['goals'];
    return PlanInfo(
      goals: rawGoals is Map
          ? PlanGoals.fromJson(Map<String, dynamic>.from(rawGoals))
          : const PlanGoals(),
      source: j['source']?.toString() ?? '',
      effectiveRateKgPerWeek: _toNullableDouble(
        j['effective_rate_kg_per_week'],
      ),
      projectedDate: j['projected_date']?.toString(),
      bmr: _toNullableInt(j['bmr']),
      tdee: _toNullableInt(j['tdee']),
    );
  }
}

/// The full `GET /api/v1/me/profile` payload. The preview endpoint returns the
/// same `profile`/`plan` shape without an `onboarding` section, so a preview
/// parses into a bundle whose [onboarding] carries neutral defaults.
class ProfileBundle {
  const ProfileBundle({
    this.onboarding = const OnboardingInfo(),
    this.profile,
    this.plan,
    this.hasOnboarding = true,
    this.healthConsent,
  });

  final OnboardingInfo onboarding;
  final UserProfile? profile;
  final PlanInfo? plan;

  /// False when the payload had no `onboarding` key at all (the preview shape).
  /// A missing section is NOT "not onboarded": the gate must not fail open.
  final bool hasOnboarding;

  /// Null when the server predates the consent and cannot record one.
  final HealthConsent? healthConsent;

  /// Body and health questions must wait for the user's consent.
  bool get needsConsent => healthConsent != null && !healthConsent!.granted;

  ProfileBundle withConsent(HealthConsent consent) => ProfileBundle(
    onboarding: onboarding,
    profile: profile,
    plan: plan,
    hasOnboarding: hasOnboarding,
    healthConsent: consent,
  );

  bool get hasSafetyFlags => profile?.hasSafetyFlags ?? false;
  bool get isCompleted => hasOnboarding && onboarding.isCompleted;
  bool get isLegacy => hasOnboarding && onboarding.isLegacy;

  factory ProfileBundle.fromJson(Map<String, dynamic> j) {
    final onboarding = j['onboarding'];
    final profile = j['profile'];
    final plan = j['plan'];
    final consent = j['health_consent'];
    return ProfileBundle(
      onboarding: onboarding is Map
          ? OnboardingInfo.fromJson(Map<String, dynamic>.from(onboarding))
          : const OnboardingInfo(),
      profile: profile is Map
          ? UserProfile.fromJson(Map<String, dynamic>.from(profile))
          : null,
      plan: plan is Map
          ? PlanInfo.fromJson(Map<String, dynamic>.from(plan))
          : null,
      hasOnboarding: onboarding is Map,
      healthConsent: consent is Map
          ? HealthConsent.fromJson(Map<String, dynamic>.from(consent))
          : null,
    );
  }
}

/// The client-side onboarding answers. Geometry is stored metric; [units] is a
/// display/input preference only. [customTargets] is non-null only after the
/// user chose "Adjust targets" on the reveal.
class ProfileDraft {
  const ProfileDraft({
    this.units = 'metric',
    this.goalType,
    this.sex,
    this.age,
    this.safetyFlags = const [],
    this.safetyAnswered = false,
    this.heightCm,
    this.weightKg,
    this.goalWeightKg,
    this.goalRateKgPerWeek,
    this.activityLevel,
    this.dietStyle = 'balanced',
    this.customTargets,
  });

  final String units;
  final String? goalType;
  final String? sex;
  final int? age;
  final List<String> safetyFlags;

  /// True once the user explicitly picked "None of these" or a flag.
  final bool safetyAnswered;

  final double? heightCm;
  final double? weightKg;
  final double? goalWeightKg;
  final double? goalRateKgPerWeek;
  final String? activityLevel;
  final String dietStyle;
  final Goals? customTargets;

  bool get hasSafetyFlags => safetyFlags.isNotEmpty;
  bool get isSafetyOverride => hasSafetyFlags || (age != null && age! < 18);

  /// Whether goal weight and pace are part of the flow: only lose/gain without
  /// a safety or age override.
  bool get needsGoalWeight =>
      (goalType == 'lose' || goalType == 'gain') && !isSafetyOverride;

  ProfileDraft copyWith({
    String? units,
    String? goalType,
    String? sex,
    int? age,
    bool clearAge = false,
    List<String>? safetyFlags,
    bool? safetyAnswered,
    double? heightCm,
    bool clearHeight = false,
    double? weightKg,
    bool clearWeight = false,
    double? goalWeightKg,
    bool clearGoalWeight = false,
    double? goalRateKgPerWeek,
    bool clearGoalRate = false,
    String? activityLevel,
    String? dietStyle,
    Goals? customTargets,
    bool clearCustomTargets = false,
  }) => ProfileDraft(
    units: units ?? this.units,
    goalType: goalType ?? this.goalType,
    sex: sex ?? this.sex,
    age: clearAge ? null : (age ?? this.age),
    safetyFlags: safetyFlags ?? this.safetyFlags,
    safetyAnswered: safetyAnswered ?? this.safetyAnswered,
    heightCm: clearHeight ? null : (heightCm ?? this.heightCm),
    weightKg: clearWeight ? null : (weightKg ?? this.weightKg),
    goalWeightKg: clearGoalWeight ? null : (goalWeightKg ?? this.goalWeightKg),
    goalRateKgPerWeek: clearGoalRate
        ? null
        : (goalRateKgPerWeek ?? this.goalRateKgPerWeek),
    activityLevel: activityLevel ?? this.activityLevel,
    dietStyle: dietStyle ?? this.dietStyle,
    customTargets: clearCustomTargets
        ? null
        : (customTargets ?? this.customTargets),
  );

  /// The snake_case request body shared by preview, completion and update.
  /// `targets` is only sent after "Adjust targets"; goal weight/pace are
  /// omitted for maintenance and for a safety/age override.
  Map<String, dynamic> toBody() {
    final body = <String, dynamic>{
      if (sex != null) 'sex': sex,
      if (age != null) 'age': age,
      if (heightCm != null) 'height_cm': heightCm,
      if (weightKg != null) 'weight_kg': weightKg,
      if (activityLevel != null) 'activity_level': activityLevel,
      if (goalType != null) 'goal_type': goalType,
      'diet_style': dietStyle,
      'safety_flags': safetyFlags,
    };
    if (!isSafetyOverride && goalType != 'maintain') {
      if (goalWeightKg != null) body['goal_weight_kg'] = goalWeightKg;
      if (goalRateKgPerWeek != null) {
        body['goal_rate_kg_per_week'] = goalRateKgPerWeek;
      }
    }
    if (customTargets != null && !isSafetyOverride) {
      body['targets'] = customTargets!.toJson();
    }
    return body;
  }

  /// The local draft blob (includes client-only fields the wire never sees).
  Map<String, dynamic> toJson() => {
    'units': units,
    'goal_type': goalType,
    'sex': sex,
    'age': age,
    'safety_flags': safetyFlags,
    'safety_answered': safetyAnswered,
    'height_cm': heightCm,
    'weight_kg': weightKg,
    'goal_weight_kg': goalWeightKg,
    'goal_rate_kg_per_week': goalRateKgPerWeek,
    'activity_level': activityLevel,
    'diet_style': dietStyle,
    'custom_targets': customTargets?.toJson(),
  };

  factory ProfileDraft.fromJson(Map<String, dynamic> j) {
    final rawFlags = j['safety_flags'];
    final rawTargets = j['custom_targets'];
    return ProfileDraft(
      units: _enumValue(j['units'], const ['metric', 'imperial'], 'metric'),
      goalType: _nullableString(j['goal_type']),
      sex: _nullableString(j['sex']),
      age: _toNullableInt(j['age']),
      safetyFlags: rawFlags is List
          ? rawFlags
                .map((value) => value?.toString() ?? '')
                .where((value) => value.isNotEmpty)
                .toList(growable: false)
          : const [],
      safetyAnswered: j['safety_answered'] == true,
      heightCm: _toNullableDouble(j['height_cm']),
      weightKg: _toNullableDouble(j['weight_kg']),
      goalWeightKg: _toNullableDouble(j['goal_weight_kg']),
      goalRateKgPerWeek: _toNullableDouble(j['goal_rate_kg_per_week']),
      activityLevel: _nullableString(j['activity_level']),
      dietStyle: _enumValue(j['diet_style'], _dietStyles, 'balanced'),
      customTargets: rawTargets is Map
          ? Goals.fromJson(Map<String, dynamic>.from(rawTargets))
          : null,
    );
  }
}

const _dietStyles = [
  'balanced',
  'high_protein',
  'lower_carb',
  'vegetarian',
  'vegan',
];

/// The four editable targets the "Adjust targets" dialog exposes.
const editableTargetFields = [
  'calorie_goal',
  'protein_goal',
  'carbs_goal',
  'fat_goal',
];

/// Client-only unit conversions. The server and the cached profile are always
/// metric; these exist only for display and input.
const kgPerPound = 0.45359237;
const cmPerInch = 2.54;

double kgToLb(double kg) => kg / kgPerPound;
double lbToKg(double lb) => lb * kgPerPound;
double cmToInches(double cm) => cm / cmPerInch;
double inchesToCm(double inches) => inches * cmPerInch;

/// `cm` → whole feet plus the remaining inches (e.g. 168 cm → 5 ft 6.1 in).
({int feet, double inches}) cmToFeetInches(double cm) {
  final totalInches = cmToInches(cm);
  final feet = totalInches ~/ 12;
  return (feet: feet, inches: totalInches - feet * 12);
}

double feetInchesToCm(int feet, double inches) =>
    inchesToCm(feet * 12 + inches);

int _toInt(Object? value) => value is num ? value.toInt() : 0;

int? _toNullableInt(Object? value) => value is num ? value.toInt() : null;

double _toDouble(Object? value) => value is num ? value.toDouble() : 0;

double? _toNullableDouble(Object? value) =>
    value is num ? value.toDouble() : null;

String? _nullableString(Object? value) {
  final text = value?.toString();
  return text == null || text.isEmpty ? null : text;
}

String _enumValue(Object? value, List<String> allowed, String fallback) {
  final text = value?.toString();
  return text != null && allowed.contains(text) ? text : fallback;
}
