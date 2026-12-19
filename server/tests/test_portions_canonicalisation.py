"""app.portions — the canonicalisation shared by migration 0007, both writer
scripts and the test fixtures.

Rules from the module docstring that must hold for EVERY input shape the legacy
data actually contains:

* one source item -> at most one canonical entry, key 'usda';
* ``grams`` comes from ``gramWeight`` ONLY, and only when it is numeric (a
  string number is NOT parsed — nothing is invented);
* a list containing ANY ambiguous item degrades to ``[]`` (the caller keeps the
  raw array under ``origin_data``);
* ``decode_json_value`` keeps the legacy reader's tolerance: objects pass
  through, JSON strings unwrap (twice), garbage becomes None.
"""

import json

import pytest

from app.portions import canonical_portions, decode_json_value


# ---------------------------------------------------------------- decode ----
def test_decode_json_value_passthrough_and_tolerance():
    assert decode_json_value(None) is None
    assert decode_json_value("") is None
    assert decode_json_value([{"a": 1}]) == [{"a": 1}]            # already parsed
    assert decode_json_value('[{"a": 1}]') == [{"a": 1}]          # one wrap
    # the real legacy double-encoding: a JSON string whose content is JSON
    assert decode_json_value(json.dumps(json.dumps([{"a": 1}]))) == [{"a": 1}]
    assert decode_json_value("[1, 2") is None                     # broken JSON
    assert decode_json_value("not json at all") is None
    # A JSON string that does NOT contain JSON decays to None: the second
    # unwrap attempt raises, and the legacy reader's contract is "a bad row
    # never 500s the endpoint". Same rule in foods._parse_json_column.
    assert decode_json_value(json.dumps("still a string")) is None
    assert decode_json_value("{}") == {}


def test_decode_json_value_stops_after_two_unwraps():
    """A triple-encoded blob is the legacy garbage case: it must not raise and
    must not loop forever — it stays a string, which canonical_portions drops."""
    thrice = json.dumps(json.dumps(json.dumps([1])))
    assert decode_json_value(thrice) == "[1]"
    assert canonical_portions(decode_json_value(thrice)) == []


# ------------------------------------------------------------ canonical -----
def test_usda_item_maps_label_and_grams():
    assert canonical_portions([
        {"id": 22067, "amount": 1, "size": "1 bagel", "gramWeight": 97.0},
    ]) == [{"key": "usda", "label": "1 1 bagel", "grams": 97.0}]


def test_liquid_amount_is_the_second_choice():
    assert canonical_portions([
        {"liquidAmount": 240, "gramWeight": 240.0},
    ]) == [{"key": "usda", "label": "240", "grams": 240.0}]


def test_amount_wins_over_liquid_amount():
    assert canonical_portions([
        {"amount": 1, "liquidAmount": 240, "gramWeight": 250.0},
    ]) == [{"key": "usda", "label": "1", "grams": 250.0}]


def test_integer_amounts_render_without_trailing_zero():
    assert canonical_portions([{"amount": 1.0, "size": "1 cup", "gramWeight": 240}]
                              ) == [{"key": "usda", "label": "1 1 cup", "grams": 240.0}]
    assert canonical_portions([{"amount": 0.5, "gramWeight": 12}]
                              ) == [{"key": "usda", "label": "0.5", "grams": 12.0}]


def test_zero_grams_is_not_treated_as_missing():
    assert canonical_portions([{"amount": 0, "gramWeight": 0}]
                              ) == [{"key": "usda", "label": "0", "grams": 0.0}]


def test_never_fabricates_grams_from_a_string_number():
    """The documented rule: grams is gramWeight when NUMERIC, else NULL."""
    assert canonical_portions([{"amount": 1, "gramWeight": "97"}]
                              ) == [{"key": "usda", "label": "1", "grams": None}]


def test_booleans_are_not_numbers():
    """JSON true/false is not a gram weight, so the item carries no usable data
    and the whole list degrades to [] (same rule as the {"id","value"} rows)."""
    assert canonical_portions([{"gramWeight": True}]) == []
    # A real gram weight next to a boolean label part is still usable.
    assert canonical_portions([{"amount": True, "gramWeight": 12.0}]) == [
        {"key": "usda", "label": None, "grams": 12.0}
    ]


def test_label_only_and_grams_only_items_are_both_kept():
    assert canonical_portions([{"size": "1 slice"}]) == [
        {"key": "usda", "label": "1 slice", "grams": None}
    ]
    assert canonical_portions([{"gramWeight": 30}]) == [
        {"key": "usda", "label": None, "grams": 30.0}
    ]


def test_ambiguous_item_degrades_the_whole_list():
    """The legacy Node app stored {"id": n, "value": x} rows."""
    assert canonical_portions([{"id": 5, "value": 3}]) == []
    assert canonical_portions([{"amount": 1, "gramWeight": 97.0}, {"id": 6}]) == []


def test_empty_and_non_list_inputs_are_empty():
    assert canonical_portions([]) == []
    assert canonical_portions(None) == []
    assert canonical_portions({"amount": 1}) == []
    assert canonical_portions("garbage") == []
    assert canonical_portions([1, 2]) == []


def test_blank_strings_do_not_become_empty_labels():
    """amount='' + no gramWeight is an ambiguous item -> [], not a ghost entry."""
    assert canonical_portions([{"amount": "   ", "size": None}]) == []
    # …but a real gramWeight still survives next to an empty label.
    assert canonical_portions([{"amount": "", "gramWeight": 5}]) == [
        {"key": "usda", "label": None, "grams": 5.0}
    ]


def test_canonical_shape_is_stable_for_the_wire():
    """P2/P3 build these in JSON responses; the key set is part of the shape."""
    [entry] = canonical_portions([{"amount": 1, "size": "cup", "gramWeight": 9}])
    assert set(entry) == {"key", "label", "grams"}
    assert entry["key"] == "usda"


@pytest.mark.parametrize("raw", [
    [{"amount": 1, "gramWeight": 100.0}],
    [{"amount": 100, "gramWeight": 100.0}],
])
def test_one_source_item_maps_to_exactly_one_canonical_entry(raw):
    assert len(canonical_portions(raw)) == 1
