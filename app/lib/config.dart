import 'package:flutter/foundation.dart';

/// App-wide constants: the display name, the default API origin and the
/// namespaced keys used to persist state in `shared_preferences`.
class AppConfig {
  const AppConfig._();

  static const appName = 'Diet Tracker';

  /// On web the bundle is served *by* the FastAPI server (`server/static/`, see
  /// `scripts/build_app.sh`), so the API is same-origin and the base URL is
  /// empty. Native targets need an absolute origin: the Android emulator
  /// reaches the host machine at `10.0.2.2`, and 8000 is the uvicorn/Docker
  /// default port. Override at build time with
  /// `--dart-define=DIET_SERVER=http://<host>:8000`.
  static String get defaultServer => kIsWeb
      ? ''
      : const String.fromEnvironment(
          'DIET_SERVER',
          defaultValue: 'http://10.0.2.2:8000',
        );

  static const kToken = 'dietapp.token';
  static const kServer = 'dietapp.server';

  /// Offline read-through caches of the server-owned settings (B3): the daily
  /// goals blob and the preferences blob (language/theme/units/week start).
  static const kGoals = 'dietapp.goals';
  static const kPreferences = 'dietapp.preferences';
}
