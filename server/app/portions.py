"""Canonical food-portion helpers (P0 of the OFF integration plan).

Migration ``0007_off_foods`` moves ``foods.food_portions`` (raw source arrays)
into the canonical ``foods.portions`` jsonb list while keeping the raw array
under ``foods.origin_data.food_portions``. The same rule is needed by the two
writer scripts and the test fixtures, so it lives here ONCE as pure stdlib —
no FastAPI, no psycopg, no DB access (docs/STACK.md §2 spirit: business logic
in importable modules, SQL at the edges).

Canonical shape (plan §3):

    [{"key": "usda" | "100g" | "serving" | "package", "label": str|null, "grams": float|null}]

USDA ``foodPortions`` items carry ``amount``/``liquidAmount`` (household
measure), ``size`` (measure name) and ``gramWeight``. We map one source item to
one canonical entry:

* ``label`` — the original amount/size text, best-effort joined (e.g. ``"1
  cup"``); NULL when neither field is present.
* ``grams`` — ``gramWeight`` when numeric; NEVER derived from anything else.

An item with neither label parts nor grams (e.g. the legacy Node app stored
``{"id": n, "value": x}`` rows) is *ambiguous*: per plan §5 / the P0 brief we
never fabricate grams, so ``canonical_portions`` returns the empty list and the
caller keeps the raw array under ``origin_data``. The OFF pipeline (P1) builds
``100g``/``serving``/``package`` entries itself and does not use the ``usda``
mapping.

NOTE FOR RENDERERS (P2/P3): every portion written by migration 0007 and by
both import scripts for FDC data carries ``key == "usda"`` — UI code must
treat "usda" like the canonical keys (label/grams optional, never fabricate).
"""

import json


def decode_json_value(value):
    """Decode a stored JSON-column value with the legacy reader's tolerance.

    ``foods.py::_parse_json_column`` had to accept psycopg-parsed objects, a
    JSON *string* containing JSON (double-encoded import rows, up to two
    unwraps) and garbage (→ None). Writers use the same rule so canonical
    ``portions`` agree with what the read path has always returned.
    """
    if value is None or value == "":
        return None
    parsed = value
    for _ in range(2):
        if not isinstance(parsed, str):
            break
        try:
            parsed = json.loads(parsed)
        except ValueError:
            return None  # not JSON at all; callers degrade to an empty list
    return parsed


def _amount_text(value):
    """Render a source amount as compact label text (1.0 → '1', 0.5 → '0.5')."""
    if isinstance(value, bool) or value is None:
        return None
    if isinstance(value, (int, float)):
        number = float(value)
        return str(int(number)) if number == int(number) else str(number)
    if isinstance(value, str):
        return value.strip() or None
    return None


def _grams(value):
    """Numeric gram weight only — never a fabricated or derived number."""
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    return float(value)


def canonical_portions(decoded):
    """Map a decoded source portions value to the canonical portions list.

    Returns ``[]`` (empty-but-valid) unless EVERY item is a dict carrying at
    least one usable field (amount/liquidAmount/size → label, gramWeight →
    grams). Callers must keep the raw decoded array under
    ``origin_data.food_portions`` so the compat view can still reproduce the
    legacy ``food_portions`` output byte-for-byte.
    """
    if not isinstance(decoded, list):
        return []
    portions = []
    for item in decoded:
        if not isinstance(item, dict):
            return []
        amount = item.get("amount")
        if amount is None:
            amount = item.get("liquidAmount")
        size = item.get("size")
        label_parts = [
            text
            for text in (_amount_text(amount), _amount_text(size))
            if text is not None
        ]
        label = " ".join(label_parts) or None
        grams = _grams(item.get("gramWeight"))
        if label is None and grams is None:
            return []  # ambiguous item → the whole list degrades to []
        portions.append({"key": "usda", "label": label, "grams": grams})
    return portions
