/// Client mirror of the SERVER's trigram search contract (docs/STACK.md §4,
/// P4b/P5): a query below THREE alphanumeric characters, or with no matchable
/// run at all ('---', 'ła'→'la'), answers ([], 0) without a query — firing it
/// would waste a round trip whose empty result then renders a misleading
/// "Nothing found". Shared by the composer and the legacy panels so the rule
/// has exactly ONE home (moved out of log_meal_provider in P6b).
final RegExp _trigramRun = RegExp(r'[\p{L}\p{N}]{3}', unicode: true);

/// Whether a raw input may hit the network at all.
bool isSearchable(String value) {
  final trimmed = value.trim();
  return trimmed.length >= 3 && _trigramRun.hasMatch(trimmed.toLowerCase());
}
