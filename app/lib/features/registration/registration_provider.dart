import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../data/repositories/account_email_repository.dart';
import '../../data/repositories/auth_repository.dart';

/// Which view the registration screen is showing.
///
/// [unavailable] is a status read that FAILED. It must never be rendered as
/// "an administrator disabled it": a 404/DNS/TLS problem cannot prove the
/// switch is off, so that answer keeps its own copy and a Retry.
enum RegistrationStatus { loading, enabled, disabled, unavailable }

/// The form fields, in the order a submit failure walks them when it has to
/// move focus to the first invalid one.
enum RegistrationField { username, email, password, confirmPassword }

/// What a submit attempt produced.
enum RegistrationSubmitOutcome {
  /// `201`: the account exists in `pending` state and the screen navigates on.
  registered,

  /// `201` with automatic approval: the account can sign in right away.
  active,

  /// `201`, but the account needs the code that was just sent by email.
  needsCode,

  /// Client-side validation stopped the request; nothing was sent.
  invalid,

  /// The server (or the network) rejected it; the form stays filled in.
  failed,
}

// Copy that also appears in docs/REGISTRATION_FLOWS.md §8. Constants so the
// screen, the provider and the tests cannot drift apart.

/// The neutral "off" state — an admin decision, not a user failure.
const registrationDisabledMessage =
    'An administrator has disabled self-registration on this server. '
    'Ask the administrator to enable it or create an account for you.';

/// A status read that could not reach the server.
const registrationStatusFailedMessage =
    'The server could not be reached. Check the server URL or your connection, '
    'then try again.';

/// The race: status said enabled, but the route is gone by the time we submit.
const registrationDisabledDuringSubmitMessage =
    'Registration was disabled while you were filling out the form.';

const registrationUsernameTakenMessage =
    'That username is taken. Choose another.';
const registrationEmailTakenMessage = 'That email is already in use.';
const registrationWeakPasswordMessage =
    'Password must be at least 8 characters.';
const registrationInvalidUsernameMessage =
    'Use 3–32 characters. Start with a letter or number; letters, numbers, '
    'dot, dash and underscore are allowed after that.';
const registrationInvalidEmailMessage = 'Enter a valid email address.';
const registrationPasswordMismatchMessage = 'Passwords do not match.';
const registrationRateLimitedMessage =
    'Too many attempts. Try again in a few minutes.';
const registrationValidationMessage =
    'Some details were not accepted. Check the form and try again.';
const registrationNetworkMessage =
    'Couldn’t reach the server. Check your connection and try again.';

/// Everything the registration screen renders from.
class RegistrationState {
  const RegistrationState({
    this.status = RegistrationStatus.loading,
    this.statusMessage,
    this.busy = false,
    this.error,
    this.fieldErrors = const {},
    this.disabledDuringSubmit = false,
    this.needsApproval = true,
    this.emailVerification = false,
    this.passwordReset = false,
  });

  final RegistrationStatus status;

  /// What the server said about new accounts; only the copy depends on it. What
  /// really happens next is decided by the status of the created account.
  final bool needsApproval;

  /// The server wants a proven address, so the email field is required.
  final bool emailVerification;

  /// The server can send mail; only the note about passwords depends on it.
  final bool passwordReset;

  /// Secondary diagnostic for a failed status read (the server's own message,
  /// when it answered at all). Never says registration is disabled.
  final String? statusMessage;

  /// A submit is in flight; the button is disabled and no second request may
  /// start.
  final bool busy;

  /// Submit-level failure: rate limit, server error, network. Field-specific
  /// failures live in [fieldErrors] instead.
  final String? error;

  final Map<RegistrationField, String> fieldErrors;

  /// Status was enabled when the form opened, but the server rejected the
  /// submit as an unknown path — an admin disabled registration meanwhile. The
  /// screen shows the disabled view (with the race copy), not a generic error.
  final bool disabledDuringSubmit;

  /// The first field to focus after a failed submit, in form order.
  RegistrationField? get firstInvalidField {
    for (final field in RegistrationField.values) {
      if (fieldErrors.containsKey(field)) return field;
    }
    return null;
  }

  RegistrationState copyWith({
    RegistrationStatus? status,
    String? statusMessage,
    bool clearStatusMessage = false,
    bool? busy,
    String? error,
    bool clearError = false,
    Map<RegistrationField, String>? fieldErrors,
    bool? disabledDuringSubmit,
    bool? needsApproval,
    bool? emailVerification,
    bool? passwordReset,
  }) => RegistrationState(
    status: status ?? this.status,
    statusMessage: clearStatusMessage
        ? null
        : (statusMessage ?? this.statusMessage),
    busy: busy ?? this.busy,
    error: clearError ? null : (error ?? this.error),
    fieldErrors: fieldErrors ?? this.fieldErrors,
    disabledDuringSubmit: disabledDuringSubmit ?? this.disabledDuringSubmit,
    needsApproval: needsApproval ?? this.needsApproval,
    emailVerification: emailVerification ?? this.emailVerification,
    passwordReset: passwordReset ?? this.passwordReset,
  );
}

class RegistrationController extends Notifier<RegistrationState> {
  @override
  RegistrationState build() => const RegistrationState();

  AuthRepository get _repo => ref.read(authRepositoryProvider);

  /// Read from the session, not from the widget: registration always targets
  /// the server the app is configured for, and a token is never attached.
  String get _baseUrl => ref.read(authStateProvider).baseUrl;

  /// `GET /api/v1/registration/status` — on entry and on Retry.
  Future<void> checkStatus() async {
    state = state.copyWith(
      status: RegistrationStatus.loading,
      clearStatusMessage: true,
      clearError: true,
      fieldErrors: const {},
      disabledDuringSubmit: false,
    );
    try {
      final flag = await _repo.registrationStatus(_baseUrl);
      state = state.copyWith(
        needsApproval: flag.needsApproval,
        emailVerification: flag.emailVerification,
        passwordReset: flag.passwordReset,
        status: flag.enabled
            ? RegistrationStatus.enabled
            : RegistrationStatus.disabled,
      );
    } on ApiException catch (e) {
      state = state.copyWith(
        status: RegistrationStatus.unavailable,
        // A failure with a status code means the server DID answer; keep its
        // explanation as a secondary line. No status code = never reached it,
        // and there is nothing truthful to add beyond the fixed copy.
        statusMessage: e.statusCode == null ? null : e.message,
      );
    } catch (_) {
      state = state.copyWith(status: RegistrationStatus.unavailable);
    }
  }

  /// `POST /api/v1/register`. Validates first (nothing is sent when a field is
  /// invalid), then maps failures onto the field or banner that explains them.
  ///
  /// The screen keeps the typed values; this never clears them.
  Future<RegistrationSubmitOutcome> submit({
    required String username,
    required String email,
    required String password,
    required String confirmPassword,
  }) async {
    if (state.busy) return RegistrationSubmitOutcome.failed;

    final errors = validateRegistrationForm(
      username: username,
      email: email,
      password: password,
      confirmPassword: confirmPassword,
      emailRequired: state.emailVerification,
    );
    if (errors.isNotEmpty) {
      state = state.copyWith(
        fieldErrors: errors,
        clearError: true,
        clearStatusMessage: true,
      );
      return RegistrationSubmitOutcome.invalid;
    }

    state = state.copyWith(
      busy: true,
      clearError: true,
      clearStatusMessage: true,
      fieldErrors: const {},
    );
    try {
      if (state.emailVerification) {
        await ref
            .read(accountEmailRepositoryProvider)
            .register(
              baseUrl: _baseUrl,
              username: username.trim(),
              password: password,
              email: email,
            );
        state = state.copyWith(busy: false);
        return RegistrationSubmitOutcome.needsCode;
      }
      final created = await _repo.register(
        baseUrl: _baseUrl,
        username: username.trim(),
        password: password,
        email: email.trim(),
      );
      state = state.copyWith(busy: false);
      return created.status == 'active'
          ? RegistrationSubmitOutcome.active
          : RegistrationSubmitOutcome.registered;
    } on ApiException catch (e) {
      _applySubmitError(e);
      return RegistrationSubmitOutcome.failed;
    } catch (_) {
      state = state.copyWith(busy: false, error: registrationNetworkMessage);
      return RegistrationSubmitOutcome.failed;
    }
  }

  /// Re-checks ONE field and merges the answer into [fieldErrors], leaving every
  /// other field's verdict alone (blur and keystroke refresh, not a submit).
  ///
  /// The screen calls this for a field it already shows; it must never make an
  /// untouched field start reporting.
  void validateField(
    RegistrationField field, {
    required String username,
    required String email,
    required String password,
    required String confirmPassword,
  }) {
    final message = validateRegistrationField(
      field: field,
      username: username,
      email: email,
      password: password,
      confirmPassword: confirmPassword,
      emailRequired: state.emailVerification,
    );
    final current = state.fieldErrors[field];
    if (current == message) return;

    final next = Map<RegistrationField, String>.from(state.fieldErrors);
    if (message == null) {
      next.remove(field);
    } else {
      next[field] = message;
    }
    state = state.copyWith(fieldErrors: next);
  }

  /// Drops one field's error while the user edits it. A still-invalid value is
  /// reported again on the next blur or submit, never mid-keystroke
  /// (docs/REGISTRATION_FLOWS.md §4.2).
  void clearFieldError(RegistrationField field) {
    if (!state.fieldErrors.containsKey(field)) return;
    final next = Map<RegistrationField, String>.from(state.fieldErrors)
      ..remove(field);
    state = state.copyWith(fieldErrors: next);
  }

  void _applySubmitError(ApiException e) {
    final status = e.statusCode;

    // The server hides `/register` entirely while registration is disabled, so
    // a submit that used to work now answers like an unknown path. That is the
    // race, not a generic failure: show the disabled state.
    if (status == 404 || status == 405) {
      state = const RegistrationState(
        status: RegistrationStatus.disabled,
        disabledDuringSubmit: true,
      );
      return;
    }

    if (status == 409 || e.code == 'conflict') {
      // The server names the offending field in `details.field`; without it,
      // assume the username — it is the unique field every signup sends.
      final emailClash = e.details['field']?.toString() == 'email';
      final field = emailClash
          ? RegistrationField.email
          : RegistrationField.username;
      final message = emailClash
          ? registrationEmailTakenMessage
          : registrationUsernameTakenMessage;
      state = state.copyWith(
        busy: false,
        clearError: true,
        fieldErrors: {field: message},
      );
      return;
    }

    if (e.code == 'weak_password') {
      state = state.copyWith(
        busy: false,
        clearError: true,
        fieldErrors: {
          RegistrationField.password: registrationWeakPasswordMessage,
        },
      );
      return;
    }

    if (e.code == 'invalid_email' || e.code == 'email_required') {
      state = state.copyWith(
        busy: false,
        clearError: true,
        fieldErrors: {RegistrationField.email: registrationInvalidEmailMessage},
      );
      return;
    }

    // Used up for the day: "in a few minutes" would be untrue.
    if (e.code == 'signup_limit_reached' || e.code == 'mail_limit_reached') {
      state = state.copyWith(busy: false, error: e.message);
      return;
    }

    if (e.code == 'rate_limited' || status == 429) {
      state = state.copyWith(
        busy: false,
        error: registrationRateLimitedMessage,
      );
      return;
    }

    if (e.code == 'validation_error' || status == 422 || status == 400) {
      state = state.copyWith(busy: false, error: registrationValidationMessage);
      return;
    }

    // No status code: the request never reached the server.
    state = state.copyWith(
      busy: false,
      error: status == null ? registrationNetworkMessage : e.message,
    );
  }
}

final registrationControllerProvider =
    NotifierProvider<RegistrationController, RegistrationState>(
      RegistrationController.new,
    );

/// The client half of the form rules (docs/REGISTRATION_FLOWS.md §4.1). The
/// username/email shapes mirror the server's `USERNAME_RE`/`EMAIL_RE` so a
/// client-side pass is never a server-side failure just for shape reasons.
///
/// Passwords are compared as typed, never trimmed: a space is a legal
/// character and silently stripping it would change the credential.
///
/// One field at a time: the screen's blur and keystroke handling touch a single
/// field, so it can never rewrite another field's verdict. Returns `null` when
/// the field is accepted.
String? validateRegistrationField({
  required RegistrationField field,
  required String username,
  required String email,
  required String password,
  required String confirmPassword,
  bool emailRequired = false,
}) => switch (field) {
  RegistrationField.username =>
    _usernamePattern.hasMatch(username.trim())
        ? null
        : registrationInvalidUsernameMessage,
  RegistrationField.email => _emailError(email, required: emailRequired),
  RegistrationField.password =>
    password.length < 8 ? registrationWeakPasswordMessage : null,
  RegistrationField.confirmPassword =>
    confirmPassword == password ? null : registrationPasswordMismatchMessage,
};

/// Unless the server requires it, only a non-empty value has to look like one.
String? _emailError(String email, {required bool required}) {
  final address = email.trim();
  if (address.isEmpty && !required) return null;
  if (address.length > 254 || !_emailPattern.hasMatch(address)) {
    return registrationInvalidEmailMessage;
  }
  return null;
}

/// The whole form, in [RegistrationField] order. Submit only: the screen
/// re-checks individual fields as they are left or edited.
Map<RegistrationField, String> validateRegistrationForm({
  required String username,
  required String email,
  required String password,
  required String confirmPassword,
  bool emailRequired = false,
}) {
  final errors = <RegistrationField, String>{};
  for (final field in RegistrationField.values) {
    final message = validateRegistrationField(
      field: field,
      username: username,
      email: email,
      password: password,
      confirmPassword: confirmPassword,
      emailRequired: emailRequired,
    );
    if (message != null) errors[field] = message;
  }
  return errors;
}

final _usernamePattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]{2,31}$');
final _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
