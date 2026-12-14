import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../core/config/test_keys.dart';
import '../../data/repositories/profile_repository.dart';
import '../../domain/models/goals.dart';
import '../../domain/models/user_profile.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../settings/settings_provider.dart';
import 'onboarding_provider.dart';
import 'profile_provider.dart';

const _pregnancyFlag = 'pregnancy_breastfeeding';
const _eatingDisorderFlag = 'eating_disorder_history';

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
  final PageController _pageController = PageController();

  ProfileDraft _draft = const ProfileDraft();
  List<OnboardingStep> _steps = onboardingSteps(const ProfileDraft());
  int _index = 0;
  bool _loading = true;
  bool _editInitialized = false;
  bool _hasExistingProfile = false;
  bool _touched = false;
  bool _saving = false;
  String? _error;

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

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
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
    _jumpTo(index);
    if (steps[index] == OnboardingStep.reveal) {
      _loadPreview();
    }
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
    _jumpTo(_index);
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
          if (draft.age == null || draft.age! < 13 || draft.age! > 100) {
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

  void _jumpTo(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pageController.hasClients) return;
      final last = _steps.length - 1;
      final target = index.clamp(0, last < 0 ? 0 : last);
      if (_pageController.page?.round() != target) {
        _pageController.jumpToPage(target);
      }
    });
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
    });

    if (_loading) {
      return Scaffold(
        key: TestKeys.onboardingScreen,
        body: const Center(
          child: CircularProgressIndicator(key: TestKeys.loading),
        ),
      );
    }

    final step = _steps[_index];
    final isReveal = step == OnboardingStep.reveal;
    final canContinue = _canContinue(step);
    // Welcome is not a question, so it does not get a "Step n of m" label.
    // The count excludes it and includes the reveal, e.g. age is "3 of 11".
    final totalSteps = _steps.length - 1;
    final progress = totalSteps <= 0 ? 0.0 : _index / totalSteps;

    return Scaffold(
      key: TestKeys.onboardingScreen,
      appBar: AppBar(
        title: Text(
          widget.edit && _hasExistingProfile
              ? 'Update plan'
              : 'Set up your plan',
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
              child: Row(
                children: [
                  Text(
                    _index == 0 ? 'Welcome' : 'Step $_index of $totalSteps',
                    key: TestKeys.onboardingProgress,
                    style: AppText.ui(
                      size: 12,
                      weight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 6,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: PageView.builder(
                controller: _pageController,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: _steps.length,
                onPageChanged: (index) => setState(() => _index = index),
                itemBuilder: (_, index) => _buildStep(_steps[index]),
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                child: Text(
                  _error!,
                  key: TestKeys.onboardingError,
                  style: AppText.ui(
                    size: 13,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ),
            _bottomBar(isReveal: isReveal, canContinue: canContinue),
          ],
        ),
      ),
    );
  }

  Widget _bottomBar({required bool isReveal, required bool canContinue}) {
    final showBack = _index > 0 || widget.edit;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Row(
        children: [
          if (showBack)
            OutlinedButton(
              key: TestKeys.onboardingBack,
              onPressed: _saving ? null : _goBack,
              child: const Text('Back'),
            ),
          if (showBack) const SizedBox(width: 12),
          Expanded(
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
        ],
      ),
    );
  }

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
      _draft.age != null && _draft.age! >= 13 && _draft.age! <= 100;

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
    if (age == null || (age >= 13 && age <= 100)) return null;
    return 'Enter an age between 13 and 100';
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
      _error = unitsError;
    });
    _persistDraft();
    _jumpTo(next);
    if (steps[next] == OnboardingStep.reveal) {
      _loadPreview();
    }
  }

  void _goBack() {
    if (_index <= 0) {
      if (widget.edit && _hasExistingProfile && context.canPop()) context.pop();
      return;
    }
    final currentStep = _steps[_index];
    // Edit mode starts at Goal and has no Welcome to go back to; Back there
    // returns to wherever the edit flow was opened from.
    if (widget.edit &&
        _hasExistingProfile &&
        currentStep == OnboardingStep.goal) {
      if (context.canPop()) context.pop();
      return;
    }
    final steps = onboardingSteps(_draft);
    var current = steps.indexOf(currentStep);
    if (current < 0) current = _index;
    final previous = current <= 0 ? 0 : current - 1;
    setState(() {
      _steps = steps;
      _index = previous;
      _error = null;
    });
    _jumpTo(previous);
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
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      children: [
        Text(title, style: AppText.display(size: 26)),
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
        const SizedBox(height: 12),
        if (_draft.age != null && _draft.age! < 18)
          _infoNote(
            'At your age we set a maintenance plan instead of a deficit.',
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
            'We will set a maintenance plan instead of a deficit.',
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
    return _page(
      title: 'Current weight',
      subtitle: 'A rough number is fine — you can update it later.',
      children: [
        _NumberField(
          fieldKey: TestKeys.onboardingWeight,
          initialText: _numberText(value),
          label: imperial ? 'Weight (lb)' : 'Weight (kg)',
          suffixText: imperial ? 'lb' : 'kg',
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
        const SizedBox(height: 16),
        _MeasurementSlider(
          key: TestKeys.onboardingWeightSlider,
          value: value,
          min: imperial ? kgToLb(30) : 30,
          max: imperial ? kgToLb(300) : 300,
          label: imperial ? 'lb' : 'kg',
          onChanged: (next) => _updateDraft(
            _draft.copyWith(weightKg: imperial ? lbToKg(next) : next),
          ),
        ),
      ],
    );
  }

  Widget _goalWeightStep() {
    final imperial = _draft.units == 'imperial';
    final value = imperial
        ? (_draft.goalWeightKg == null ? null : kgToLb(_draft.goalWeightKg!))
        : _draft.goalWeightKg;
    final range = healthyWeightRange(_draft.heightCm);
    final rangeText = range == null
        ? null
        : imperial
        ? '${kgToLb(range.min).round()}–${kgToLb(range.max).round()} lb'
        : '${range.min.round()}–${range.max.round()} kg';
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
        _NumberField(
          fieldKey: TestKeys.onboardingGoalWeight,
          initialText: _numberText(value),
          label: imperial ? 'Goal weight (lb)' : 'Goal weight (kg)',
          suffixText: imperial ? 'lb' : 'kg',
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
        const SizedBox(height: 16),
        _MeasurementSlider(
          key: TestKeys.onboardingGoalWeightSlider,
          value: value,
          min: imperial ? kgToLb(30) : 30,
          max: imperial ? kgToLb(300) : 300,
          label: imperial ? 'lb' : 'kg',
          onChanged: (next) => _updateDraft(
            _draft.copyWith(goalWeightKg: imperial ? lbToKg(next) : next),
          ),
        ),
      ],
    );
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
    return ListView(
      key: TestKeys.onboardingReveal,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      children: [
        Text('Your daily plan', style: AppText.display(size: 26)),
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
              Text(
                '${goals?.calorieGoal ?? 0} kcal',
                key: TestKeys.onboardingRevealCalories,
                style: AppText.display(size: 36, color: scheme.primary),
              ),
              const SizedBox(height: 6),
              Text(
                '${_grams(goals?.proteinGoal)} g protein · '
                '${_grams(goals?.carbsGoal)} g carbs · '
                '${_grams(goals?.fatGoal)} g fat · '
                '${_grams(goals?.fiberGoal)} g fiber',
                style: AppText.ui(size: 13),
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
    return "Calorie deficits aren't recommended at your age. The plan below is "
        'maintenance; a professional can help if you want to change weight.';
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
class _ChoiceCard extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      excludeSemantics: true,
      label: subtitle == null ? title : '$title. $subtitle',
      onTap: onTap,
      child: Card(
        color: selected ? scheme.primaryContainer : null,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppColors.radius),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          style: AppText.ui(size: 15, weight: FontWeight.w600),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle!,
                            style: AppText.ui(
                              size: 12,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (selected)
                    Icon(Icons.check_circle, color: scheme.primary, size: 22),
                ],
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
  });

  final Key fieldKey;
  final String initialText;
  final ValueChanged<String> onChanged;
  final String label;
  final String? suffixText;
  final String? errorText;
  final bool decimal;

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
    if (oldWidget.initialText != widget.initialText && !_focus.hasFocus) {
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
    required this.onChanged,
  });

  final double? value;
  final double min;
  final double max;
  final String label;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final safe = (value ?? min).clamp(min, max).toDouble();
    return Semantics(
      slider: true,
      label: 'Slider in $label',
      value: '${_numberText(safe)} $label',
      child: Slider(
        value: safe,
        min: min,
        max: max,
        divisions: ((max - min)).round().clamp(1, 1000),
        label: '${_numberText(safe)} $label',
        onChanged: onChanged,
      ),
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
