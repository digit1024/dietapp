import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../config.dart';
import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../data/repositories/profile_repository.dart';
import '../../domain/models/goals.dart';
import '../../domain/models/user_profile.dart';
import '../consent/health_consent.dart' show healthConsentVersion;
import '../settings/settings_provider.dart';

/// Where the gate currently stands.
///
/// `unknown` is NOT "not onboarded": it means the client has not heard from the
/// server yet and has no cached answer. The gate shows a splash then, and only
/// turns it into [unavailable] after a failed fetch with no cache.
enum ProfileGateStatus { unknown, pending, done, unavailable }

/// The question-relevant state of the profile: the gate status, the server's
/// `required` flag, the last bundle, and how trustworthy the answer is.
class ProfileState {
  const ProfileState({
    this.status = ProfileGateStatus.unknown,
    this.required = false,
    this.bundle,
    this.offline = false,
    this.error,
  });

  final ProfileGateStatus status;
  final bool required;
  final ProfileBundle? bundle;

  /// A cached status is being shown because the last fetch was unreachable.
  final bool offline;

  /// Why the last load/write failed, safe to show verbatim. Null after success.
  final String? error;

  ProfileState copyWith({
    ProfileGateStatus? status,
    bool? required,
    ProfileBundle? bundle,
    bool clearBundle = false,
    bool? offline,
    String? error,
    bool clearError = false,
  }) => ProfileState(
    status: status ?? this.status,
    required: required ?? this.required,
    bundle: clearBundle ? null : (bundle ?? this.bundle),
    offline: offline ?? this.offline,
    error: clearError ? null : (error ?? this.error),
  );
}

/// The cached gate status read before `runApp`, tagged with the session token it
/// belongs to. A seed from another session is ignored, exactly like settings.
class ProfileSeed {
  const ProfileSeed({this.token, this.status = ProfileGateStatus.unknown});

  final String? token;
  final ProfileGateStatus status;
}

/// Device-local cache of the gate status only (`{token, status}`).
///
/// The profile bundle itself is never cached: body data can change on another
/// device, and the gate's offline contract only needs the last known status.
class OnboardingCache {
  const OnboardingCache();

  Future<ProfileSeed> load() async {
    final raw = (await SharedPreferences.getInstance()).getString(
      AppConfig.kOnboarding,
    );
    if (raw == null) return const ProfileSeed();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return ProfileSeed(
          token: decoded['token']?.toString(),
          status: _statusFromName(decoded['status']?.toString()),
        );
      }
    } on FormatException {
      // A corrupt blob is simply "no cached answer".
    }
    return const ProfileSeed();
  }

  Future<void> save(String? token, ProfileGateStatus status) async {
    final prefs = await SharedPreferences.getInstance();
    if (token == null || token.isEmpty) {
      await prefs.remove(AppConfig.kOnboarding);
      return;
    }
    await prefs.setString(
      AppConfig.kOnboarding,
      jsonEncode({'token': token, 'status': status.name}),
    );
  }

  Future<void> clear() async {
    try {
      await (await SharedPreferences.getInstance()).remove(
        AppConfig.kOnboarding,
      );
    } catch (_) {
      // Best-effort; a device-store failure is not fatal.
    }
  }
}

/// A resumable onboarding draft, keyed by the session token so a shared device
/// never restores one user's answers for another.
class OnboardingDraftStore {
  const OnboardingDraftStore();

  String _key(String? token) => '${AppConfig.kOnboardingDraft}.$token';

  Future<ProfileDraft?> load(String? token) async {
    if (token == null || token.isEmpty) return null;
    final raw = (await SharedPreferences.getInstance()).getString(_key(token));
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return ProfileDraft.fromJson(Map<String, dynamic>.from(decoded));
      }
    } on FormatException {
      // A corrupt draft restarts the wizard rather than blocking it.
    }
    return null;
  }

  Future<void> save(String? token, ProfileDraft draft) async {
    if (token == null || token.isEmpty) return;
    await (await SharedPreferences.getInstance()).setString(
      _key(token),
      jsonEncode(draft.toJson()),
    );
  }

  Future<void> clear(String? token) async {
    if (token == null || token.isEmpty) return;
    await (await SharedPreferences.getInstance()).remove(_key(token));
  }

  /// Sweep every draft key except the current session's. Called on logout/start
  /// so a shared device does not accumulate another user's answers.
  Future<void> clearAll({String? keepToken}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final prefix = '${AppConfig.kOnboardingDraft}.';
      final keep = keepToken == null || keepToken.isEmpty
          ? null
          : '$prefix$keepToken';
      for (final key in prefs.getKeys().toList()) {
        if (!key.startsWith(prefix) || key == keep) continue;
        await prefs.remove(key);
      }
    } catch (_) {
      // Best-effort cleanup; a device-store failure is not fatal.
    }
  }
}

ProfileGateStatus _statusFromName(String? name) => switch (name) {
  'pending' => ProfileGateStatus.pending,
  'done' => ProfileGateStatus.done,
  'unavailable' => ProfileGateStatus.unavailable,
  _ => ProfileGateStatus.unknown,
};

/// Owns the onboarding gate and the server sync of the profile bundle.
///
/// The session is watched, so signing in re-syncs and signing out drops the
/// cached status. A network failure keeps a cached `pending`/`done` answer
/// (marked [ProfileState.offline]); an `unknown` answer stays unknown and the
/// gate turns it into [ProfileGateStatus.unavailable] rather than guessing.
class ProfileNotifier extends Notifier<ProfileState> {
  ProfileNotifier([this._seed]);

  final ProfileSeed? _seed;
  bool _syncInFlight = false;
  bool _writeInFlight = false;

  String? _sessionToken;
  int _generation = 0;

  /// The last emitted state, kept so a same-token rebuild (e.g. the server URL
  /// changing) does not throw away the loaded bundle while the re-sync runs.
  ProfileState? _lastState;

  @override
  ProfileState build() {
    final session = ref.watch(authStateProvider);
    final tokenChanged = session.token != _sessionToken;
    if (tokenChanged) {
      _sessionToken = session.token;
      _generation++;
      _syncInFlight = false;
      _writeInFlight = false;
      _lastState = null;
      // Sweep every draft that does not belong to the current session. A
      // signed-out start clears them all.
      unawaited(
        _draftStore.clearAll(
          keepToken: session.isAuthenticated ? _sessionToken : null,
        ),
      );
    }
    if (!session.isAuthenticated) {
      unawaited(_cache.clear());
      unawaited(_draftStore.clearAll());
      _lastState = null;
      return const ProfileState();
    }
    if (!tokenChanged && _lastState != null) {
      // Same session, different account metadata: keep the visible answer and
      // refresh it in the background.
      Future.microtask(sync);
      return _lastState!;
    }
    final seed = _seed;
    final usable = seed != null && seed.token == session.token;
    // Non-blocking: the cached status is the first frame, the server supersedes
    // it the moment it answers.
    Future.microtask(sync);
    final initial = ProfileState(
      status: usable ? seed.status : ProfileGateStatus.unknown,
      required: true,
    );
    _lastState = initial;
    return initial;
  }

  void _emit(ProfileState next) {
    _lastState = next;
    state = next;
  }

  OnboardingCache get _cache => ref.read(onboardingCacheProvider);
  OnboardingDraftStore get _draftStore =>
      ref.read(onboardingDraftStoreProvider);

  bool _isCurrent(int generation) =>
      generation == _generation &&
      ref.read(authStateProvider).token == _sessionToken;

  /// Cache/draft writes are best-effort: a device store failure must never turn
  /// a successful server write into a reported failure.
  Future<void> _persistStatus(ProfileGateStatus status) async {
    try {
      await _cache.save(_sessionToken, status);
    } catch (_) {
      // Swallowed — the server remains authoritative.
    }
  }

  Future<void> _clearCurrentDraft() async {
    try {
      await _draftStore.clear(_sessionToken);
    } catch (_) {
      // Swallowed — a stale draft is cleaned on the next start sweep.
    }
  }

  /// Adopt the server-calculated plan into the settings state immediately, so
  /// Today's ring is correct without waiting for a relaunch or a second GET.
  void _adoptPlanGoals(ProfileBundle bundle) {
    final goals = bundle.plan?.goals.toGoals();
    if (goals == null) return;
    _adoptGoals(goals);
  }

  void _adoptGoals(Goals goals) {
    try {
      ref.read(settingsProvider.notifier).adoptGoals(goals);
    } catch (_) {
      // Best-effort: the server write already succeeded.
    }
  }

  /// Fetch the bundle. Safe to call repeatedly (re-entrancy guarded) and on
  /// every launch/sign-in; it is also the gate's Retry.
  Future<void> sync() async {
    final generation = _generation;
    if (_syncInFlight || !ref.read(isLoggedInProvider)) return;
    _syncInFlight = true;
    try {
      final bundle = await ref.read(profileRepositoryProvider).fetch();
      if (!_isCurrent(generation)) return;
      if (!bundle.hasOnboarding) {
        // A payload without the section is not evidence of "not onboarded".
        // Never fail open into Today on an incomplete response.
        _emit(
          ProfileState(
            status: ProfileGateStatus.unavailable,
            required: state.required,
            bundle: bundle,
            error:
                'The server did not report your onboarding state. Try again.',
          ),
        );
        return;
      }
      final status = bundle.isCompleted
          ? ProfileGateStatus.done
          : ProfileGateStatus.pending;
      _emit(
        ProfileState(
          status: status,
          required: bundle.onboarding.required,
          bundle: bundle,
        ),
      );
      await _persistStatus(status);
      if (status == ProfileGateStatus.done) {
        // The server says this account is already set up (possibly on another
        // device): any local draft is stale.
        await _clearCurrentDraft();
      }
    } on ApiException catch (e) {
      if (e.isUnauthorized || !_isCurrent(generation)) return;
      _applyLoadFailure(e.message, offline: e.statusCode == null);
    } catch (e) {
      if (!_isCurrent(generation)) return;
      _applyLoadFailure('Cannot check your setup', offline: true);
    } finally {
      if (generation == _generation) _syncInFlight = false;
    }
  }

  /// Gate Retry; equivalent to [sync] but reads better at the call site.
  Future<void> retry() => sync();

  void _applyLoadFailure(String message, {required bool offline}) {
    final status = state.status;
    if (status == ProfileGateStatus.pending ||
        status == ProfileGateStatus.done) {
      // Keep the cached answer; the gate can still route, just stale.
      _emit(state.copyWith(offline: offline, error: message));
    } else {
      // Unknown is not false: do not guess.
      _emit(
        ProfileState(
          status: ProfileGateStatus.unavailable,
          required: state.required,
          offline: offline,
          error: message,
        ),
      );
    }
  }

  /// Commit the draft. Returns true only when the server confirmed the write;
  /// on failure the caller must stay on the reveal and show [state.error].
  Future<bool> complete(ProfileDraft draft) async {
    if (_writeInFlight) return false;
    _writeInFlight = true;
    final generation = _generation;
    _emit(state.copyWith(clearError: true));
    try {
      final bundle = await ref.read(profileRepositoryProvider).complete(draft);
      if (!_isCurrent(generation)) return false;
      // Completion succeeded. Even a response shaped `{profile,plan}` (no
      // `onboarding`) must not re-gate the user who just finished.
      const status = ProfileGateStatus.done;
      // Adopt before emitting done so Today never renders one frame with the
      // pre-onboarding goals.
      _adoptPlanGoals(bundle);
      _emit(
        ProfileState(
          status: status,
          required: bundle.hasOnboarding
              ? bundle.onboarding.required
              : state.required,
          bundle: bundle,
        ),
      );
      await _persistStatus(status);
      await _clearCurrentDraft();
      return true;
    } on ApiException catch (e) {
      if (!_isCurrent(generation)) return false;
      if (e.code == 'already_onboarded') {
        // The account is already completed (lost response or another device).
        // Refresh the bundle, but never leave the user in a retry loop.
        await sync();
        if (!_isCurrent(generation)) return false;
        if (state.bundle != null) {
          _adoptPlanGoals(state.bundle!);
        }
        if (state.status != ProfileGateStatus.done) {
          _emit(
            state.copyWith(status: ProfileGateStatus.done, clearError: true),
          );
        }
        await _clearCurrentDraft();
        return true;
      }
      _emit(state.copyWith(error: e.message, offline: e.statusCode == null));
      return false;
    } catch (_) {
      if (!_isCurrent(generation)) return false;
      _emit(state.copyWith(error: 'Could not save your plan', offline: true));
      return false;
    } finally {
      _writeInFlight = false;
    }
  }

  /// Recompute an already-completed plan (`PUT /me/profile`). Completion is
  /// kept by the server; the gate status remains done.
  Future<bool> update(ProfileDraft draft) async {
    if (_writeInFlight) return false;
    _writeInFlight = true;
    final generation = _generation;
    _emit(state.copyWith(clearError: true));
    try {
      final bundle = await ref.read(profileRepositoryProvider).update(draft);
      if (!_isCurrent(generation)) return false;
      // A PUT keeps completion. If the response has no onboarding section, keep
      // the status we already had rather than inferring pending.
      final status = !bundle.hasOnboarding
          ? state.status
          : bundle.isCompleted
          ? ProfileGateStatus.done
          : state.status;
      // Adopt before emitting so Today sees the new targets immediately.
      _adoptPlanGoals(bundle);
      _emit(
        ProfileState(
          status: status,
          required: bundle.hasOnboarding
              ? bundle.onboarding.required
              : state.required,
          bundle: bundle,
        ),
      );
      await _persistStatus(status);
      if (status == ProfileGateStatus.done) {
        await _clearCurrentDraft();
      }
      return true;
    } on ApiException catch (e) {
      if (!_isCurrent(generation)) return false;
      _emit(state.copyWith(error: e.message, offline: e.statusCode == null));
      return false;
    } catch (_) {
      if (!_isCurrent(generation)) return false;
      _emit(state.copyWith(error: 'Could not save your plan', offline: true));
      return false;
    } finally {
      _writeInFlight = false;
    }
  }

  /// Records the consent. Returns null on success, otherwise why it failed.
  Future<String?> grantConsent() => _consentCall(() async {
    final consent = await ref
        .read(profileRepositoryProvider)
        .grantConsent(healthConsentVersion);
    return (state.bundle ?? const ProfileBundle()).withConsent(consent);
  });

  /// Withdraws the consent; the server deletes the health profile and the
  /// targets that came from it. Local answers go too. Null on success.
  Future<String?> withdrawConsent() => _consentCall(() async {
    final repository = ref.read(profileRepositoryProvider);
    await repository.withdrawConsent();
    await _clearCurrentDraft();
    _adoptGoals(const Goals());
    try {
      return await repository.fetch();
    } on ApiException {
      // Withdrawn all the same; show that rather than a failure.
      return ProfileBundle(
        onboarding: state.bundle?.onboarding ?? const OnboardingInfo(),
        healthConsent: const HealthConsent(),
      );
    }
  });

  /// Finishes setup without a health profile. Null on success.
  Future<String?> skipSetup() => _consentCall(() async {
    final bundle = await ref.read(profileRepositoryProvider).skip();
    await _clearCurrentDraft();
    return bundle;
  });

  Future<String?> _consentCall(Future<ProfileBundle> Function() call) async {
    if (_writeInFlight) return 'Still working on the last change';
    _writeInFlight = true;
    final generation = _generation;
    try {
      final bundle = await call();
      if (!_isCurrent(generation)) return null;
      final status = !bundle.hasOnboarding
          ? state.status
          : bundle.isCompleted
          ? ProfileGateStatus.done
          : ProfileGateStatus.pending;
      _emit(
        ProfileState(
          status: status,
          required: bundle.hasOnboarding
              ? bundle.onboarding.required
              : state.required,
          bundle: bundle,
        ),
      );
      await _persistStatus(status);
      return null;
    } on ApiException catch (e) {
      return e.message;
    } finally {
      _writeInFlight = false;
    }
  }

  /// Clear the profile and completion on the server, then flip the gate to
  /// pending immediately so the router can open onboarding without relaunching.
  Future<bool> reset() async {
    if (_writeInFlight) return false;
    _writeInFlight = true;
    final generation = _generation;
    _emit(state.copyWith(clearError: true));
    try {
      await ref.read(profileRepositoryProvider).reset();
      if (!_isCurrent(generation)) return false;
      // Defaults before emitting pending, so a screen that briefly remains on
      // Today cannot show the old plan.
      _adoptGoals(const Goals());
      _emit(
        ProfileState(
          status: ProfileGateStatus.pending,
          required: state.required,
        ),
      );
      await _persistStatus(ProfileGateStatus.pending);
      await _clearCurrentDraft();
      return true;
    } on ApiException catch (e) {
      if (!_isCurrent(generation)) return false;
      // Failure leaves the previous state intact: no partial reset.
      _emit(state.copyWith(error: e.message, offline: e.statusCode == null));
      return false;
    } catch (_) {
      if (!_isCurrent(generation)) return false;
      _emit(state.copyWith(error: 'Could not reset your setup', offline: true));
      return false;
    } finally {
      _writeInFlight = false;
    }
  }
}

final profileProvider = NotifierProvider<ProfileNotifier, ProfileState>(
  ProfileNotifier.new,
);

/// The last bundle, for screens (Settings plan, Today's legacy prompt) that
/// only need the data. Null until the first successful fetch.
final profileBundleProvider = Provider<ProfileBundle?>(
  (ref) => ref.watch(profileProvider).bundle,
);

/// The gate status alone, watched by the router.
final profileGateProvider = Provider<ProfileGateStatus>(
  (ref) => ref.watch(profileProvider).status,
);

final onboardingCacheProvider = Provider<OnboardingCache>(
  (ref) => const OnboardingCache(),
);

final onboardingDraftStoreProvider = Provider<OnboardingDraftStore>(
  (ref) => const OnboardingDraftStore(),
);
