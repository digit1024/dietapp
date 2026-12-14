import 'package:dietapp/config.dart';
import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/data/repositories/profile_repository.dart';
import 'package:dietapp/data/repositories/settings_repository.dart';
import 'package:dietapp/domain/models/goals.dart';
import 'package:dietapp/domain/models/user_profile.dart';
import 'package:dietapp/features/onboarding/profile_provider.dart';
import 'package:dietapp/features/settings/settings_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/profile_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const session = AuthState(baseUrl: 'http://test.local', token: harnessToken);
  final offline = ApiException('Cannot reach the server (network or URL)');

  const draft = ProfileDraft(
    goalType: 'lose',
    sex: 'female',
    age: 32,
    safetyAnswered: true,
    heightCm: 168,
    weightKg: 72,
  );

  ProviderContainer buildContainer({
    required FakeProfileRepository repository,
    required ProfileSeed seed,
  }) {
    final container = ProviderContainer(
      overrides: [
        authStorageProvider.overrideWithValue(MemoryAuthStorage()),
        authStateProvider.overrideWith(() => AuthNotifier(session)),
        settingsRepositoryProvider.overrideWithValue(EchoSettingsRepository()),
        settingsProvider.overrideWith(
          () => SettingsNotifier(const SettingsSeed(token: harnessToken)),
        ),
        profileRepositoryProvider.overrideWithValue(repository),
        profileProvider.overrideWith(() => ProfileNotifier(seed)),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  test(
    'a successful sync caches {token,status} and clears a stale draft',
    () async {
      SharedPreferences.setMockInitialValues({});
      await const OnboardingDraftStore().save(harnessToken, draft);

      final repository = FakeProfileRepository();
      final container = buildContainer(
        repository: repository,
        seed: const ProfileSeed(
          token: harnessToken,
          status: ProfileGateStatus.unknown,
        ),
      );

      container.read(profileProvider);
      await pumpEventQueue();

      final state = container.read(profileProvider);
      expect(state.status, ProfileGateStatus.done);
      expect(state.bundle?.profile?.goalType, 'lose');

      final prefs = await SharedPreferences.getInstance();
      final cached = prefs.getString(AppConfig.kOnboarding);
      expect(cached, contains(harnessToken));
      expect(cached, contains('done'));
      // The server says the account is already set up, so the draft is stale.
      expect(
        prefs.getString('${AppConfig.kOnboardingDraft}.$harnessToken'),
        isNull,
      );
    },
  );

  test('unknown + failure becomes unavailable, never a guess', () async {
    SharedPreferences.setMockInitialValues({});
    final repository = FakeProfileRepository()..fetchError = offline;
    final container = buildContainer(
      repository: repository,
      seed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.unknown,
      ),
    );

    container.read(profileProvider);
    await pumpEventQueue();

    final state = container.read(profileProvider);
    expect(state.status, ProfileGateStatus.unavailable);
    expect(state.offline, isTrue);
    expect(state.error, 'Cannot reach the server (network or URL)');
  });

  test('a cached done survives a failure and is flagged offline', () async {
    SharedPreferences.setMockInitialValues({});
    final repository = FakeProfileRepository()..fetchError = offline;
    final container = buildContainer(
      repository: repository,
      seed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.done,
      ),
    );

    container.read(profileProvider);
    await pumpEventQueue();

    final state = container.read(profileProvider);
    expect(state.status, ProfileGateStatus.done);
    expect(state.offline, isTrue);
  });

  test('complete flips the gate to done and clears the draft', () async {
    SharedPreferences.setMockInitialValues({});
    await const OnboardingDraftStore().save(harnessToken, draft);

    final container = buildContainer(
      repository: FakeProfileRepository(),
      seed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.pending,
      ),
    );
    container.read(profileProvider);
    await pumpEventQueue();

    final ok = await container.read(profileProvider.notifier).complete(draft);
    expect(ok, isTrue);
    expect(container.read(profileProvider).status, ProfileGateStatus.done);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getString('${AppConfig.kOnboardingDraft}.$harnessToken'),
      isNull,
    );
    expect(prefs.getString(AppConfig.kOnboarding), contains('done'));
  });

  test('reset flips the gate to pending and clears the draft', () async {
    SharedPreferences.setMockInitialValues({});
    final container = buildContainer(
      repository: FakeProfileRepository(),
      seed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.done,
      ),
    );
    container.read(profileProvider);
    await pumpEventQueue();
    await const OnboardingDraftStore().save(harnessToken, draft);

    final ok = await container.read(profileProvider.notifier).reset();
    expect(ok, isTrue);
    final state = container.read(profileProvider);
    expect(state.status, ProfileGateStatus.pending);
    expect(state.bundle, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getString('${AppConfig.kOnboardingDraft}.$harnessToken'),
      isNull,
    );
    expect(prefs.getString(AppConfig.kOnboarding), contains('pending'));
  });

  Future<void> warmSettings(ProviderContainer container) async {
    container.read(goalsProvider);
    await pumpEventQueue();
  }

  test('complete adopts the calculated goals immediately', () async {
    SharedPreferences.setMockInitialValues({});
    final container = buildContainer(
      repository: FakeProfileRepository(),
      seed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.pending,
      ),
    );
    container.read(profileProvider);
    await pumpEventQueue();
    await warmSettings(container);
    expect(container.read(goalsProvider).calorieGoal, 2000);

    final ok = await container.read(profileProvider.notifier).complete(draft);

    expect(ok, isTrue);
    final goals = container.read(goalsProvider);
    expect(goals.calorieGoal, 1720);
    expect(goals.proteinGoal, 129);
    expect(goals.carbsGoal, 170);
    expect(goals.fatGoal, 58);
  });

  test('update adopts the recalculated goals immediately', () async {
    SharedPreferences.setMockInitialValues({});
    final container = buildContainer(
      repository: FakeProfileRepository(),
      seed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.done,
      ),
    );
    container.read(profileProvider);
    await pumpEventQueue();
    await warmSettings(container);

    final ok = await container.read(profileProvider.notifier).update(draft);

    expect(ok, isTrue);
    expect(container.read(goalsProvider).calorieGoal, 1720);
  });

  test('reset restores the canonical default goals', () async {
    SharedPreferences.setMockInitialValues({});
    final container = buildContainer(
      repository: FakeProfileRepository(),
      seed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.pending,
      ),
    );
    container.read(profileProvider);
    await pumpEventQueue();
    await warmSettings(container);
    await container.read(profileProvider.notifier).complete(draft);
    expect(container.read(goalsProvider).calorieGoal, 1720);

    final ok = await container.read(profileProvider.notifier).reset();

    expect(ok, isTrue);
    expect(container.read(goalsProvider), const Goals());
  });

  test('a GET without onboarding is unavailable, never pending', () async {
    SharedPreferences.setMockInitialValues({});
    final container = buildContainer(
      repository: FakeProfileRepository(bundle: samplePreviewBundle()),
      seed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.unknown,
      ),
    );

    container.read(profileProvider);
    await pumpEventQueue();

    final state = container.read(profileProvider);
    expect(state.status, ProfileGateStatus.unavailable);
    expect(state.error, contains('did not report'));
  });

  test('completion with a {profile,plan} response still flips done', () async {
    SharedPreferences.setMockInitialValues({});
    final repository = FakeProfileRepository()
      ..completeResponse = samplePreviewBundle();
    final container = buildContainer(
      repository: repository,
      seed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.pending,
      ),
    );
    container.read(profileProvider);
    await pumpEventQueue();
    await warmSettings(container);

    final ok = await container.read(profileProvider.notifier).complete(draft);

    expect(ok, isTrue);
    expect(container.read(profileProvider).status, ProfileGateStatus.done);
    // The plan in the partial response still refreshes Today's targets.
    expect(container.read(goalsProvider).calorieGoal, 1720);
  });

  test('update with a {profile,plan} response keeps the done status', () async {
    SharedPreferences.setMockInitialValues({});
    final repository = FakeProfileRepository()
      ..updateResponse = samplePreviewBundle();
    final container = buildContainer(
      repository: repository,
      seed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.done,
      ),
    );
    container.read(profileProvider);
    await pumpEventQueue();
    // Completion/update adopts the plan into settings; warm that provider first
    // so the adoption is a state write, not a cold build racing container
    // disposal.
    await warmSettings(container);

    final ok = await container.read(profileProvider.notifier).update(draft);

    expect(ok, isTrue);
    expect(container.read(profileProvider).status, ProfileGateStatus.done);
  });

  test('a double submit issues only one completion POST', () async {
    SharedPreferences.setMockInitialValues({});
    final repository = FakeProfileRepository();
    final container = buildContainer(
      repository: repository,
      seed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.pending,
      ),
    );
    container.read(profileProvider);
    await pumpEventQueue();
    await warmSettings(container);
    final notifier = container.read(profileProvider.notifier);

    final first = notifier.complete(draft);
    final second = notifier.complete(draft);
    await Future.wait([first, second]);

    expect(repository.completeCalls, 1);
  });

  test('409 already_onboarded recovers via sync instead of looping', () async {
    SharedPreferences.setMockInitialValues({});
    await const OnboardingDraftStore().save(harnessToken, draft);
    final repository = FakeProfileRepository()
      ..completeError = ApiException(
        'Already onboarded',
        code: 'already_onboarded',
        statusCode: 409,
      );
    final container = buildContainer(
      repository: repository,
      seed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.pending,
      ),
    );
    container.read(profileProvider);
    await pumpEventQueue();

    final ok = await container.read(profileProvider.notifier).complete(draft);

    expect(ok, isTrue);
    expect(container.read(profileProvider).status, ProfileGateStatus.done);
    expect(repository.completeCalls, 1);
    expect(repository.fetchCalls, greaterThan(0));
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getString('${AppConfig.kOnboardingDraft}.$harnessToken'),
      isNull,
    );
  });
}
