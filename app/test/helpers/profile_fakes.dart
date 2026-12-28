import 'dart:async';

import 'package:dietapp/data/repositories/profile_repository.dart';
import 'package:dietapp/domain/models/user_profile.dart';

/// The worked example from docs/ONBOARDING.md §5.6, parsed through the real
/// `fromJson` so tests exercise the same defensive parsing as the app.
ProfileBundle sampleDoneBundle({
  String setup = 'done',
  String? completedAt = '2026-12-14T09:00:00',
  int version = 1,
  String sex = 'female',
  int birthYear = 1994,
  double heightCm = 168,
  double weightKg = 72,
  String activityLevel = 'light',
  String goalType = 'lose',
  String? planMode,
  double? goalWeightKg = 65,
  double? goalRateKgPerWeek = 0.25,
  String dietStyle = 'balanced',
  List<String> safetyFlags = const [],
  int calorieGoal = 1720,
  double proteinGoal = 129,
  double carbsGoal = 170,
  double fatGoal = 58,
  double fiberGoal = 24,
  double sugarGoal = 43,
  String planSource = 'calculated',
  double? effectiveRate = 0.25,
  String? projectedDate = '2027-06-28',
  int bmr = 1449,
  int tdee = 1992,
}) => ProfileBundle.fromJson({
  'onboarding': {
    'completed_at': completedAt,
    'version': version,
    'required': true,
    'setup': setup,
  },
  'profile': {
    'sex': sex,
    'birth_year': birthYear,
    'height_cm': heightCm,
    'weight_kg': weightKg,
    'activity_level': activityLevel,
    'goal_type': goalType,
    'plan_mode': planMode ?? (safetyFlags.isEmpty ? goalType : 'maintain'),
    'goal_weight_kg': safetyFlags.isEmpty ? goalWeightKg : null,
    'goal_rate_kg_per_week': safetyFlags.isEmpty ? goalRateKgPerWeek : null,
    'diet_style': dietStyle,
    'safety_flags': safetyFlags,
    'plan_formula_version': 1,
  },
  'plan': {
    'goals': {
      'calorie_goal': calorieGoal,
      'protein_goal': proteinGoal,
      'carbs_goal': carbsGoal,
      'fat_goal': fatGoal,
      'fiber_goal': fiberGoal,
      'sugar_goal': sugarGoal,
    },
    'source': planSource,
    'effective_rate_kg_per_week': effectiveRate,
    'projected_date': projectedDate,
    'bmr': bmr,
    'tdee': tdee,
  },
});

/// A completed account whose plan was calculated with a safety override.
ProfileBundle sampleSafetyOverrideBundle() => sampleDoneBundle(
  safetyFlags: const ['eating_disorder_history'],
  planMode: 'maintain',
  goalWeightKg: null,
  goalRateKgPerWeek: null,
  effectiveRate: null,
  projectedDate: null,
  calorieGoal: 1992,
  proteinGoal: 149,
  carbsGoal: 199,
  fatGoal: 66,
);

/// A grandfathered account: completion timestamp, version 0, no profile.
ProfileBundle sampleLegacyBundle() => ProfileBundle.fromJson({
  'onboarding': {
    'completed_at': '2025-01-01T00:00:00',
    'version': 0,
    'required': true,
    'setup': 'legacy',
  },
  'profile': null,
  'plan': null,
});

/// A never-onboarded account: no timestamp, no profile, no plan.
ProfileBundle samplePendingBundle() => ProfileBundle.fromJson({
  'onboarding': {
    'completed_at': null,
    'version': 0,
    'required': true,
    'setup': 'pending',
  },
  'profile': null,
  'plan': null,
});

/// The read-only preview response (no onboarding section).
ProfileBundle samplePreviewBundle({
  int calorieGoal = 1720,
  double proteinGoal = 129,
  double carbsGoal = 170,
  double fatGoal = 58,
  double fiberGoal = 24,
  String goalType = 'lose',
  String planMode = 'lose',
  List<String> safetyFlags = const [],
  double? effectiveRate = 0.25,
  String? projectedDate = '2027-06-28',
}) => ProfileBundle.fromJson({
  'profile': {
    'sex': 'female',
    'birth_year': 1994,
    'height_cm': 168,
    'weight_kg': 72,
    'activity_level': 'light',
    'goal_type': goalType,
    'plan_mode': planMode,
    'goal_weight_kg': safetyFlags.isEmpty ? 65 : null,
    'goal_rate_kg_per_week': safetyFlags.isEmpty ? 0.25 : null,
    'diet_style': 'balanced',
    'safety_flags': safetyFlags,
    'plan_formula_version': 1,
  },
  'plan': {
    'goals': {
      'calorie_goal': calorieGoal,
      'protein_goal': proteinGoal,
      'carbs_goal': carbsGoal,
      'fat_goal': fatGoal,
      'fiber_goal': fiberGoal,
      'sugar_goal': 43,
    },
    'source': 'calculated',
    'effective_rate_kg_per_week': effectiveRate,
    'projected_date': projectedDate,
    'bmr': 1449,
    'tdee': 1992,
  },
});

/// A completed account whose plan hit the 1,200 kcal floor: the server reports
/// an effective rate of 0.0, never a negative one.
ProfileBundle sampleNoDeficitBundle() => sampleDoneBundle(
  calorieGoal: 1200,
  effectiveRate: 0,
  projectedDate: null,
  proteinGoal: 120,
  carbsGoal: 120,
  fatGoal: 40,
  fiberGoal: 17,
);

/// The matching preview shape for the no-deficit reveal.
ProfileBundle sampleNoDeficitPreview() => samplePreviewBundle(
  calorieGoal: 1200,
  proteinGoal: 120,
  carbsGoal: 120,
  fatGoal: 40,
  fiberGoal: 17,
  effectiveRate: 0,
  projectedDate: null,
);

/// In-memory profile repository recording every payload for assertions.
class FakeProfileRepository implements ProfileRepository {
  FakeProfileRepository({
    ProfileBundle? bundle,
    ProfileBundle? previewBundle,
    this.fetchNeverCompletes = false,
  }) : bundle = bundle ?? sampleDoneBundle(),
       previewOverride = previewBundle;

  ProfileBundle bundle;

  /// When set, `preview()` returns this exact bundle. Otherwise the preview
  /// echoes the draft's goal/plan mode so maintain and safety paths are real.
  ProfileBundle? previewOverride;

  /// Optional exact responses for the write paths (e.g. a `{profile,plan}`
  /// shape without an `onboarding` section).
  ProfileBundle? completeResponse;
  ProfileBundle? updateResponse;

  /// When true, `fetch()` returns a future the test controls (the gate's
  /// "unknown" splash case). Never completed unless the test does so.
  bool fetchNeverCompletes;
  Completer<ProfileBundle>? fetchGate;

  Object? fetchError;
  Object? previewError;
  Object? completeError;
  Object? updateError;
  Object? resetError;

  int fetchCalls = 0;
  int previewCalls = 0;
  int completeCalls = 0;
  int updateCalls = 0;
  int resetCalls = 0;

  Map<String, dynamic>? lastPreviewBody;
  Map<String, dynamic>? lastCompleteBody;
  Map<String, dynamic>? lastUpdateBody;

  /// Preview derived from the draft so a maintain draft gets maintain numbers
  /// and an in-review safety draft stays maintenance.
  ProfileBundle previewForDraft(ProfileDraft draft) {
    final goal = draft.goalType ?? 'lose';
    final maintain = goal == 'maintain' || draft.isSafetyOverride;
    return samplePreviewBundle(
      goalType: goal,
      planMode: maintain ? 'maintain' : goal,
      safetyFlags: draft.safetyFlags,
      effectiveRate: maintain ? null : 0.25,
      projectedDate: maintain ? null : '2027-06-28',
      calorieGoal: maintain ? 1992 : 1720,
      proteinGoal: maintain ? 149 : 129,
      carbsGoal: maintain ? 199 : 170,
      fatGoal: maintain ? 66 : 58,
    );
  }

  @override
  Future<ProfileBundle> fetch() {
    fetchCalls++;
    if (fetchNeverCompletes) {
      fetchGate ??= Completer<ProfileBundle>();
      return fetchGate!.future;
    }
    if (fetchError != null) return Future.error(fetchError!);
    return Future.value(bundle);
  }

  @override
  Future<ProfileBundle> preview(ProfileDraft draft) async {
    previewCalls++;
    lastPreviewBody = draft.toBody();
    if (previewError != null) throw previewError!;
    return previewOverride ?? previewForDraft(draft);
  }

  @override
  Future<ProfileBundle> complete(ProfileDraft draft) async {
    completeCalls++;
    lastCompleteBody = draft.toBody();
    if (completeError != null) throw completeError!;
    bundle = completeResponse ?? sampleDoneBundle();
    return bundle;
  }

  @override
  Future<ProfileBundle> update(ProfileDraft draft) async {
    updateCalls++;
    lastUpdateBody = draft.toBody();
    if (updateError != null) throw updateError!;
    bundle = updateResponse ?? sampleDoneBundle();
    return bundle;
  }

  Object? consentError;
  String? grantedVersion;
  int withdrawCalls = 0;
  int skipCalls = 0;

  @override
  Future<HealthConsent> grantConsent(String version) async {
    if (consentError != null) throw consentError!;
    grantedVersion = version;
    const consent = HealthConsent(
      granted: true,
      grantedAt: '2026-12-28T10:00:00',
    );
    bundle = bundle.withConsent(consent);
    return consent;
  }

  @override
  Future<void> withdrawConsent() async {
    withdrawCalls++;
    if (consentError != null) throw consentError!;
    bundle = sampleLegacyBundle().withConsent(const HealthConsent());
  }

  @override
  Future<ProfileBundle> skip() async {
    skipCalls++;
    if (consentError != null) throw consentError!;
    return bundle = sampleLegacyBundle().withConsent(const HealthConsent());
  }

  @override
  Future<void> reset() async {
    resetCalls++;
    if (resetError != null) throw resetError!;
    bundle = samplePendingBundle();
  }
}
