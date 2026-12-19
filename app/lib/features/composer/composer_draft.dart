import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../config.dart';

/// The composer's on-device draft (P6b spec: "drafts are device-local only,
/// per day+slot"): the header fields plus the item lines, stored under
/// `dietapp.composer.draft.<date>.<slot>` in SharedPreferences. NEVER sent to
/// the server; cleared on save; discarded explicitly or on overwrite.
class ComposerDraftLine {
  const ComposerDraftLine({
    this.foodId,
    required this.label,
    required this.grams,
    required this.unit,
    this.manual = false,
    this.per100 = const {},
  });

  final int? foodId;
  final String label;
  final double grams;
  final String unit;

  /// A free-text line carries its own per-100 macros (only these are stored —
  /// catalog lines re-resolve from the server at save, so a draft must not
  /// smuggle stale client macros, matching the snapshot-not-trusted rule).
  final bool manual;
  final Map<String, double?> per100;

  Map<String, dynamic> toJson() => {
    'food_id': foodId,
    'label': label,
    'grams': grams,
    'unit': unit,
    'manual': manual,
    if (manual) 'per100': per100,
  };

  factory ComposerDraftLine.fromJson(Map<String, dynamic> j) =>
      ComposerDraftLine(
        foodId: j['food_id'] is num ? (j['food_id'] as num).toInt() : null,
        label: j['label']?.toString() ?? '',
        grams: j['grams'] is num ? (j['grams'] as num).toDouble() : 0,
        unit: j['unit']?.toString() ?? 'g',
        manual: j['manual'] == true,
        per100: j['per100'] is Map
            ? {
                for (final e in (j['per100'] as Map).entries)
                  e.key.toString(): e.value is num
                      ? (e.value as num).toDouble()
                      : null,
              }
            : const {},
      );
}

class ComposerDraft {
  const ComposerDraft({
    required this.date,
    required this.slot,
    required this.savedAt,
    this.savedOn = '',
    this.time = '',
    this.name = '',
    this.notes,
    this.lines = const [],
  });

  /// `YYYY-MM-DD` and the meal-type slot the composer was opened for.
  final String date;
  final String slot;

  /// Wall clock when the draft was kept — the banner reads
  /// "Draft from Dec 18, 13:42".
  final String savedAt;

  /// The CALENDAR DAY the draft was kept on (`YYYY-MM-DD`) — what the 14-day
  /// TTL sweep ages on; [savedAt] is time-of-day only.
  final String savedOn;
  final String time;
  final String name;
  final String? notes;
  final List<ComposerDraftLine> lines;

  bool get hasContent => lines.isNotEmpty;

  Map<String, dynamic> toJson() => {
    'date': date,
    'slot': slot,
    'saved_at': savedAt,
    'saved_on': savedOn,
    'time': time,
    'name': name,
    'notes': notes,
    'lines': [for (final l in lines) l.toJson()],
  };

  factory ComposerDraft.fromJson(Map<String, dynamic> j) => ComposerDraft(
    date: j['date']?.toString() ?? '',
    slot: j['slot']?.toString() ?? '',
    savedAt: j['saved_at']?.toString() ?? '',
    savedOn: j['saved_on']?.toString() ?? '',
    time: j['time']?.toString() ?? '',
    name: j['name']?.toString() ?? '',
    notes: j['notes']?.toString(),
    lines: ((j['lines'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => ComposerDraftLine.fromJson(Map<String, dynamic>.from(e)))
        .toList(),
  );
}

/// Keyed persistence for [ComposerDraft]s. Best-effort like every other
/// `shared_preferences` use in the app: a failure never blocks the flow,
/// it just loses the convenience.
///
/// Identity scoping (B1/F6, mirroring the P5 token/username convention in
/// `config.dart`): keys are namespaced by the SIGNED-IN USERNAME, foreign
/// accounts' drafts die when the session changes, and drafts older than
/// [_maxAgeDays] are swept at app start — one account's half-logged lunch
/// must never flash for the next person on the device.
class ComposerDraftStore {
  const ComposerDraftStore();

  static const maxAgeDays = 14;

  /// The namespace every sweep walks: `<prefix>.<user>.<date>.<slot>`.
  static String get _prefix => '${AppConfig.kComposerDraft}.';

  static String keyFor(String user, String date, String slot) =>
      '$_prefix$user.$date.$slot';

  static String fallbackUser(String? user) =>
      (user ?? '').trim().isEmpty ? 'anon' : user!.trim();

  Future<ComposerDraft?> load(String user, String date, String slot) async {
    if (date.isEmpty) return null;
    try {
      final raw = (await SharedPreferences.getInstance()).getString(
        keyFor(fallbackUser(user), date, slot),
      );
      if (raw == null) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final draft = ComposerDraft.fromJson(Map<String, dynamic>.from(decoded));
      // A draft with no lines is pointless (save requires >=1 item anyway).
      return draft.hasContent ? draft : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> save(String user, ComposerDraft draft) async {
    if (!draft.hasContent) return clear(user, draft.date, draft.slot);
    try {
      await (await SharedPreferences.getInstance()).setString(
        keyFor(fallbackUser(user), draft.date, draft.slot),
        jsonEncode(draft.toJson()),
      );
    } catch (_) {
      // Best-effort (see class doc).
    }
  }

  Future<void> clear(String user, String date, String slot) async {
    try {
      await (await SharedPreferences.getInstance()).remove(
        keyFor(fallbackUser(user), date, slot),
      );
    } catch (_) {
      // Best-effort.
    }
  }

  /// Sign-out / account-change sweep (the onboarding `clearAll` parity):
  /// every draft not belonging to [keepUser] dies. Null/empty = signed out,
  /// so ALL composer drafts die.
  Future<void> purge({String? keepUser}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final keep = keepUser == null || keepUser.trim().isEmpty
          ? null
          : '$_prefix${keepUser.trim()}.';
      for (final key in prefs.getKeys().toList()) {
        if (!key.startsWith(_prefix)) continue;
        if (keep != null && key.startsWith(keep)) continue;
        await prefs.remove(key);
      }
    } catch (_) {
      // Best-effort.
    }
  }

  /// App-start TTL sweep: drop drafts whose `saved_on` day is older than
  /// [maxAgeDays] (a draft kept before a long-absence relaunch is stale
  /// context, not continuity). Entries missing the age stamp (or corrupt)
  /// age on their target [ComposerDraft.date]; anything unparsable dies.
  Future<void> sweepExpired({DateTime? now}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cutoff = (now ?? DateTime.now()).subtract(
        const Duration(days: maxAgeDays),
      );
      for (final key in prefs.getKeys().toList()) {
        if (!key.startsWith(_prefix)) continue;
        final raw = prefs.getString(key);
        if (raw == null) continue;
        DateTime? keptOn;
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            final draft = ComposerDraft.fromJson(
              Map<String, dynamic>.from(decoded),
            );
            keptOn = DateTime.tryParse(
              draft.savedOn.isNotEmpty ? draft.savedOn : draft.date,
            );
          }
        } on FormatException {
          keptOn = null; // corrupt: it goes
        }
        if (keptOn == null || keptOn.isBefore(cutoff)) await prefs.remove(key);
      }
    } catch (_) {
      // Best-effort.
    }
  }
}
