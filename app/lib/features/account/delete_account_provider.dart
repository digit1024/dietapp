import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../data/repositories/auth_repository.dart';
import 'local_account_data.dart';

class DeleteAccountState {
  const DeleteAccountState({this.busy = false, this.error});

  final bool busy;

  /// Why the last attempt failed, safe to show verbatim.
  final String? error;
}

/// `POST /api/v1/me/delete`, then forgets the account on this device.
class DeleteAccountController extends Notifier<DeleteAccountState> {
  @override
  DeleteAccountState build() => const DeleteAccountState();

  /// Clears a previous attempt's error when the dialog opens again.
  void reset() => state = const DeleteAccountState();

  /// Returns true only when the server confirmed the deletion. On false the
  /// account still exists, nothing local was touched and [state] says why.
  Future<bool> delete(String currentPassword) async {
    if (state.busy) return false;
    if (currentPassword.isEmpty) {
      state = const DeleteAccountState(error: 'Enter your current password');
      return false;
    }
    state = const DeleteAccountState(busy: true);
    // Asked for first: after a restart only the token is known, and once the
    // account is gone the server can no longer say whose it was.
    final username = await _username();
    try {
      await ref.read(authRepositoryProvider).deleteAccount(currentPassword);
    } on ApiException catch (e) {
      state = DeleteAccountState(error: _message(e));
      return false;
    }
    final auth = ref.read(authStateProvider.notifier);
    await auth.forgetUsername(username);
    // Sign out BEFORE clearing: ending the session discards settings syncs that
    // are still in flight and would write the caches again.
    await auth.signOut();
    await clearLocalAccountData(username);
    state = const DeleteAccountState();
    return true;
  }

  Future<String> _username() async {
    final known = ref.read(authStateProvider).username;
    if (known.isNotEmpty) return known;
    try {
      return (await ref.read(authRepositoryProvider).me()).username;
    } on ApiException {
      // The last name this server confirmed; the deletion reports its own error.
      return ref.read(authStateProvider).rememberedUsername;
    }
  }

  String _message(ApiException e) {
    if (e.code == 'rate_limited' || e.statusCode == 429) {
      return 'Too many attempts. Try again in a few minutes.';
    }
    if (e.code == 'invalid_state') {
      return 'You are the only administrator of this server. Make another '
          'account an administrator first, then try again.';
    }
    // A self-hosted server older than this feature.
    if (e.statusCode == 404 || e.statusCode == 405) {
      return 'This server cannot delete accounts from the app yet. Ask its '
          'administrator to delete your account.';
    }
    return e.message;
  }
}

final deleteAccountProvider =
    NotifierProvider<DeleteAccountController, DeleteAccountState>(
      DeleteAccountController.new,
    );
