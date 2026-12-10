/// Server-backed UI preferences — the `preferences` object of
/// GET/PUT `/api/v1/me/settings` (docs/STACK.md §4).
///
/// Values are the server's enumerations as plain strings: `domain/` imports
/// only `dart:`, so mapping to Flutter types (e.g. `ThemeMode`) happens in the
/// provider layer. Parsing is defensive like every model's: a missing key, a
/// null, a wrong type, or a value outside the server's allowlist degrades to
/// the canonical default instead of throwing.
class UserPreferences {
  const UserPreferences({
    this.language = defaultLanguage,
    this.themeMode = defaultThemeMode,
    this.units = defaultUnits,
    this.weekStartDay = defaultWeekStartDay,
  });

  /// The server's allowlists (models.PreferencesIn / user_settings). A value
  /// outside these never survives `fromJson`.
  static const allowedLanguages = ['en', 'pl'];
  static const allowedThemeModes = ['light', 'dark', 'system'];
  static const allowedUnits = ['metric', 'imperial'];

  static const defaultLanguage = 'en';
  static const defaultThemeMode = 'system';
  static const defaultUnits = 'metric';

  /// ISO-8601 weekday: 1 = Monday … 7 = Sunday (same as `DateTime.weekday`).
  static const defaultWeekStartDay = 1;

  final String language;
  final String themeMode;
  final String units;
  final int weekStartDay;

  UserPreferences copyWith({
    String? language,
    String? themeMode,
    String? units,
    int? weekStartDay,
  }) => UserPreferences(
    language: language ?? this.language,
    themeMode: themeMode ?? this.themeMode,
    units: units ?? this.units,
    weekStartDay: weekStartDay ?? this.weekStartDay,
  );

  /// The PUT patch shape — snake_case, exactly the server's allowed keys.
  Map<String, dynamic> toJson() => {
    'language': language,
    'theme_mode': themeMode,
    'units': units,
    'week_start_day': weekStartDay,
  };

  factory UserPreferences.fromJson(Map<String, dynamic> j) {
    String enumerated(String key, List<String> allowed, String fallback) {
      final value = j[key];
      return value is String && allowed.contains(value) ? value : fallback;
    }

    final rawWeekStart = j['week_start_day'];
    final weekStart = rawWeekStart is num
        ? rawWeekStart.toInt()
        : defaultWeekStartDay;
    return UserPreferences(
      language: enumerated('language', allowedLanguages, defaultLanguage),
      themeMode: enumerated('theme_mode', allowedThemeModes, defaultThemeMode),
      units: enumerated('units', allowedUnits, defaultUnits),
      weekStartDay: weekStart >= 1 && weekStart <= 7
          ? weekStart
          : defaultWeekStartDay,
    );
  }
}
