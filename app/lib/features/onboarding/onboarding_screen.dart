import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../core/config/test_keys.dart';
import '../../data/repositories/profile_repository.dart';
import '../../domain/models/goals.dart';
import '../../domain/models/user_profile.dart';
import '../../theme.dart';
import '../../widgets/themed_artwork.dart';
import '../../widgets/common.dart';
import '../account/account_actions.dart';
import '../consent/health_consent.dart';
import '../settings/settings_provider.dart';
import 'onboarding_provider.dart';
import 'profile_provider.dart';

const _pregnancyFlag = 'pregnancy_breastfeeding';
const _eatingDisorderFlag = 'eating_disorder_history';

/// The question was skipped. The server plans as if a deficit might be unsafe.
const _undisclosedFlag = 'not_disclosed';
const _minAge = 18;

/// The first-run (and "Update plan") wizard: one question per page, a resumable
/// draft, and a server-calculated reveal. The gate routes users here; the
/// reveal is the only place that commits, so closing mid-flow keeps them gated.
class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key, this.from, this.edit = false});

  /// Local path to return to after completion. Null means /today (or /settings
  /// in edit mode).
  final String? from;

  /// Prefilled update flow (`/onboarding?edit=1`): starts at Goal and saves
  /// with PUT instead of completing onboarding.
  final bool edit;

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  ProfileDraft _draft = const ProfileDraft();
  List<OnboardingStep> _steps = onboardingSteps(const ProfileDraft());
  int _index = 0;
  bool _loading = true;
  bool _editInitialized = false;
  bool _hasExistingProfile = false;
  bool _touched = false;
  bool _saving = false;
  String? _error;

  /// Direction of the last step change, so the slide transition matches it.
  bool _forward = true;

  /// Bumped when a stepper or slider writes a value programmatically, so the
  /// numeric field adopts it even while focused (typing itself never bumps it).
  int _revision = 0;

  bool _previewLoading = false;
  ProfileBundle? _preview;
  String? _previewError;

  // Kept as raw text so the imperial ft/in pair does not fight the user's
  // typing when the parent rebuilds.
  String _feetText = '';
  String _inchesText = '';

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    if (widget.edit) {
      final bundle = ref.read(profileBundleProvider);
      if (bundle != null && (bundle.isCompleted || bundle.isLegacy)) {
        await _applyEditBundle(bundle);
        return;
      }
      // A deep link to edit mode before the bundle is loaded falls through to
      // the listener below; it prefills once the completed bundle arrives.
    }
    final token = ref.read(authStateProvider).token;
    final saved = await ref.read(onboardingDraftStoreProvider).load(token);
    if (!mounted || _editInitialized) return;
    final units = ref.read(preferencesProvider).units;
    final draft = saved ?? ProfileDraft(units: units);
    final steps = onboardingSteps(draft);
    // Resume at the first unanswered question; a saved draft has already
    // passed Welcome (the units choice).
    final index = saved == null ? 0 : _resumeIndex(draft, steps);
    setState(() {
      _draft = draft;
      _steps = steps;
      _index = index;
      _loading = false;
      _syncHeightTexts();
    });
    if (steps[index] == OnboardingStep.reveal) _loadPreviewIfAllowed();
  }

  /// Nothing about the user's body leaves the device before the server has said
  /// that their consent is on file (or that it does not record one).
  bool get _mayUseHealthData {
    final bundle = ref.read(profileBundleProvider);
    return bundle != null && !bundle.needsConsent;
  }

  void _loadPreviewIfAllowed() {
    if (_mayUseHealthData && _preview == null) _loadPreview();
  }

  Future<void> _applyEditBundle(ProfileBundle bundle) async {
    if (!mounted || _editInitialized) return;
    // Set this before the await so the listener cannot start a second load.
    _editInitialized = true;
    final units = ref.read(preferencesProvider).units;
    var draft = draftFromBundle(bundle, units: units);
    // A grandfathered account has completion metadata but no profile row. Reuse
    // a resumable draft if there is one; otherwise the blank draft is filled by
    // the wizard (still starting at Goal, and still saving with PUT).
    if (bundle.profile == null) {
      final token = ref.read(authStateProvider).token;
      final saved = await ref.read(onboardingDraftStoreProvider).load(token);
      if (saved != null) draft = saved;
    }
    if (!mounted) return;
    final steps = onboardingSteps(draft);
    final goalIndex = steps.indexOf(OnboardingStep.goal);
    setState(() {
      _draft = draft;
      _steps = steps;
      _index = goalIndex < 0 ? 0 : goalIndex;
      _hasExistingProfile = bundle.isCompleted || bundle.isLegacy;
      _touched = false;
      _loading = false;
      _syncHeightTexts();
    });
  }

  /// The first question a saved draft has not answered. Welcome is already
  /// behind a saved draft, and diet style has a valid default.
  int _resumeIndex(ProfileDraft draft, List<OnboardingStep> steps) {
    for (var i = 0; i < steps.length; i++) {
      switch (steps[i]) {
        case OnboardingStep.welcome:
          continue;
        case OnboardingStep.goal:
          if (draft.goalType == null) return i;
        case OnboardingStep.sex:
          if (draft.sex == null) return i;
        case OnboardingStep.age:
          if (draft.age == null || draft.age! < _minAge || draft.age! > 100) {
            return i;
          }
        case OnboardingStep.safety:
          if (!draft.safetyAnswered) return i;
        case OnboardingStep.height:
          final height = draft.heightCm;
          if (height == null || height < 120 || height > 230) return i;
        case OnboardingStep.weight:
          final weight = draft.weightKg;
          if (weight == null || weight < 30 || weight > 300) return i;
        case OnboardingStep.goalWeight:
          if (draft.needsGoalWeight &&
              (draft.goalWeightKg == null ||
                  _goalWeightErrorFor(draft) != null)) {
            return i;
          }
        case OnboardingStep.pace:
          if (draft.needsGoalWeight && draft.goalRateKgPerWeek == null) {
            return i;
          }
        case OnboardingStep.activity:
          if (draft.activityLevel == null) return i;
        case OnboardingStep.dietStyle:
          continue;
        case OnboardingStep.reveal:
          return i;
      }
    }
    return steps.length - 1;
  }

  void _syncHeightTexts() {
    final cm = _draft.heightCm;
    if (cm == null || cm <= 0) {
      _feetText = '';
      _inchesText = '';
      return;
    }
    final value = cmToFeetInches(cm);
    _feetText = '${value.feet}';
    _inchesText = _numberText(value.inches);
  }

  String get _token => ref.read(authStateProvider).token ?? '';

  void _persistDraft() {
    unawaited(_persistDraftBestEffort());
  }

  Future<void> _persistDraftBestEffort() async {
    try {
      await ref.read(onboardingDraftStoreProvider).save(_token, _draft);
    } catch (_) {
      // A device-store failure must not break the wizard.
    }
  }

  void _updateDraft(ProfileDraft next) {
    setState(() {
      _touched = true;
      _draft = next;
      _steps = onboardingSteps(next);
      if (_index >= _steps.length) _index = _steps.length - 1;
    });
    _persistDraft();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(profileBundleProvider, (_, next) {
      if (widget.edit &&
          !_editInitialized &&
          !_touched &&
          next != null &&
          (next.isCompleted || next.isLegacy)) {
        unawaited(_applyEditBundle(next));
      }
      // A resumed draft waited on the reveal for the consent.
      if (!_loading && _steps[_index] == OnboardingStep.reveal) {
        _loadPreviewIfAllowed();
      }
    });
    final bundle = ref.watch(profileBundleProvider);
    final loadError = ref.watch(profileProvider.select((s) => s.error));

    if (_loading) {
      return Scaffold(
        key: TestKeys.onboardingScreen,
        body: const Center(
          child: CircularProgressIndicator(key: TestKeys.loading),
        ),
      );
    }

    if (bundle == null || bundle.needsConsent) {
      return _beforeQuestions(bundle, loadError);
    }

    final step = _steps[_index];
    final isReveal = step == OnboardingStep.reveal;
    final canContinue = _canContinue(step);
    // Welcome is not a question, so it does not get a "Step n of m" label.
    // The count excludes it and includes the reveal, e.g. age is "3 of 11".
    final totalSteps = _steps.length - 1;
    final progress = totalSteps <= 0 ? 0.0 : _index / totalSteps;
    final width = MediaQuery.sizeOf(context).width;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    final wide = width >= 860;
    final heroHeight = keyboardOpen ? 120.0 : _heroHeightFor(width);

    return Scaffold(
      key: TestKeys.onboardingScreen,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1080),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _topBar(totalSteps: totalSteps, progress: progress),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      // The hero is the only flexible vertical cost besides the
                      // CTA, so it gives way first on short/landscape viewports.
                      final available = constraints.maxHeight;
                      final double heroH;
                      if (wide) {
                        // A row has no vertical contention; only the viewport
                        // (or a keyboard) can cap the hero.
                        heroH = keyboardOpen
                            ? math.min(120.0, available)
                            : math.min(heroHeight, available);
                      } else if (available < 240) {
                        // Too short for a hero and the CTA: drop the artwork
                        // rather than overflow the button off-screen.
                        heroH = 0;
                      } else if (keyboardOpen) {
                        heroH = math.min(120.0, available);
                      } else {
                        heroH = math.min(heroHeight, available * 0.40);
                      }
                      final celebrate =
                          isReveal && !_previewLoading && _preview != null;
                      final hero = heroH > 0
                          ? _hero(step, height: heroH, celebrate: celebrate)
                          : null;
                      final content = _contentColumn(
                        step: step,
                        isReveal: isReveal,
                        canContinue: canContinue,
                        reduceMotion: reduceMotion,
                      );
                      if (wide) {
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              flex: 4,
                              child: Center(
                                child: hero ?? const SizedBox.shrink(),
                              ),
                            ),
                            Expanded(flex: 6, child: content),
                          ],
                        );
                      }
                      return Column(
                        children: [
                          ?hero,
                          Expanded(child: content),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The consent question, or the wait for the server to say whether it is
  /// needed. No health question is shown until then.
  Widget _beforeQuestions(ProfileBundle? bundle, String? loadError) {
    final palette = AppPalette.of(context);
    return Scaffold(
      key: TestKeys.onboardingScreen,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
                  child: Row(
                    children: [
                      if (widget.edit)
                        IconButton(
                          key: TestKeys.onboardingBack,
                          color: palette.ink,
                          tooltip: 'Close',
                          onPressed: _closeEdit,
                          icon: const Icon(Icons.close),
                        ),
                      const Spacer(),
                      if (!widget.edit) const AccountMenuButton(),
                    ],
                  ),
                ),
                Expanded(
                  child: bundle != null
                      ? HealthConsentView(
                          declineLabel: widget.edit
                              ? 'Not now'
                              : 'Continue without a plan',
                          onDecline: widget.edit
                              ? () async => _closeEdit()
                              : _skipSetup,
                        )
                      : Center(
                          child: loadError == null
                              ? const CircularProgressIndicator(
                                  key: TestKeys.loading,
                                )
                              : Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(loadError),
                                    const SizedBox(height: 12),
                                    FilledButton(
                                      onPressed: () => ref
                                          .read(profileProvider.notifier)
                                          .retry(),
                                      child: const Text('Retry'),
                                    ),
                                  ],
                                ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _skipSetup() async {
    final error = await ref.read(profileProvider.notifier).skipSetup();
    if (!mounted) return;
    if (error == null) {
      context.go(_returnTarget);
    } else {
      showAppSnackBar(context, error, isError: true);
    }
  }

  double _heroHeightFor(double width) {
    if (width >= 860) return 320;
    if (width >= 600) return 280;
    return 220;
  }

  Widget _topBar({required int totalSteps, required double progress}) {
    final palette = AppPalette.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final showBack = _index > 0 || widget.edit;
    final counter = _index == 0 ? 'Welcome' : 'Step $_index of $totalSteps';
    return Padding(
      padding: EdgeInsets.fromLTRB(12, 4, widget.edit ? 20 : 8, 4),
      child: Row(
        children: [
          if (showBack)
            IconButton(
              key: TestKeys.onboardingBack,
              color: palette.ink,
              tooltip: widget.edit ? 'Close' : 'Back',
              onPressed: _saving ? null : _goBack,
              icon: Icon(widget.edit ? Icons.close : Icons.arrow_back),
            )
          else
            const SizedBox(width: 48),
          const Spacer(),
          Semantics(
            liveRegion: true,
            label: counter,
            excludeSemantics: true,
            child: Text(
              counter,
              key: TestKeys.onboardingProgress,
              style: AppText.ui(
                size: 12,
                weight: FontWeight.w600,
                color: palette.inkMuted,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Semantics(
            label: 'Setup progress',
            value: '${(progress * 100).round()}%',
            child: ExcludeSemantics(
              child: SizedBox(
                width: 96,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween<double>(begin: 0, end: progress),
                    duration: reduceMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 250),
                    curve: Curves.easeOutCubic,
                    builder: (_, value, _) => LinearProgressIndicator(
                      key: TestKeys.onboardingProgressBar,
                      value: value,
                      minHeight: 6,
                    ),
                  ),
                ),
              ),
            ),
          ),
          // First-run setup hides Settings; editing the plan later does not.
          if (!widget.edit) AccountMenuButton(enabled: !_saving),
        ],
      ),
    );
  }

  Widget _contentColumn({
    required OnboardingStep step,
    required bool isReveal,
    required bool canContinue,
    required bool reduceMotion,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Expanded(
          child: AnimatedSwitcher(
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 280),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, animation) {
              // A short 24 px slide plus a fade. AnimatedSwitcher runs the
              // outgoing child's animation in reverse, so the outgoing child
              // must start on the *opposite* side; otherwise both pages slide
              // the same way and the transition reads as a jump.
              final width = MediaQuery.sizeOf(context).width;
              final slide = 24 / (width <= 0 ? 1 : width);
              final incoming = child.key == ValueKey<OnboardingStep>(step);
              final dx = incoming
                  ? (_forward ? slide : -slide)
                  : (_forward ? -slide : slide);
              final offset = Tween<Offset>(
                begin: Offset(dx, 0),
                end: Offset.zero,
              ).animate(animation);
              return FadeTransition(
                opacity: animation,
                child: SlideTransition(position: offset, child: child),
              );
            },
            child: KeyedSubtree(
              key: ValueKey<OnboardingStep>(step),
              child: _buildStep(step),
            ),
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Text(
              _error!,
              key: TestKeys.onboardingError,
              style: AppText.ui(size: 13, color: scheme.error),
            ),
          ),
        _bottomBar(isReveal: isReveal, canContinue: canContinue),
      ],
    );
  }

  Widget _bottomBar({required bool isReveal, required bool canContinue}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
      child: SizedBox(
        width: double.infinity,
        child: FilledButton(
          key: isReveal
              ? TestKeys.onboardingStartTracking
              : TestKeys.onboardingNext,
          onPressed: canContinue && !_saving ? _goNext : null,
          child: _saving
              ? const SizedBox(
                  height: 20,
                  width: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(
                  isReveal
                      ? (widget.edit && _hasExistingProfile
                            ? 'Save plan'
                            : 'Start tracking')
                      : 'Continue',
                ),
        ),
      ),
    );
  }

  Widget _hero(
    OnboardingStep step, {
    required double height,
    required bool celebrate,
  }) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final assetPath = _heroAssetFor(step);
    final palette = AppPalette.of(context);
    return RepaintBoundary(
      key: TestKeys.onboardingHero,
      child: AnimatedContainer(
        duration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        height: height,
        width: double.infinity,
        child: _OnboardingHero(
          assetPath: assetPath,
          secondarySoft: _heroSecondarySoft(step, palette),
          celebrate: celebrate,
        ),
      ),
    );
  }

  String _heroAssetFor(OnboardingStep step) {
    final theme = Theme.of(context).brightness == Brightness.dark
        ? 'dark'
        : 'light';
    return 'assets/illustrations/onboarding/$theme/'
        '${onboardingIllustrationName(step)}.svg';
  }

  /// Cycles the hero's second soft shape through the non-green washes so the
  /// palette's coral/blue/purple fills are part of the art, not dead tokens.
  Color _heroSecondarySoft(OnboardingStep step, AppPalette palette) =>
      switch (step.index % 4) {
        0 => palette.amberSoft,
        1 => palette.coralSoft,
        2 => palette.blueSoft,
        _ => palette.purpleSoft,
      };

  bool _canContinue(OnboardingStep step) {
    switch (step) {
      case OnboardingStep.welcome:
        return true;
      case OnboardingStep.goal:
        return _goalSelectionValid;
      case OnboardingStep.sex:
        return _draft.sex != null;
      case OnboardingStep.age:
        return _validAge;
      case OnboardingStep.safety:
        return _draft.safetyAnswered;
      case OnboardingStep.height:
        return _validHeight;
      case OnboardingStep.weight:
        return _validWeight;
      case OnboardingStep.goalWeight:
        return _draft.goalWeightKg != null && _goalWeightError == null;
      case OnboardingStep.pace:
        return _draft.goalRateKgPerWeek != null;
      case OnboardingStep.activity:
        return _draft.activityLevel != null;
      case OnboardingStep.dietStyle:
        return true;
      case OnboardingStep.reveal:
        return !_previewLoading && _previewError == null && _preview != null;
    }
  }

  bool get _validAge =>
      _draft.age != null && _draft.age! >= _minAge && _draft.age! <= 100;

  bool get _validHeight =>
      _draft.heightCm != null &&
      _draft.heightCm! >= 120 &&
      _draft.heightCm! <= 230;

  bool get _validWeight =>
      _draft.weightKg != null &&
      _draft.weightKg! >= 30 &&
      _draft.weightKg! <= 300;

  /// The current BMI when both body inputs are known; null otherwise.
  double? get _currentBmi => _currentBmiFor(_draft);

  double? _currentBmiFor(ProfileDraft draft) {
    final height = draft.heightCm;
    final weight = draft.weightKg;
    if (height == null || weight == null || height <= 0) return null;
    final metres = height / 100;
    return weight / (metres * metres);
  }

  /// A lose intent is unsafe underweight; the server rejects it before preview.
  bool get _loseBlockedByBmi {
    final bmi = _currentBmi;
    return _draft.goalType == 'lose' && bmi != null && bmi < 18.5;
  }

  bool get _goalSelectionValid => _draft.goalType != null && !_loseBlockedByBmi;

  String? get _ageError {
    final age = _draft.age;
    if (age == null || (age >= _minAge && age <= 100)) return null;
    // While the first digit is being typed there is nothing to complain about.
    if (age > 0 && age < 10) return null;
    if (age < _minAge) return 'Diet Tracker is for people aged 18 or older';
    return 'Enter an age between 18 and 100';
  }

  String? get _heightError {
    final cm = _draft.heightCm;
    if (cm == null || (cm >= 120 && cm <= 230)) return null;
    return 'Enter a height between 120 and 230 cm';
  }

  String? get _weightError {
    final kg = _draft.weightKg;
    if (kg == null || (kg >= 30 && kg <= 300)) return null;
    return 'Enter a weight between 30 and 300 kg';
  }

  String? get _goalWeightError => _goalWeightErrorFor(_draft);

  String? _goalWeightErrorFor(ProfileDraft draft) {
    final goal = draft.goalWeightKg;
    final height = draft.heightCm;
    final current = draft.weightKg;
    if (goal == null || height == null) return null;
    if (goal < 30 || goal > 300) {
      return 'Choose a goal weight between 30 and 300 kg';
    }
    if (draft.goalType == 'lose') {
      final currentBmi = current == null ? null : _currentBmiFor(draft);
      if (currentBmi != null && currentBmi < 18.5) {
        return 'A lose goal is not available below a BMI of 18.5. '
            'Choose maintain or gain.';
      }
    }
    final bmi = goal / ((height / 100) * (height / 100));
    if (bmi < 18.5) return 'Choose a goal weight at or above a BMI of 18.5';
    if (draft.goalType == 'lose' && current != null && goal >= current) {
      return 'A lose goal needs a weight below your current weight';
    }
    if (draft.goalType == 'gain' && current != null && goal <= current) {
      return 'A gain goal needs a weight above your current weight';
    }
    return null;
  }

  Future<void> _goNext() async {
    final step = _steps[_index];
    if (!_canContinue(step)) return;
    _touched = true;
    if (step == OnboardingStep.reveal) {
      await _start();
      return;
    }
    String? unitsError;
    if (step == OnboardingStep.welcome) {
      unitsError = await _saveUnits();
    }
    final steps = onboardingSteps(_draft);
    var current = steps.indexOf(step);
    if (current < 0) current = _index;
    var next = current + 1;
    if (next >= steps.length) next = steps.length - 1;
    // Seed the branch defaults when the branch step is first shown.
    if (steps[next] == OnboardingStep.goalWeight &&
        _draft.goalWeightKg == null) {
      _draft = _draft.copyWith(goalWeightKg: _defaultGoalWeight());
    }
    if (steps[next] == OnboardingStep.pace &&
        _draft.goalRateKgPerWeek == null) {
      _draft = _draft.copyWith(
        goalRateKgPerWeek: _draft.goalType == 'gain' ? 0.25 : 0.5,
      );
    }
    setState(() {
      _steps = steps;
      _index = next;
      _forward = true;
      _error = unitsError;
    });
    _persistDraft();
    if (steps[next] == OnboardingStep.reveal) {
      _loadPreview();
    }
  }

  void _goBack() {
    if (widget.edit && _index <= 0) {
      _closeEdit();
      return;
    }
    final currentStep = _steps[_index];
    // Edit mode starts at Goal and has no Welcome to go back to; Close there
    // returns to wherever the edit flow was opened from (or Settings if this
    // is the top route, e.g. a legacy account opened directly).
    if (widget.edit && currentStep == OnboardingStep.goal) {
      _closeEdit();
      return;
    }
    final steps = onboardingSteps(_draft);
    var current = steps.indexOf(currentStep);
    if (current < 0) current = _index;
    final previous = current <= 0 ? 0 : current - 1;
    setState(() {
      _steps = steps;
      _index = previous;
      _forward = false;
      _error = null;
    });
  }

  /// Leave the edit flow from its first step. A legacy account with no profile
  /// row still gets a working Close: fall back to Settings when there is no
  /// route to pop.
  void _closeEdit() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/settings');
    }
  }

  Future<String?> _saveUnits() async {
    final saved = await ref
        .read(settingsProvider.notifier)
        .save(preferences: {'units': _draft.units});
    if (!mounted || saved) return null;
    return ref.read(settingsProvider).error ?? 'Could not save your units';
  }

  ProfileDraft get _previewDraft => _draft.isSafetyOverride
      ? _draft.copyWith(clearCustomTargets: true)
      : _draft;

  Future<void> _loadPreview() async {
    if (_previewLoading) return;
    setState(() {
      _previewLoading = true;
      _previewError = null;
    });
    try {
      final bundle = await ref
          .read(profileRepositoryProvider)
          .preview(_previewDraft);
      if (!mounted) return;
      setState(() {
        _preview = bundle;
        _previewLoading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _previewError = e.message;
        _previewLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _previewError = 'Could not calculate your plan';
        _previewLoading = false;
      });
    }
  }

  Future<void> _start() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final notifier = ref.read(profileProvider.notifier);
    final useUpdate = widget.edit && _hasExistingProfile;
    final ok = useUpdate
        ? await notifier.update(_draft)
        : await notifier.complete(_draft);
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      context.go(_returnTarget);
    } else {
      setState(
        () => _error =
            ref.read(profileProvider).error ?? 'Could not save your plan',
      );
    }
  }

  String get _returnTarget {
    final from = widget.from;
    if (from != null && from.isNotEmpty) return from;
    return widget.edit && _hasExistingProfile ? '/settings' : '/today';
  }

  Future<void> _adjustTargets() async {
    final current =
        _preview?.plan?.goals.toGoals() ??
        _draft.customTargets ??
        const Goals();
    final result = await showDialog<Goals>(
      context: context,
      builder: (_) => _AdjustTargetsDialog(initial: current),
    );
    if (result == null || !mounted) return;
    _updateDraft(_draft.copyWith(customTargets: result));
    await _loadPreview();
  }

  double _defaultGoalWeight() {
    final current = _draft.weightKg ?? 70;
    final range = healthyWeightRange(_draft.heightCm);
    final min = range?.min ?? 30;
    final max = range?.max ?? 300;
    if (_draft.goalType == 'gain') {
      var candidate = current + 5;
      if (candidate <= current) candidate = current + 1;
      if (candidate > max) candidate = max;
      if (candidate <= current) candidate = current + 1;
      return candidate.clamp(30, 300);
    }
    var candidate = current - 5;
    if (candidate < min) candidate = min;
    if (candidate >= current) {
      candidate = min < current ? min : current - 1;
    }
    return candidate.clamp(30, 300);
  }

  // ---------------------------------------------------------------------------
  // Step rendering
  // ---------------------------------------------------------------------------

  Widget _buildStep(OnboardingStep step) {
    switch (step) {
      case OnboardingStep.welcome:
        return _welcomeStep();
      case OnboardingStep.goal:
        return _goalStep();
      case OnboardingStep.sex:
        return _sexStep();
      case OnboardingStep.age:
        return _ageStep();
      case OnboardingStep.safety:
        return _safetyStep();
      case OnboardingStep.height:
        return _heightStep();
      case OnboardingStep.weight:
        return _weightStep();
      case OnboardingStep.goalWeight:
        return _goalWeightStep();
      case OnboardingStep.pace:
        return _paceStep();
      case OnboardingStep.activity:
        return _activityStep();
      case OnboardingStep.dietStyle:
        return _dietStyleStep();
      case OnboardingStep.reveal:
        return _revealStep();
    }
  }

  Widget _page({
    required String title,
    String? subtitle,
    required List<Widget> children,
  }) {
    final wide = MediaQuery.sizeOf(context).width >= 860;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      children: [
        Text(title, style: AppText.display(size: wide ? 32 : 28)),
        if (subtitle != null) ...[
          const SizedBox(height: 8),
          Text(
            subtitle,
            style: AppText.ui(
              size: 14,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 20),
        ...children,
      ],
    );
  }

  Widget _welcomeStep() {
    return _page(
      title: 'Welcome',
      subtitle: 'About 2 minutes. Every answer can be changed later.',
      children: [
        Text('Units', style: AppText.ui(size: 13, weight: FontWeight.w700)),
        const SizedBox(height: 8),
        _ChoiceCard(
          key: TestKeys.onboardingUnitsMetric,
          title: 'Metric',
          subtitle: 'kg and cm',
          selected: _draft.units == 'metric',
          onTap: () => _updateDraft(_draft.copyWith(units: 'metric')),
        ),
        const SizedBox(height: 8),
        _ChoiceCard(
          key: TestKeys.onboardingUnitsImperial,
          title: 'Imperial',
          subtitle: 'lb and ft/in',
          selected: _draft.units == 'imperial',
          onTap: () {
            _updateDraft(_draft.copyWith(units: 'imperial'));
            _syncHeightTexts();
          },
        ),
      ],
    );
  }

  Widget _goalStep() {
    return _page(
      title: 'What is your goal?',
      subtitle: "We'll build your calories and macros around this.",
      children: [
        _ChoiceCard(
          key: TestKeys.onboardingGoalLose,
          title: 'Lose weight',
          subtitle: 'A steady, safe calorie deficit',
          selected: _draft.goalType == 'lose',
          onTap: () => _setGoal('lose'),
        ),
        const SizedBox(height: 8),
        _ChoiceCard(
          key: TestKeys.onboardingGoalMaintain,
          title: 'Stay the same',
          subtitle: 'Maintain your current weight',
          selected: _draft.goalType == 'maintain',
          onTap: () => _setGoal('maintain'),
        ),
        const SizedBox(height: 8),
        _ChoiceCard(
          key: TestKeys.onboardingGoalGain,
          title: 'Gain weight or muscle',
          subtitle: 'A small calorie surplus',
          selected: _draft.goalType == 'gain',
          onTap: () => _setGoal('gain'),
        ),
        if (_loseBlockedByBmi) ...[
          const SizedBox(height: 12),
          _infoNote(
            'A lose goal is not available below a BMI of 18.5. '
            'Choose maintain or gain.',
          ),
        ],
      ],
    );
  }

  void _setGoal(String goal) {
    if (goal == 'lose') {
      final bmi = _currentBmi;
      if (bmi != null && bmi < 18.5) {
        setState(
          () => _error =
              'A lose goal is not available below a BMI of 18.5. '
              'Choose maintain or gain.',
        );
        return;
      }
    }
    var next = _draft.copyWith(goalType: goal);
    if (goal == 'maintain') {
      next = next.copyWith(
        clearGoalWeight: true,
        clearGoalRate: true,
        clearCustomTargets: true,
      );
    }
    _updateDraft(next);
  }

  Widget _sexStep() {
    return _page(
      title: 'Sex',
      subtitle:
          'Calorie needs differ by about 160 kcal. Used only for the estimate.',
      children: [
        _ChoiceCard(
          key: TestKeys.onboardingSexFemale,
          title: 'Female',
          selected: _draft.sex == 'female',
          onTap: () => _setSex('female'),
        ),
        const SizedBox(height: 8),
        _ChoiceCard(
          key: TestKeys.onboardingSexMale,
          title: 'Male',
          selected: _draft.sex == 'male',
          onTap: () => _setSex('male'),
        ),
      ],
    );
  }

  void _setSex(String sex) {
    final hadFlags = _draft.safetyFlags.isNotEmpty;
    var flags = _draft.safetyFlags;
    if (sex != 'female') {
      flags = flags
          .where((flag) => flag != _pregnancyFlag)
          .toList(growable: false);
    }
    // Removing the only flag (pregnancy) leaves no explicit safety answer;
    // the safety step must ask again instead of silently meaning "none".
    final clearedLastFlag = hadFlags && flags.isEmpty;
    _updateDraft(
      _draft.copyWith(
        sex: sex,
        safetyFlags: flags,
        safetyAnswered: clearedLastFlag ? false : _draft.safetyAnswered,
      ),
    );
  }

  Widget _ageStep() {
    return _page(
      title: 'How old are you?',
      subtitle: 'Calorie needs drop slowly with age.',
      children: [
        _NumberField(
          fieldKey: TestKeys.onboardingAge,
          initialText: _draft.age == null ? '' : '${_draft.age}',
          label: 'Age',
          decimal: false,
          errorText: _ageError,
          onChanged: (text) {
            final age = parseWholeNumber(text);
            _updateDraft(
              age == null
                  ? _draft.copyWith(clearAge: true)
                  : _draft.copyWith(age: age),
            );
          },
        ),
      ],
    );
  }

  Widget _safetyStep() {
    final isFemale = _draft.sex == 'female';
    final flags = _draft.safetyFlags;
    final none = _draft.safetyAnswered && flags.isEmpty;
    return _page(
      title: 'Before we build your plan',
      subtitle: 'Is any of this true for you?',
      children: [
        if (isFemale)
          _safetyTile(
            key: TestKeys.onboardingSafetyPregnancy,
            title: 'Pregnant or breastfeeding',
            value: flags.contains(_pregnancyFlag),
            onChanged: (value) => _toggleSafety(_pregnancyFlag, value),
          ),
        _safetyTile(
          key: TestKeys.onboardingSafetyEatingDisorder,
          title: 'History of an eating disorder',
          value: flags.contains(_eatingDisorderFlag),
          onChanged: (value) => _toggleSafety(_eatingDisorderFlag, value),
        ),
        // A server without the consent does not know this answer either.
        if (ref.watch(profileBundleProvider)?.healthConsent != null)
          _safetyTile(
            key: TestKeys.onboardingSafetyUndisclosed,
            title: 'Prefer not to say',
            value: flags.contains(_undisclosedFlag),
            onChanged: (value) => _toggleSafety(_undisclosedFlag, value),
          ),
        _safetyTile(
          key: TestKeys.onboardingSafetyNone,
          title: 'None of these',
          value: none,
          onChanged: (value) {
            if (value) _selectNoSafetyFlags();
          },
        ),
        const SizedBox(height: 12),
        Text(
          'This only changes whether we suggest a calorie deficit. It never '
          'blocks meal tracking. It stays in your own account — it is not shown '
          'in admin screens, logs, or analytics.',
          style: AppText.ui(
            size: 12,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        if (_draft.isSafetyOverride) ...[
          const SizedBox(height: 12),
          _infoNote(
            flags.contains(_undisclosedFlag)
                ? 'Without this answer we cannot tell whether a calorie '
                      'deficit is safe for you, so we will set a maintenance '
                      'plan. You can answer later.'
                : 'We will set a maintenance plan instead of a deficit.',
            key: TestKeys.onboardingSafetyOverrideNote,
          ),
        ],
      ],
    );
  }

  Widget _safetyTile({
    required Key key,
    required String title,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return CheckboxListTile(
      key: key,
      value: value,
      onChanged: (next) => onChanged(next ?? false),
      title: Text(title),
      controlAffinity: ListTileControlAffinity.leading,
      contentPadding: EdgeInsets.zero,
    );
  }

  void _toggleSafety(String flag, bool selected) {
    final flags = [..._draft.safetyFlags];
    if (selected) {
      // "Prefer not to say" and an actual answer exclude each other.
      flags.removeWhere(
        (f) => (f == _undisclosedFlag) != (flag == _undisclosedFlag),
      );
      if (!flags.contains(flag)) flags.add(flag);
    } else {
      flags.remove(flag);
    }
    _updateDraft(
      _draft.copyWith(
        safetyFlags: flags,
        safetyAnswered: selected || flags.isNotEmpty,
      ),
    );
  }

  void _selectNoSafetyFlags() {
    _updateDraft(_draft.copyWith(safetyFlags: const [], safetyAnswered: true));
  }

  Widget _heightStep() {
    final imperial = _draft.units == 'imperial';
    return _page(
      title: 'Height',
      subtitle: 'Used to estimate your resting energy needs.',
      children: [
        if (imperial) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _NumberField(
                  fieldKey: TestKeys.onboardingHeightFeet,
                  initialText: _feetText,
                  label: 'Feet',
                  decimal: false,
                  onChanged: (text) {
                    _feetText = text;
                    _updateImperialHeight();
                  },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _NumberField(
                  fieldKey: TestKeys.onboardingHeightInches,
                  initialText: _inchesText,
                  label: 'Inches',
                  onChanged: (text) {
                    _inchesText = text;
                    _updateImperialHeight();
                  },
                ),
              ),
            ],
          ),
          if (_heightError != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _heightError!,
                style: AppText.ui(
                  size: 12,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
        ] else
          _NumberField(
            fieldKey: TestKeys.onboardingHeight,
            initialText: _numberText(_draft.heightCm),
            label: 'Height (cm)',
            suffixText: 'cm',
            errorText: _heightError,
            onChanged: (text) {
              final cm = parseDecimal(text);
              _updateDraft(
                cm == null
                    ? _draft.copyWith(clearHeight: true)
                    : _draft.copyWith(heightCm: cm),
              );
            },
          ),
      ],
    );
  }

  void _updateImperialHeight() {
    final feet = parseWholeNumber(_feetText);
    final inches = parseDecimal(_inchesText);
    if (feet == null && inches == null) {
      _updateDraft(_draft.copyWith(clearHeight: true));
      return;
    }
    final cm = feetInchesToCm(feet ?? 0, inches ?? 0);
    _updateDraft(_draft.copyWith(heightCm: cm));
  }

  Widget _weightStep() {
    final imperial = _draft.units == 'imperial';
    final value = imperial
        ? (_draft.weightKg == null ? null : kgToLb(_draft.weightKg!))
        : _draft.weightKg;
    final min = imperial ? kgToLb(35) : 35.0;
    final max = imperial ? kgToLb(200) : 200.0;
    final step = imperial ? kgToLb(0.5) : 0.5;
    final unit = imperial ? 'lb' : 'kg';
    final hasValue = value != null;
    final showSlider = value != null && value >= min && value <= max;
    return _page(
      title: 'Current weight',
      subtitle: 'A rough number is fine — you can update it later.',
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _StepperButton(
              key: TestKeys.onboardingWeightDecrease,
              icon: Icons.remove,
              tooltip: 'Decrease weight',
              onPressed: hasValue ? () => _nudgeWeight(-0.5) : null,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _NumberField(
                fieldKey: TestKeys.onboardingWeight,
                initialText: _numberText(value),
                revision: _revision,
                label: imperial ? 'Weight (lb)' : 'Weight (kg)',
                suffixText: unit,
                errorText: _weightError,
                onChanged: (text) {
                  final parsed = parseDecimal(text);
                  final kg = parsed == null
                      ? null
                      : (imperial ? lbToKg(parsed) : parsed);
                  _updateDraft(
                    kg == null
                        ? _draft.copyWith(clearWeight: true)
                        : _draft.copyWith(weightKg: kg),
                  );
                },
              ),
            ),
            const SizedBox(width: 8),
            _StepperButton(
              key: TestKeys.onboardingWeightIncrease,
              icon: Icons.add,
              tooltip: 'Increase weight',
              onPressed: hasValue ? () => _nudgeWeight(0.5) : null,
            ),
          ],
        ),
        if (hasValue) ...[
          const SizedBox(height: 20),
          _BigValue(value: value, unit: unit),
          if (showSlider) ...[
            const SizedBox(height: 4),
            _MeasurementSlider(
              key: TestKeys.onboardingWeightSlider,
              value: value,
              min: min,
              max: max,
              step: step,
              label: unit,
              semanticsLabel: 'Current weight',
              onChanged: (next) {
                _revision++;
                _updateDraft(
                  _draft.copyWith(weightKg: imperial ? lbToKg(next) : next),
                );
              },
            ),
          ] else
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Slider covers ${_numberText(min)}–${_numberText(max)} $unit.',
                textAlign: TextAlign.center,
                style: AppText.ui(
                  size: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ],
    );
  }

  void _nudgeWeight(double delta) {
    final current = _draft.weightKg;
    if (current == null) return;
    // Step from the current value and only clamp to what the validator accepts
    // (30–300); the slider's narrower 35–200 band must not rewrite the number.
    final next = (current + delta).clamp(30.0, 300.0);
    _revision++;
    _updateDraft(_draft.copyWith(weightKg: next));
  }

  Widget _goalWeightStep() {
    final imperial = _draft.units == 'imperial';
    final value = imperial
        ? (_draft.goalWeightKg == null ? null : kgToLb(_draft.goalWeightKg!))
        : _draft.goalWeightKg;
    final bounds = _goalWeightBounds(imperial: imperial);
    final range = healthyWeightRange(_draft.heightCm);
    final rangeText = range == null
        ? null
        : imperial
        ? '${kgToLb(range.min).round()}–${kgToLb(range.max).round()} lb'
        : '${range.min.round()}–${range.max.round()} kg';
    final step = imperial ? kgToLb(0.5) : 0.5;
    final unit = imperial ? 'lb' : 'kg';
    final hasValue = value != null;
    final showSlider =
        bounds != null &&
        value != null &&
        value >= bounds.min &&
        value <= bounds.max;
    return _page(
      title: 'Goal weight',
      subtitle: 'Healthy BMI range for your height is 18.5–24.9.',
      children: [
        if (rangeText != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'Healthy range: $rangeText',
              key: TestKeys.onboardingHealthyRange,
              style: AppText.ui(
                size: 13,
                weight: FontWeight.w600,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _StepperButton(
              key: TestKeys.onboardingGoalWeightDecrease,
              icon: Icons.remove,
              tooltip: 'Decrease goal weight',
              onPressed: hasValue ? () => _nudgeGoalWeight(-0.5) : null,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _NumberField(
                fieldKey: TestKeys.onboardingGoalWeight,
                initialText: _numberText(value),
                revision: _revision,
                label: imperial ? 'Goal weight (lb)' : 'Goal weight (kg)',
                suffixText: unit,
                errorText: _goalWeightError,
                onChanged: (text) {
                  final parsed = parseDecimal(text);
                  final kg = parsed == null
                      ? null
                      : (imperial ? lbToKg(parsed) : parsed);
                  _updateDraft(
                    kg == null
                        ? _draft.copyWith(clearGoalWeight: true)
                        : _draft.copyWith(goalWeightKg: kg),
                  );
                },
              ),
            ),
            const SizedBox(width: 8),
            _StepperButton(
              key: TestKeys.onboardingGoalWeightIncrease,
              icon: Icons.add,
              tooltip: 'Increase goal weight',
              onPressed: hasValue ? () => _nudgeGoalWeight(0.5) : null,
            ),
          ],
        ),
        if (hasValue) ...[
          const SizedBox(height: 20),
          _BigValue(value: value, unit: unit),
          if (showSlider) ...[
            const SizedBox(height: 4),
            _MeasurementSlider(
              key: TestKeys.onboardingGoalWeightSlider,
              value: value,
              min: bounds.min,
              max: bounds.max,
              step: step,
              label: unit,
              semanticsLabel: 'Goal weight',
              onChanged: (next) {
                _revision++;
                _updateDraft(
                  _draft.copyWith(goalWeightKg: imperial ? lbToKg(next) : next),
                );
              },
            ),
          ] else
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                bounds == null
                    ? 'No slider band is available for this goal.'
                    : 'Slider covers ${_numberText(bounds.min)}–'
                          '${_numberText(bounds.max)} $unit.',
                textAlign: TextAlign.center,
                style: AppText.ui(
                  size: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ],
    );
  }

  void _nudgeGoalWeight(double delta) {
    final current = _draft.goalWeightKg;
    if (current == null) return;
    final bounds = _goalWeightBounds(imperial: false);
    final next = bounds == null
        ? (current + delta).clamp(30.0, 300.0)
        : (current + delta).clamp(bounds.min, bounds.max);
    _revision++;
    _updateDraft(_draft.copyWith(goalWeightKg: next));
  }

  /// The allowed slider band for the goal weight in the displayed unit. A lose
  /// goal runs from the healthy minimum up to just below the current weight; a
  /// gain goal runs from just above the current weight up to the healthy
  /// maximum. Both endpoints are values the validator accepts and are clamped
  /// to the 30–300 kg the server allows. `null` means the band is empty (e.g.
  /// the current weight already sits on/beyond the relevant healthy bound), so
  /// the slider must be hidden rather than inverted.
  ({double min, double max})? _goalWeightBounds({required bool imperial}) {
    final healthy = healthyWeightRange(_draft.heightCm);
    final current = _draft.weightKg;
    double minKg;
    double maxKg;
    if (_draft.goalType == 'gain') {
      // Start just above the current weight, but never below the BMI 18.5
      // floor: the endpoint has to pass the same validator as the field.
      minKg = math.max(
        current == null ? 30 : current + 0.5,
        healthy?.min ?? 30,
      );
      maxKg = healthy?.max ?? 300;
    } else {
      minKg = healthy?.min ?? 30;
      maxKg = current == null ? 300 : current - 0.5;
    }
    minKg = minKg.clamp(30.0, 300.0);
    maxKg = maxKg.clamp(30.0, 300.0);
    if (minKg > maxKg) return null;
    return imperial
        ? (min: kgToLb(minKg), max: kgToLb(maxKg))
        : (min: minKg, max: maxKg);
  }

  Widget _paceStep() {
    final imperial = _draft.units == 'imperial';
    final presets = pacePresets(_draft.goalType);
    return _page(
      title: 'Pace',
      subtitle: 'A slower pace is easier to sustain.',
      children: [
        for (final rate in presets) ...[
          _ChoiceCard(
            key: _paceKey(rate),
            title: _paceLabel(rate, imperial),
            subtitle: _paceSubtitle(
              rate,
              projectedDateFor(_draft.copyWith(goalRateKgPerWeek: rate)),
            ),
            selected: _draft.goalRateKgPerWeek == rate,
            onTap: () => _updateDraft(_draft.copyWith(goalRateKgPerWeek: rate)),
          ),
          const SizedBox(height: 8),
        ],
        const SizedBox(height: 8),
        Text(
          'The exact calorie target comes from the server on the next screen.',
          style: AppText.ui(
            size: 12,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Key _paceKey(double rate) => switch (rate) {
    0.25 => TestKeys.onboardingPace025,
    0.5 => TestKeys.onboardingPace05,
    _ => TestKeys.onboardingPace075,
  };

  String _paceLabel(double rate, bool imperial) {
    if (!imperial) return '${_numberText(rate)} kg per week';
    // The kg presets are the canonical values the server accepts; the imperial
    // copy uses their familiar half-pound equivalents.
    final pounds = switch (rate) {
      0.25 => '0.5',
      0.5 => '1',
      0.75 => '1.5',
      _ => _numberText(kgToLb(rate)),
    };
    return '$pounds lb per week';
  }

  String _paceSubtitle(double rate, DateTime? projected) {
    final pace = rate == 0.25
        ? 'Slow and steady'
        : rate == 0.5
        ? 'Steady'
        : 'Fast';
    final date = projected == null
        ? 'your goal weight'
        : 'goal around ${DateFormat.yMMMd().format(projected)}';
    return '$pace · $date';
  }

  Widget _activityStep() {
    return _page(
      title: 'How active are you?',
      subtitle:
          'Overestimating activity is the #1 reason targets feel too generous.',
      children: [
        _ChoiceCard(
          key: TestKeys.onboardingActivitySedentary,
          title: 'Sedentary',
          subtitle: 'Desk job, under 5,000 steps most days',
          selected: _draft.activityLevel == 'sedentary',
          onTap: () =>
              _updateDraft(_draft.copyWith(activityLevel: 'sedentary')),
        ),
        const SizedBox(height: 8),
        _ChoiceCard(
          key: TestKeys.onboardingActivityLight,
          title: 'Lightly active',
          subtitle: '1–3 workouts per week',
          selected: _draft.activityLevel == 'light',
          onTap: () => _updateDraft(_draft.copyWith(activityLevel: 'light')),
        ),
        const SizedBox(height: 8),
        _ChoiceCard(
          key: TestKeys.onboardingActivityModerate,
          title: 'Moderately active',
          subtitle: '3–5 workouts per week',
          selected: _draft.activityLevel == 'moderate',
          onTap: () => _updateDraft(_draft.copyWith(activityLevel: 'moderate')),
        ),
        const SizedBox(height: 8),
        _ChoiceCard(
          key: TestKeys.onboardingActivityActive,
          title: 'Active',
          subtitle: '6–7 workouts per week',
          selected: _draft.activityLevel == 'active',
          onTap: () => _updateDraft(_draft.copyWith(activityLevel: 'active')),
        ),
        const SizedBox(height: 8),
        _ChoiceCard(
          key: TestKeys.onboardingActivityVeryActive,
          title: 'Very active',
          subtitle: 'Physical job, or two sessions a day',
          selected: _draft.activityLevel == 'very_active',
          onTap: () =>
              _updateDraft(_draft.copyWith(activityLevel: 'very_active')),
        ),
      ],
    );
  }

  Widget _dietStyleStep() {
    return _page(
      title: 'Diet style',
      subtitle: 'Optional — only changes the macro split.',
      children: [
        _ChoiceCard(
          key: TestKeys.onboardingDietBalanced,
          title: 'Balanced',
          subtitle: '30% protein · 40% carbs · 30% fat',
          selected: _draft.dietStyle == 'balanced',
          onTap: () => _updateDraft(_draft.copyWith(dietStyle: 'balanced')),
        ),
        const SizedBox(height: 8),
        _ChoiceCard(
          key: TestKeys.onboardingDietHighProtein,
          title: 'High protein',
          subtitle: '35% protein · 35% carbs · 30% fat',
          selected: _draft.dietStyle == 'high_protein',
          onTap: () => _updateDraft(_draft.copyWith(dietStyle: 'high_protein')),
        ),
        const SizedBox(height: 8),
        _ChoiceCard(
          key: TestKeys.onboardingDietLowerCarb,
          title: 'Lower carb',
          subtitle: '30% protein · 25% carbs · 45% fat',
          selected: _draft.dietStyle == 'lower_carb',
          onTap: () => _updateDraft(_draft.copyWith(dietStyle: 'lower_carb')),
        ),
        const SizedBox(height: 8),
        _ChoiceCard(
          key: TestKeys.onboardingDietVegetarian,
          title: 'Vegetarian',
          subtitle: 'Balanced split with a protein-floor warning',
          selected: _draft.dietStyle == 'vegetarian',
          onTap: () => _updateDraft(_draft.copyWith(dietStyle: 'vegetarian')),
        ),
        const SizedBox(height: 8),
        _ChoiceCard(
          key: TestKeys.onboardingDietVegan,
          title: 'Vegan',
          subtitle: 'Balanced split with a protein-floor warning',
          selected: _draft.dietStyle == 'vegan',
          onTap: () => _updateDraft(_draft.copyWith(dietStyle: 'vegan')),
        ),
      ],
    );
  }

  Widget _revealStep() {
    if (_previewLoading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: const [
            CircularProgressIndicator(key: TestKeys.onboardingPreviewLoading),
            SizedBox(height: 12),
            Text('Calculating your plan…'),
          ],
        ),
      );
    }
    if (_previewError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _previewError!,
                key: TestKeys.onboardingPreviewError,
                textAlign: TextAlign.center,
                style: AppText.ui(
                  size: 13,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
              const SizedBox(height: 12),
              FilledButton(
                key: TestKeys.onboardingPreviewRetry,
                onPressed: _loadPreview,
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }
    final preview = _preview;
    if (preview == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final plan = preview.plan;
    final goals = plan?.goals;
    // A safety/age override is the only case that changes the user's stated
    // goal into maintenance. A deliberate "Stay the same" is a normal
    // maintenance plan, not an override.
    final safetyOverride =
        _draft.isSafetyOverride ||
        (preview.profile?.planMode == 'maintain' &&
            (_draft.goalType == 'lose' || _draft.goalType == 'gain'));
    final maintenance =
        preview.profile?.planMode == 'maintain' ||
        _draft.goalType == 'maintain';
    final scheme = Theme.of(context).colorScheme;
    final rate = plan?.effectiveRateKgPerWeek;
    final hasDeficit = rate != null && rate > 0;
    final noDeficit = !safetyOverride && !maintenance && !hasDeficit;
    final projected = _prettyDate(plan?.projectedDate);
    final String statusLine;
    if (safetyOverride || maintenance) {
      statusLine = 'Maintenance plan';
    } else if (noDeficit) {
      statusLine = 'No calorie deficit available';
    } else {
      statusLine = [
        _goalLabel(_draft.goalType),
        _rateLabel(rate!),
        if (projected != null) 'around $projected',
      ].join(' · ');
    }
    final wide = MediaQuery.sizeOf(context).width >= 860;
    return ListView(
      key: TestKeys.onboardingReveal,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      children: [
        Text('Your daily plan', style: AppText.display(size: wide ? 32 : 28)),
        if (safetyOverride) ...[
          const SizedBox(height: 8),
          _infoNote(_overrideExplanation()),
        ],
        if (noDeficit) ...[
          const SizedBox(height: 8),
          _infoNote(
            'No calorie deficit is available at the '
            '${_draft.sex == 'male' ? '1,500' : '1,200'} kcal safety floor. '
            'You can still track meals.',
          ),
        ],
        const SizedBox(height: 16),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _CountUp(
                value: goals?.calorieGoal ?? 0,
                textKey: TestKeys.onboardingRevealCalories,
                style: AppText.display(size: 36, color: scheme.primary),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _MacroChip(
                    label: '${_grams(goals?.proteinGoal)} g protein',
                    color: scheme.protein,
                    delayMs: 0,
                  ),
                  _MacroChip(
                    label: '${_grams(goals?.carbsGoal)} g carbs',
                    color: scheme.carbs,
                    delayMs: 60,
                  ),
                  _MacroChip(
                    label: '${_grams(goals?.fatGoal)} g fat',
                    color: scheme.fat,
                    delayMs: 120,
                  ),
                  _MacroChip(
                    label: '${_grams(goals?.fiberGoal)} g fiber',
                    color: scheme.fiber,
                    delayMs: 180,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                statusLine,
                style: AppText.ui(
                  size: 13,
                  weight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Text(
          "Based on your age, height, weight and activity. It's an estimate — "
          'your real burn may differ. We will refine it after 2–3 weeks of '
          'logging.',
          style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 6),
        Text(
          healthDisclaimer,
          key: TestKeys.onboardingHealthNote,
          style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 12),
        Card(
          child: ExpansionTile(
            key: TestKeys.onboardingHowCalculated,
            title: const Text('How we calculated this'),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'BMR (Mifflin-St Jeor): ${plan?.bmr ?? '—'} kcal\n'
                'Maintenance (TDEE): ${plan?.tdee ?? '—'} kcal\n'
                'Plan source: ${plan?.source ?? 'calculated'}',
                style: AppText.ui(size: 13),
              ),
            ],
          ),
        ),
        if (!safetyOverride) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: TestKeys.onboardingAdjustTargets,
            onPressed: _adjustTargets,
            icon: const Icon(Icons.tune, size: 18),
            label: const Text('Adjust targets'),
          ),
        ],
      ],
    );
  }

  String _goalLabel(String? goal) => switch (goal) {
    'lose' => 'Lose weight',
    'gain' => 'Gain weight',
    _ => 'Maintain',
  };

  String _rateLabel(double rate) {
    if (_draft.units != 'imperial') {
      return '${_numberText(rate, decimals: 2)} kg/week';
    }
    return '${_numberText(kgToLb(rate), decimals: 2)} lb/week';
  }

  String _overrideExplanation() {
    if (_draft.safetyFlags.contains('pregnancy_breastfeeding')) {
      return "We don't suggest a calorie deficit during pregnancy or "
          'breastfeeding. Your clinician can advise on extra needs. You can '
          'still track meals.';
    }
    if (_draft.safetyFlags.contains('eating_disorder_history')) {
      return "We're not setting a calorie deficit. Support is available from a "
          'qualified professional or a local eating-disorder support line. '
          'You can still track meals.';
    }
    return 'You chose not to answer the safety question, so the plan below is '
        'maintenance. Answer it to get a plan for your weight goal.';
  }

  Widget _infoNote(String text, {Key? key}) => Container(
    key: key,
    width: double.infinity,
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.secondaryContainer,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text(
      text,
      style: AppText.ui(
        size: 13,
        color: Theme.of(context).colorScheme.onSecondaryContainer,
      ),
    ),
  );
}

String _numberText(double? value, {int decimals = 1}) {
  if (value == null) return '';
  final text = value.toStringAsFixed(decimals);
  if (!text.contains('.')) return text;
  final trimmed = text.replaceAll(RegExp(r'0+$'), '');
  return trimmed.endsWith('.')
      ? trimmed.substring(0, trimmed.length - 1)
      : trimmed;
}

String _grams(double? value) =>
    value == null || value <= 0 ? '0' : _numberText(value, decimals: 0);

String? _prettyDate(String? iso) {
  if (iso == null || iso.isEmpty) return null;
  final parsed = DateTime.tryParse(iso);
  return parsed == null ? iso : DateFormat.yMMMd().format(parsed);
}

/// A selectable card used by the goal/sex/activity/diet/units/pace questions.
/// Selection animates the border, fill and a short 0.98 press scale, with a
/// light haptic when a new option is chosen.
class _ChoiceCard extends StatefulWidget {
  const _ChoiceCard({
    super.key,
    required this.title,
    required this.selected,
    required this.onTap,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_ChoiceCard> createState() => _ChoiceCardState();
}

class _ChoiceCardState extends State<_ChoiceCard> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
  }

  void _handleTap() {
    if (!widget.selected) HapticFeedback.selectionClick();
    widget.onTap();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final duration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 150);
    return Semantics(
      selected: widget.selected,
      button: true,
      excludeSemantics: true,
      label: widget.subtitle == null
          ? widget.title
          : '${widget.title}. ${widget.subtitle}',
      onTap: _handleTap,
      child: AnimatedScale(
        scale: _pressed ? 0.98 : 1.0,
        duration: duration,
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: duration,
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            color: widget.selected
                ? scheme.primaryContainer
                : scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(AppColors.radius),
            border: Border.all(
              color: widget.selected ? scheme.primary : scheme.outlineVariant,
              width: widget.selected ? 1.5 : 1,
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(AppColors.radius),
              onTapDown: (_) => _setPressed(true),
              onTapCancel: () => _setPressed(false),
              onTapUp: (_) => _setPressed(false),
              onTap: _handleTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 56),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              widget.title,
                              style: AppText.ui(
                                size: 15,
                                weight: FontWeight.w600,
                                color: widget.selected
                                    ? scheme.onPrimaryContainer
                                    : scheme.onSurface,
                              ),
                            ),
                            if (widget.subtitle != null) ...[
                              const SizedBox(height: 2),
                              Text(
                                widget.subtitle!,
                                style: AppText.ui(
                                  size: 12,
                                  color: widget.selected
                                      ? scheme.onPrimaryContainer
                                      : scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (widget.selected)
                        Icon(
                          Icons.check_circle,
                          color: scheme.onPrimaryContainer,
                          size: 22,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A keyed numeric `TextField` that stays in sync with external changes (a
/// slider) unless the field itself has focus. The numeric alternative to every
/// slider.
class _NumberField extends StatefulWidget {
  const _NumberField({
    required this.fieldKey,
    required this.initialText,
    required this.onChanged,
    required this.label,
    this.suffixText,
    this.errorText,
    this.decimal = true,
    this.revision = 0,
  });

  final Key fieldKey;
  final String initialText;
  final ValueChanged<String> onChanged;
  final String label;
  final String? suffixText;
  final String? errorText;
  final bool decimal;

  /// Incremented by steppers/sliders so their value is adopted even when the
  /// field currently has focus. Typing leaves it unchanged.
  final int revision;

  @override
  State<_NumberField> createState() => _NumberFieldState();
}

class _NumberFieldState extends State<_NumberField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );
  final FocusNode _focus = FocusNode();

  @override
  void didUpdateWidget(_NumberField oldWidget) {
    super.didUpdateWidget(oldWidget);
    final externalChange =
        oldWidget.revision != widget.revision || !_focus.hasFocus;
    if (oldWidget.initialText != widget.initialText && externalChange) {
      _controller.text = widget.initialText;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      key: widget.fieldKey,
      controller: _controller,
      focusNode: _focus,
      keyboardType: widget.decimal
          ? const TextInputType.numberWithOptions(decimal: true)
          : TextInputType.number,
      onChanged: widget.onChanged,
      decoration: InputDecoration(
        labelText: widget.label,
        suffixText: widget.suffixText,
        errorText: widget.errorText,
      ),
    );
  }
}

/// A slider with a visible accessible label; always paired with a numeric
/// input by the caller.
class _MeasurementSlider extends StatelessWidget {
  const _MeasurementSlider({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.label,
    required this.semanticsLabel,
    required this.onChanged,
    this.step = 1,
  });

  final double? value;
  final double min;
  final double max;
  final String label;
  final String semanticsLabel;
  final ValueChanged<double> onChanged;
  final double step;

  @override
  Widget build(BuildContext context) {
    final safe = (value ?? min).clamp(min, max).toDouble();
    final divisions = ((max - min) / step).round().clamp(1, 1000);
    // The Slider owns the slider flag, value and adjust actions. Merge the label
    // into that node instead of adding a second, actionless node.
    return MergeSemantics(
      child: Semantics(
        label: semanticsLabel,
        child: Slider(
          value: safe,
          min: min,
          max: max,
          divisions: divisions,
          label: '${_numberText(safe)} $label',
          onChanged: onChanged,
        ),
      ),
    );
  }
}

/// The asset basename for a step's decorative hero. Kept public so tests can
/// assert the full step-to-artwork mapping without walking the whole wizard.
String onboardingIllustrationName(OnboardingStep step) => switch (step) {
  OnboardingStep.welcome => 'welcome_plate',
  OnboardingStep.goal => 'goal_paths',
  OnboardingStep.sex => 'sex_pair',
  OnboardingStep.age => 'age_cake',
  OnboardingStep.safety => 'safety_shield',
  OnboardingStep.height => 'height_ruler',
  OnboardingStep.weight => 'weight_scale',
  OnboardingStep.goalWeight => 'goal_weight_target',
  OnboardingStep.pace => 'pace_gauge',
  OnboardingStep.activity => 'activity_shoe',
  OnboardingStep.dietStyle => 'diet_plate',
  OnboardingStep.reveal => 'reveal_celebration',
};

/// The hero backdrop: two soft palette shapes, a rotating ring and the step's
/// SVG. The drift/scale and ring controllers are owned by a
/// [TickerProviderStateMixin], so Flutter mutes them under a disabled
/// [TickerMode] (offstage routes) and they never run under reduced motion.
class _OnboardingHero extends StatefulWidget {
  const _OnboardingHero({
    required this.assetPath,
    required this.secondarySoft,
    required this.celebrate,
  });

  final String assetPath;
  final Color secondarySoft;
  final bool celebrate;

  @override
  State<_OnboardingHero> createState() => _OnboardingHeroState();
}

class _OnboardingHeroState extends State<_OnboardingHero>
    with TickerProviderStateMixin {
  late final AnimationController _drift = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 24),
  );
  late final AnimationController _ring = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 60),
  );
  late final Listenable _animation = Listenable.merge([_drift, _ring]);
  bool _reduce = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduce = MediaQuery.disableAnimationsOf(context);
    _sync();
  }

  void _sync() {
    if (_reduce) {
      _drift.stop();
      _ring.stop();
      _drift.value = 0;
      _ring.value = 0;
      return;
    }
    if (!_drift.isAnimating) _drift.repeat(reverse: true);
    if (!_ring.isAnimating) _ring.repeat();
  }

  @override
  void dispose() {
    _drift.dispose();
    _ring.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final shortest = size.shortestSide;
        final illustration = (shortest * 0.6).clamp(96.0, 200.0);
        final ringSize = (shortest * 0.72).clamp(120.0, 260.0);
        final shape = shortest * 0.62;
        // Built once per step, not once per animation frame: only the transform
        // around it changes while the hero drifts.
        final artwork = AnimatedSwitcher(
          duration: _reduce ? Duration.zero : const Duration(milliseconds: 320),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          child: SizedBox(
            key: ValueKey<String>(widget.assetPath),
            width: illustration,
            height: illustration,
            child: SvgPicture.asset(
              widget.assetPath,
              fit: BoxFit.contain,
              colorMapper: ThemedArtwork(Theme.of(context).colorScheme),
              excludeFromSemantics: true,
            ),
          ),
        );
        return AnimatedBuilder(
          animation: _animation,
          child: artwork,
          builder: (context, child) {
            final drift = _reduce ? 0.0 : (_drift.value - 0.5) * 10;
            final scale = _reduce ? 1.0 : 1.0 + 0.02 * _drift.value;
            return Transform.translate(
              offset: Offset(0, drift),
              child: Transform.scale(
                scale: scale,
                child: Stack(
                  alignment: Alignment.center,
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: size.width * 0.08,
                      top: size.height * 0.06,
                      child: _softShape(shape, palette.greenSoft),
                    ),
                    Positioned(
                      right: size.width * 0.08,
                      bottom: size.height * 0.06,
                      child: _softShape(shape * 0.72, widget.secondarySoft),
                    ),
                    Transform.rotate(
                      angle: _ring.value * 2 * math.pi,
                      child: CustomPaint(
                        size: Size.square(ringSize),
                        painter: _RingPainter(color: palette.green),
                      ),
                    ),
                    ?child,
                    if (widget.celebrate && !_reduce)
                      const Positioned.fill(
                        child: IgnorePointer(
                          child: ExcludeSemantics(
                            child: _Confetti(key: TestKeys.onboardingConfetti),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _softShape(double diameter, Color color) => Container(
    width: diameter,
    height: diameter,
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.6),
      shape: BoxShape.circle,
    ),
  );
}

/// A faint full ring with one accent arc; rotating it reads as motion without
/// animating any SVG path.
class _RingPainter extends CustomPainter {
  const _RingPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2 - 4;
    final faint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = color.withValues(alpha: 0.3);
    canvas.drawCircle(center, radius, faint);
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..color = color;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      math.pi / 2,
      false,
      arc,
    );
    canvas.drawCircle(
      Offset(center.dx, center.dy - radius),
      3.5,
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(covariant _RingPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// One-shot, decorative confetti: 20 particles, 6–10 px, no loop. The parent
/// only mounts it when motion is allowed, so reduced motion paints nothing.
class _Confetti extends StatefulWidget {
  const _Confetti({super.key});

  @override
  State<_Confetti> createState() => _ConfettiState();
}

class _ConfettiState extends State<_Confetti>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  final List<_ConfettiParticle> _particles = _buildParticles();

  @override
  void initState() {
    super.initState();
    _controller.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) _controller.stop();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return const SizedBox.shrink();
    }
    final palette = AppPalette.of(context);
    final colors = [
      palette.green,
      palette.amber,
      palette.coral,
      palette.blue,
      palette.purple,
    ];
    return AnimatedBuilder(
      animation: _controller,
      builder: (_, _) => CustomPaint(
        size: Size.infinite,
        painter: _ConfettiPainter(
          progress: _controller.value,
          particles: _particles,
          colors: colors,
        ),
      ),
    );
  }
}

List<_ConfettiParticle> _buildParticles() {
  final random = math.Random(7);
  return List<_ConfettiParticle>.generate(20, (i) {
    return _ConfettiParticle(
      startX: 0.15 + random.nextDouble() * 0.7,
      startY: -0.1 + random.nextDouble() * 0.2,
      fall: 0.55 + random.nextDouble() * 0.4,
      sway: (random.nextDouble() - 0.5) * 0.12,
      size: 6 + random.nextDouble() * 4,
      rotation: random.nextDouble() * math.pi * 2,
      colorIndex: i % 5,
      delay: random.nextDouble() * 0.2,
      opacity: 0.55 + random.nextDouble() * 0.2,
    );
  });
}

class _ConfettiParticle {
  const _ConfettiParticle({
    required this.startX,
    required this.startY,
    required this.fall,
    required this.sway,
    required this.size,
    required this.rotation,
    required this.colorIndex,
    required this.delay,
    required this.opacity,
  });

  final double startX;
  final double startY;
  final double fall;
  final double sway;
  final double size;
  final double rotation;
  final int colorIndex;
  final double delay;
  final double opacity;
}

class _ConfettiPainter extends CustomPainter {
  const _ConfettiPainter({
    required this.progress,
    required this.particles,
    required this.colors,
  });

  final double progress;
  final List<_ConfettiParticle> particles;
  final List<Color> colors;

  @override
  void paint(Canvas canvas, Size size) {
    for (final particle in particles) {
      final span = 1 - particle.delay;
      final t = ((progress - particle.delay) / span).clamp(0.0, 1.0);
      final opacity = particle.opacity * math.sin(math.pi * t);
      if (opacity <= 0) continue;
      final x =
          (particle.startX + math.sin(t * math.pi * 2) * particle.sway) *
          size.width;
      final y = (particle.startY + t * particle.fall) * size.height;
      final paint = Paint()
        ..color = colors[particle.colorIndex].withValues(alpha: opacity);
      final rect = Rect.fromCenter(
        center: Offset(x, y),
        width: particle.size,
        height: particle.size * 0.6,
      );
      canvas.save();
      canvas.translate(rect.center.dx, rect.center.dy);
      canvas.rotate(particle.rotation + t * math.pi);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset.zero,
            width: particle.size,
            height: particle.size * 0.6,
          ),
          const Radius.circular(1.5),
        ),
        paint,
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _ConfettiPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.colors != colors;
}

/// The large centred number above a measurement track.
class _BigValue extends StatelessWidget {
  const _BigValue({required this.value, required this.unit});

  final double? value;
  final String unit;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: Text(
        '${_numberText(value)} $unit',
        textAlign: TextAlign.center,
        style: AppText.display(
          size: 40,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}

/// The +/- affordance flanking a numeric weight field.
class _StepperButton extends StatelessWidget {
  const _StepperButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    return IconButton.outlined(
      onPressed: onPressed,
      tooltip: tooltip,
      icon: Icon(icon),
      visualDensity: VisualDensity.compact,
    );
  }
}

/// Counts the revealed calorie target up over 700 ms. Reduced motion renders
/// the final value immediately.
class _CountUp extends StatefulWidget {
  const _CountUp({required this.value, required this.style, this.textKey});

  final int value;
  final TextStyle style;
  final Key? textKey;

  @override
  State<_CountUp> createState() => _CountUpState();
}

class _CountUpState extends State<_CountUp>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
    } else if (!_controller.isAnimating && _controller.value == 0) {
      _controller.forward();
    }
  }

  @override
  void didUpdateWidget(_CountUp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value &&
        !MediaQuery.disableAnimationsOf(context)) {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return Text(
        '${widget.value} kcal',
        key: widget.textKey,
        style: widget.style,
      );
    }
    return AnimatedBuilder(
      animation: _controller,
      builder: (_, _) => Text(
        '${(widget.value * _controller.value).round()} kcal',
        key: widget.textKey,
        style: widget.style,
      ),
    );
  }
}

/// A small coloured macro chip that fades/slides in after [delayMs]. Reduced
/// motion shows it immediately.
class _MacroChip extends StatefulWidget {
  const _MacroChip({
    required this.label,
    required this.color,
    required this.delayMs,
  });

  final String label;
  final Color color;
  final int delayMs;

  @override
  State<_MacroChip> createState() => _MacroChipState();
}

class _MacroChipState extends State<_MacroChip>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  );
  Timer? _timer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _timer?.cancel();
      _timer = null;
      _controller.value = 1;
    } else if (_controller.value == 0 && _timer == null) {
      _timer = Timer(Duration(milliseconds: widget.delayMs), () {
        if (mounted) _controller.forward();
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  Widget _chip() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: widget.color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: widget.color,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            widget.label,
            style: AppText.ui(size: 13, weight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return _chip();
    return AnimatedBuilder(
      animation: _controller,
      builder: (_, child) => Opacity(
        opacity: _controller.value,
        child: Transform.translate(
          offset: Offset(0, 8 * (1 - _controller.value)),
          child: child,
        ),
      ),
      child: _chip(),
    );
  }
}

/// Edits the four manual targets on the reveal; the server preview is re-run
/// after Apply, so the shown kcal/macros are always the server's.
class _AdjustTargetsDialog extends StatefulWidget {
  const _AdjustTargetsDialog({required this.initial});

  final Goals initial;

  @override
  State<_AdjustTargetsDialog> createState() => _AdjustTargetsDialogState();
}

class _AdjustTargetsDialogState extends State<_AdjustTargetsDialog> {
  late final TextEditingController _calories = TextEditingController(
    text: '${widget.initial.calorieGoal}',
  );
  late final TextEditingController _protein = TextEditingController(
    text: _numberText(widget.initial.proteinGoal, decimals: 0),
  );
  late final TextEditingController _carbs = TextEditingController(
    text: _numberText(widget.initial.carbsGoal, decimals: 0),
  );
  late final TextEditingController _fat = TextEditingController(
    text: _numberText(widget.initial.fatGoal, decimals: 0),
  );
  String? _error;

  @override
  void dispose() {
    _calories.dispose();
    _protein.dispose();
    _carbs.dispose();
    _fat.dispose();
    super.dispose();
  }

  void _apply() {
    final calories = int.tryParse(_calories.text.trim());
    final protein = parseDecimal(_protein.text);
    final carbs = parseDecimal(_carbs.text);
    final fat = parseDecimal(_fat.text);
    if (calories == null || protein == null || carbs == null || fat == null) {
      setState(() => _error = 'Enter a number for every target');
      return;
    }
    if (calories < 500 || calories > 10000) {
      setState(() => _error = 'Calories must be between 500 and 10,000');
      return;
    }
    final macros = [protein, carbs, fat];
    if (macros.any((value) => value < 0 || value > 1000)) {
      setState(() => _error = 'Macros must be between 0 and 1,000 g');
      return;
    }
    Navigator.pop(
      context,
      Goals(
        calorieGoal: calories,
        proteinGoal: protein,
        carbsGoal: carbs,
        fatGoal: fat,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Adjust targets'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: TestKeys.onboardingAdjustCalories,
              controller: _calories,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Calories (kcal)'),
            ),
            const SizedBox(height: 8),
            TextField(
              key: TestKeys.onboardingAdjustProtein,
              controller: _protein,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(labelText: 'Protein (g)'),
            ),
            const SizedBox(height: 8),
            TextField(
              key: TestKeys.onboardingAdjustCarbs,
              controller: _carbs,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(labelText: 'Carbs (g)'),
            ),
            const SizedBox(height: 8),
            TextField(
              key: TestKeys.onboardingAdjustFat,
              controller: _fat,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(labelText: 'Fat (g)'),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _error!,
                  key: TestKeys.onboardingAdjustError,
                  style: AppText.ui(
                    size: 12,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: TestKeys.onboardingAdjustCancel,
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: TestKeys.onboardingAdjustApply,
          onPressed: _apply,
          child: const Text('Apply'),
        ),
      ],
    );
  }
}
