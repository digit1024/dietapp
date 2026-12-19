import 'package:flutter/material.dart';

import '../../../domain/models/food.dart';

/// The quantity model behind the review card, extracted so the ladder-fixing
/// rules are unit-testable without pumping a widget.
///
/// Defect #4 was a free-text unit beside gram arithmetic: a "250 ml" line
/// logged under 100 g per-100g math silently meant something else. Here the
/// unit is ALWAYS canonical `g` and the quantity ALWAYS grams, chosen either
/// by tapping a server-validated portion chip or by typing grams directly.
class ReviewQuantity {
  const ReviewQuantity({this.grams = defaultGrams, this.activeKey});

  /// Falling back to 100 g matches the per-100g values shown on the card, so
  /// the number the user sees first is the number the record means.
  static const defaultGrams = 100.0;

  final double grams;

  /// The chip currently selected (`serving`/`package`/`100g`/`usda`), or null
  /// when the amount came from the manual field.
  final String? activeKey;

  /// Chips are rendered ONLY for entries with non-null grams: the server
  /// already gated plausibility, and a chip without a weight cannot set one.
  static List<FoodPortionOption> renderableChips(List<FoodPortionOption> all) =>
      all.where((option) => option.hasGrams).toList();

  /// Default selection: `serving` when the product carries one with grams,
  /// else the 100 g line (which is implicit — it needs no chip to exist).
  static ReviewQuantity initial(List<FoodPortionOption> all) {
    final chips = renderableChips(all);
    final serving = chips
        .where((option) => option.key == 'serving')
        .firstOrNull;
    if (serving != null && serving.grams != null) {
      return ReviewQuantity(grams: serving.grams!, activeKey: serving.key);
    }
    return const ReviewQuantity();
  }

  ReviewQuantity selected(FoodPortionOption option) => ReviewQuantity(
    grams: option.grams ?? defaultGrams,
    activeKey: option.key,
  );

  /// Manual grams. Nothing is invented: an unparseable or non-positive amount
  /// leaves the previous selection untouched (the field shows why).
  ReviewQuantity typed(String raw) {
    final value = double.tryParse(raw.trim().replaceAll(',', '.'));
    if (value == null || value <= 0) return this;
    return ReviewQuantity(grams: value, activeKey: null);
  }
}

/// Nutri-Score presentation. The grade must never be colour-only (a11y rule in
/// docs/BRAND_AND_GRAPHIC_GUIDELINES.md §9), so a badge carries the letter, a
/// word AND a distinct glyph; the hue is decoration on top.
class NutriScoreView {
  const NutriScoreView({
    required this.grade,
    required this.word,
    required this.icon,
    required this.color,
    required this.isNeutral,
  });

  final String grade;
  final String word;

  /// Chosen so the five grades differ by SHAPE (disc, scalloped badge,
  /// minus-disc, triangle, octagon), not by hue alone.
  final IconData icon;
  final Color color;

  /// Unknown grade ("x", junk): no health claim is made — the badge shows the
  /// letter plus "Not rated" in neutral colours.
  final bool isNeutral;

  static const Map<String, (String, IconData)> _grades = {
    'a': ('Excellent', Icons.check_circle),
    'b': ('Good', Icons.verified),
    'c': ('Average', Icons.remove_circle_outline),
    'd': ('Poor', Icons.warning_amber),
    'e': ('Unhealthy', Icons.dangerous),
  };

  /// Fixed Nutri-Score official hues — decoration beside the
  /// letter/word/glyph, never the sole signal.
  static const Map<String, Color> _colors = {
    'a': Color(0xFF09850F),
    'b': Color(0xFF5EC30F),
    'c': Color(0xFFB8930A),
    'd': Color(0xFFE07B2A),
    'e': Color(0xFFC23B3B),
  };

  /// `null` grade → no badge at all (the product carries no Nutri-Score).
  /// Anything unrecognized → neutral "Not rated".
  static NutriScoreView? from(String? grade) {
    final raw = grade?.trim();
    if (raw == null || raw.isEmpty) return null;
    final key = raw.toLowerCase();
    final known = _grades[key];
    if (known == null) {
      return NutriScoreView(
        grade: raw.toUpperCase(),
        word: 'Not rated',
        icon: Icons.help_outline,
        color: const Color(0xFF7D9283),
        isNeutral: true,
      );
    }
    return NutriScoreView(
      grade: key.toUpperCase(),
      word: known.$1,
      icon: known.$2,
      color: _colors[key]!,
      isNeutral: false,
    );
  }
}

/// NOVA is process information, not a judgement the app shares: shown as a
/// neutral labelled fact (docs/STACK.md §4 keeps `nova_group` bare).
({String label, String explanation})? novaInfo(int? group) => switch (group) {
  1 => (label: 'NOVA 1', explanation: 'Unprocessed or minimally processed'),
  2 => (label: 'NOVA 2', explanation: 'Processed culinary ingredient'),
  3 => (label: 'NOVA 3', explanation: 'Processed food'),
  4 => (label: 'NOVA 4', explanation: 'Ultra-processed food'),
  _ => null,
};

/// The "shown in Deutsch" language-fallback chip (journey invariant #4: the
/// name on screen may not be in the user's language). `xx` is OFF's
/// unknown-language placeholder — a fallback claim would be a lie, so null.
({String code, String label})? languageFallback(
  String? itemLanguage,
  String? userLanguage,
) {
  final lang = itemLanguage?.trim();
  if (lang == null || lang.isEmpty || lang == 'xx') return null;
  if (lang == (userLanguage ?? 'en')) return null;
  final endonym = _endonyms[lang];
  if (endonym == null) return null;
  return (code: lang, label: 'shown in $endonym');
}

/// Endonyms — the language's own name, which is what the user is looking at.
const _endonyms = {
  'en': 'English',
  'pl': 'polski',
  'de': 'Deutsch',
  'fr': 'français',
  'es': 'español',
  'it': 'italiano',
  'nl': 'Nederlands',
  'pt': 'português',
  'cs': 'čeština',
  'sk': 'slovenčina',
  'uk': 'українська',
  'ru': 'русский',
};
