#!/usr/bin/env python3
"""Stage 3 (P4a): translation runner for the name-less tail. CHANNEL DECIDED
by the owner (2026-12-17): backend A = LOCAL OLLAMA, model ``gemma3:4b``
(measured ~5.8 tok/s on this 4-core CPU box, 7.5 GB RAM). The runner stays
pluggable (``--backend openai`` remains the hosted fallback), but the FULL
batch has NOT been run by this build pass — P4a ships build + calibration
(`--smoke` + `--dry-run`); the owner triggers the real pass.

Hardware-tuned defaults (gemma3:4b on 4 cores / 7.5 GB, alongside Postgres):
batch 20 names per request; num_ctx 2048 (context memory stays inside RAM
next to the 3.3 GB model; a 20-name batch is ~400 prompt + ~600 completion
tokens); per-request timeout 300 s; keep_alive 30 m so the model is not
re-loaded between batches; CONCURRENCY 1 — parallel requests only split the
same CPU throughput (and add tail latency), so the driver is strictly serial.
A faster-but-weaker comparison option the owner may probe is qwen3:1.7b
(`OFF_TRANSLATE_MODEL=qwen3:1.7b --extra-json '{"think": false}'`) — QA and
resume make an abandoned comparison harmless.

Pipeline position: 06_artifacts produced the work list
(data/off/translation_tail.csv.gz: import-ready products WITHOUT a usable
PL name, already market-tagged). This stage turns it into
`translations_<market>.csv` (code,lang,term,source_backend,model,qa_flags).
02_normalize then OPTIONALLY merges that CSV as gap-fill origin='translated'
food_texts rows (dump rows always win; --translations flag, README
"Translation merge" semantics). NO stage here runs 02/05 — the merge is
load-time, not live-time.

Usage (stdlib only; repo .venv or any python3 >= 3.10):

  # CALIBRATE FIRST — ONE real tiny run against local ollama (default 10
  # names, brand-bearing ones included): prints wall time, completion tokens
  # (ollama usage fields; char-count fallback), derived tok/s and the
  # measured ETA for the PL launch tail and the full tail. Unreachable
  # ollama = clear message + nonzero exit; never hangs past --timeout:
  python3 scripts/off/03_translate.py --backend ollama --market PL --smoke

  # INSPECT WITHOUT CALLING (exact prompt + body; the API key only ever
  # appears as its env-var NAME):
  python3 scripts/off/03_translate.py --backend ollama --market PL --limit 5 --dry-run
  OFF_TRANSLATE_API_BASE=https://api.example.com/v1 \
  python3 scripts/off/03_translate.py --backend openai --market PL --limit 5 --dry-run

  # THE REAL PASS (owner-triggered, resumable):
  #   (a) launch pass — PL tail products with >=5 scans (860 names):
  python3 scripts/off/03_translate.py --backend ollama --market PL --lang pl --min-scans 5
  #   (b) full overnight pass — every PL-tail name (8,782):
  python3 scripts/off/03_translate.py --backend ollama --market PL --lang pl
  #   (c) resume-after-crash — re-run the SAME command; the checkpoint
  #       (work/translate_PL_pl.state.json) skips every finished code.
  # ollama knobs: OLLAMA_HOST (default http://127.0.0.1:11434),
  #               OFF_TRANSLATE_MODEL (default gemma3:4b),
  #               OLLAMA_KEEP_ALIVE (default 30m),
  #               OFF_TRANSLATE_NUM_CTX (default 2048)
  # hosted fallback knobs: OFF_TRANSLATE_API_BASE (required),
  #               OFF_TRANSLATE_API_KEY (required AT CALL TIME — refused
  #               cleanly when absent, never stored in a file),
  #               OFF_TRANSLATE_API_MODEL (default gpt-4o-mini)

  # then the load-time merge (documented, not executed by this stage):
  data/off/venv/bin/python scripts/off/02_normalize.py \
      --translations data/off/translations_PL.csv
  bash scripts/off/05_load.sh post --force   # ~25 min reload — README

Options: --input (tail CSV, .csv or .csv.gz), --market (tail market filter;
default PL), --lang (target language, default pl), --min-scans (tail
unique_scans_n floor, default 0), --limit (first N candidates), --batch-size
(items per request, default 20), --timeout, --retries (extra attempts per
batch, default 2), --state (checkpoint path, default
work/translate_<market>_<lang>.state.json), --out (default
data/off/translations_<market>.csv), --failures (default <out>.failures.csv),
--smoke [N] (real calibration run, default 10 names), --extra-json (merge raw
JSON into the backend request body, e.g. '{"think": false}' to silence
qwen3's thinking mode when comparing models — gemma3 needs nothing).

QA rules per returned term (ALL violations are LISTED in the failures file —
never silently dropped): reply items must ECHO the source name verbatim
(`name_mismatch`, M4 — catches row shifts and reply-side injection) and a
term equal to ANOTHER item's source name is rejected (`cross_row_leak`);
non-empty with letters; NOT identical to the source (`untranslated` — the
smoke-calibration rule: copies add nothing over the fallback display);
length ratio within [LENGTH_RATIO_LO, LENGTH_RATIO_HI]; brand tokens that
appear in the source name must survive in the translation — matched
case/apostrophe-insensitively, a pure casing/apostrophe drift is
DETERMINISTICALLY RESTORED to the source spelling and shipped under a
qa_flags value (review-visible, never silent), a translated-away token fails
QA (`brand_lost:<tok>`) with the candidate kept in the review file.
Encoding sanity: no U+FFFD / control characters. A code with a failure row
gets NO output row, so the merge stage cannot import a bad translation even
with --force.

Checkpoint/resume: the state file records finished codes + failure rows per
run; re-running skips completed codes and APPENDS nothing twice (output is
rewritten from state on every save, so partial CSVs never exist on disk —
os.replace is atomic). Ctrl-C between batches is safe.
"""

import argparse
import csv
import gzip
import json
import os
import pathlib
import re
import sys
import time
import unicodedata
import urllib.error
import urllib.request

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import off_common as oc  # noqa: E402
sys.path.insert(0, str(oc.ROOT / "scripts" / "off"))

# QA bands and token rules are DETERMINISTIC constants: pin them in tests.
LENGTH_RATIO_LO, LENGTH_RATIO_HI = 0.35, 3.0
BRAND_TOKEN_MIN = 4          # shorter brand fragments are too ambiguous
OUT_HEADER = ("code", "lang", "term", "source_backend", "model", "qa_flags")
DEFAULT_OLLAMA_MODEL = os.environ.get("OFF_TRANSLATE_MODEL", "gemma3:4b")
DEFAULT_OAI_MODEL = os.environ.get("OFF_TRANSLATE_API_MODEL", "gpt-4o-mini")
# Owner-calibrated for gemma3:4b on a 4-core CPU box (7.5 GB RAM, Postgres
# resident alongside): small context, long keep-alive, serial requests.
DEFAULT_NUM_CTX = int(os.environ.get("OFF_TRANSLATE_NUM_CTX", "2048"))
DEFAULT_KEEP_ALIVE = os.environ.get("OLLAMA_KEEP_ALIVE", "30m")
DEFAULT_TIMEOUT = 300
USER_PROMPT_CONTRACT = (
    'Reply with JSON only: {"t":[{"c":"<code>","n":"<name copied from the '
    'input>","x":"<translated name>"}]} covering every input item exactly '
    'once. The "n" field MUST echo the input name verbatim.'
)


# unaccent also folds these mark-less letters; kept in sync with
# 02_normalize._FOLD_EXTRA (QA-only use, small enough to mirror here — the
# stages stay independently runnable).
_FOLD_EXTRA = str.maketrans({
    "ı": "i", "ŀ": "l", "ł": "l", "Ń": "n", "ŉ": "n", "ŧ": "t", "ø": "o",
    "đ": "d", "æ": "ae", "œ": "oe", "ß": "ss", "Ŋ": "n", "ħ": "h",
})


def fold(text):
    """Same approximation as 02_normalize.fold_term (kept local so this
    stage stays import-light); QA only."""
    d = unicodedata.normalize("NFD", str(text).lower())
    return "".join(c for c in d if not unicodedata.combining(c)).translate(
        _FOLD_EXTRA)


# --------------------------------------------------------------------------
# input
# --------------------------------------------------------------------------

def load_candidates(path, market="PL", lang="pl", min_scans=0, limit=0):
    """Tail CSV -> [ {code, name, brands, scans} ] (market-filtered, ordered,
    deduped by code, self-target rows dropped). Raises when the file or its
    header shape is wrong — an empty run must be EXPLICIT, never a silently
    empty translations file."""
    p = pathlib.Path(path)
    if not p.is_file():
        raise FileNotFoundError(
            f"{p} missing — run scripts/off/06_artifacts.py first")
    opener = (gzip.open if p.suffix == ".gz" else open)
    out, seen = [], set()
    with opener(p, "rt", newline="", encoding="utf-8") as fh:
        reader = csv.DictReader(fh)
        need = {"code", "name", "market", "unique_scans_n"}
        if not reader.fieldnames or not need <= set(reader.fieldnames):
            raise ValueError(f"{p}: tail CSV needs columns {sorted(need)}, "
                             f"found {reader.fieldnames}")
        for row in reader:
            if market and row["market"] != market:
                continue
            try:
                scans = int(row["unique_scans_n"] or 0)
            except ValueError:
                scans = 0
            if scans < min_scans:
                continue
            code = row["code"].strip()
            name = (row["name"] or "").strip()
            if not code or not name or code in seen:
                continue
            # (name_source stays informational: the TAIL is by definition the
            # set WITHOUT a usable target-language name — no extra gate.)
            seen.add(code)
            out.append({"code": code, "name": name,
                        "brands": (row.get("brands") or "").strip(),
                        "scans": scans})
            if limit and len(out) >= limit:
                break
    return out


# --------------------------------------------------------------------------
# prompt + backends
# --------------------------------------------------------------------------

def build_messages(items, lang):
    """The one shared prompt (both backends send the same messages array).

    The MUST-translate sentence + the one-shot example are P4a SMOKE
    CALIBRATION, not filler: gemma3:4b at temperature 0 returned all 10
    smoke names VERBATIM against the rules-only prompt (2026-12-17);
    instructions alone were not enough for this small model, an example was.
    """
    system = (
        f"You translate grocery product names into natural {lang}. Echo the "
        "requested JSON keys {c,n,x} for every item (n = the input name "
        "copied verbatim). You MUST "
        f"translate every name into {lang}: returning the source unchanged "
        "is a failure (unless the name is already Polish). Rules: "
        "1) translate descriptive words only; "
        "2) keep brand names, trade names, letters+digits markers (e.g. "
        "'0,0%', 'B2'), and quantity strings (e.g. '400 g') EXACTLY as in "
        "the source; 3) never add marketing text, claims or notes; "
        "4) one output per input item; "
        "5) never copy text between items. "
        'Structure example (do NOT reuse its words): input '
        '{"items":[{"c":"EX","n":"Example Bread","b":"Xmark"}]} '
        '-> reply {"t":[{"c":"EX","n":"Example Bread",'
        '"x":"Xmark Przykładowy Chleb"}]}')
    user = json.dumps(
        {"items": [{"c": it["code"], "n": it["name"], "b": it["brands"]}
                   for it in items]}, ensure_ascii=False)
    return [{"role": "system", "content": system},
            {"role": "user", "content": user + "\n" + USER_PROMPT_CONTRACT}]


def parse_reply(text, want):
    """Model reply -> {code: term}. `want` is {code: expected_name} (a plain
    list of codes is accepted too, disabling the echo check). Accepts the
    documented object form or a bare list; unknown/missing/duplicate codes
    are reported, never guessed. M4: an item whose echoed "n" differs from
    the input name is REJECTED (`name_mismatch:<code>`) — a deterministic
    catch for batch misalignment and for reply-side prompt injection (the
    model restating a different string proves it processed the wrong row).
    Returns (terms, problems)."""
    if not isinstance(want, dict):
        want = {c: None for c in want}
    try:
        obj = json.loads(text)
    except ValueError:
        m = re.search(r"\{.*\}|\[.*\]", text or "", re.S)
        if not m:
            return {}, ["unparseable_reply"]
        try:
            obj = json.loads(m.group(0))
        except ValueError:
            return {}, ["unparseable_reply"]
    rows = obj.get("t") if isinstance(obj, dict) else obj
    if not isinstance(rows, list):
        return {}, ["bad_shape"]
    terms, problems = {}, []
    rejected: set[str] = set()  # F: first-reject wins; no missing_code pile-on
    by_name = {}
    for c, n in want.items():
        if n:
            by_name.setdefault(str(n).strip(), c)
    for r in rows:
        if not (isinstance(r, dict) and isinstance(r.get("c"), str)):
            problems.append("bad_item")
            continue
        c = r["c"].strip()
        x = r.get("x")
        if c not in want:
            problems.append(f"unknown_code:{c}")
            continue
        if want[c] is not None:
            echo = r.get("n")
            if not isinstance(echo, str) or echo.strip() != want[c].strip():
                problems.append(f"name_mismatch:{c}")
                rejected.add(c)
                continue
            x = r.get("x")
            if isinstance(x, str) and x.strip() in by_name \
                    and by_name[x.strip()] != c:
                # close-out: a reply equal to ANOTHER item's source name is
                # row misalignment (or example leakage) — reject the item,
                # never let it become someone else's name.
                problems.append(f"cross_row_leak:{c}")
                rejected.add(c)
                continue
        if c in terms:
            problems.append(f"duplicate_code:{c}")
            rejected.add(c)
            continue
        terms[c] = x if isinstance(x, str) else ""
    for c in want:
        if c not in terms and c not in rejected:
            problems.append(f"missing_code:{c}")
    return terms, problems


class OllamaBackend:
    name = "ollama"

    def __init__(self, host=None, model=None, timeout=DEFAULT_TIMEOUT,
                 extra=None):
        self.host = (host or os.environ.get("OLLAMA_HOST",
                                           "http://127.0.0.1:11434")).rstrip("/")
        self.model = model or DEFAULT_OLLAMA_MODEL
        self.timeout = timeout
        self.extra = extra or {}
        # token stats of the last call (ollama usage fields) — smoke reads it:
        self.last_usage = {}

    def request_body(self, messages):
        return {"model": self.model, "messages": messages, "stream": False,
                "format": "json",
                "options": {"temperature": 0, "num_ctx": DEFAULT_NUM_CTX},
                "keep_alive": DEFAULT_KEEP_ALIVE, **self.extra}

    def preview(self, messages):
        body = json.dumps(self.request_body(messages), ensure_ascii=False)
        return [f"POST {self.host}/api/chat",
                "  (equivalent: curl -sS " + self.host +
                "/api/chat -d '<the JSON below>')",
                "  body:", "    " + body]

    def call(self, messages):
        req = urllib.request.Request(
            self.host + "/api/chat",
            data=json.dumps(self.request_body(messages)).encode("utf-8"),
            headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=self.timeout) as resp:
            payload = json.loads(resp.read().decode("utf-8"))
        self.last_usage = {
            "eval_count": payload.get("eval_count"),
            "prompt_eval_count": payload.get("prompt_eval_count"),
        }
        return payload["message"]["content"]


class OpenAIBackend:
    name = "openai"
    ENV_KEY = "OFF_TRANSLATE_API_KEY"
    ENV_BASE = "OFF_TRANSLATE_API_BASE"

    def __init__(self, base_url=None, key=None, model=None, timeout=120,
                 extra=None):
        self.base = (base_url or os.environ.get(self.ENV_BASE) or "").rstrip("/")
        # key() resolves lazily so --dry-run on an unconfigured machine still
        # previews; call() REFUSES without the key (never an empty auth).
        self.key = key or os.environ.get(self.ENV_KEY) or ""
        self.model = model or DEFAULT_OAI_MODEL
        self.timeout = timeout
        self.extra = extra or {}
        if not self.base:
            raise SystemExit(f"{self.__class__.name} backend needs "
                             f"{self.ENV_BASE} (e.g. https://api.openai.com/v1)")

    def request_body(self, messages):
        return {"model": self.model, "messages": messages, "temperature": 0,
                "response_format": {"type": "json_object"}, **self.extra}

    def _headers(self, masked):
        v = ("$OFF_TRANSLATE_API_KEY" if masked else self.key) or \
            "<REFUSED: set OFF_TRANSLATE_API_KEY>"
        return {"Authorization": "Bearer " + v,
                "Content-Type": "application/json"}

    def preview(self, messages):
        return [f"POST {self.base}/chat/completions",
                f"  headers: {json.dumps(self._headers(masked=True))}",
                "  body:", "    " + json.dumps(
                    self.request_body(messages), ensure_ascii=False)]

    def call(self, messages):
        if not self.key:
            raise SystemExit(
                f"{self.ENV_KEY} is not set — refusing to call the hosted API "
                "without a key (put it in the environment, never in a file).")
        req = urllib.request.Request(
            self.base + "/chat/completions",
            data=json.dumps(self.request_body(messages)).encode("utf-8"),
            headers=self._headers(masked=False))
        with urllib.request.urlopen(req, timeout=self.timeout) as resp:
            payload = json.loads(resp.read().decode("utf-8"))
        return payload["choices"][0]["message"]["content"]


def make_backend(kind, args):
    if kind == "ollama":
        return OllamaBackend(model=args.model, timeout=args.timeout,
                            extra=args.extra_json)
    if kind == "openai":
        return OpenAIBackend(model=args.model, timeout=args.timeout,
                             extra=args.extra_json)
    oc.die(f"unknown backend {kind!r} (ollama|openai)")


# --------------------------------------------------------------------------
# QA (the plan's rules; every violation is LISTED, never auto-rejected)
# --------------------------------------------------------------------------

BAD_CHARS_RE = re.compile(r"[\uFFFD\x00-\x08\x0B\x0C\x0E-\x1F]")


def brand_requirements(name, brands):
    """[(folded_key, source_spelling)] for brand words that actually appear
    IN the source name — those are the ones the translation must carry.
    source_spelling is the NAME's own token (original casing/apostrophe), the
    deterministic restore target."""
    name_map = {}
    for part in re.split(r"[\s,;]+", name or ""):
        key = fold(re.sub(r"['’]", "", part))
        if key and key not in name_map:
            name_map[key] = part
    out, seen = [], set()
    for frag in re.split(r"[,;]", brands or ""):
        for part in re.split(r"\s+", frag.strip()):
            key = fold(re.sub(r"['’]", "", part))
            if len(key) >= BRAND_TOKEN_MIN and key in name_map \
                    and key not in seen:
                seen.add(key)
                out.append((key, name_map[key]))
    return out


def apply_brand_rules(term, reqs):
    """Returns (cleaned, flags, missing). PRESENCE is matched loosely (any
    casing, any/absent apostrophe — fold-level drift on a brand is the normal
    model failure); a match that differs from the source spelling is
    DETERMINISTICALLY RESTORED to it and flagged for review
    (brand_casing_restored). A brand the model translated or transliterated
    away entirely has no deterministic restore target -> 'missing' (the row
    fails QA and lands in the review file, never ships silently)."""
    flags, missing = [], []
    for key, spelling in reqs:
        pat = "".join(r"['’]?" if ch in "'’" else re.escape(ch)
                      for ch in spelling)
        m = re.search(pat, term, flags=re.IGNORECASE)
        if m is None:
            missing.append(key)
            continue
        if m.group(0) != spelling:
            term = term[:m.start()] + spelling + term[m.end():]
            flags.append(f"brand_casing_restored:{key}")
    return term, flags, missing


def qa_check(source, term, brands):
    """Returns (reason_or_None, cleaned_term, flags). Order matters only for
    the report; brand restore runs BEFORE the ratio bound is (re)checked so a
    restored casing never trips the band.

    ``untranslated`` (P4a smoke calibration, 2026-12-17): gemma3:4b answered
    WHOLE NAMES VERBATIM on every smoke row. Identity adds zero value over
    the existing fallback display (the foreign name is already shown), and
    would ship a lang='pl' food_texts row that is not Polish — QA FAILS it
    into the review file instead of importing it."""
    if not term or not term.strip():
        return "empty", term, []
    if BAD_CHARS_RE.search(term):
        return "encoding_sanity", term, []
    if not re.search(r"\w", unicodedata.normalize("NFC", term)):
        return "no_letters", term, []
    if term.strip() == source.strip():
        return "untranslated", term, []
    cleaned, flags, missing = apply_brand_rules(
        term.strip(), brand_requirements(source, brands))
    if missing:
        return f"brand_lost:{missing[0]}", term, flags
    ratio = len(cleaned) / max(1, len(source.strip()))
    if not (LENGTH_RATIO_LO <= ratio <= LENGTH_RATIO_HI):
        return f"length_ratio({ratio:.2f})", term, flags
    return None, cleaned, flags


# --------------------------------------------------------------------------
# checkpoint state
# --------------------------------------------------------------------------

class State:
    """{code: term} done-set + failures, JSON-file-backed, atomic save."""

    def __init__(self, path):
        self.path = pathlib.Path(path)
        self.done = {}    # code -> {"term", "backend", "model"}
        self.failures = []  # [code, where, reason, detail]

    def load(self):
        if self.path.is_file():
            # 8e: a corrupt checkpoint is a WORD refusal, never a traceback —
            # it usually means an interrupted-era manual edit; the operator
            # fixes or deletes the file deliberately.
            try:
                data = json.loads(self.path.read_text(encoding="utf-8"))
            except ValueError as exc:
                raise SystemExit(
                    f"checkpoint {self.path} is corrupt JSON ({exc}); "
                    "repair it or delete it to restart from scratch")
            self.done = data.get("done", {})
            self.failures = [list(x) for x in data.get("failures", [])]
        return self

    def save(self):
        # M3 close-out: a code that LATER succeeds retires its failure rows
        # (empty-code rows are run-level and stay).
        self.failures = [f for f in self.failures
                         if not f or not f[0] or f[0] not in self.done]
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps(
            {"done": self.done, "failures": self.failures},
            ensure_ascii=False), encoding="utf-8")
        os.replace(tmp, self.path)

    def write_outputs(self, out_path, fail_path, lang):
        tmp = pathlib.Path(str(out_path) + ".tmp")
        with tmp.open("w", newline="", encoding="utf-8") as fh:
            w = csv.writer(fh)
            w.writerow(OUT_HEADER)
            for code in sorted(self.done):
                d = self.done[code]
                w.writerow([code, lang, d["term"], d["backend"], d["model"],
                            ";".join(d.get("flags", []))])
        os.replace(tmp, out_path)
        ftmp = pathlib.Path(str(fail_path) + ".tmp")
        with ftmp.open("w", newline="", encoding="utf-8") as fh:
            w = csv.writer(fh)
            w.writerow(["code", "stage", "reason", "detail"])
            w.writerows(sorted({tuple(x) for x in self.failures}))  # dedupe across runs
        os.replace(ftmp, fail_path)


# --------------------------------------------------------------------------
# driver
# --------------------------------------------------------------------------

def run_batch(backend, items, lang, retries, sleep=time.sleep):
    """One batched call with retry; returns (ok dict, failures list)."""
    messages = build_messages(items, lang)
    codes = [it["code"] for it in items]
    by_code = {it["code"]: it for it in items}
    last = "n/a"
    for attempt in range(retries + 1):
        try:
            raw = backend.call(messages)
        except (urllib.error.URLError, OSError, KeyError, ValueError) as exc:
            last = f"transport({type(exc).__name__}: {str(exc)[:120]})"
            if attempt < retries:
                sleep(min(8, 1.5 * (2 ** attempt)))
            continue
        terms, problems = parse_reply(raw, {c: by_code[c]["name"]
                                            for c in codes})
        ok, fails = {}, []
        for code, term in terms.items():
            reason, cleaned, flags = qa_check(
                by_code[code]["name"], term, by_code[code]["brands"])
            if reason:
                fails.append([code, "qa", reason, (term or "")[:160]])
            else:
                ok[code] = {"term": cleaned, "backend": backend.name,
                            "model": getattr(backend, "model", ""),
                            "flags": flags}
        for p in problems:
            if p.startswith(("missing_code:", "name_mismatch:")):
                fails.append([p.split(":", 1)[1], "reply", p, ""])
            elif p not in ("unparseable_reply", "bad_shape"):
                fails.append(["", "reply", p, ""])
        # M3/M4 close-out: when the model ANSWERED, the per-item rows are
        # the truth — return immediately (retrying cannot fix a systematic
        # echo-mismatch or a dropped item). Only wholly-unparseable replies
        # (a format wobble) earn a retry.
        retryable = bool(problems) and set(problems) <= {
            "unparseable_reply", "bad_shape"}
        if ok or not retryable:
            return ok, fails
        last = "unusable_reply"
        if attempt < retries:
            sleep(1.0)
    stage = "transport" if last.startswith("transport") else "reply"
    return {}, [[it["code"], stage, last, ""] for it in items]


def run_smoke(args, extra):
    """ONE real batch against the configured backend + measured extrapolation.
    Zero file writes; nonzero exit (2) when the backend is unreachable."""
    backend = make_backend(args.backend, argparse.Namespace(
        model=args.model, timeout=args.timeout, extra_json=extra))
    cands = load_candidates(args.input, market=args.market, lang=args.lang,
                            min_scans=0)
    branded = [c for c in cands if brand_requirements(c["name"], c["brands"])]
    branded_ids = {c["code"] for c in branded}
    plain = [c for c in cands if c["code"] not in branded_ids]
    n = max(1, args.smoke)
    picks = (branded[:max(1, n // 3)] + plain)[:n]
    print(f"=== SMOKE: {len(picks)} names via {args.backend} "
          f"({backend.model}), serial, timeout {backend.timeout}s ===")
    t0 = time.perf_counter()
    try:
        raw = backend.call(build_messages(picks, args.lang))
    except (urllib.error.URLError, OSError) as exc:
        print(f"SMOKE FAIL: backend unreachable/timeout — {exc}")
        return 2
    wall = time.perf_counter() - t0
    terms, problems = parse_reply(
        raw, {c["code"]: c["name"] for c in picks})
    usage = getattr(backend, "last_usage", {}) or {}
    out_tokens = usage.get("eval_count") or 0
    in_tokens = usage.get("prompt_eval_count") or 0
    chars = sum(len(t) for t in terms.values())
    print(f"wall={wall:.1f}s  items={len(picks)}  ok={len(terms)}  "
          f"problems={len(problems)}")
    if out_tokens:
        print(f"tokens: prompt={in_tokens} completion={out_tokens} "
              f"-> {out_tokens / wall:.1f} tok/s")
    else:  # backend without usage fields: char-count fallback, stated
        print(f"tokens: usage fields absent — char proxy={chars} "
              f"-> {chars / wall:.1f} chars/s")
    spn = wall / max(1, len(picks))
    launch = [c for c in cands if c["scans"] >= 5]
    rate = (out_tokens / wall) if out_tokens else 0.0
    for label, cnt in ((f"launch tail (min_scans>=5) {len(launch):,}", len(launch)),
                       (f"full tail {len(cands):,}", len(cands))):
        eta_h = cnt * spn / 3600
        print(f"ETA {label}: ~{cnt * spn / 60:.0f} min ({eta_h:.1f} h) serial "
              f"at {spn:.1f}s/name" + (f" ({rate:.1f} tok/s)" if rate else ""))
    print("--- per-row QA ---")
    for c in picks:
        term = terms.get(c["code"])
        if term is None:
            print(f"  {c['code']} MISSING in reply")
            continue
        reason, cleaned, flags = qa_check(c["name"], term, c["brands"])
        note = f"FAIL {reason}" if reason else "ok"
        if flags:
            note += " flags=" + ",".join(flags)
        print(f"  {c['code']} [{note}]\n      src: {c['name']}\n      out: {cleaned}")
    print("(first batch may include model load; keep_alive="
          f"{DEFAULT_KEEP_ALIVE} amortizes it across the run)")
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--backend", choices=("ollama", "openai"), required=True)
    ap.add_argument("--input", default=str(oc.OFF_DIR / "translation_tail.csv.gz"))
    ap.add_argument("--market", default="PL")
    ap.add_argument("--lang", default="pl")
    ap.add_argument("--min-scans", type=int, default=0)
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--batch-size", type=int, default=20)
    ap.add_argument("--retries", type=int, default=2)
    ap.add_argument("--timeout", type=int, default=DEFAULT_TIMEOUT)
    ap.add_argument("--model", default="", help="override the backend default")
    ap.add_argument("--extra-json", default="",
                    help="raw JSON merged into the request body, e.g. '{\"think\":false}'")
    ap.add_argument("--state", default="")
    ap.add_argument("--out", default=str(oc.OFF_DIR / "translations_{market}.csv"))
    ap.add_argument("--failures", default="{out}.failures.csv")
    ap.add_argument("--smoke", nargs="?", const=10, type=int, default=0,
                    help="real calibration batch (default 10 names), no files")
    ap.add_argument("--dry-run", action="store_true",
                    help="print prompts + commands per backend, call nothing")
    args = ap.parse_args(argv)

    out_path = args.out.format(market=args.market)
    fail_path = args.failures.format(out=out_path)
    state_path = args.state or str(oc.WORK_DIR /
                                   f"translate_{args.market}_{args.lang}.state.json")
    extra = json.loads(args.extra_json) if args.extra_json else {}

    cands = load_candidates(args.input, market=args.market, lang=args.lang,
                            min_scans=args.min_scans, limit=args.limit)
    oc.log(f"candidates: {len(cands):,} (market={args.market} "
           f"min_scans={args.min_scans} limit={args.limit or 'off'})")
    if not cands:
        oc.die("no candidates — empty run refused (check --market/--input)")

    if args.smoke:
        return run_smoke(args, extra)

    if args.dry_run:
        # Preview ONLY the selected backend (the owner runs the command twice
        # to compare A/B side by side); NOTHING here opens a connection and
        # the API key is never printed — only its env-var NAME.
        print("=== DRY RUN — no calls, no files written ===")
        batch = cands[:min(len(cands), args.batch_size)]
        messages = build_messages(batch, args.lang)
        print(f"QA rules: length ratio in [{LENGTH_RATIO_LO}, {LENGTH_RATIO_HI}], "
              "non-empty + letters, no U+FFFD/control chars, brand tokens "
              "(>=4 chars present in the source name) survive folded verbatim\n")
        kind = args.backend
        try:
            backend = (OllamaBackend if kind == "ollama" else OpenAIBackend)(
                model=args.model or None, extra=extra)
        except SystemExit as exc:   # e.g. openai without a base URL: show it
            print(f"--- backend {kind}: refused — {exc}\n")
            return 0
        print(f"--- backend {kind} ({backend.model}) ---")
        for line in backend.preview(messages):
            print(line)
        print(f"\n--- would send {len(batch)} items in 1 batch "
              f"(of {len(cands):,} candidates, batch-size {args.batch_size})")
        return 0

    backend = make_backend(args.backend, argparse.Namespace(
        model=args.model, timeout=args.timeout, extra_json=extra))
    state = State(state_path).load()
    todo = [c for c in cands if c["code"] not in state.done]
    oc.log(f"resume: {len(state.done):,} done, {len(state.failures):,} failures "
           f"on record; {len(todo):,} to go")
    t0 = time.time()
    for i in range(0, len(todo), args.batch_size):
        batch = todo[i:i + args.batch_size]
        ok, fails = run_batch(backend, batch, args.lang, args.retries)
        state.done.update(ok)
        state.failures.extend(fails)
        state.save()          # atomic; interrupt-safe at any point
        # M3: CSVs are CURRENT after every batch (8.7k rows rewrite in well
        # under a second), so a hard stop loses nothing beyond that batch.
        state.write_outputs(out_path, fail_path, args.lang)
        oc.log(f"batch {i // args.batch_size + 1}: ok={len(ok)} fail={len(fails)} "
               f"cum={len(state.done):,}/{len(todo):,} ({round(time.time()-t0)}s)")
    state.write_outputs(out_path, fail_path, args.lang)
    oc.log(f"wrote {out_path} ({len(state.done):,} rows) and "
           f"{fail_path} ({len(state.failures):,} review rows)")
    if not state.done:
        oc.die("zero translations survived QA — backend output unusable; "
               f"inspect {fail_path}")
    oc.log("TRANSLATE_OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
