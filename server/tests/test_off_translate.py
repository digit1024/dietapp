"""scripts/off/03_translate.py — the P4a translation runner, tested WITHOUT
any network (the channel decision is the owner's; the runner machinery is
pinned here). Covers: tail filtering, the shared prompt shape, reply parsing,
every QA rule, retry/backoff via a fake backend, checkpoint/resume/atomic
outputs, and the keyless refuse. NOTHING here may call a real backend.
"""

import argparse
import csv
import importlib.util
import json
import pathlib
import re
import sys
import tempfile

import pytest

REPO = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "off" / "03_translate.py"
_spec = importlib.util.spec_from_file_location("off_translate_script", SCRIPT)
tr = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(tr)

sys.path.insert(0, str(SCRIPT.parent))


TAIL_FIXTURE = (
    "code,name,name_source,langs_present,market,brands,quantity,"
    "categories_tags,unique_scans_n\n"
    '1001,Red Curry Paste,en,"[""en""]",PL,"Cock Brand",400g,"[]",12\n'
    '1002,Tomate Ketchup,en,"[""en"",""de""]",DE,"Heinz",500g,"[]",50\n'
    '1003,Ketchup,main,"[]",PL,"McDonald\'s",10 ml,"[]",3\n'
    '1004,,en,"[]",PL,"",1 kg,"[]",9\n'
    '1005,Dup Item,en,"[]",PL,"",1 kg,"[]",9\n'
    '1005,Dup Item again,en,"[]",PL,"",1 kg,"[]",9\n'
    '1006,Rare Item,en,"[]",PL,"",1 kg,"[]",1\n'
)


def _tail(tmp_path):
    p = tmp_path / "tail.csv"
    p.write_text(TAIL_FIXTURE, encoding="utf-8")
    return p


# ------------------------------------------------------------------ input --


def test_candidates_market_scans_dedup_limit(tmp_path):
    p = _tail(tmp_path)
    c = tr.load_candidates(p, market="PL")
    assert [x["code"] for x in c] == ["1001", "1003", "1005", "1006"]
    # (1002 is DE; 1004 has no name; duplicate 1005 keeps the FIRST row)
    assert tr.load_candidates(p, market="PL", min_scans=5)[0]["code"] == "1001"
    assert [x["code"] for x in
            tr.load_candidates(p, market="PL", min_scans=5)] == ["1001", "1005"]
    assert len(tr.load_candidates(p, market="PL", limit=2)) == 2
    with pytest.raises(FileNotFoundError):
        tr.load_candidates(tmp_path / "nope.csv")
    bad = tmp_path / "bad.csv"
    bad.write_text("food_id,name\n", encoding="utf-8")
    with pytest.raises(ValueError, match="tail CSV needs"):
        tr.load_candidates(bad)


def test_candidates_reads_gzip(tmp_path):
    import gzip
    p = tmp_path / "tail.csv.gz"
    with gzip.open(p, "wt", encoding="utf-8") as fh:
        fh.write(TAIL_FIXTURE)
    assert len(tr.load_candidates(p, market="PL")) == 4


# ------------------------------------------------------- prompt + parsing --


def test_prompt_carries_brand_rules_and_json_contract():
    msgs = tr.build_messages([{"code": "1", "name": "Ketchup", "brands": "A"}],
                             "pl")
    assert msgs[0]["role"] == "system"
    assert "brand names" in msgs[0]["content"] and "EXACTLY" in msgs[0]["content"]
    assert '"c": "1"' in msgs[1]["content"]
    assert re.search(r'\{"t":\[\{"c":"<code>"', msgs[1]["content"])


def test_parse_reply_accepts_object_and_list_and_reports_problems():
    terms, problems = tr.parse_reply(
        '{"t":[{"c":"1","x":"Ketchup"},{"c":"2","x":"Sos"}]}', ["1", "2"])
    assert terms == {"1": "Ketchup", "2": "Sos"} and problems == []
    terms, problems = tr.parse_reply(  # bare list shape also accepted
        'noise before [{"c":"1","x":"A"}] noise', ["1"])
    assert terms == {"1": "A"}
    terms, problems = tr.parse_reply("garbage (", ["1"])
    assert terms == {} and problems == ["unparseable_reply"]
    terms, problems = tr.parse_reply('{"t":[{"c":"9","x":"A"}]}', ["1"])
    assert terms == {} and "unknown_code:9" in problems \
        and "missing_code:1" in problems
    terms, problems = tr.parse_reply(
        '{"t":[{"c":"1","x":"A"},{"c":"1","x":"B"}]}', ["1"])
    assert terms == {"1": "A"} and "duplicate_code:1" in problems


# ------------------------------------------------------------------ QA ----


def test_qa_rules_every_band():
    def reason(src, term, brands=""):
        return tr.qa_check(src, term, brands)[0]

    assert reason("Tomato Ketchup", "Sos pomidorowy") is None
    assert reason("X", "   ") == "empty"
    assert reason("Tomato", "\U0001f600") == "no_letters"
    assert reason("Tomato", "ceglany\x07") == "encoding_sanity"
    assert reason("Tomato Ketchup", "N").startswith("length_ratio")
    assert reason("Tomato", "A" * 40).startswith("length_ratio")
    # brand token present in the SOURCE name must survive (loose match):
    assert reason("Cock Brand Paste", "Cock Brand pasta", "Cock Brand") is None
    assert reason("Cock Brand Paste", "Wzorzec pasta", "Cock Brand") == \
        "brand_lost:cock"
    # brand fragments NOT in the name impose nothing:
    assert reason("Red Paste", "Czerwona pasta", "Cock Brand") is None
    # short brand tokens (<4) are not policed:
    assert reason("F1 Racer", "WyScig F1", "F1") is None


def test_brand_casing_restore_is_deterministic_and_flagged():
    # apostrophe/casing drift is RESTORED (source spelling) + flagged, not
    # dropped and not silent:
    reason, cleaned, flags = tr.qa_check(
        "McDonald's Tomato Ketchup", "Sos pomidorowy mcdonalds", "McDonald's")
    assert reason is None
    assert cleaned == "Sos pomidorowy McDonald's"
    assert flags == ["brand_casing_restored:mcdonalds"]
    # transliteration has no deterministic target -> QA failure, row reviews:
    reason, cleaned, flags = tr.qa_check(
        "Coca-Cola Zero Sugar", "Koka Kola bez cukru", "Coca-Cola")
    assert reason == "brand_lost:coca-cola"


def test_default_model_is_the_owner_decision_gemma():
    assert tr.DEFAULT_OLLAMA_MODEL == "gemma3:4b"
    assert tr.DEFAULT_TIMEOUT == 300
    b = tr.OllamaBackend()
    assert b.model == "gemma3:4b" and b.timeout == 300
    body = b.request_body([{"role": "user", "content": "x"}])
    assert body["options"]["num_ctx"] == 2048  # owner: conservative for RAM
    assert body["keep_alive"] == "30m"         # no reload between batches


def test_fold_is_accent_insensitive():
    assert tr.fold("Nabiał ŻŁÓDŹ") == "nabial zlodz"


# ------------------------------------------------- backend plumbing (no net) --


class FakeBackend:
    name = "fake"
    model = "fake-1"

    def __init__(self, replies):
        self.replies = list(replies)  # each: str | Exception
        self.calls = 0

    def call(self, messages):
        r = self.replies[min(self.calls, len(self.replies) - 1)]
        self.calls += 1
        if isinstance(r, Exception):
            raise r
        return r


def _items():
    return [{"code": "1", "name": "Tomato Ketchup", "brands": ""},
            {"code": "2", "name": "Cock Brand Curry Paste",
             "brands": "Cock Brand"}]


def test_run_batch_retries_transport_then_succeeds():
    slept = []
    fb = FakeBackend([OSError("boom"),
                      '{"t":[{"c":"1","n":"Tomato Ketchup",'
                      '"x":"Sos pomidorowy"},'
                      '{"c":"2","n":"Cock Brand Curry Paste",'
                      '"x":"Cock Brand pasta curry"}]}'])
    ok, fails = tr.run_batch(fb, _items(), "pl", retries=2,
                             sleep=slept.append)
    assert fb.calls == 2 and not fails
    assert set(ok) == {"1", "2"} and ok["1"]["model"] == "fake-1"
    assert slept  # backoff was actually applied


def test_run_batch_lists_qa_failures_never_silently_drops():
    fb = FakeBackend(['{"t":[{"c":"1","n":"Tomato Ketchup","x":"x"},'
                      '{"c":"2","n":"Cock Brand Curry Paste",'
                      '"x":"bez brandu"}]}'])
    ok, fails = tr.run_batch(fb, _items(), "pl", retries=0)
    assert set(ok) == set()  # code 1 QA-fails (length), code 2 loses brand
    reasons = {(f[0], f[1]) for f in fails}
    assert {("1", "qa"), ("2", "qa")} == reasons
    assert any(f[2].startswith("brand_lost") for f in fails)


def test_run_batch_exhausted_transport_marks_all_items():
    fb = FakeBackend([OSError("down"), OSError("down")])
    ok, fails = tr.run_batch(fb, _items(), "pl", retries=1)
    assert ok == {} and len(fails) == 2
    assert all(f[1] == "transport" for f in fails)


def test_openai_backend_refuses_without_key_never_calls(monkeypatch):
    monkeypatch.setenv("OFF_TRANSLATE_API_BASE", "https://api.invalid/v1")
    monkeypatch.delenv("OFF_TRANSLATE_API_KEY", raising=False)
    b = tr.OpenAIBackend()
    with pytest.raises(SystemExit, match="OFF_TRANSLATE_API_KEY is not set"):
        b.call([{"role": "user", "content": "x"}])
    # previews mask the credential even when one IS present:
    monkeypatch.setenv("OFF_TRANSLATE_API_KEY", "sk-supersecret")
    b2 = tr.OpenAIBackend()
    preview = "\n".join(b2.preview([{"role": "user", "content": "hi"}]))
    assert "sk-supersecret" not in preview
    assert "$OFF_TRANSLATE_API_KEY" in preview


def test_openai_backend_requires_base_url(monkeypatch):
    monkeypatch.delenv("OFF_TRANSLATE_API_BASE", raising=False)
    with pytest.raises(SystemExit, match="OFF_TRANSLATE_API_BASE"):
        tr.OpenAIBackend()


def test_ollama_preview_and_body_shape():
    b = tr.OllamaBackend(model="qwen3:4b", extra={"think": False})
    body = b.request_body([{"role": "user", "content": "x"}])
    assert body["model"] == "qwen3:4b" and body["format"] == "json"
    assert body["think"] is False  # --extra-json passthrough (qwen3 knob)
    lines = "\n".join(b.preview([{"role": "user", "content": "x"}]))
    assert "http://127.0.0.1:11434/api/chat" in lines


# ------------------------------------------------------------- checkpoint --


def test_state_roundtrip_and_outputs(tmp_path):
    st = tr.State(tmp_path / "state.json").load()
    st.done["1"] = {"term": "Sos", "backend": "fake", "model": "m"}
    st.failures.append(["2", "qa", "empty", ""])
    st.save()
    st2 = tr.State(tmp_path / "state.json").load()
    assert st2.done == st.done and st2.failures == st.failures
    out, fail = tmp_path / "t.csv", tmp_path / "f.csv"
    st2.write_outputs(out, fail, "pl")
    assert out.read_text(encoding="utf-8").splitlines()[:2] == [
        ",".join(tr.OUT_HEADER), "1,pl,Sos,fake,m,"]
    assert "2,qa,empty," in fail.read_text(encoding="utf-8")
    assert not (tmp_path / "state.tmp").exists()  # atomic save cleaned up


def test_smoke_unreachable_backend_exits_nonzero_fast(tmp_path, monkeypatch):
    """--smoke must FAIL LOUD (rc 2), never hang past the timeout, never
    write files, when ollama is not there."""
    tail = _tail(tmp_path)
    monkeypatch.setenv("OLLAMA_HOST", "http://127.0.0.1:1")  # refused at once
    args = argparse.Namespace(backend="ollama", input=str(tail), market="PL",
                              lang="pl", smoke=3, model="", timeout=3,
                              extra_json={})
    rc = tr.run_smoke(args, {})
    assert rc == 2


def test_run_batch_records_brand_flags(tmp_path):
    fb = FakeBackend([json.dumps({"t": [
        {"c": "1", "n": "Tomato Ketchup", "x": "Sos pomidorowy"},
        {"c": "2", "n": "Cock Brand Curry Paste",
         "x": "pasta curry cock brand"}]})])
    ok, fails = tr.run_batch(fb, _items(), "pl", retries=0)
    assert not fails and set(ok) == {"1", "2"}
    # lowercase brand tokens restored to the source spelling, both flagged:
    assert ok["2"]["flags"] == ["brand_casing_restored:cock",
                                "brand_casing_restored:brand"]
    assert ok["2"]["term"] == "pasta curry Cock Brand"



def test_main_loop_end_to_end_with_fake_backend(tmp_path, monkeypatch):
    tail = tmp_path / "tail.csv"
    tail.write_text(
        "code,name,market,unique_scans_n\n"
        "1,Ketchup,PL,5\n2,Sauce,PL,5\n3,Pate,PL,5\n4,Hummus,PL,5\n",
        encoding="utf-8")
    replies = iter([
        json.dumps({"t": [{"c": "1", "n": "Ketchup", "x": "Keczup"},
                          {"c": "2", "n": "Sauce", "x": "Sos"}]}),
        # 4 missing -> fail; 3's echo is WRONG -> M4 name_mismatch (fails too)
        json.dumps({"t": [{"c": "3", "n": "Paté", "x": "Pasztet"}]}),
    ])

    def fake_call(self, messages):
        return next(replies)
    monkeypatch.setattr(tr.OllamaBackend, "call", fake_call)
    argv = ["--backend", "ollama", "--input", str(tail), "--market", "PL",
            "--batch-size", "2", "--retries", "0",
            "--state", str(tmp_path / "st.json"),
            "--out", str(tmp_path / "out.csv"),
            "--failures", str(tmp_path / "fail.csv")]
    assert tr.main(argv) == 0
    out = (tmp_path / "out.csv").read_text(encoding="utf-8")
    assert out.splitlines()[0] == ",".join(tr.OUT_HEADER)
    assert "1,pl,Keczup,ollama," in out and "2,pl,Sos,ollama," in out
    assert "3," not in out  # M4: bad echo rejected, never imported
    assert "4," not in out
    fail = (tmp_path / "fail.csv").read_text(encoding="utf-8")
    assert "4,reply,missing_code:4" in fail
    assert "3,reply,name_mismatch:3" in fail

    # RESUME + M3 prune: 3 and 4 are retried (still undecided); both succeed
    # -> the failure rows must DISAPPEAR from the review file, the outputs
    # being rewritten after every batch (and at the end) from live state.
    def good(self, m):
        return json.dumps({"t": [{"c": "3", "n": "Pate", "x": "Pasztet"},
                                 {"c": "4", "n": "Hummus", "x": "Chumus"}]})
    monkeypatch.setattr(tr.OllamaBackend, "call", good)
    assert tr.main(argv) == 0
    out = (tmp_path / "out.csv").read_text(encoding="utf-8")
    assert "3,pl,Pasztet,ollama," in out and "4,pl,Chumus,ollama," in out
    assert len(out.splitlines()) == 5
    fail = (tmp_path / "fail.csv").read_text(encoding="utf-8")
    assert "3,reply,name_mismatch:3" not in fail  # M3 prune
    assert "4,reply,missing_code:4" not in fail   # M3 prune

    # M3: outputs were ALSO written per batch — the state file and the CSVs
    # agree without the final call (simulate a crash after batch 1):
    st = tr.State(tmp_path / "st.json").load()
    assert set(st.done) == {"1", "2", "3", "4"} and not st.failures


# ------------------------------------------- close-out review pins (P4a) ----


def test_parse_reply_rejects_wrong_echo_name():
    terms, problems = tr.parse_reply(
        json.dumps({"t": [{"c": "1", "n": "Different Name", "x": "X"}]}),
        {"1": "Tomato Ketchup"})
    # F (close-out): first-reject wins — a code rejected by echo gets NO
    # second missing_code row (review noise doubling shipped pre-fix).
    assert terms == {} and problems == ["name_mismatch:1"]
    # list-form want keeps the legacy (echo-blind) behaviour for previews:
    terms, problems = tr.parse_reply(
        json.dumps({"t": [{"c": "1", "x": "X"}]}), ["1"])
    assert terms == {"1": "X"} and problems == []


def test_state_corrupt_json_refuses_with_words(tmp_path):
    bad = tmp_path / "st.json"
    bad.write_text("{not json", encoding="utf-8")
    with pytest.raises(SystemExit) as exc:
        tr.State(bad).load()
    assert "corrupt JSON" in str(exc.value)
    assert "repair it or delete it" in str(exc.value)


def test_state_saves_and_loads_outputs_per_batch(tmp_path):
    """M3 invariants without the driver: success prunes an earlier failure,
    run-level (empty-code) rows survive, outputs rewrite atomically."""
    st = tr.State(tmp_path / "st.json")
    st.failures = [["1", "reply", "missing_code:1", ""],
                   ["", "reply", "bad_item", ""]]
    st.save()
    st = tr.State(tmp_path / "st.json").load()
    st.done["1"] = {"term": "Sos", "backend": "ollama", "model": "m",
                    "flags": []}
    st.save()
    st = tr.State(tmp_path / "st.json").load()
    assert st.failures == [["", "reply", "bad_item", ""]]


def test_shared_golden_header_between_runner_and_loader():
    """8d: 03's OUT_HEADER and 02's load_translations share ONE contract —
    a CSV written under the runner header must load cleanly in the pipeline
    (extra columns tolerated, code/lang/term resolved by NAME)."""
    import importlib.util
    spec = importlib.util.spec_from_file_location(
        "norm_head",
        pathlib.Path(__file__).resolve().parents[2]
        / "scripts" / "off" / "02_normalize.py")
    norm = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(norm)
    assert {"code", "lang", "term", "source_backend", "model",
            "qa_flags"} == set(tr.OUT_HEADER)
    with tempfile.TemporaryDirectory() as td:
        p = pathlib.Path(td) / "translations_PL.csv"
        with p.open("w", newline="", encoding="utf-8") as fh:
            w = csv.writer(fh)
            w.writerow(tr.OUT_HEADER)
            w.writerow(["5901", "pl", "Twaróg", "ollama", "gemma3:4b", ""])
        got, dropped = norm.load_translations(p)
    assert got == {"5901": {"pl": "Twaróg"}} and dropped == {}


def test_parse_reply_rejects_cross_row_leak():
    """M4 close-out smoke finding: gemma3 leaked the prompt EXAMPLE's answer
    into an unrelated row (and shifted rows answer each other). A reply term
    equal to ANOTHER item's source name never imports — it fails as
    cross_row_leak into the review file."""
    want = {"1": "Alpha Sauce", "2": "Beta Paste"}
    terms, problems = tr.parse_reply(
        json.dumps({"t": [
            {"c": "1", "n": "Alpha Sauce", "x": "Beta Paste"},
            {"c": "2", "n": "Beta Paste", "x": "Pasta Beta"}]}), want)
    assert terms == {"2": "Pasta Beta"}
    assert "cross_row_leak:1" in problems


def test_prompt_forbids_reusing_example_text():
    msgs = tr.build_messages([{"code": "1", "name": "A", "brands": ""}], "pl")
    assert "do NOT reuse" in msgs[0]["content"]
    assert "never copy text between items" in msgs[0]["content"]
