"""P3a N2: the client barcode mirror and the server rule share one truth.

The Dart scanner gate (`app/lib/core/utils/barcode.dart::normalizeBarcode`)
claims to be a byte-for-byte client mirror of `off_rules.normalize_barcode`.
This suite pins that claim against a SHARED golden-vector file — the same
JSON the Dart suite iterates (`app/test/core/utils/barcode_vectors_test.dart`)
— so a change to either side must show up here as a failure with the exact
divergent input named. One file, no duplication to drift.
"""

import json
import pathlib

import pytest

from app.off_rules import normalize_barcode

# repo/app/test/data/barcode_vectors.json — repo root is two levels above
# server/tests/.
REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
VECTORS_FILE = REPO_ROOT / "app" / "test" / "data" / "barcode_vectors.json"


def _vectors() -> list[dict]:
    data = json.loads(VECTORS_FILE.read_text(encoding="utf-8"))
    return data["vectors"]


def test_shared_vectors_file_is_the_single_source():
    # The Dart side reads the same path relative to its own package root; if
    # the file moves, both suites must move together.
    assert VECTORS_FILE.is_file(), f"shared golden vectors missing: {VECTORS_FILE}"
    assert len(_vectors()) >= 25, "the shared vector list was meant to stay broad"


@pytest.mark.parametrize("vector", _vectors(), ids=range(len(_vectors())))
def test_normalize_barcode_matches_shared_vectors(vector):
    result = normalize_barcode(vector["input"])
    assert result == vector["expected"], (
        f"input={vector['input']!r}: server says {result!r}, "
        f"shared vectors pin {vector['expected']!r}"
    )
