import 'dart:async';

import 'package:dietapp/config.dart';
import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/data/repositories/settings_repository.dart';
import 'package:dietapp/domain/models/goals.dart';
import 'package:dietapp/domain/models/user_preferences.dart';
import 'package:dietapp/domain/models/user_settings.dart';
import 'package:dietapp/features/settings/settings_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_harness.dart';

/// A repository whose fetches stay pending until the test completes them, so a
/// session switch can be forced *while* the first user's sync is in flight.
class _DeferredSettingsRepository implements SettingsRepository {
  final List<Completer<UserSettings>> fetches = [];

  @override
  Future<UserSettings> fetch() {
    final completer = Completer<UserSettings>();
    fetches.add(completer);
    return completer.future;
  }

  @override
  Future<UserSettings> save({
    Goals? goals,
    Map<String, dynamic>? preferences,
  }) async => const UserSettings();
}

/// The sync contract of [SettingsNotifier]: server first, cache as the
/// offline fallback, staleness flagged, seeds scoped to their session, and a
/// failed save never applied as if it had succeeded.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const session = AuthState(baseUrl: 'http://test.local', token: harnessToken);

  ProviderContainer buildContainer({
    SettingsRepository? settings,
    SettingsSeed? seed,
    AuthState? authState,
  }) {
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(
      overrides: [
        authStorageProvider.overrideWithValue(MemoryAuthStorage()),
        authStateProvider.overrideWith(
          () => AuthNotifier(authState ?? session),
        ),
        settingsRepositoryProvider.overrideWithValue(
          settings ?? EchoSettingsRepository(),
        ),
        if (seed != null)
          settingsProvider.overrideWith(() => SettingsNotifier(seed)),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('the server copy supersedes the cached seed on sync', () async {
    final container = buildContainer(
      settings: EchoSettingsRepository(goals: const Goals(calorieGoal: 2600)),
      seed: const SettingsSeed(
        token: harnessToken,
        goals: Goals(calorieGoal: 2200),
      ),
    );
    // build() is synchronous: the cached seed renders on the first frame.
    expect(container.read(goalsProvider).calorieGoal, 2200);
    await pumpEventQueue();
    expect(container.read(goalsProvider).calorieGoal, 2600);
    final state = container.read(settingsProvider);
    expect(state.syncing, isFalse);
    expect(state.offline, isFalse);
  });

  test(
    'a connectivity failure keeps the cached goals and flags offline',
    () async {
      final failing = MockSettingsRepository();
      when(() => failing.fetch())
          .thenThrow(ApiException('Cannot reach the server (network or URL)'));
      final container = buildContainer(
        settings: failing,
        seed: const SettingsSeed(
          token: harnessToken,
          goals: Goals(calorieGoal: 2200),
        ),
      );
      // Providers are lazy: read once so build() runs and schedules the sync.
      expect(container.read(settingsProvider).syncing, isTrue);
      await pumpEventQueue();
      final state = container.read(settingsProvider);
      expect(state.goals.calorieGoal, 2200);
      expect(state.offline, isTrue);
      expect(container.read(settingsOfflineProvider), isTrue);
    },
  );

  test(
    'a server error keeps the cached goals without claiming offline',
    () async {
      final failing = MockSettingsRepository();
      when(() => failing.fetch())
          .thenThrow(ApiException('Server returned 500', statusCode: 500));
      final container = buildContainer(
        settings: failing,
        seed: const SettingsSeed(
          token: harnessToken,
          goals: Goals(calorieGoal: 2200),
        ),
      );
      container.read(settingsProvider); // kick build() -> schedules the sync
      await pumpEventQueue();
      final state = container.read(settingsProvider);
      expect(state.goals.calorieGoal, 2200);
      expect(state.offline, isFalse);
    },
  );

  test("a seed cached under another session's token is ignored", () async {
    // User switch on a shared device: the previous user's cached goals must
    // not flash for the new session — defaults render until the sync lands.
    final container = buildContainer(
      seed: const SettingsSeed(
        token: 'some-other-user-token',
        goals: Goals(calorieGoal: 4321),
      ),
    );
    expect(container.read(goalsProvider).calorieGoal, 2000);
    await pumpEventQueue();
    expect(container.read(goalsProvider).calorieGoal, 2000);
  });

  test(
    'a sync from user A cannot write into user B after a runtime switch',
    () async {
      // The provider is NOT recreated when build() re-runs, so an in-flight
      // fetch started under A survives the switch to B. Its result must be
      // discarded — neither shown to B nor written to B's cache.
      final repo = _DeferredSettingsRepository();
      final container = buildContainer(settings: repo);
      final sub = container.listen(settingsProvider, (_, _) {});
      addTearDown(sub.close);

      await pumpEventQueue();
      expect(repo.fetches, hasLength(1)); // A's fetch is pending

      await container
          .read(authStateProvider.notifier)
          .signIn(baseUrl: 'http://test.local', token: 'token-b');
      await pumpEventQueue();
      // B's own sync must not be suppressed by A's still-pending guard.
      expect(repo.fetches, hasLength(2));

      // A's response arrives now. It must not become B's state or cache.
      repo.fetches[0].complete(
        const UserSettings(goals: Goals(calorieGoal: 9999)),
      );
      await pumpEventQueue();
      expect(container.read(goalsProvider).calorieGoal, 2000); // B's defaults
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AppConfig.kGoals), isNull);

      // B's own response is the only one applied and cached.
      repo.fetches[1].complete(
        const UserSettings(goals: Goals(calorieGoal: 2100)),
      );
      await pumpEventQueue();
      expect(container.read(goalsProvider).calorieGoal, 2100);
      expect(prefs.getString(AppConfig.kGoals), contains('2100'));
    },
  );

  test('signed out: device defaults and no server call', () async {
    final repo = MockSettingsRepository();
    final container = buildContainer(
      settings: repo,
      authState: const AuthState(baseUrl: 'http://test.local'),
      seed: const SettingsSeed(
        token: harnessToken,
        goals: Goals(calorieGoal: 2200),
      ),
    );
    container.read(settingsProvider); // kick build(); signed-out must not sync
    await pumpEventQueue();
    expect(container.read(goalsProvider).calorieGoal, 2000);
    verifyNever(() => repo.fetch());
  });

  test(
    'save() reports failure, keeps the previous goals and sets the error',
    () async {
      final repo = MockSettingsRepository();
      when(() => repo.fetch()).thenAnswer((_) async => const UserSettings());
      when(
        () => repo.save(
          goals: any(named: 'goals'),
          preferences: any(named: 'preferences'),
        ),
      ).thenThrow(ApiException('Server returned 500', statusCode: 500));
      final container = buildContainer(settings: repo);
      await pumpEventQueue();

      final ok = await container
          .read(settingsProvider.notifier)
          .save(goals: const Goals(calorieGoal: 1800));
      expect(ok, isFalse);
      final state = container.read(settingsProvider);
      expect(state.goals.calorieGoal, 2000); // NOT applied
      expect(state.error, 'Server returned 500');
      expect(state.saving, isFalse);
      expect(
        state.offline,
        isFalse,
      ); // the server answered — not a connectivity loss
    },
  );

  test('save() adopts the server echo and clears the error', () async {
    final container = buildContainer();
    await pumpEventQueue();

    final ok = await container
        .read(settingsProvider.notifier)
        .save(goals: const Goals(calorieGoal: 1800));
    expect(ok, isTrue);
    expect(container.read(goalsProvider).calorieGoal, 1800);
    expect(container.read(settingsProvider).error, isNull);
  });

  test(
    'themeModeProvider maps the cached preference before any sync',
    () async {
      final container = buildContainer(
        settings: EchoSettingsRepository(
          preferences: const UserPreferences(themeMode: 'dark'),
        ),
        seed: const SettingsSeed(
          token: harnessToken,
          preferences: UserPreferences(themeMode: 'dark'),
        ),
      );
      // From the cache seed synchronously — this is what prevents a theme
      // flash on startup.
      expect(container.read(themeModeProvider), ThemeMode.dark);
      await pumpEventQueue();
      expect(container.read(themeModeProvider), ThemeMode.dark);
    },
  );

  test('themeModeProvider degrades unknown values to system', () async {
    final container = buildContainer(
      seed: const SettingsSeed(
        token: harnessToken,
        preferences: UserPreferences(),
      ),
    );
    expect(container.read(themeModeProvider), ThemeMode.system);
  });

  test('a plan adopted during an in-flight GET is not overwritten', () async {
    // The onboarding flow adopts the server-calculated goals immediately so
    // Today's ring is right. A settings GET that started before that adoption
    // must not land afterwards and restore the older targets.
    final repository = _DeferredSettingsRepository();
    final container = buildContainer(
      settings: repository,
      seed: const SettingsSeed(
        token: harnessToken,
        goals: Goals(calorieGoal: 2000),
      ),
    );
    container.read(settingsProvider);
    await pumpEventQueue();
    expect(repository.fetches, hasLength(1));

    container
        .read(settingsProvider.notifier)
        .adoptGoals(const Goals(calorieGoal: 1720, proteinGoal: 129));
    expect(container.read(goalsProvider).calorieGoal, 1720);

    // The pre-adoption GET finally answers with the old row.
    repository.fetches.single.complete(
      const UserSettings(goals: Goals(calorieGoal: 2000)),
    );
    await pumpEventQueue();

    expect(container.read(goalsProvider).calorieGoal, 1720);
    expect(container.read(goalsProvider).proteinGoal, 129);
  });
}
