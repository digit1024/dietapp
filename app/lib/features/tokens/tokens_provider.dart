import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../data/repositories/tokens_repository.dart';
import '../../domain/models/personal_access_token.dart';

/// The number of tokens shown per page. Matches the server default (max 100) so
/// the pager's `page * limit` lines up with what the server returned.
const tokensPageSize = 50;

/// The current list page. Riverpod 3: a `Notifier`, never `StateProvider`.
///
/// `autoDispose` ties this to the mounted tokens screen, so a page number cannot
/// outlive a logout/login (a different user must not land on page 3 of an empty
/// list). Re-opening the screen rebuilds from the default first page.
class TokensPage extends Notifier<int> {
  @override
  int build() => 1;

  void setPage(int page) {
    if (page < 1 || page == state) return;
    state = page;
  }

  /// Back to the first page — after a create (newest first) or a revoke-all the
  /// visible result set changes shape, so an old page number is meaningless.
  void reset() => state = 1;
}

final tokensPageProvider = NotifierProvider.autoDispose<TokensPage, int>(
  TokensPage.new,
);

/// The tokens for [page]. `autoDispose.family` keeps per-page state from
/// accumulating; refresh with `ref.invalidate(tokensListProvider)`.
final tokensListProvider = FutureProvider.autoDispose
    .family<PersonalAccessTokenPage, int>(
      (ref, page) => ref
          .watch(tokensRepositoryProvider)
          .list(page: page, limit: tokensPageSize),
    );

/// Outcome of a token mutation. On failure, [error] is safe to show verbatim and
/// [errorCode] carries the server's stable machine token (`bad_current_password`,
/// `token_limit_exceeded`, `rate_limited`, `validation_error`) so the UI can
/// render the right inline message — in particular a wrong current password must
/// NOT be treated as a session failure.
class TokensActionState {
  const TokensActionState({this.error, this.errorCode, this.limit});

  final String? error;
  final String? errorCode;

  /// The active-token cap from a `token_limit_exceeded` refusal, when present.
  final int? limit;
}

/// Create / revoke / revoke-all actions.
///
/// Every successful mutation invalidates the list with `ref.invalidate` (never
/// `ref.refresh`), so the on-screen value is kept while the fresh page loads.
/// A 401 has already ended the session in the Dio interceptor before it surfaces
/// here; a 403 `bad_current_password` is deliberately local to the create form.
class TokensActions extends Notifier<TokensActionState> {
  @override
  TokensActionState build() => const TokensActionState();

  int? _limitOf(ApiException e) {
    final value = e.details['limit'];
    return value is num ? value.toInt() : null;
  }

  String? _effectiveCode(ApiException e) =>
      e.code ??
      switch (e.statusCode) {
        403 => 'bad_current_password',
        409 => 'token_limit_exceeded',
        429 => 'rate_limited',
        _ => null,
      };

  String _messageFor(ApiException e) => switch (_effectiveCode(e)) {
    'bad_current_password' => 'Current password is incorrect',
    'token_limit_exceeded' =>
      _limitOf(e) == null
          ? 'Token limit reached — revoke one to make room.'
          : 'Token limit reached (${_limitOf(e)}). Revoke one to make room.',
    'rate_limited' => 'Too many attempts — retry later.',
    // 422 validation and other refusals carry a human-readable server message.
    _ => e.message,
  };

  /// Mints a token. Returns the created token (with its one-time plaintext) on
  /// success, or `null` on failure with [state] describing why. The plaintext is
  /// returned to the caller for the show-once panel; it is never stored here.
  Future<PersonalAccessTokenCreated?> create({
    required String name,
    required String currentPassword,
  }) async {
    try {
      final created = await ref
          .read(tokensRepositoryProvider)
          .create(name: name, currentPassword: currentPassword);
      ref.invalidate(tokensListProvider);
      ref.read(tokensPageProvider.notifier).reset();
      state = const TokensActionState();
      return created;
    } on ApiException catch (e) {
      state = TokensActionState(
        error: _messageFor(e),
        errorCode: _effectiveCode(e),
        limit: _limitOf(e),
      );
      return null;
    }
  }

  /// Revokes one token. Returns true on success (including an idempotent already-
  /// revoked 204).
  Future<bool> revoke(int id) async {
    try {
      await ref.read(tokensRepositoryProvider).revoke(id);
      ref.invalidate(tokensListProvider);
      state = const TokensActionState();
      return true;
    } on ApiException catch (e) {
      state = TokensActionState(
        error: _messageFor(e),
        errorCode: _effectiveCode(e),
      );
      return false;
    }
  }

  /// Revokes every active token; returns the count revoked, or `null` on failure.
  Future<int?> revokeAll() async {
    try {
      final revoked = await ref.read(tokensRepositoryProvider).revokeAll();
      ref.invalidate(tokensListProvider);
      ref.read(tokensPageProvider.notifier).reset();
      state = const TokensActionState();
      return revoked;
    } on ApiException catch (e) {
      state = TokensActionState(
        error: _messageFor(e),
        errorCode: _effectiveCode(e),
      );
      return null;
    }
  }
}

final tokensActionsProvider =
    NotifierProvider<TokensActions, TokensActionState>(TokensActions.new);
