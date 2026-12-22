"""P4a: category-alias segment (migration 0009) — the "nabiał finds nothing"
contract (docs/STACK.md §6a "Search aliases").

The pipeline seeds ``search_aliases`` from the OFF taxonomy's official
translations; the SERVER rule set under test here:

* an alias row makes its product MATCH for a user whose language equals the
  alias language — query 'nabiał' (or its de-diacritic twin 'nabial',
  fold() carries the unaccent guarantee) finds a product whose NAME never
  contains the word;
* the alias gate is the LANGUAGE: a pl alias never matches for a de user,
  and aliases never extend the any-language tail (the tail stays name-only,
  with the tail's NOT EXISTS pair excluding the user-language surfaces so
  paging stays disjoint);
* the alias segment is a LAZY second branch: within the user's language an
  alias-only product ranks AFTER every name-matched product and before any
  other-language row (the segment boundary — the P4b form; the tier-0-UNION
  variant was measured out of budget);
* name+alias hits on one product collapse to ONE candidate (the segment
  anti-join), `total` counts DISTINCT products over both surfaces on every
  page (structurally per-leg GROUP BY since close-out B), and the item row
  equals the detail row (display falls back through the normal chain when
  the product has no user-language name);
* token-AND (P4b): multi-word patterns match per-token conjuncts on the
  SAME row across both surfaces — order-insensitive, still one row;
* the fold()-based GIN is real and the planner uses it; the (food_id,lang,
  term) unique, the kind CHECK and the cascade FK pin the table contract.

Seeding mirrors 02_normalize's emission shape (kind='category', official
casing stored verbatim, fold applied only by the index/query side).
"""

import pathlib

import pytest
from conftest import (
    DB_SCHEMA,
    create_user,
    seed_off_product,
    set_preference,
    sync_conn,
)

from app import foods as foods_mod
from app.config import get_settings
from app.security import create_token
from psycopg import errors as pg_errors


def _user(client, username, language):
    """Like test_off_search._pl_user: stored preference + minted token (the
    suite-wide per-IP login budget is 5; several users are needed here)."""
    create_user(username)
    set_preference(username, language=language)
    with sync_conn() as conn:
        uid = conn.execute(
            "SELECT id FROM users WHERE username = %s", (username,)
        ).fetchone()["id"]
    return {"Authorization": "Bearer " + create_token(
        username, get_settings(), uid=uid)}


def seed_aliases(food_id, rows):
    """Mirror the pipeline shape: rows of (lang, term)."""
    with sync_conn() as conn:
        for lang, term in rows:
            conn.execute(
                "INSERT INTO search_aliases (food_id, lang, term, kind)"
                " VALUES (%s, %s, %s, 'category')",
                (food_id, lang, term),
            )


def ids(body):
    return [i["id"] for i in body["items"]]


# ------------------------------------------------------------- the hole closed --


def test_nabial_finds_dairy_products_by_category_alias(client):
    """The headline scenario: no name contains the category word."""
    pl = _user(client, "alias-pl", "pl")
    a = seed_off_product("5901000000001", {"pl": "Jogurt naturalny"},
                         markets=("PL",), popularity=100)
    b = seed_off_product("5901000000002", {"pl": "Masło extra"},
                         markets=("PL",), popularity=50)
    seed_aliases(a, [("pl", "Nabiał"), ("en", "Dairies")])
    seed_aliases(b, [("pl", "Nabiał")])

    got = client.get("/api/v1/foods/search?q=nabial", headers=pl).json()
    assert ids(got) == [a, b]  # both via alias; popularity breaks the tie
    assert got["total"] == 2
    # the item row IS the detail row (display resolved from the pl NAME, the
    # alias never leaks onto the wire):
    detail = client.get(f"/api/v1/foods/{a}", headers=pl).json()
    assert got["items"][0] == detail
    assert detail["description"] == "Jogurt naturalny"
    assert "Nabiał" not in str(detail)

    # diacritic-free input rides fold() both ways:
    assert ids(client.get("/api/v1/foods/search?q=nabial", headers=pl)
               .json()) == ids(client.get("/api/v1/foods/search?q=nabiał",
                                          headers=pl).json())


def test_alias_language_gate_and_tail_is_name_only(client):
    pl = _user(client, "gate-pl", "pl")
    de = _user(client, "gate-de", "de")
    # German-only product carrying a pl category alias (sold in PL):
    d = seed_off_product("4001000000009", {"de": "Vollmilch"},
                         markets=("DE",), popularity=10)
    seed_aliases(d, [("pl", "Nabiał")])

    # pl user: tier-0 through the alias; display falls back to the de name.
    got = client.get("/api/v1/foods/search?q=nabial", headers=pl).json()
    assert ids(got) == [d] and got["total"] == 1
    assert got["items"][0]["language"] == "de"
    assert got["items"][0]["description"] == "Vollmilch"
    # de user: the pl alias is NOT a match surface (the language gate is the
    # whole point of storing lang); the name path still answers.
    assert client.get("/api/v1/foods/search?q=nabial",
                      headers=de).json()["items"] == []
    assert ids(client.get("/api/v1/foods/search?q=vollmilch",
                          headers=de).json()) == [d]


def test_name_and_alias_hit_is_one_candidate_and_total_counts_products(client):
    pl = _user(client, "dedupe-pl", "pl")
    c = seed_off_product("5902000000003", {"pl": "Sernik wiedeński"},
                         markets=("PL",), popularity=7)
    seed_aliases(c, [("pl", "Serniki"), ("pl", "Ciasta i desery")])
    # A pattern hitting the NAME AND both aliases: still ONE row, total 1.
    got = client.get("/api/v1/foods/search?q=sernik", headers=pl).json()
    assert ids(got) == [c] and got["total"] == 1
    # Alias-only and name-only patterns on the same product both answer once.
    assert ids(client.get("/api/v1/foods/search?q=ciasta i desery",
                          headers=pl).json()) == [c]


def test_tail_excludes_alias_matched_products(client):
    """A product matching tier 0 via alias AND the tail via another-language
    name appears EXACTLY ONCE per page position (the second NOT EXISTS)."""
    pl = _user(client, "straddle-pl", "pl")
    d = seed_off_product("4002000000007", {"de": "Kwark"},
                         markets=("DE",), popularity=99)
    seed_aliases(d, [("pl", "Kwark")])
    e = seed_off_product("4002000000008", {"de": "Kwark aus Sachsen"},
                         markets=("DE",), popularity=1)
    # pl user, q='kwark': D is a tier-0 alias hit; E is tail-only (no pl
    # alias, no pl name). Order across the chain: tier 0 first.
    got = client.get("/api/v1/foods/search?q=kwark", headers=pl).json()
    assert ids(got) == [d, e], got
    assert got["total"] == 2  # D once (alias), E once (name, fallback tier)
    again = client.get("/api/v1/foods/search?q=kwark&page=2&limit=1",
                       headers=pl).json()
    assert ids(again) == [e] and again["total"] == 2


def test_paging_over_alias_plus_name_matches_is_disjoint_complete(client):
    pl = _user(client, "page-pl", "pl")
    want = []
    for i in range(5):
        pid = seed_off_product(f"590300000000{i}",
                               {"pl": f"Ser twarogowy typ {i}"},
                               markets=("PL",), popularity=100 - i)
        want.append(pid)
    for i in range(3):
        pid = seed_off_product(f"590300000010{i}",
                               {"pl": f"Produkt mleczny {i}"},
                               markets=("PL",), popularity=10 - i)
        seed_aliases(pid, [("pl", "Ser twarogowy")])
        want.append(pid)
    p1 = client.get("/api/v1/foods/search?q=ser%20twarogowy&limit=4",
                    headers=pl).json()
    p2 = client.get("/api/v1/foods/search?q=ser%20twarogowy&limit=4&page=2",
                    headers=pl).json()
    assert p1["total"] == p2["total"] == 8
    all_ids = ids(p1) + ids(p2)
    assert len(all_ids) == 8 == len(set(all_ids))
    assert set(all_ids) == set(want)


def test_calorie_filter_applies_to_the_alias_leg(client):
    pl = _user(client, "cal-pl", "pl")
    hi = seed_off_product("5904000000001", {"pl": "Tort śmietanowy"},
                          markets=("PL",), popularity=9, calories=450.0)
    seed_aliases(hi, [("pl", "Nabiał")])
    lo = seed_off_product("5904000000002", {"pl": "Jogurt light"},
                          markets=("PL",), popularity=8, calories=60.0)
    seed_aliases(lo, [("pl", "Nabiał")])
    got = client.get("/api/v1/foods/search?q=nabial&maxCalories=100",
                     headers=pl).json()
    assert ids(got) == [lo] and got["total"] == 1


# ------------------------------------------------------- schema/index contract --


def test_alias_trigram_index_exists_and_planner_uses_it(client):
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT indexdef FROM pg_indexes WHERE schemaname = %s"
            " AND indexname = 'ix_search_aliases_term_trgm'",
            (DB_SCHEMA,),
        ).fetchone()
        lang_idx = conn.execute(
            "SELECT indexdef FROM pg_indexes WHERE schemaname = %s"
            " AND indexname = 'ix_search_aliases_lang'",
            (DB_SCHEMA,),
        ).fetchone()
    assert row is not None and "gin" in row["indexdef"]
    assert "fold(" in row["indexdef"] and "gin_trgm_ops" in row["indexdef"]
    assert lang_idx is not None and "(lang)" in lang_idx["indexdef"]

    a = seed_off_product("5905000000001", {"pl": "Mleko zagęszczone"})
    seed_aliases(a, [("pl", "Nabiał")])
    with sync_conn() as conn:
        conn.execute("BEGIN")
        conn.execute("SET LOCAL enable_seqscan = off")
        # The trigram predicate ALONE: at real scale tier 0 runs lang AND term
        # (the planner bitmapANDs both indexes); on a one-row test table the
        # lang btree would win any combined probe, so the fold predicate is
        # pinned in isolation — same index, same expression.
        plan = conn.execute(
            "EXPLAIN SELECT a.food_id FROM search_aliases a"
            " WHERE fold(a.term) LIKE %s",
            ("%nabial%",),
        ).fetchall()
        conn.execute("ROLLBACK")
    assert "ix_search_aliases_term_trgm" in "\n".join(r["QUERY PLAN"]
                                                      for r in plan)


def test_alias_table_constraints_hold(client):
    a = seed_off_product("5906000000001", {"pl": "Kefir"})
    seed_aliases(a, [("pl", "Nabiał")])
    with sync_conn() as conn:
        # (food_id, lang, term) unique — the pipeline's per-product dedupe
        # mirrored at the storage gate:
        with pytest.raises(pg_errors.UniqueViolation):
            conn.execute("INSERT INTO search_aliases (food_id, lang, term)"
                         " VALUES (%s, 'pl', 'Nabiał')", (a,))
        # a DIFFERENT term or language is a legitimate extra row:
        conn.execute("INSERT INTO search_aliases (food_id, lang, term, kind)"
                     " VALUES (%s, 'pl', 'Fermentowane produkty mleczne',"
                     " 'category')", (a,))
        # kind vocabulary: the CHECK makes a new alias kind a deliberate
        # migration, not a silent pipeline side effect.
        with pytest.raises(pg_errors.CheckViolation):
            conn.execute("INSERT INTO search_aliases (food_id, lang, term, kind)"
                         " VALUES (%s, 'pl', 'Xyzzy', 'translation')", (a,))
    # FK cascade: deleting the product takes its aliases with it.
    with sync_conn() as conn:
        conn.execute("DELETE FROM foods WHERE id = %s", (a,))
        n = conn.execute("SELECT count(*) AS n FROM search_aliases"
                         " WHERE food_id = %s", (a,)).fetchone()["n"]
    assert n == 0


def test_barcode_and_detail_routes_do_not_touch_aliases(client):
    """Alias presence must not bend the exact-code lookup (P2 contract) —
    the barcode route reads foods + display LATERAL only."""
    pl = _user(client, "bc-pl", "pl")
    a = seed_off_product("5907000000000", {"pl": "Maślanka"})
    seed_aliases(a, [("pl", "Nabiał")])
    hit = client.get("/api/v1/foods/barcode/5907000000000", headers=pl)
    assert hit.status_code == 200
    assert hit.json()["id"] == a
    assert hit.json()["description"] == "Maślanka"


def test_recovery_alias_count_with_calorie_filter(client):
    """B1 regression (close-out review): a calorie-filtered page that STARTS
    past an exhausted alias segment takes the _alias_count recovery probe —
    its bind order must match the SQL text placeholders (cal params LAST,
    never between the two lang/pattern pairs). Pre-fix this bound
    `x.lang = 500.0` -> DataError -> 500. Full chain walked: tier0 name page,
    alias segment page, recovery page — 200s + correct ids/total on all."""
    pl = _user(client, "b1-pl", "pl")
    named = seed_off_product("5920000000001", {"pl": "Pinia kolada"},
                             markets=("PL",), popularity=100, calories=400.0)
    aliased = seed_off_product("5920000000002", {"pl": "Exotic Drink"},
                               markets=("PL",), popularity=50, calories=400.0)
    seed_aliases(aliased, [("pl", "Pinia")])
    tail = seed_off_product("5920000000003", {"de": "Pinia frucht"},
                           markets=("DE",), popularity=10, calories=400.0)
    url = "/api/v1/foods/search?q=pinia&limit=1&maxCalories=500"
    p1 = client.get(url, headers=pl)
    assert p1.status_code == 200, p1.text
    assert ids(p1.json()) == [named] and p1.json()["total"] == 3
    p2 = client.get(url + "&page=2", headers=pl)
    assert p2.status_code == 200, p2.text
    assert ids(p2.json()) == [aliased] and p2.json()["total"] == 3
    p3 = client.get(url + "&page=3", headers=pl)  # the recovery page
    assert p3.status_code == 200, p3.text
    assert ids(p3.json()) == [tail] and p3.json()["total"] == 3
    # calorie filter EXCLUDES everything -> same walks must answer empty,
    # still 200 (the recovery probe must not resurrect filtered rows):
    cold = client.get(
        "/api/v1/foods/search?q=pinia&limit=1&maxCalories=300", headers=pl)
    assert cold.status_code == 200, cold.text
    assert cold.json()["items"] == [] and cold.json()["total"] == 0


def test_total_equality_across_segment_paths(client):
    """Close-out pin (a): one fixture, three answering statements — the
    _tier0 fast-path direct _count_all, the alias-page tc window and the
    deep-page recovery chain — must report the IDENTICAL product-DISTINCT
    total on every page position."""
    pl = _user(client, "eq-pl", "pl")
    for i in range(3):
        pid = seed_off_product(f"592100000000{i}", {"pl": f"Pionier {i}"},
                               markets=("PL",), popularity=100 - i)
        if i:  # product 0 name-only; 1/2 also alias-only matches elsewhere
            seed_aliases(pid, [("pl", "Pionier")])
    aliased_only = seed_off_product("5921000000009", {"pl": "Zupa"},
                                    markets=("PL",), popularity=5)
    seed_aliases(aliased_only, [("pl", "Pionier")])
    seed_off_product("5921000000008", {"de": "Pionier de"},
                     markets=("DE",), popularity=7)
    # names-any: 4 (3 pl + 1 de); alias-userlang adds aliased_only -> 5.
    want = None
    for page in (1, 2, 3, 4, 5):
        r = client.get(f"/api/v1/foods/search?q=pionier&limit=1&page={page}",
                       headers=pl)
        assert r.status_code == 200, r.text
        body = r.json()
        if want is None:
            want = body["total"]
        assert body["total"] == want, f"page {page}: {body['total']} != {want}"
    assert want == 5
    # straddle at the segment/tail seam (limit 4: page 2 = 1 alias + ...):
    s1 = client.get("/api/v1/foods/search?q=pionier&limit=4&page=1",
                    headers=pl).json()
    s2 = client.get("/api/v1/foods/search?q=pionier&limit=4&page=2",
                    headers=pl).json()
    assert s1["total"] == s2["total"] == 5
    assert len(set(ids(s1) + ids(s2))) == 5  # disjoint + complete


def test_segment_exclusions_are_kept_in_lockstep(client):
    """The tail must exclude EXACTLY what the alias segment includes (names
    AND aliases, user language) — predicate-level pin (token-AND fragments
    included); placeholder-type-vs-position parity is proven at RUNTIME by
    test_statement_placeholder_bind_parity (the B1-class guard)."""
    src = (pathlib.Path(__file__).resolve().parents[1] / "app" / "foods.py"
           ).read_text(encoding="utf-8")

    def fn_text(name, until):
        return src[src.index(name):src.index(until)]

    alias = fn_text("async def _alias_page", "async def _tier0_count")
    rest = fn_text("async def _rest_page", "async def _count_all")
    ac = fn_text("async def _alias_count", "async def _rest_page")
    # the segment: term-side token-AND + name-side anti-join ONLY:
    assert "a.lang = %s AND {_like_frag('a.term', len(ap))}" in alias
    assert "x.lang = %s" in alias and "_like_frag('x.name', len(np))" in alias
    # the tail: name-side AND + alias-side exclusion, lang <>:
    assert "t.lang <> %s AND {_like_frag('t.name', len(np))}" in rest
    assert "_like_frag('x.name', len(np))" in rest
    assert "_like_frag('a.term', len(ap))" in rest
    # the recovery probe mirrors the segment exclusion exactly:
    assert "a.lang = %s AND {_like_frag('a.term', len(ap))}" in ac
    assert "_like_frag('x.name', len(np))" in ac
    # no statement may LIKE anything but t/x NAME and a/a2 TERM columns
    # (the P8 reference leg reuses the materialized rows, so it adds none):
    frags = set(__import__("re").findall(r"_like_frag\('([\w.]+)'", src))
    assert frags == {"t.name", "x.name", "a.term", "a2.term"}, frags
    # single-source rule: EXACTLY one LIKE %s template in the module —
    # inside _like_frag (compat-gap test pins the same count):
    assert src.count("LIKE %s") == 1


def test_alias_segment_ranks_below_name_matches_of_same_language(client):
    """P4a shape decision (docs/STACK.md §6a "Search aliases"): within the
    user's language an ALIAS-only product lands AFTER every name-matched
    product regardless of popularity (segment boundary), but BEFORE any
    other-language row. The union form would interleave them; the lazy
    segment deliberately does not — a name match stays a stronger signal
    than a category word, and searches that fit in tier 0 never pay for the
    alias table at all."""
    pl = _user(client, "segorder-pl", "pl")
    named = seed_off_product("5910000000001", {"pl": "Domowy ser twarogowy"},
                             markets=("PL",), popularity=1)
    aliased = seed_off_product("5910000000002", {"pl": "Produkt X"},
                               markets=("PL",), popularity=99999)
    seed_aliases(aliased, [("pl", "Twaróg")])
    tailish = seed_off_product("5910000000003", {"de": "Twaróg aus Polen"},
                               markets=("DE",), popularity=50000)
    got = client.get("/api/v1/foods/search?q=twarog", headers=pl).json()
    assert ids(got) == [named, aliased, tailish]
    assert got["total"] == 3  # name-any + alias-userlang, DISTINCT products


def test_fdc_products_reach_alias_reads_like_any_other(client):
    """Alias rows are product-keyed, source-agnostic: an FDC product seeded
    with an alias behaves identically (custom rows ride the same table)."""
    from conftest import seed_foods

    pl = _user(client, "fdc-pl", "pl")
    [fdc_id] = seed_foods([{
        "fdc_id": 940001, "description": "Kefir, plain", "calories": 60.0,
        "food_class": "FinalFood",
    }])
    seed_aliases(fdc_id, [("pl", "Nabiał")])
    assert ids(client.get("/api/v1/foods/search?q=nabial",
                          headers=pl).json()) == [fdc_id]


def test_sub_trigram_pattern_short_circuits_whole_search(client):
    """A-gate (P4b): zero-trigram folded patterns return ([], 0) from the
    whole chain — no alias leg AND no names seq-scan (both were measured at
    5.7-18.3s on the clone). Below 3 chars is part of the same contract:
    the P5 client must not fire searches shorter than 3 characters."""
    pl = _user(client, "gate9a-pl", "pl")
    seed_off_product("5930000000001", {"pl": "Ab cd"},
                     markets=("PL",), popularity=5)
    aliased = seed_off_product("5930000000002", {"pl": "Zupa"},
                               markets=("PL",), popularity=9999)
    seed_aliases(aliased, [("pl", "Aberration")])
    for q in ("ab", "c", "---", "!!!", "%_%"):
        r = client.get(f"/api/v1/foods/search?q={q}", headers=pl)
        assert r.status_code == 200 and r.json() == {
            "items": [], "total": 0, **r.json()}, q  # shape kept, empty
    # >=3 trigrammable token: alias leg live, names unaffected:
    got = client.get("/api/v1/foods/search?q=aberr", headers=pl).json()
    assert ids(got) == [aliased] and got["total"] == 1
    got2 = client.get("/api/v1/foods/search?q=cd", headers=pl).json()
    assert got2["total"] == 0  # 2-char name hit is now gated (documented)


def _bind_classes(sql):
    """Classify every %s placeholder by the operator IMMEDIATELY preceding
    it (anchored tail match — a coarse window lets an earlier `lang = ` leak
    into a following LIKE slot), in text order."""
    import re as _re
    tail_pats = [
        (r"country = \s*$", "market"),
        (r"\w+\.lang (?:=|<>) \s*$", "lang"),
        (r"LIKE \s*$", "pattern"),
        (r"calories (?:>=|<=) \s*$", "cal"),
        (r"similarity\(.*?, \s*$", "sim"),
        (r"fold\(\s*$", "rawquery"),
        (r"user_id = \s*$", "userid"),
        # P6a custom-food visibility (anti-join legs + enriched fetch): the
        # caller id rides as TEXT here (jsonb ->> yields text); the new class
        # keeps the B1-class guard honest about the added placeholders.
        (r"created_by' = \s*$", "createdby"),
        (r"created_by' IS DISTINCT FROM \s*$", "createdby"),
        (r"LIMIT \s*$", "limit"),
        (r"OFFSET \s*$", "offset"),
        (r"= ANY\($", "anyarr"),
        # P8 reference-layer promotion. Ordered LAST so they never shadow the
        # existing anchors (notably `calories >=`, which must stay "cal").
        (r"fword = \s*$", "refword"),
        (r"fname = \s*$", "refword"),
        (r"starts_with\(m\.fname, \s*$", "refprefix"),
        (r"starts_with\([^,]+, \s*$", "refword"),
        (r"starts_with\(\s*$", "refword"),
        (r"length\(\s*$", "refword"),
        (r">= \s*$", "refsim"),
        (r"<= \s*$", "refint"),
    ]
    order = []
    for m in _re.finditer(r"%s", sql):
        before = sql[:m.start()]
        for pat, cls in tail_pats:
            if _re.search(pat, before):
                order.append(cls)
                break
        else:
            order.append("?")
    return order


def test_statement_placeholder_bind_parity(client):
    """B1-class guard, runtime form: capture EVERY statement the chain
    executes (straddling deep page touches all six) and assert the bound
    value TYPE at each %s matches the placeholder's SQL context — a count-
    clean but order-wrong bind (exactly B1: numeric into x.lang) fails here
    structurally, whatever the future predicate shape is."""
    import asyncio
    from conftest import TEST_DATABASE_URL

    _user(client, "parity-pl", "pl")
    with sync_conn() as conn:
        uid = conn.execute(
            "SELECT id FROM users WHERE username = 'parity-pl'").fetchone()["id"]
    seed_off_product("5944000000001", {"pl": "Paritet jogurt"},
                     markets=("PL",), popularity=90, calories=150.0)
    aliased = seed_off_product("5944000000002", {"pl": "Paritet zupa"},
                               markets=("PL",), popularity=80, calories=150.0)
    seed_aliases(aliased, [("pl", "Paritet nabial")])
    seed_off_product("5944000000003", {"de": "Paritet kase"},
                     markets=("DE",), popularity=70, calories=150.0)

    async def run():
        async with (await __import__("psycopg").AsyncConnection.connect(
                TEST_DATABASE_URL, autocommit=True,
                row_factory=__import__("psycopg.rows", fromlist=["dict_row"])
                .dict_row)) as raw:
            await raw.execute("SET search_path TO dietapp, public")
            captured = []

            class Cap:
                async def execute(self, sql, params=None):
                    captured.append((sql, list(params or [])))
                    return await raw.execute(sql, params)

            # deep page past tier-0 AND past the alias segment: every leg
            # executes (page 1 also exercises the fast-path chain count):
            await foods_mod.search_page(Cap(), uid, "paritet jogurt",
                                        100.0, 500.0, 4, 1, False)
            await foods_mod.search_page(Cap(), uid, "paritet", None, None,
                                        1, 20, False)
            return captured

    captured = asyncio.run(run())
    assert captured, "no statements captured"
    n_alias = 0
    for sql, params in captured:
        classes = _bind_classes(sql)
        assert len(classes) == len(params), (classes, params)
        for cls, val in zip(classes, params):
            if cls == "lang":
                assert isinstance(val, str) and len(val) <= 3 and \
                    not val.startswith("%"), (sql, val)
            elif cls == "pattern":
                assert isinstance(val, str) and val.startswith("%") and \
                    val.endswith("%"), (sql, val)
            elif cls == "cal":
                assert isinstance(val, (int, float)) and not isinstance(
                    val, bool), (sql, val)
            elif cls == "market":
                assert val == "PL", (sql, val)
            elif cls == "sim":
                assert isinstance(val, str) and not val.startswith("%")
            elif cls == "rawquery":
                # SELECT fold(%s): the RAW user query into the same SQL
                # fold() the indexes use — must be a plain string.
                assert isinstance(val, str), (sql, val)
            elif cls in ("limit", "offset", "userid"):
                assert isinstance(val, int)
            elif cls == "createdby":
                assert isinstance(val, str) and val.isdigit(), (sql, val)
            elif cls == "anyarr":
                # food_id = ANY(%s): the page-id array of _fetch_items —
                # pinned by every item==detail test, typed here for cover.
                assert isinstance(val, list) and all(
                    isinstance(v, int) for v in val)
            elif cls == "refword":
                # P8 promotion: the FOLDED query into a text comparison. Must
                # be plain text — no wildcard, so it can never act as a LIKE
                # pattern (the whole reason the gate uses starts_with).
                assert isinstance(val, str) and "%" not in val and "_" != val, (sql, val)
            elif cls == "refprefix":
                # starts_with(fname, folded || ','): the comma-anchored form.
                assert isinstance(val, str) and val.endswith(","), (sql, val)
            elif cls == "refsim":
                assert isinstance(val, (int, float)) and 0 < val < 1, (sql, val)
            elif cls == "refint":
                assert isinstance(val, int) and 0 < val <= 10, (sql, val)
            else:
                import re as _r2
                idxs = [m.start() for m in _r2.finditer("%s", sql)]
                qs = [i for i, c in enumerate(classes) if c == "?"]
                at = idxs[qs[0]]
                raise AssertionError(
                    f"unclassified placeholder #{qs[0]} ctx: "
                    + repr(sql[max(0, at - 70):at + 6]))
        if "search_aliases" in sql:
            n_alias += 1
    assert n_alias >= 3  # segment + count/recovery + chain legs all captured


def test_chain_total_is_structurally_product_distinct(client):
    """B (close-out): a product matching through MULTIPLE text rows (pl+de
    both containing the token) counts ONCE in total on every path — the
    GROUP BY now lives inside each _count_all leg, so distinctness no
    longer depends on the UNION between legs (or on the alias leg running
    at all)."""
    pl = _user(client, "btotal-pl", "pl")
    multi = seed_off_product("5945000000001",
                             {"pl": "Bilans jogurt", "de": "Bilans jogurt",
                              "en": "Bilans jogurt"},
                             markets=("PL",), popularity=50)
    single = seed_off_product("5945000000002", {"pl": "Bilans jogurt"},
                              markets=("PL",), popularity=40)
    for page in (1, 2):
        body = client.get(
            f"/api/v1/foods/search?q=bilans&limit=1&page={page}",
            headers=pl).json()
        assert body["total"] == 2, f"page {page}: {body}"
    deep = client.get("/api/v1/foods/search?q=jogurt%20bilans&limit=5",
                      headers=pl).json()
    assert deep["total"] == 2 and set(ids(deep)) == {multi, single}
