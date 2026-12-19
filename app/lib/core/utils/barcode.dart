/// Client-side mirror of the server `off_rules.normalize_barcode` rule
/// (docs/STACK.md §4): 8–14 ASCII digits, surrounding whitespace trimmed,
/// N9 junk placeholders rejected (all-zero, or fewer than 8 significant
/// digits after leading zeros).
///
/// Pinned equal to the Python rule by SHARED golden vectors (P3a N2):
/// `test/data/barcode_vectors.json` is iterated here
/// (`test/core/utils/barcode_vectors_test.dart`) and by the server suite
/// (`server/tests/test_barcode_golden_vectors.py`).
///
/// Gating locally keeps scanner noise out of the URL path (a QR mis-scan can
/// carry slashes and dots) and saves a round trip; the server stays
/// authoritative — its 400 `invalid_barcode` still lands in the same UI path.
library;

final RegExp _digits = RegExp(r'^[0-9]+$');

String? normalizeBarcode(String raw) {
  final code = raw.trim();
  if (code.length < 8 || code.length > 14) return null;
  if (!_digits.hasMatch(code)) return null;
  if (code.replaceAll(RegExp('^0+'), '').length < 8) return null;
  return code;
}
