import '../../core/api/api_exception.dart';

/// Six digits; what the server accepts and the mails contain.
final emailCodePattern = RegExp(r'^[0-9]{6}$');

const emailCodeInvalidMessage = 'Enter the 6 digits from the email.';

/// Failures of the email-code flows in words the user can act on.
String emailErrorMessage(ApiException e) => switch (e.code) {
  'invalid_code' => 'That code is wrong or no longer valid. Ask for a new one.',
  'code_cooldown' => 'Wait a minute before asking for another code.',
  'invalid_email' || 'email_required' => 'Enter a valid email address.',
  'mail_disabled' =>
    'This server cannot send email. Ask its administrator for help.',
  'bad_current_password' => 'The password is not correct.',
  'conflict' => 'This address already belongs to another account.',
  'rate_limited' => 'Too many attempts. Try again in a few minutes.',
  'weak_password' => 'Password must be at least 8 characters.',
  _ when e.statusCode == 404 || e.statusCode == 405 =>
    'This server does not support this yet.',
  _ => e.message,
};
