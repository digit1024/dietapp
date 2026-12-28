import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../domain/models/user_profile.dart';

/// The caller's own onboarding/profile/plan surface over HTTP.
///
/// Everything under `/api/v1/me/profile` and `/api/v1/me/onboarding` is
/// self-scoped; the admin surface never sees any of it. Request bodies are the
/// bare snake_case draft shape from [ProfileDraft.toBody], and the server is
/// authoritative for the calculated plan (preview and commit share the same
/// implementation server-side).
class ProfileRepository {
  ProfileRepository(this._client);

  final ApiClient _client;

  Future<ProfileBundle> fetch() async =>
      ProfileBundle.fromJson(await _client.getMap('/api/v1/me/profile'));

  /// Read-only calculation for the reveal. Writes nothing; returns the same
  /// `profile`/`plan` shape without an `onboarding` section.
  Future<ProfileBundle> preview(ProfileDraft draft) async =>
      ProfileBundle.fromJson(
        await _client.postMap(
          '/api/v1/me/onboarding/preview',
          body: draft.toBody(),
        ),
      );

  /// Atomic completion: profile + calculated goals + the completion flag.
  Future<ProfileBundle> complete(ProfileDraft draft) async =>
      ProfileBundle.fromJson(
        await _client.postMap('/api/v1/me/onboarding', body: draft.toBody()),
      );

  /// Recomputes an already-completed plan; never changes completion.
  Future<ProfileBundle> update(ProfileDraft draft) async =>
      ProfileBundle.fromJson(
        await _client.putMap('/api/v1/me/profile', body: draft.toBody()),
      );

  /// Records explicit consent to the consent text [version].
  Future<HealthConsent> grantConsent(String version) async =>
      HealthConsent.fromJson(
        await _client.postMap(
          '/api/v1/me/health-consent',
          body: {'version': version},
        ),
      );

  /// Withdraws the consent and deletes the health profile. 204.
  Future<void> withdrawConsent() =>
      _client.deleteForEmpty('/api/v1/me/health-consent');

  /// Finishes setup without a health profile.
  Future<ProfileBundle> skip() async => ProfileBundle.fromJson(
    await _client.postMap('/api/v1/me/onboarding/skip'),
  );

  /// Removes the profile and completion flag, restoring default goals. 204.
  Future<void> reset() => _client.postForEmpty('/api/v1/me/onboarding/reset');
}

final profileRepositoryProvider = Provider<ProfileRepository>(
  (ref) => ProfileRepository(ref.watch(apiClientProvider)),
);
