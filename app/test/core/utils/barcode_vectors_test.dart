import 'dart:convert';
import 'dart:io';

import 'package:dietapp/core/utils/barcode.dart';
import 'package:flutter_test/flutter_test.dart';

/// P3a N2: the client mirror is pinned to the SERVER rule through one shared
/// golden-vector file. The same JSON drives `server/tests/
/// test_barcode_golden_vectors.py`; a change to either implementation that
/// diverges fails one side — and both sides fail on the exact input.
void main() {
  group('normalizeBarcode shared golden vectors', () {
    final file = File('test/data/barcode_vectors.json');
    final data = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    final vectors = (data['vectors'] as List).cast<Map<String, dynamic>>();

    test('the shared file exists and stays broad', () {
      expect(file.existsSync(), isTrue);
      expect(vectors.length, greaterThanOrEqualTo(25));
    });

    test('every vector resolves exactly as pinned for BOTH languages', () {
      for (final vector in vectors) {
        expect(
          normalizeBarcode(vector['input'] as String),
          vector['expected'],
          reason: 'input=${jsonEncode(vector['input'])}',
        );
      }
    });
  });
}
