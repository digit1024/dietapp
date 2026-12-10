import 'goals.dart';
import 'user_preferences.dart';

/// The full payload of GET `/api/v1/me/settings`:
/// `{"goals": {...}, "preferences": {...}, "updated_at": "..."}`.
///
/// The server owns the canonical defaults and answers with every key filled
/// in; a missing or wrong-typed section still degrades to that section's
/// defaults here, because `fromJson` never throws (docs/STACK.md §4).
class UserSettings {
  const UserSettings({
    this.goals = const Goals(),
    this.preferences = const UserPreferences(),
    this.updatedAt,
  });

  final Goals goals;
  final UserPreferences preferences;

  /// Server-side timestamp of the last successful update, in the project's
  /// wire format (`%Y-%m-%dT%H:%M:%S`, UTC). Null when absent.
  final String? updatedAt;

  factory UserSettings.fromJson(Map<String, dynamic> j) {
    final goals = j['goals'];
    final preferences = j['preferences'];
    return UserSettings(
      goals: goals is Map
          ? Goals.fromJson(Map<String, dynamic>.from(goals))
          : const Goals(),
      preferences: preferences is Map
          ? UserPreferences.fromJson(Map<String, dynamic>.from(preferences))
          : const UserPreferences(),
      updatedAt: j['updated_at']?.toString(),
    );
  }
}
