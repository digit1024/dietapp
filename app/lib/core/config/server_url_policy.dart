import 'package:flutter/foundation.dart';

/// Which server URLs this build may talk to.
///
/// Native RELEASE builds are HTTPS only: the password, the bearer token and
/// health data must never cross a network in the clear. The Android manifest
/// says the same (`usesCleartextTraffic="false"`), but Dart sockets do not
/// honour that attribute, so the rule is enforced here as well. Debug and
/// profile builds keep plain HTTP for a local dev server, and on web the bundle
/// is same-origin, so there is no URL to check.

/// Shown wherever a URL is entered, and for a stored one.
const httpsRequiredMessage =
    'This app only connects over HTTPS. Use a server address that starts with '
    'https://';

/// Lets a test run the release rule in a debug build. Always reset it to null.
@visibleForTesting
bool? debugHttpsOnlyOverride;

bool get httpsOnly => debugHttpsOnlyOverride ?? (kReleaseMode && !kIsWeb);

/// Why [url] cannot be used as a server origin in this build, or `null` when it
/// is acceptable.
String? serverUrlError(String url) {
  if (!httpsOnly) return null;
  final uri = Uri.tryParse(url.trim());
  final ok = uri != null && uri.isScheme('https') && uri.host.isNotEmpty;
  return ok ? null : httpsRequiredMessage;
}
