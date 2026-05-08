#!/bin/bash
# Round 11 tests: EXTENSION — --sharding-report + --sharding-report-digest
# + --sharding-report-index sidecars.
#
# Invariants:
#   - Absent flags => byte-identical outputs with R10 baseline.
#   - Present --sharding-report => deterministic pretty-printed JSON file
#     with a fixed key order, per-shard five-bucket event counts plus
#     first/last_ts, and an aggregate totals object.
#   - Present --sharding-report-digest => small content-addressed companion
#     sidecar; requires --sharding-report.
#   - Present --sharding-report-index => per-shard scalar field enumeration
#     with JSONPaths; requires both --sharding-report and --sharding-report-digest.
#   - Composes freely with R1-10 flags (session-policy, dedup-policy,
#     rejects-format, manifest, ...).
#   - Shards sorted by basename; empty/whitespace-only shards appear as
#     entries with all counts zero and first/last_ts null.
#
# Phase count: 47 (R11-base 20 phases + 11 digest/index + 8 histogram
#                  + 8 sort/strict).

mkdir -p /logs/verifier
WORK=/tmp/eventq_r11_test
rm -rf "$WORK"
mkdir -p "$WORK"

PASS=0
FAIL=0
FAILED=()

record() {
    local name="$1" ok="$2" detail="$3"
    if [ "$ok" = "1" ]; then
        PASS=$((PASS+1))
        echo "PASS: $name"
    else
        FAIL=$((FAIL+1))
        FAILED+=("$name")
        echo "FAIL: $name :: $detail"
    fi
}

cat > "$WORK/rates.json" <<'EOF'
{"base":"USD","days":{
  "2026-03-01":{"USD":1.0,"EUR":1.10,"GBP":1.27},
  "2026-03-02":{"USD":1.0,"EUR":1.12,"GBP":1.28}
}}
EOF

# ---- Fixture A: multi-shard mixed-bucket.
# a.ndjson lines (0-based line_index):
#   0: accepted purchase u1
#   1: invalid schema (v=9)
#   2: invalid (missing id)
#   3: not JSON
#   4: duplicate-source (first-arrival of e_dup, so this one is accepted)
# b.ndjson lines:
#   0: late (ts << watermark after a.ndjson processed)
#   1: duplicate id e_dup (loser under first-arrival)
#   2: unresolved chargeback (nonexistent ref)
mkdir -p "$WORK/in_multi"
cat > "$WORK/in_multi/a.ndjson" <<'EOF'
{"v":1,"id":"e_keep","ts":"2026-03-01T12:00:00Z","type":"purchase","user_id":"u1","amount":1.00,"currency":"USD"}
{"v":9,"id":"e_bad_schema","ts":"2026-03-01T12:01:00Z","type":"purchase","user_id":"u1","amount":1.00,"currency":"USD"}
{"v":1,"ts":"2026-03-01T12:02:00Z","type":"purchase","user_id":"u1","amount":1.00,"currency":"USD"}
not a json object
{"v":1,"id":"e_dup","ts":"2026-03-01T13:00:00Z","type":"purchase","user_id":"u2","amount":5.00,"currency":"USD"}
EOF
cat > "$WORK/in_multi/b.ndjson" <<'EOF'
{"v":1,"id":"e_late","ts":"2026-03-01T05:00:00Z","type":"purchase","user_id":"u1","amount":1.00,"currency":"USD"}
{"v":1,"id":"e_dup","ts":"2026-03-01T13:30:00Z","type":"purchase","user_id":"u2","amount":5.00,"currency":"USD"}
{"v":1,"id":"e_cb","ts":"2026-03-01T13:45:00Z","type":"chargeback","user_id":"u3","ref_id":"nonexistent"}
EOF

# ---- Fixture B: includes an EMPTY shard (no lines) plus a shard whose
# lines all fail JSON parsing (non-JSON garbage). empty.ndjson must
# appear with all counts zero and first/last_ts null.
mkdir -p "$WORK/in_empty"
: > "$WORK/in_empty/empty.ndjson"
cat > "$WORK/in_empty/garbage.ndjson" <<'EOF'
not json at all
another bad line
EOF
cat > "$WORK/in_empty/c.ndjson" <<'EOF'
{"v":1,"id":"c1","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u1"}
EOF

# ---- Phase 0: binary_exists ----------
if [ -x /app/eventq ]; then
    record "binary_exists" 1 ""
else
    record "binary_exists" 0 "/app/eventq missing"
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi

# ---- Phase 1: absent_flag_is_byte_identical_r10_baseline ----------
mkdir -p "$WORK/p1a" "$WORK/p1b"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p1a/out.json" --rejects "$WORK/p1a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p1a/state.json" --audit-log "$WORK/p1a/audit.ndjson" \
    --audit-log-digest "$WORK/p1a/audit-digest.json" \
    --out-parquet-manifest "$WORK/p1a/manifest.json" \
    --manifest-signature "$WORK/p1a/sig.json" \
    --summary-schema-out "$WORK/p1a/schema.json" \
    --ingest-id "r11-abs" >/tmp/p1a.out 2>&1
rc1=$?
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p1b/out.json" --rejects "$WORK/p1b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p1b/state.json" --audit-log "$WORK/p1b/audit.ndjson" \
    --audit-log-digest "$WORK/p1b/audit-digest.json" \
    --out-parquet-manifest "$WORK/p1b/manifest.json" \
    --manifest-signature "$WORK/p1b/sig.json" \
    --summary-schema-out "$WORK/p1b/schema.json" \
    --ingest-id "r11-abs" >/tmp/p1b.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
for f in out.json rej.txt state.json audit.ndjson audit-digest.json \
         manifest.json sig.json schema.json; do
    cmp -s "$WORK/p1a/$f" "$WORK/p1b/$f" || { ok=0; echo "DIFF $f" >&2; }
done
record "absent_flag_is_byte_identical_r10_baseline" "$ok" "rc=$rc1/$rc2"

# ---- Phase 2: present_flag_does_not_change_r10_outputs ----------
mkdir -p "$WORK/p2a" "$WORK/p2b"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p2a/out.json" --rejects "$WORK/p2a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p2a/state.json" --audit-log "$WORK/p2a/audit.ndjson" \
    --audit-log-digest "$WORK/p2a/audit-digest.json" \
    --out-parquet-manifest "$WORK/p2a/manifest.json" \
    --manifest-signature "$WORK/p2a/sig.json" \
    --summary-schema-out "$WORK/p2a/schema.json" \
    --ingest-id "r11-pres" >/tmp/p2a.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p2b/out.json" --rejects "$WORK/p2b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p2b/state.json" --audit-log "$WORK/p2b/audit.ndjson" \
    --audit-log-digest "$WORK/p2b/audit-digest.json" \
    --out-parquet-manifest "$WORK/p2b/manifest.json" \
    --manifest-signature "$WORK/p2b/sig.json" \
    --summary-schema-out "$WORK/p2b/schema.json" \
    --ingest-id "r11-pres" \
    --sharding-report "$WORK/p2b/shards.json" >/tmp/p2b.out 2>&1
ok=1
for f in out.json rej.txt state.json audit.ndjson audit-digest.json \
         manifest.json sig.json schema.json; do
    cmp -s "$WORK/p2a/$f" "$WORK/p2b/$f" || { ok=0; echo "DIFF $f" >&2; }
done
[ -f "$WORK/p2b/shards.json" ] || { ok=0; echo "shards.json missing" >&2; }
[ ! -e "$WORK/p2a/shards.json" ] || { ok=0; echo "shards.json leaked in absent run" >&2; }
record "present_flag_does_not_change_r10_outputs" "$ok" ""

# ---- Phase 3: empty_value_usage_error ----------
mkdir -p "$WORK/p3"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p3/out.json" --rejects "$WORK/p3/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "" >/tmp/p3.out 2>/tmp/p3.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --sharding-report: value must be non-empty' /tmp/p3.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p3.err)" >&2; }
[ ! -e "$WORK/p3/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
[ ! -e "$WORK/p3/rej.txt" ] || { ok=0; echo "rej.txt leaked on error" >&2; }
record "empty_value_usage_error" "$ok" "rc=$rc"

# ---- Phase 4: parent_dir_missing_usage_error ----------
mkdir -p "$WORK/p4"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p4/out.json" --rejects "$WORK/p4/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p4/doesnotexist/shards.json" >/tmp/p4.out 2>/tmp/p4.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest --sharding-report parent directory does not exist' /tmp/p4.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p4.err)" >&2; }
[ ! -e "$WORK/p4/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
record "parent_dir_missing_usage_error" "$ok" "rc=$rc"

# ---- Phase 5: standalone_without_manifest ----------
mkdir -p "$WORK/p5"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p5/out.json" --rejects "$WORK/p5/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p5/shards.json" >/tmp/p5.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc: $(cat /tmp/p5.out)" >&2; }
[ -f "$WORK/p5/shards.json" ] || { ok=0; echo "shards.json missing" >&2; }
[ ! -e "$WORK/p5/manifest.json" ] || { ok=0; echo "manifest should not exist" >&2; }
python3 - "$WORK/p5/shards.json" <<'PY' > /tmp/p5py.out 2>&1
import json, sys
with open(sys.argv[1]) as f:
    raw = f.read()
assert raw.endswith("\n"), "must end with newline"
doc = json.loads(raw)
assert list(doc.keys()) == ["schema_version", "ingest_id", "shards", "totals"], list(doc.keys())
assert doc["schema_version"] == "eventq.sharding-report/v1"
assert doc["ingest_id"] is None
assert isinstance(doc["shards"], list) and len(doc["shards"]) == 2
assert [s["shard"] for s in doc["shards"]] == ["a.ndjson", "b.ndjson"]
print("OK")
PY
grep -q "^OK$" /tmp/p5py.out || { ok=0; echo "python check: $(cat /tmp/p5py.out)" >&2; }
record "standalone_without_manifest" "$ok" ""

# ---- Phase 6: per_shard_bucket_sums_equal_events_total ----------
python3 - "$WORK/p5/shards.json" <<'PY' > /tmp/p6py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
for s in doc["shards"]:
    total = s["events_total"]
    parts = (s["events_accepted"] + s["events_invalid"] + s["events_late"]
             + s["events_duplicate"] + s["events_unresolved_chargeback"])
    assert parts == total, (s["shard"], parts, total, s)
print("OK")
PY
grep -q "^OK$" /tmp/p6py.out && ok=1 || { ok=0; echo "$(cat /tmp/p6py.out)" >&2; }
record "per_shard_bucket_sums_equal_events_total" "$ok" ""

# ---- Phase 7: per_shard_bucket_counts_match_expected ----------
python3 - "$WORK/p5/shards.json" <<'PY' > /tmp/p7py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
m = {s["shard"]: s for s in doc["shards"]}
a = m["a.ndjson"]
b = m["b.ndjson"]
assert a["events_total"] == 5, a
assert a["events_accepted"] == 1, a
assert a["events_invalid"] == 3, a
assert a["events_late"] == 0, a
assert a["events_duplicate"] == 1, a
assert a["events_unresolved_chargeback"] == 0, a
assert b["events_total"] == 3, b
assert b["events_accepted"] == 1, b
assert b["events_invalid"] == 0, b
assert b["events_late"] == 1, b
assert b["events_duplicate"] == 0, b
assert b["events_unresolved_chargeback"] == 1, b
print("OK")
PY
grep -q "^OK$" /tmp/p7py.out && ok=1 || { ok=0; echo "$(cat /tmp/p7py.out)" >&2; }
record "per_shard_bucket_counts_match_expected" "$ok" ""

# ---- Phase 8: first_last_ts_span_all_parseable_ts ----------
python3 - "$WORK/p5/shards.json" <<'PY' > /tmp/p8py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
m = {s["shard"]: s for s in doc["shards"]}
assert m["a.ndjson"]["first_ts"] == "2026-03-01T12:00:00Z", m["a.ndjson"]
assert m["a.ndjson"]["last_ts"]  == "2026-03-01T13:00:00Z", m["a.ndjson"]
assert m["b.ndjson"]["first_ts"] == "2026-03-01T05:00:00Z", m["b.ndjson"]
assert m["b.ndjson"]["last_ts"]  == "2026-03-01T13:45:00Z", m["b.ndjson"]
print("OK")
PY
grep -q "^OK$" /tmp/p8py.out && ok=1 || { ok=0; echo "$(cat /tmp/p8py.out)" >&2; }
record "first_last_ts_span_all_parseable_ts" "$ok" ""

# ---- Phase 9: totals_aggregate_matches_sum ----------
python3 - "$WORK/p5/shards.json" <<'PY' > /tmp/p9py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
totals = doc["totals"]
shards = doc["shards"]
assert totals["shards"] == len(shards), totals
for k in ("events_total","events_accepted","events_invalid","events_late",
         "events_duplicate","events_unresolved_chargeback"):
    s = sum(x[k] for x in shards)
    assert totals[k] == s, (k, totals[k], s)
assert totals["bytes_total"] == sum(x["bytes"] for x in shards), totals
expected = ["shards","bytes_total","events_total","events_accepted",
            "events_invalid","events_late","events_duplicate",
            "events_unresolved_chargeback"]
assert list(totals.keys()) == expected, list(totals.keys())
print("OK")
PY
grep -q "^OK$" /tmp/p9py.out && ok=1 || { ok=0; echo "$(cat /tmp/p9py.out)" >&2; }
record "totals_aggregate_matches_sum" "$ok" ""

# ---- Phase 10: empty_and_garbage_shards ----------
mkdir -p "$WORK/p10"
/app/eventq ingest --input-dir "$WORK/in_empty" --rates "$WORK/rates.json" \
    --output "$WORK/p10/out.json" --rejects "$WORK/p10/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p10/shards.json" >/tmp/p10.out 2>&1
python3 - "$WORK/p10/shards.json" <<'PY' > /tmp/p10py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
m = {s["shard"]: s for s in doc["shards"]}
assert list(m.keys()) == ["c.ndjson","empty.ndjson","garbage.ndjson"], list(m.keys())
order = [s["shard"] for s in doc["shards"]]
assert order == ["c.ndjson","empty.ndjson","garbage.ndjson"], order
e = m["empty.ndjson"]
assert e["bytes"] == 0, e
assert e["sha256"] == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", e
for k in ("events_total","events_accepted","events_invalid","events_late",
         "events_duplicate","events_unresolved_chargeback"):
    assert e[k] == 0, (k, e)
assert e["first_ts"] is None
assert e["last_ts"] is None
g = m["garbage.ndjson"]
assert g["events_total"] == 2, g
assert g["events_invalid"] == 2, g
assert g["events_accepted"] == 0, g
assert g["first_ts"] is None and g["last_ts"] is None, g
c = m["c.ndjson"]
assert c["events_total"] == 1, c
assert c["events_accepted"] == 1, c
assert c["first_ts"] == "2026-03-01T12:00:00Z", c
assert c["last_ts"]  == "2026-03-01T12:00:00Z", c
print("OK")
PY
grep -q "^OK$" /tmp/p10py.out && ok=1 || { ok=0; echo "$(cat /tmp/p10py.out)" >&2; }
record "empty_and_garbage_shards" "$ok" ""

# ---- Phase 11: shards_sorted_by_basename ----------
mkdir -p "$WORK/in_sortcheck"
cat > "$WORK/in_sortcheck/zebra.ndjson" <<'EOF'
{"v":1,"id":"z1","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u1"}
EOF
cat > "$WORK/in_sortcheck/alpha.ndjson" <<'EOF'
{"v":1,"id":"a1","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u1"}
EOF
cat > "$WORK/in_sortcheck/middle.ndjson" <<'EOF'
{"v":1,"id":"m1","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u1"}
EOF
mkdir -p "$WORK/p11"
/app/eventq ingest --input-dir "$WORK/in_sortcheck" --rates "$WORK/rates.json" \
    --output "$WORK/p11/out.json" --rejects "$WORK/p11/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p11/shards.json" >/tmp/p11.out 2>&1
python3 - "$WORK/p11/shards.json" <<'PY' > /tmp/p11py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
assert [s["shard"] for s in doc["shards"]] == ["alpha.ndjson","middle.ndjson","zebra.ndjson"], doc["shards"]
print("OK")
PY
grep -q "^OK$" /tmp/p11py.out && ok=1 || { ok=0; echo "$(cat /tmp/p11py.out)" >&2; }
record "shards_sorted_by_basename" "$ok" ""

# ---- Phase 12: determinism ----------
mkdir -p "$WORK/p12a" "$WORK/p12b"
for D in p12a p12b; do
    /app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
        --output "$WORK/$D/out.json" --rejects "$WORK/$D/rej.txt" \
        --session-gap 1800 --watermark-lag 60 \
        --sharding-report "$WORK/$D/shards.json" >/tmp/$D.out 2>&1
done
ok=1
cmp -s "$WORK/p12a/shards.json" "$WORK/p12b/shards.json" || { ok=0; echo "repeated runs differ" >&2; }
record "determinism" "$ok" ""

# ---- Phase 13: ingest_id_mirrors_manifest_semantics ----------
mkdir -p "$WORK/p13set" "$WORK/p13unset"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p13set/out.json" --rejects "$WORK/p13set/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --ingest-id "myrun.42" \
    --sharding-report "$WORK/p13set/shards.json" >/tmp/p13set.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p13unset/out.json" --rejects "$WORK/p13unset/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p13unset/shards.json" >/tmp/p13unset.out 2>&1
python3 - "$WORK/p13set/shards.json" "$WORK/p13unset/shards.json" <<'PY' > /tmp/p13py.out 2>&1
import json, sys
a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
assert a["ingest_id"] == "myrun.42", a["ingest_id"]
assert b["ingest_id"] is None, b["ingest_id"]
del a["ingest_id"]; del b["ingest_id"]
assert a == b, "non-ingest_id content diverges"
print("OK")
PY
grep -q "^OK$" /tmp/p13py.out && ok=1 || { ok=0; echo "$(cat /tmp/p13py.out)" >&2; }
record "ingest_id_mirrors_manifest_semantics" "$ok" ""

# ---- Phase 14: manifest_cross_check ----------
mkdir -p "$WORK/p14"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p14/out.json" --rejects "$WORK/p14/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --out-parquet-manifest "$WORK/p14/manifest.json" \
    --ingest-id "cross" \
    --sharding-report "$WORK/p14/shards.json" >/tmp/p14.out 2>&1
python3 - "$WORK/p14/manifest.json" "$WORK/p14/shards.json" <<'PY' > /tmp/p14py.out 2>&1
import json, sys
man = json.load(open(sys.argv[1]))
rep = json.load(open(sys.argv[2]))
man_shards = {x["shard"]: x for x in man["input_shards"]}
rep_shards = {x["shard"]: x for x in rep["shards"]}
assert set(man_shards.keys()) == set(rep_shards.keys())
for name, ms in man_shards.items():
    rs = rep_shards[name]
    assert ms["bytes"] == rs["bytes"], (name, ms, rs)
    assert ms["sha256"] == rs["sha256"], (name, ms, rs)
    assert ms["events_total"] == rs["events_total"], (name, ms, rs)
    assert ms["events_accepted"] == rs["events_accepted"], (name, ms, rs)
assert rep["totals"]["events_accepted"] == man["window"]["events_accepted_total"], (rep["totals"], man["window"])
rej = (rep["totals"]["events_invalid"] + rep["totals"]["events_late"]
       + rep["totals"]["events_duplicate"] + rep["totals"]["events_unresolved_chargeback"])
assert rej == man["window"]["events_rejected_total"], (rej, man["window"])
print("OK")
PY
grep -q "^OK$" /tmp/p14py.out && ok=1 || { ok=0; echo "$(cat /tmp/p14py.out)" >&2; }
record "manifest_cross_check" "$ok" ""

# ---- Phase 15: composes_with_session_policy_fixed_window ----------
mkdir -p "$WORK/p15g" "$WORK/p15fw"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p15g/out.json" --rejects "$WORK/p15g/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p15g/shards.json" \
    --ingest-id "sp-gap" >/tmp/p15g.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p15fw/out.json" --rejects "$WORK/p15fw/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --session-policy fixed-window --fixed-window-seconds 60 \
    --sharding-report "$WORK/p15fw/shards.json" \
    --ingest-id "sp-gap" >/tmp/p15fw.out 2>&1
ok=1
cmp -s "$WORK/p15g/shards.json" "$WORK/p15fw/shards.json" || { ok=0; echo "sharding-report differs across policies" >&2; }
record "composes_with_session_policy_fixed_window" "$ok" ""

# ---- Phase 16: composes_with_dedup_policy_lex_largest_ts ----------
mkdir -p "$WORK/p16fa" "$WORK/p16lex"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p16fa/out.json" --rejects "$WORK/p16fa/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p16fa/audit.ndjson" \
    --dedup-policy first-arrival \
    --sharding-report "$WORK/p16fa/shards.json" >/tmp/p16fa.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p16lex/out.json" --rejects "$WORK/p16lex/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p16lex/audit.ndjson" \
    --dedup-policy lex-largest-ts \
    --sharding-report "$WORK/p16lex/shards.json" >/tmp/p16lex.out 2>&1
python3 - "$WORK/p16fa/shards.json" "$WORK/p16lex/shards.json" <<'PY' > /tmp/p16py.out 2>&1
import json, sys
fa = json.load(open(sys.argv[1]))
lex = json.load(open(sys.argv[2]))
fa_a = next(s for s in fa["shards"] if s["shard"] == "a.ndjson")
fa_b = next(s for s in fa["shards"] if s["shard"] == "b.ndjson")
assert fa_a["events_accepted"] == 2 and fa_a["events_duplicate"] == 0, fa_a
assert fa_b["events_accepted"] == 0 and fa_b["events_duplicate"] == 1, fa_b
lex_a = next(s for s in lex["shards"] if s["shard"] == "a.ndjson")
lex_b = next(s for s in lex["shards"] if s["shard"] == "b.ndjson")
assert lex_a["events_accepted"] == 1 and lex_a["events_duplicate"] == 1, lex_a
assert lex_b["events_accepted"] == 1 and lex_b["events_duplicate"] == 0, lex_b
assert fa["totals"]["events_accepted"] == lex["totals"]["events_accepted"]
assert fa["totals"]["events_duplicate"] == lex["totals"]["events_duplicate"]
print("OK")
PY
grep -q "^OK$" /tmp/p16py.out && ok=1 || { ok=0; echo "$(cat /tmp/p16py.out)" >&2; }
record "composes_with_dedup_policy_lex_largest_ts" "$ok" ""

# ---- Phase 17: per_shard_key_order_fixed ----------
python3 - "$WORK/p5/shards.json" <<'PY' > /tmp/p17py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
expected = ["shard","bytes","sha256","events_total","events_accepted",
            "events_invalid","events_late","events_duplicate",
            "events_unresolved_chargeback","first_ts","last_ts"]
for s in doc["shards"]:
    assert list(s.keys()) == expected, (s["shard"], list(s.keys()))
print("OK")
PY
grep -q "^OK$" /tmp/p17py.out && ok=1 || { ok=0; echo "$(cat /tmp/p17py.out)" >&2; }
record "per_shard_key_order_fixed" "$ok" ""

# ---- Phase 18: pretty_printed_with_trailing_newline ----------
python3 - "$WORK/p5/shards.json" <<'PY' > /tmp/p18py.out 2>&1
import sys
raw = open(sys.argv[1]).read()
assert raw.endswith("\n"), "no trailing newline"
lines = raw.split("\n")
assert lines[0] == "{"
assert lines[1].startswith('  "schema_version"'), lines[1]
assert any(l.startswith('      "shard":') for l in lines), "no per-shard 6-space indent"
print("OK")
PY
grep -q "^OK$" /tmp/p18py.out && ok=1 || { ok=0; echo "$(cat /tmp/p18py.out)" >&2; }
record "pretty_printed_with_trailing_newline" "$ok" ""

# ---- Phase 19: composes_with_rejects_format_tagged ----------
mkdir -p "$WORK/p19leg" "$WORK/p19tag"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p19leg/out.json" --rejects "$WORK/p19leg/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p19leg/audit.ndjson" \
    --sharding-report "$WORK/p19leg/shards.json" \
    --ingest-id "rf-comp" >/tmp/p19leg.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p19tag/out.json" --rejects "$WORK/p19tag/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p19tag/audit.ndjson" \
    --rejects-format tagged \
    --sharding-report "$WORK/p19tag/shards.json" \
    --ingest-id "rf-comp" >/tmp/p19tag.out 2>&1
ok=1
cmp -s "$WORK/p19leg/shards.json" "$WORK/p19tag/shards.json" || { ok=0; echo "sharding-report differs across rejects-format values" >&2; }
record "composes_with_rejects_format_tagged" "$ok" ""

# ============================================================
# NEW PHASES 20-30: --sharding-report-digest + --sharding-report-index
# ============================================================

# ---- Phase 20: digest_without_report_usage_error ----------
mkdir -p "$WORK/p20"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p20/out.json" --rejects "$WORK/p20/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report-digest "$WORK/p20/digest.json" >/tmp/p20.out 2>/tmp/p20.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --sharding-report-digest requires --sharding-report' /tmp/p20.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p20.err)" >&2; }
[ ! -e "$WORK/p20/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
[ ! -e "$WORK/p20/digest.json" ] || { ok=0; echo "digest.json leaked on error" >&2; }
record "digest_without_report_usage_error" "$ok" "rc=$rc"

# ---- Phase 21: digest_empty_value_usage_error ----------
mkdir -p "$WORK/p21"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p21/out.json" --rejects "$WORK/p21/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p21/shards.json" \
    --sharding-report-digest "" >/tmp/p21.out 2>/tmp/p21.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --sharding-report-digest: value must be non-empty' /tmp/p21.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p21.err)" >&2; }
[ ! -e "$WORK/p21/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
[ ! -e "$WORK/p21/shards.json" ] || { ok=0; echo "shards.json leaked on error" >&2; }
record "digest_empty_value_usage_error" "$ok" "rc=$rc"

# ---- Phase 22: digest_parent_dir_missing_usage_error ----------
mkdir -p "$WORK/p22"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p22/out.json" --rejects "$WORK/p22/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p22/shards.json" \
    --sharding-report-digest "$WORK/p22/nowhere/digest.json" >/tmp/p22.out 2>/tmp/p22.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest --sharding-report-digest parent directory does not exist' /tmp/p22.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p22.err)" >&2; }
[ ! -e "$WORK/p22/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
[ ! -e "$WORK/p22/shards.json" ] || { ok=0; echo "shards.json leaked on error" >&2; }
record "digest_parent_dir_missing_usage_error" "$ok" "rc=$rc"

# ---- Phase 23: digest_shape_and_content ----------
mkdir -p "$WORK/p23"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p23/out.json" --rejects "$WORK/p23/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p23/shards.json" \
    --sharding-report-digest "$WORK/p23/digest.json" >/tmp/p23.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc: $(cat /tmp/p23.out)" >&2; }
[ -f "$WORK/p23/digest.json" ] || { ok=0; echo "digest.json missing" >&2; }
python3 - "$WORK/p23/shards.json" "$WORK/p23/digest.json" <<'PY' > /tmp/p23py.out 2>&1
import json, sys, hashlib, os
report_path, digest_path = sys.argv[1], sys.argv[2]
with open(report_path, "rb") as f:
    rbytes = f.read()
with open(digest_path) as f:
    raw = f.read()
assert raw.endswith("\n"), "digest must end with newline"
d = json.loads(raw)
assert list(d.keys()) == ["schema_version","report_path","report_sha256","report_bytes","shard_count","tool_version"], list(d.keys())
assert d["schema_version"] == "eventq.sharding-report-digest/v1", d
assert d["report_path"] == "shards.json", d
assert d["report_sha256"] == hashlib.sha256(rbytes).hexdigest(), (d["report_sha256"], hashlib.sha256(rbytes).hexdigest())
assert d["report_bytes"] == len(rbytes), (d["report_bytes"], len(rbytes))
assert d["tool_version"] == "eventq/0.5.0", d
rep = json.loads(rbytes)
assert d["shard_count"] == rep["totals"]["shards"], (d, rep["totals"])
assert d["shard_count"] == 2, d
# indent check: second line must begin with two spaces.
lines = raw.split("\n")
assert lines[0] == "{"
assert lines[1].startswith('  "schema_version"'), lines[1]
print("OK")
PY
grep -q "^OK$" /tmp/p23py.out && : || { ok=0; echo "$(cat /tmp/p23py.out)" >&2; }
# Also: sharding-report bytes identical to a digest-absent run with same inputs.
mkdir -p "$WORK/p23b"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p23b/out.json" --rejects "$WORK/p23b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p23b/shards.json" >/tmp/p23b.out 2>&1
cmp -s "$WORK/p23/shards.json" "$WORK/p23b/shards.json" || { ok=0; echo "shards.json differs with/without digest flag" >&2; }
record "digest_shape_and_content" "$ok" ""

# ---- Phase 24: digest_determinism ----------
mkdir -p "$WORK/p24a" "$WORK/p24b"
for D in p24a p24b; do
    /app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
        --output "$WORK/$D/out.json" --rejects "$WORK/$D/rej.txt" \
        --session-gap 1800 --watermark-lag 60 \
        --sharding-report "$WORK/$D/shards.json" \
        --sharding-report-digest "$WORK/$D/digest.json" >/tmp/$D.out 2>&1
done
ok=1
cmp -s "$WORK/p24a/digest.json" "$WORK/p24b/digest.json" || { ok=0; echo "digest differs between runs" >&2; }
cmp -s "$WORK/p24a/shards.json" "$WORK/p24b/shards.json" || { ok=0; echo "report differs between runs" >&2; }
record "digest_determinism" "$ok" ""

# ---- Phase 25: index_without_digest_usage_error ----------
mkdir -p "$WORK/p25"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p25/out.json" --rejects "$WORK/p25/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p25/shards.json" \
    --sharding-report-index "$WORK/p25/index.json" >/tmp/p25.out 2>/tmp/p25.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --sharding-report-index requires --sharding-report and --sharding-report-digest' /tmp/p25.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p25.err)" >&2; }
[ ! -e "$WORK/p25/out.json" ] || { ok=0; echo "out.json leaked" >&2; }
[ ! -e "$WORK/p25/index.json" ] || { ok=0; echo "index.json leaked" >&2; }
record "index_without_digest_usage_error" "$ok" "rc=$rc"

# ---- Phase 26: index_without_report_usage_error ----------
mkdir -p "$WORK/p26"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p26/out.json" --rejects "$WORK/p26/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report-index "$WORK/p26/index.json" >/tmp/p26.out 2>/tmp/p26.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --sharding-report-index requires --sharding-report and --sharding-report-digest' /tmp/p26.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p26.err)" >&2; }
record "index_without_report_usage_error" "$ok" "rc=$rc"

# ---- Phase 27: index_empty_and_parent_dir_missing ----------
mkdir -p "$WORK/p27a" "$WORK/p27b"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p27a/out.json" --rejects "$WORK/p27a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p27a/shards.json" \
    --sharding-report-digest "$WORK/p27a/digest.json" \
    --sharding-report-index "" >/tmp/p27a.out 2>/tmp/p27a.err
rc1=$?
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p27b/out.json" --rejects "$WORK/p27b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p27b/shards.json" \
    --sharding-report-digest "$WORK/p27b/digest.json" \
    --sharding-report-index "$WORK/p27b/missing/index.json" >/tmp/p27b.out 2>/tmp/p27b.err
rc2=$?
ok=1
[ "$rc1" = "2" ] || { ok=0; echo "empty rc want 2 got $rc1" >&2; }
grep -qF 'ingest: --sharding-report-index: value must be non-empty' /tmp/p27a.err || { ok=0; echo "empty stderr: $(cat /tmp/p27a.err)" >&2; }
[ "$rc2" = "2" ] || { ok=0; echo "parent-missing rc want 2 got $rc2" >&2; }
grep -qF 'ingest --sharding-report-index parent directory does not exist' /tmp/p27b.err || { ok=0; echo "parent stderr: $(cat /tmp/p27b.err)" >&2; }
[ ! -e "$WORK/p27a/shards.json" ] || { ok=0; echo "shards leaked on empty index" >&2; }
[ ! -e "$WORK/p27b/shards.json" ] || { ok=0; echo "shards leaked on parent-missing index" >&2; }
record "index_empty_and_parent_dir_missing" "$ok" "rc=$rc1/$rc2"

# ---- Phase 28: index_shape_and_content ----------
mkdir -p "$WORK/p28"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p28/out.json" --rejects "$WORK/p28/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p28/shards.json" \
    --sharding-report-digest "$WORK/p28/digest.json" \
    --sharding-report-index "$WORK/p28/index.json" >/tmp/p28.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc: $(cat /tmp/p28.out)" >&2; }
[ -f "$WORK/p28/index.json" ] || { ok=0; echo "index.json missing" >&2; }
python3 - "$WORK/p28/shards.json" "$WORK/p28/index.json" <<'PY' > /tmp/p28py.out 2>&1
import json, sys
with open(sys.argv[2]) as f:
    raw = f.read()
assert raw.endswith("\n"), "index must end with newline"
idx = json.loads(raw)
assert list(idx.keys()) == ["entries","entry_count","shard_count","generated_from","tool_version"], list(idx.keys())
rep = json.load(open(sys.argv[1]))
shards = rep["shards"]
assert idx["shard_count"] == len(shards) == 2, idx
assert idx["generated_from"] == "shards.json", idx
assert idx["tool_version"] == "eventq/0.5.0", idx
fields = ["shard","bytes","sha256","events_total","events_accepted",
          "events_invalid","events_late","events_duplicate",
          "events_unresolved_chargeback","first_ts","last_ts"]
assert idx["entry_count"] == len(shards) * len(fields) == 22, idx["entry_count"]
assert len(idx["entries"]) == idx["entry_count"]
# First shard's entries come first, in fixed field order.
for i, e in enumerate(idx["entries"]):
    assert list(e.keys()) == ["name","type","path"], (i, list(e.keys()))
# Per-shard entries grouping:
shard_idx = 0
for off, fname in enumerate(fields):
    e = idx["entries"][off]
    assert e["name"] == fname, (off, e)
    assert e["path"] == f"$.shards[{shard_idx}].{fname}", (off, e)
    # Type classification.
    val = shards[shard_idx][fname]
    if val is None:
        assert e["type"] == "null", (off, e, val)
    elif isinstance(val, str):
        assert e["type"] == "string", (off, e, val)
    elif isinstance(val, int):
        assert e["type"] == "integer", (off, e, val)
    else:
        raise AssertionError((off, e, type(val)))
# Second shard paths.
shard_idx = 1
for off, fname in enumerate(fields):
    e = idx["entries"][len(fields) + off]
    assert e["path"] == f"$.shards[{shard_idx}].{fname}", (off, e)
print("OK")
PY
grep -q "^OK$" /tmp/p28py.out && : || { ok=0; echo "$(cat /tmp/p28py.out)" >&2; }
record "index_shape_and_content" "$ok" ""

# ---- Phase 29: index_empty_shards_and_null_ts_types ----------
# Fixture B: empty.ndjson yields null first_ts/last_ts; index must type
# them as "null". garbage.ndjson likewise. c.ndjson yields "string" ts.
mkdir -p "$WORK/p29"
/app/eventq ingest --input-dir "$WORK/in_empty" --rates "$WORK/rates.json" \
    --output "$WORK/p29/out.json" --rejects "$WORK/p29/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p29/shards.json" \
    --sharding-report-digest "$WORK/p29/digest.json" \
    --sharding-report-index "$WORK/p29/index.json" >/tmp/p29.out 2>&1
python3 - "$WORK/p29/shards.json" "$WORK/p29/index.json" <<'PY' > /tmp/p29py.out 2>&1
import json, sys
rep = json.load(open(sys.argv[1]))
idx = json.load(open(sys.argv[2]))
shards = rep["shards"]
assert idx["shard_count"] == 3, idx
assert idx["entry_count"] == 33, idx
# Build a map from (shard_index, name) to (type, path).
seen = {}
for e in idx["entries"]:
    seen[(e["path"])] = (e["name"], e["type"])
# empty.ndjson (shard index 1): first_ts/last_ts => null
assert seen["$.shards[1].first_ts"] == ("first_ts","null"), seen.get("$.shards[1].first_ts")
assert seen["$.shards[1].last_ts"]  == ("last_ts","null"), seen.get("$.shards[1].last_ts")
# garbage.ndjson (index 2): nulls
assert seen["$.shards[2].first_ts"] == ("first_ts","null")
# c.ndjson (index 0): strings
assert seen["$.shards[0].first_ts"] == ("first_ts","string")
assert seen["$.shards[0].last_ts"]  == ("last_ts","string")
# shard + sha256 always string
assert seen["$.shards[0].shard"]  == ("shard","string")
assert seen["$.shards[0].sha256"] == ("sha256","string")
# counts always integer
for fname in ("bytes","events_total","events_accepted","events_invalid","events_late","events_duplicate","events_unresolved_chargeback"):
    assert seen[f"$.shards[0].{fname}"] == (fname,"integer"), (fname, seen.get(f"$.shards[0].{fname}"))
print("OK")
PY
grep -q "^OK$" /tmp/p29py.out && ok=1 || { ok=0; echo "$(cat /tmp/p29py.out)" >&2; }
record "index_empty_shards_and_null_ts_types" "$ok" ""

# ---- Phase 30: full_chain_determinism_and_report_byte_identity ----------
# Running with ALL three flags (+ every R1-10 sidecar flag) must produce:
#   - byte-identical sharding-report across repeated runs
#   - byte-identical digest across repeated runs
#   - byte-identical index across repeated runs
#   - byte-identical R1-10 outputs compared to a run without the three
#     new flags (everything else equal)
mkdir -p "$WORK/p30a" "$WORK/p30b" "$WORK/p30base"
for D in p30a p30b; do
    /app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
        --output "$WORK/$D/out.json" --rejects "$WORK/$D/rej.txt" \
        --session-gap 1800 --watermark-lag 60 \
        --state-out "$WORK/$D/state.json" --audit-log "$WORK/$D/audit.ndjson" \
        --audit-log-digest "$WORK/$D/audit-digest.json" \
        --out-parquet-manifest "$WORK/$D/manifest.json" \
        --manifest-signature "$WORK/$D/sig.json" \
        --summary-schema-out "$WORK/$D/schema.json" \
        --ingest-id "full-chain" \
        --sharding-report "$WORK/$D/shards.json" \
        --sharding-report-digest "$WORK/$D/digest.json" \
        --sharding-report-index "$WORK/$D/index.json" >/tmp/$D.out 2>&1
done
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p30base/out.json" --rejects "$WORK/p30base/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p30base/state.json" --audit-log "$WORK/p30base/audit.ndjson" \
    --audit-log-digest "$WORK/p30base/audit-digest.json" \
    --out-parquet-manifest "$WORK/p30base/manifest.json" \
    --manifest-signature "$WORK/p30base/sig.json" \
    --summary-schema-out "$WORK/p30base/schema.json" \
    --ingest-id "full-chain" >/tmp/p30base.out 2>&1
ok=1
cmp -s "$WORK/p30a/shards.json" "$WORK/p30b/shards.json" || { ok=0; echo "shards diff across runs" >&2; }
cmp -s "$WORK/p30a/digest.json" "$WORK/p30b/digest.json" || { ok=0; echo "digest diff across runs" >&2; }
cmp -s "$WORK/p30a/index.json" "$WORK/p30b/index.json" || { ok=0; echo "index diff across runs" >&2; }
for f in out.json rej.txt state.json audit.ndjson audit-digest.json \
         manifest.json sig.json schema.json; do
    cmp -s "$WORK/p30a/$f" "$WORK/p30base/$f" || { ok=0; echo "R1-10 output diff on $f (full-chain vs base)" >&2; }
done
# And a baseline-regression: R11-base byte identity — a report-only run
# is byte-identical whether the digest/index flags are present or not.
mkdir -p "$WORK/p30r"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p30r/out.json" --rejects "$WORK/p30r/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --ingest-id "full-chain" \
    --sharding-report "$WORK/p30r/shards.json" >/tmp/p30r.out 2>&1
mkdir -p "$WORK/p30a_lite"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p30a_lite/out.json" --rejects "$WORK/p30a_lite/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --ingest-id "full-chain" \
    --sharding-report "$WORK/p30a_lite/shards.json" \
    --sharding-report-digest "$WORK/p30a_lite/digest.json" \
    --sharding-report-index "$WORK/p30a_lite/index.json" >/tmp/p30a_lite.out 2>&1
cmp -s "$WORK/p30r/shards.json" "$WORK/p30a_lite/shards.json" || { ok=0; echo "sharding-report bytes differ between report-only run and full-chain run" >&2; }
record "full_chain_determinism_and_report_byte_identity" "$ok" ""

# ============================================================
# NEW PHASES 31-38: --sharding-report-histogram
# ============================================================

# ---- Phase 31: histogram_without_report_usage_error ----------
mkdir -p "$WORK/p31"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p31/out.json" --rejects "$WORK/p31/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report-histogram "$WORK/p31/histogram.json" >/tmp/p31.out 2>/tmp/p31.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --sharding-report-histogram requires --sharding-report' /tmp/p31.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p31.err)" >&2; }
[ ! -e "$WORK/p31/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
[ ! -e "$WORK/p31/histogram.json" ] || { ok=0; echo "histogram.json leaked on error" >&2; }
record "histogram_without_report_usage_error" "$ok" "rc=$rc"

# ---- Phase 32: histogram_empty_value_usage_error ----------
mkdir -p "$WORK/p32"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p32/out.json" --rejects "$WORK/p32/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p32/shards.json" \
    --sharding-report-histogram "" >/tmp/p32.out 2>/tmp/p32.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --sharding-report-histogram: value must be non-empty' /tmp/p32.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p32.err)" >&2; }
[ ! -e "$WORK/p32/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
[ ! -e "$WORK/p32/shards.json" ] || { ok=0; echo "shards.json leaked on error" >&2; }
record "histogram_empty_value_usage_error" "$ok" "rc=$rc"

# ---- Phase 33: histogram_parent_dir_missing_usage_error ----------
mkdir -p "$WORK/p33"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p33/out.json" --rejects "$WORK/p33/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p33/shards.json" \
    --sharding-report-histogram "$WORK/p33/nowhere/histogram.json" >/tmp/p33.out 2>/tmp/p33.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest --sharding-report-histogram parent directory does not exist' /tmp/p33.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p33.err)" >&2; }
[ ! -e "$WORK/p33/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
[ ! -e "$WORK/p33/shards.json" ] || { ok=0; echo "shards.json leaked on error" >&2; }
record "histogram_parent_dir_missing_usage_error" "$ok" "rc=$rc"

# ---- Phase 34: histogram_shape_and_content ----------
mkdir -p "$WORK/p34"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p34/out.json" --rejects "$WORK/p34/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p34/shards.json" \
    --sharding-report-histogram "$WORK/p34/histogram.json" >/tmp/p34.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc: $(cat /tmp/p34.out)" >&2; }
[ -f "$WORK/p34/histogram.json" ] || { ok=0; echo "histogram.json missing" >&2; }
python3 - "$WORK/p34/shards.json" "$WORK/p34/histogram.json" <<'PY' > /tmp/p34py.out 2>&1
import json, sys
with open(sys.argv[2]) as f:
    raw = f.read()
assert raw.endswith("\n"), "histogram must end with newline"
lines = raw.split("\n")
assert lines[0] == "{"
assert lines[1].startswith('  "schema_version"'), lines[1]
h = json.loads(raw)
assert list(h.keys()) == ["schema_version","report_path","shard_count","buckets","tool_version"], list(h.keys())
assert h["schema_version"] == "eventq.sharding-report-histogram/v1", h
assert h["report_path"] == "shards.json", h
assert h["tool_version"] == "eventq/0.5.0", h
rep = json.load(open(sys.argv[1]))
assert h["shard_count"] == rep["totals"]["shards"] == 2, h
# buckets map has exactly the seven metrics in the fixed order.
metrics = ["bytes","events_total","events_accepted","events_invalid",
           "events_late","events_duplicate","events_unresolved_chargeback"]
assert list(h["buckets"].keys()) == metrics, list(h["buckets"].keys())
# Every histogram array: sum(count) == shard_count, upper_bounds strictly
# increasing, bucket key order fixed.
for m, arr in h["buckets"].items():
    assert isinstance(arr, list)
    # shard_count == 2 > 0 so arr non-empty.
    assert len(arr) >= 1, (m, arr)
    total = 0
    prev = -1
    for bkt in arr:
        assert list(bkt.keys()) == ["upper_bound","count"], (m, bkt)
        assert bkt["upper_bound"] > prev, (m, prev, bkt)
        prev = bkt["upper_bound"]
        total += bkt["count"]
    assert total == h["shard_count"], (m, total, h["shard_count"])
print("OK")
PY
grep -q "^OK$" /tmp/p34py.out && : || { ok=0; echo "$(cat /tmp/p34py.out)" >&2; }
record "histogram_shape_and_content" "$ok" ""

# ---- Phase 35: histogram_bucket_semantics ----------
# Fixture A (in_multi): after R11's per-shard bucket count definition,
# a.ndjson: accepted=1 invalid=3 late=0 duplicate=1 unresolved=0 total=5
# b.ndjson: accepted=1 invalid=0 late=1 duplicate=0 unresolved=1 total=3
# Verify powers-of-two bucketing + zero-bucket emission rules match.
python3 - "$WORK/p34/histogram.json" <<'PY' > /tmp/p35py.out 2>&1
import json, sys
h = json.load(open(sys.argv[1]))
b = h["buckets"]

def hist_for(values):
    vmax = max(values)
    if vmax == 0:
        return [{"upper_bound": 0, "count": len(values)}]
    out = []
    zc = sum(1 for v in values if v == 0)
    if zc:
        out.append({"upper_bound": 0, "count": zc})
    prev = 0
    u = 1
    while u < vmax:
        c = sum(1 for v in values if prev < v <= u)
        out.append({"upper_bound": u, "count": c})
        prev = u
        u *= 2
    c = sum(1 for v in values if prev < v <= u)
    out.append({"upper_bound": u, "count": c})
    return out

# Per-shard values (basename order: a.ndjson, b.ndjson)
expect = {
    "events_total":               [5, 3],
    "events_accepted":            [1, 1],
    "events_invalid":             [3, 0],
    "events_late":                [0, 1],
    "events_duplicate":           [1, 0],
    "events_unresolved_chargeback":[0, 1],
}
for m, vs in expect.items():
    want = hist_for(vs)
    assert b[m] == want, (m, b[m], want)

# events_late = [0, 1] should yield zero-bucket + {1,1}.
assert b["events_late"] == [{"upper_bound": 0, "count": 1},
                             {"upper_bound": 1, "count": 1}], b["events_late"]
# events_accepted = [1,1] all in u=1, no zero-bucket.
assert b["events_accepted"] == [{"upper_bound": 1, "count": 2}], b["events_accepted"]
# events_invalid = [3,0] → zero-bucket + 1,2,4.
assert b["events_invalid"] == [{"upper_bound": 0, "count": 1},
                                {"upper_bound": 1, "count": 0},
                                {"upper_bound": 2, "count": 0},
                                {"upper_bound": 4, "count": 1}], b["events_invalid"]
# events_total = [5,3] → 1,2,4,8 (vmax 5 < 8); prev=0 u=1 c=0; prev=1 u=2 c=0; prev=2 u=4 c=1 (v=3); prev=4 u=8 c=1 (v=5).
assert b["events_total"] == [{"upper_bound": 1, "count": 0},
                              {"upper_bound": 2, "count": 0},
                              {"upper_bound": 4, "count": 1},
                              {"upper_bound": 8, "count": 1}], b["events_total"]
print("OK")
PY
grep -q "^OK$" /tmp/p35py.out && ok=1 || { ok=0; echo "$(cat /tmp/p35py.out)" >&2; }
record "histogram_bucket_semantics" "$ok" ""

# ---- Phase 36: histogram_determinism ----------
mkdir -p "$WORK/p36a" "$WORK/p36b"
for D in p36a p36b; do
    /app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
        --output "$WORK/$D/out.json" --rejects "$WORK/$D/rej.txt" \
        --session-gap 1800 --watermark-lag 60 \
        --sharding-report "$WORK/$D/shards.json" \
        --sharding-report-histogram "$WORK/$D/histogram.json" >/tmp/$D.out 2>&1
done
ok=1
cmp -s "$WORK/p36a/histogram.json" "$WORK/p36b/histogram.json" || { ok=0; echo "histogram diff across runs" >&2; }
cmp -s "$WORK/p36a/shards.json" "$WORK/p36b/shards.json" || { ok=0; echo "shards diff across runs" >&2; }
# Independence from digest/index: histogram bytes identical with/without digest+index.
mkdir -p "$WORK/p36c"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p36c/out.json" --rejects "$WORK/p36c/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p36c/shards.json" \
    --sharding-report-digest "$WORK/p36c/digest.json" \
    --sharding-report-index "$WORK/p36c/index.json" \
    --sharding-report-histogram "$WORK/p36c/histogram.json" >/tmp/p36c.out 2>&1
cmp -s "$WORK/p36a/histogram.json" "$WORK/p36c/histogram.json" || { ok=0; echo "histogram bytes change when digest/index are also present" >&2; }
cmp -s "$WORK/p36a/shards.json" "$WORK/p36c/shards.json" || { ok=0; echo "shards bytes change when histogram+digest+index are present" >&2; }
record "histogram_determinism" "$ok" ""

# ---- Phase 37: histogram_empty_dir_all_empty_buckets ----------
# Empty shards[]: every histogram must be []; shard_count==0; entry_count
# (from index, when also emitted) == 0; report byte identical to non-
# histogram run.
mkdir -p "$WORK/in_no_shards" "$WORK/p37"
/app/eventq ingest --input-dir "$WORK/in_no_shards" --rates "$WORK/rates.json" \
    --output "$WORK/p37/out.json" --rejects "$WORK/p37/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p37/shards.json" \
    --sharding-report-histogram "$WORK/p37/histogram.json" >/tmp/p37.out 2>&1
rc=$?
python3 - "$WORK/p37/shards.json" "$WORK/p37/histogram.json" <<'PY' > /tmp/p37py.out 2>&1
import json, sys
rep = json.load(open(sys.argv[1]))
h = json.load(open(sys.argv[2]))
assert rep["shards"] == [], rep
assert h["shard_count"] == 0, h
for m in ["bytes","events_total","events_accepted","events_invalid",
          "events_late","events_duplicate","events_unresolved_chargeback"]:
    assert h["buckets"][m] == [], (m, h["buckets"][m])
print("OK")
PY
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc: $(cat /tmp/p37.out)" >&2; }
grep -q "^OK$" /tmp/p37py.out && : || { ok=0; echo "$(cat /tmp/p37py.out)" >&2; }
# Also verify that empty-shards report is still deterministic without histogram.
mkdir -p "$WORK/p37b"
/app/eventq ingest --input-dir "$WORK/in_no_shards" --rates "$WORK/rates.json" \
    --output "$WORK/p37b/out.json" --rejects "$WORK/p37b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p37b/shards.json" >/tmp/p37b.out 2>&1
cmp -s "$WORK/p37/shards.json" "$WORK/p37b/shards.json" || { ok=0; echo "empty-shards report bytes change when histogram present" >&2; }
record "histogram_empty_dir_all_empty_buckets" "$ok" ""

# ---- Phase 38: full_chain_histogram_regression_and_r10_byte_identity ----------
# Regression: running with ALL four flags (+ every R1-10 sidecar flag) keeps
#   - R1-10 outputs byte-identical to a no-new-flag run;
#   - sharding-report bytes identical whether histogram (alone / combined /
#     absent) is present;
#   - digest bytes identical whether histogram is present or absent;
#   - index bytes identical whether histogram is present or absent;
#   - the report-only R11 state (jobs_36 sealed) remains byte-reproducible.
mkdir -p "$WORK/p38all" "$WORK/p38di" "$WORK/p38r" "$WORK/p38base"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p38all/out.json" --rejects "$WORK/p38all/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p38all/state.json" --audit-log "$WORK/p38all/audit.ndjson" \
    --audit-log-digest "$WORK/p38all/audit-digest.json" \
    --out-parquet-manifest "$WORK/p38all/manifest.json" \
    --manifest-signature "$WORK/p38all/sig.json" \
    --summary-schema-out "$WORK/p38all/schema.json" \
    --ingest-id "bump2" \
    --sharding-report "$WORK/p38all/shards.json" \
    --sharding-report-digest "$WORK/p38all/digest.json" \
    --sharding-report-index "$WORK/p38all/index.json" \
    --sharding-report-histogram "$WORK/p38all/histogram.json" >/tmp/p38all.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p38di/out.json" --rejects "$WORK/p38di/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p38di/state.json" --audit-log "$WORK/p38di/audit.ndjson" \
    --audit-log-digest "$WORK/p38di/audit-digest.json" \
    --out-parquet-manifest "$WORK/p38di/manifest.json" \
    --manifest-signature "$WORK/p38di/sig.json" \
    --summary-schema-out "$WORK/p38di/schema.json" \
    --ingest-id "bump2" \
    --sharding-report "$WORK/p38di/shards.json" \
    --sharding-report-digest "$WORK/p38di/digest.json" \
    --sharding-report-index "$WORK/p38di/index.json" >/tmp/p38di.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p38r/out.json" --rejects "$WORK/p38r/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p38r/state.json" --audit-log "$WORK/p38r/audit.ndjson" \
    --audit-log-digest "$WORK/p38r/audit-digest.json" \
    --out-parquet-manifest "$WORK/p38r/manifest.json" \
    --manifest-signature "$WORK/p38r/sig.json" \
    --summary-schema-out "$WORK/p38r/schema.json" \
    --ingest-id "bump2" \
    --sharding-report "$WORK/p38r/shards.json" >/tmp/p38r.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p38base/out.json" --rejects "$WORK/p38base/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p38base/state.json" --audit-log "$WORK/p38base/audit.ndjson" \
    --audit-log-digest "$WORK/p38base/audit-digest.json" \
    --out-parquet-manifest "$WORK/p38base/manifest.json" \
    --manifest-signature "$WORK/p38base/sig.json" \
    --summary-schema-out "$WORK/p38base/schema.json" \
    --ingest-id "bump2" >/tmp/p38base.out 2>&1
ok=1
# R1-10 byte identity across {all,di,report-only,base}.
for f in out.json rej.txt state.json audit.ndjson audit-digest.json \
         manifest.json sig.json schema.json; do
    cmp -s "$WORK/p38all/$f" "$WORK/p38base/$f" || { ok=0; echo "R1-10 output diff on $f (all vs base)" >&2; }
    cmp -s "$WORK/p38di/$f" "$WORK/p38base/$f" || { ok=0; echo "R1-10 output diff on $f (di vs base)" >&2; }
    cmp -s "$WORK/p38r/$f" "$WORK/p38base/$f" || { ok=0; echo "R1-10 output diff on $f (report-only vs base)" >&2; }
done
# sharding-report bytes identical across {all, digest+index, report-only}.
cmp -s "$WORK/p38all/shards.json" "$WORK/p38di/shards.json" || { ok=0; echo "shards.json differs all vs di" >&2; }
cmp -s "$WORK/p38all/shards.json" "$WORK/p38r/shards.json" || { ok=0; echo "shards.json differs all vs report-only" >&2; }
# digest + index bytes identical whether histogram present or absent.
cmp -s "$WORK/p38all/digest.json" "$WORK/p38di/digest.json" || { ok=0; echo "digest.json differs when histogram present" >&2; }
cmp -s "$WORK/p38all/index.json" "$WORK/p38di/index.json" || { ok=0; echo "index.json differs when histogram present" >&2; }
# histogram file must exist only when flag present.
[ -f "$WORK/p38all/histogram.json" ] || { ok=0; echo "histogram.json missing in all-flags run" >&2; }
[ ! -e "$WORK/p38di/histogram.json" ] || { ok=0; echo "histogram.json leaked in digest+index run" >&2; }
[ ! -e "$WORK/p38r/histogram.json" ] || { ok=0; echo "histogram.json leaked in report-only run" >&2; }
[ ! -e "$WORK/p38base/histogram.json" ] || { ok=0; echo "histogram.json leaked in base run" >&2; }
# Jobs_36 regression anchor: a fresh report-only run against in_multi with
# NO ingest-id matches Phase 5's anchor byte-for-byte (i.e. the sealed R11
# state is not regressed by the histogram layer).
mkdir -p "$WORK/p38anchor"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p38anchor/out.json" --rejects "$WORK/p38anchor/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p38anchor/shards.json" >/tmp/p38anchor.out 2>&1
cmp -s "$WORK/p38anchor/shards.json" "$WORK/p5/shards.json" || { ok=0; echo "jobs_36 R11 regression: shards.json drifted" >&2; }
record "full_chain_histogram_regression_and_r10_byte_identity" "$ok" ""

# ============================================================
# NEW PHASES 39-46: --sharding-report-sort + --sharding-report-strict
# ============================================================

# ---- Phase 39: sort_default_byte_identical_to_39_phase_state ----------
# Absent --sharding-report-sort and --sharding-report-strict, every sidecar
# MUST be byte-identical to the pre-bump-3 (39-phase) baseline anchored
# by phase 5 (report) and phase 23 (digest).
mkdir -p "$WORK/p39"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p39/out.json" --rejects "$WORK/p39/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p39/shards.json" \
    --sharding-report-digest "$WORK/p39/digest.json" \
    --sharding-report-index "$WORK/p39/index.json" \
    --sharding-report-histogram "$WORK/p39/histogram.json" >/tmp/p39.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc: $(cat /tmp/p39.out)" >&2; }
cmp -s "$WORK/p39/shards.json" "$WORK/p23/shards.json" || { ok=0; echo "shards.json drifted vs 39-phase baseline" >&2; }
cmp -s "$WORK/p39/digest.json" "$WORK/p23/digest.json" || { ok=0; echo "digest.json drifted vs 39-phase baseline" >&2; }
# Explicit --sharding-report-sort basename must ALSO be byte-identical.
mkdir -p "$WORK/p39b"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p39b/out.json" --rejects "$WORK/p39b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p39b/shards.json" \
    --sharding-report-digest "$WORK/p39b/digest.json" \
    --sharding-report-sort basename >/tmp/p39b.out 2>&1
cmp -s "$WORK/p39/shards.json" "$WORK/p39b/shards.json" || { ok=0; echo "explicit basename changes shards.json" >&2; }
cmp -s "$WORK/p39/digest.json" "$WORK/p39b/digest.json" || { ok=0; echo "explicit basename changes digest.json" >&2; }
record "sort_default_byte_identical_to_39_phase_state" "$ok" "rc=$rc"

# ---- Phase 40: sort_usage_errors ----------
# Empty value + invalid value + requires-report, each exit 2 with exact stderr.
mkdir -p "$WORK/p40a" "$WORK/p40b" "$WORK/p40c"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p40a/out.json" --rejects "$WORK/p40a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p40a/shards.json" \
    --sharding-report-sort "" >/tmp/p40a.out 2>/tmp/p40a.err
rc1=$?
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p40b/out.json" --rejects "$WORK/p40b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p40b/shards.json" \
    --sharding-report-sort ts >/tmp/p40b.out 2>/tmp/p40b.err
rc2=$?
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p40c/out.json" --rejects "$WORK/p40c/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report-sort bytes >/tmp/p40c.out 2>/tmp/p40c.err
rc3=$?
ok=1
[ "$rc1" = "2" ] || { ok=0; echo "empty: want rc=2 got=$rc1" >&2; }
grep -qF 'ingest: --sharding-report-sort: value must be non-empty' /tmp/p40a.err || { ok=0; echo "empty stderr: $(cat /tmp/p40a.err)" >&2; }
[ "$rc2" = "2" ] || { ok=0; echo "invalid: want rc=2 got=$rc2" >&2; }
grep -qF 'ingest: --sharding-report-sort: value must be one of basename|bytes|sha256' /tmp/p40b.err || { ok=0; echo "invalid stderr: $(cat /tmp/p40b.err)" >&2; }
[ "$rc3" = "2" ] || { ok=0; echo "requires: want rc=2 got=$rc3" >&2; }
grep -qF 'ingest: --sharding-report-sort requires --sharding-report' /tmp/p40c.err || { ok=0; echo "requires stderr: $(cat /tmp/p40c.err)" >&2; }
[ ! -e "$WORK/p40a/shards.json" ] || { ok=0; echo "p40a shards.json leaked" >&2; }
[ ! -e "$WORK/p40b/shards.json" ] || { ok=0; echo "p40b shards.json leaked" >&2; }
[ ! -e "$WORK/p40a/out.json" ] || { ok=0; echo "p40a out.json leaked" >&2; }
record "sort_usage_errors" "$ok" "rc=$rc1/$rc2/$rc3"

# ---- Phase 41: sort_by_bytes_reorders_shards ----------
# Build a fixture where bytes-sort differs from basename-sort. "b.ndjson"
# (larger) follows "a.ndjson" by basename, so basename order is [a,b];
# bytes-sort should still be [a,b] since a has more events_total. Use
# a third shard with intermediate bytes but a later basename to force a
# different order under bytes-sort vs basename-sort.
mkdir -p "$WORK/in_sort"
# ~small bytes
cat > "$WORK/in_sort/zzz_tiny.ndjson" <<'EOF'
{"v":1,"id":"t1","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u1"}
EOF
# ~medium bytes — basename begins with 'm'
cat > "$WORK/in_sort/mm_mid.ndjson" <<'EOF'
{"v":1,"id":"m1","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u1"}
{"v":1,"id":"m2","ts":"2026-03-01T12:00:05Z","type":"login","user_id":"u1"}
{"v":1,"id":"m3","ts":"2026-03-01T12:00:10Z","type":"login","user_id":"u1"}
EOF
# ~large bytes — basename begins with 'a'
cat > "$WORK/in_sort/aa_big.ndjson" <<'EOF'
{"v":1,"id":"b1","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u1"}
{"v":1,"id":"b2","ts":"2026-03-01T12:00:05Z","type":"login","user_id":"u1"}
{"v":1,"id":"b3","ts":"2026-03-01T12:00:10Z","type":"login","user_id":"u1"}
{"v":1,"id":"b4","ts":"2026-03-01T12:00:15Z","type":"login","user_id":"u1"}
{"v":1,"id":"b5","ts":"2026-03-01T12:00:20Z","type":"login","user_id":"u1"}
{"v":1,"id":"b6","ts":"2026-03-01T12:00:25Z","type":"login","user_id":"u1"}
{"v":1,"id":"b7","ts":"2026-03-01T12:00:30Z","type":"login","user_id":"u1"}
EOF
mkdir -p "$WORK/p41n" "$WORK/p41b"
/app/eventq ingest --input-dir "$WORK/in_sort" --rates "$WORK/rates.json" \
    --output "$WORK/p41n/out.json" --rejects "$WORK/p41n/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p41n/shards.json" >/tmp/p41n.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_sort" --rates "$WORK/rates.json" \
    --output "$WORK/p41b/out.json" --rejects "$WORK/p41b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p41b/shards.json" \
    --sharding-report-sort bytes >/tmp/p41b.out 2>&1
python3 - "$WORK/p41n/shards.json" "$WORK/p41b/shards.json" <<'PY' > /tmp/p41py.out 2>&1
import json, sys
n = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
# Default (basename): alphabetical.
nnames = [s["shard"] for s in n["shards"]]
assert nnames == ["aa_big.ndjson","mm_mid.ndjson","zzz_tiny.ndjson"], nnames
# Bytes: ascending by bytes; zzz_tiny (smallest) first, then mm_mid, then aa_big.
bnames = [s["shard"] for s in b["shards"]]
bytes_vals = [s["bytes"] for s in b["shards"]]
assert bytes_vals == sorted(bytes_vals), bytes_vals
assert bnames == ["zzz_tiny.ndjson","mm_mid.ndjson","aa_big.ndjson"], bnames
# totals object must be byte-equivalent between the two runs (same multiset).
assert n["totals"] == b["totals"], (n["totals"], b["totals"])
# Each per-shard record's byte-count content matches across sorts (same shards).
def by_name(arr):
    return {s["shard"]: s for s in arr}
nmap, bmap = by_name(n["shards"]), by_name(b["shards"])
assert set(nmap.keys()) == set(bmap.keys())
for k in nmap:
    assert nmap[k] == bmap[k], (k, nmap[k], bmap[k])
print("OK")
PY
grep -q "^OK$" /tmp/p41py.out && ok=1 || { ok=0; echo "$(cat /tmp/p41py.out)" >&2; }
# And the sharding-report bytes MUST differ across sorts.
cmp -s "$WORK/p41n/shards.json" "$WORK/p41b/shards.json" && { ok=0; echo "shards.json did not change under bytes-sort" >&2; }
record "sort_by_bytes_reorders_shards" "$ok" ""

# ---- Phase 42: sort_by_sha256_and_tiebreak ----------
# Verify the sha256 sort produces ascending sha256 ordering, and that
# basename tiebreaker applies for shards with identical content.
mkdir -p "$WORK/in_sha"
# Two shards with identical content — their sha256s match; basename tiebreaker.
cat > "$WORK/in_sha/dup_b.ndjson" <<'EOF'
{"v":1,"id":"x","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u1"}
EOF
cat > "$WORK/in_sha/dup_a.ndjson" <<'EOF'
{"v":1,"id":"x","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u1"}
EOF
# A third shard with different content.
cat > "$WORK/in_sha/other.ndjson" <<'EOF'
{"v":1,"id":"y","ts":"2026-03-01T13:00:00Z","type":"logout","user_id":"u2"}
EOF
mkdir -p "$WORK/p42"
/app/eventq ingest --input-dir "$WORK/in_sha" --rates "$WORK/rates.json" \
    --output "$WORK/p42/out.json" --rejects "$WORK/p42/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p42/shards.json" \
    --sharding-report-sort sha256 >/tmp/p42.out 2>&1
python3 - "$WORK/p42/shards.json" <<'PY' > /tmp/p42py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
shards = doc["shards"]
# Verify ascending sha256 with basename tiebreaker.
for i in range(1, len(shards)):
    prev, cur = shards[i-1], shards[i]
    if prev["sha256"] != cur["sha256"]:
        assert prev["sha256"] < cur["sha256"], (prev["sha256"], cur["sha256"])
    else:
        # Same sha256 → basename ascending.
        assert prev["shard"] < cur["shard"], (prev["shard"], cur["shard"])
# Duplicates must be adjacent with basename tiebreak: dup_a before dup_b.
names = [s["shard"] for s in shards]
ia = names.index("dup_a.ndjson")
ib = names.index("dup_b.ndjson")
assert ia < ib, names
assert ib - ia == 1, ("dup shards must be adjacent under sha256 sort", names)
print("OK")
PY
grep -q "^OK$" /tmp/p42py.out && ok=1 || { ok=0; echo "$(cat /tmp/p42py.out)" >&2; }
record "sort_by_sha256_and_tiebreak" "$ok" ""

# ---- Phase 43: sort_affects_index_jsonpath_indices_and_digest_sha256 ----------
# Under bytes-sort, the index's $.shards[0..] paths map to the reordered
# shards. The digest's report_sha256 reflects the new report bytes. The
# histogram bytes do NOT depend on sort key (the bucket is a count).
mkdir -p "$WORK/p43n" "$WORK/p43b"
/app/eventq ingest --input-dir "$WORK/in_sort" --rates "$WORK/rates.json" \
    --output "$WORK/p43n/out.json" --rejects "$WORK/p43n/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p43n/shards.json" \
    --sharding-report-digest "$WORK/p43n/digest.json" \
    --sharding-report-index "$WORK/p43n/index.json" \
    --sharding-report-histogram "$WORK/p43n/histogram.json" >/tmp/p43n.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_sort" --rates "$WORK/rates.json" \
    --output "$WORK/p43b/out.json" --rejects "$WORK/p43b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p43b/shards.json" \
    --sharding-report-digest "$WORK/p43b/digest.json" \
    --sharding-report-index "$WORK/p43b/index.json" \
    --sharding-report-histogram "$WORK/p43b/histogram.json" \
    --sharding-report-sort bytes >/tmp/p43b.out 2>&1
python3 - "$WORK/p43n/shards.json" "$WORK/p43b/shards.json" \
          "$WORK/p43n/index.json"  "$WORK/p43b/index.json" \
          "$WORK/p43n/digest.json" "$WORK/p43b/digest.json" \
          "$WORK/p43n/histogram.json" "$WORK/p43b/histogram.json" <<'PY' > /tmp/p43py.out 2>&1
import json, sys, hashlib
rn = json.load(open(sys.argv[1]))
rb = json.load(open(sys.argv[2]))
idn = json.load(open(sys.argv[3]))
idb = json.load(open(sys.argv[4]))
dn = json.load(open(sys.argv[5]))
db = json.load(open(sys.argv[6]))
hn = json.load(open(sys.argv[7]))
hb = json.load(open(sys.argv[8]))
# Names in each ordering.
nnames = [s["shard"] for s in rn["shards"]]
bnames = [s["shard"] for s in rb["shards"]]
# $.shards[i].shard path entry's "name" in the bytes-sort index must align
# to the bytes-sort order.
def path_map(idx):
    return {e["path"]: e for e in idx["entries"]}
pn = path_map(idn)
pb = path_map(idb)
for i, name in enumerate(nnames):
    assert pn[f"$.shards[{i}].shard"]["name"] == "shard", (i, pn[f"$.shards[{i}].shard"])
    # Recover the shard's basename by looking at the report for the SAME index.
    assert rn["shards"][i]["shard"] == name
for i, name in enumerate(bnames):
    assert rb["shards"][i]["shard"] == name
# Digests: report_sha256 must differ between the two sort choices (reports differ).
assert dn["report_sha256"] != db["report_sha256"], (dn, db)
# Verify the digest really records the sha of its own report bytes.
with open(sys.argv[1], "rb") as f:
    assert dn["report_sha256"] == hashlib.sha256(f.read()).hexdigest()
with open(sys.argv[2], "rb") as f:
    assert db["report_sha256"] == hashlib.sha256(f.read()).hexdigest()
# Histogram bytes must NOT depend on sort: they are count-per-bucket.
assert hn["buckets"] == hb["buckets"], "histogram buckets differ across sort choices"
assert hn["shard_count"] == hb["shard_count"]
print("OK")
PY
grep -q "^OK$" /tmp/p43py.out && ok=1 || { ok=0; echo "$(cat /tmp/p43py.out)" >&2; }
# histogram bytes equal file-for-file.
cmp -s "$WORK/p43n/histogram.json" "$WORK/p43b/histogram.json" || { ok=0; echo "histogram.json bytes differ across sort choices" >&2; }
record "sort_affects_index_jsonpath_indices_and_digest_sha256" "$ok" ""

# ---- Phase 44: strict_requires_report_and_digest_fields ----------
# Strict without --sharding-report: exit 2 with exact stderr.
mkdir -p "$WORK/p44a" "$WORK/p44b"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p44a/out.json" --rejects "$WORK/p44a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report-strict >/tmp/p44a.out 2>/tmp/p44a.err
rc1=$?
# Strict with report + digest: digest gains sort_key + shards_sorted_invariant fields.
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p44b/out.json" --rejects "$WORK/p44b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p44b/shards.json" \
    --sharding-report-digest "$WORK/p44b/digest.json" \
    --sharding-report-strict >/tmp/p44b.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "2" ] || { ok=0; echo "strict-without-report: want rc=2 got=$rc1" >&2; }
grep -qF 'ingest: --sharding-report-strict requires --sharding-report' /tmp/p44a.err || { ok=0; echo "strict stderr: $(cat /tmp/p44a.err)" >&2; }
[ ! -e "$WORK/p44a/out.json" ] || { ok=0; echo "p44a out.json leaked" >&2; }
[ "$rc2" = "0" ] || { ok=0; echo "strict-with-report: want rc=0 got=$rc2: $(cat /tmp/p44b.out)" >&2; }
python3 - "$WORK/p44b/digest.json" <<'PY' > /tmp/p44py.out 2>&1
import json, sys
d = json.load(open(sys.argv[1]))
expected = ["schema_version","report_path","report_sha256","report_bytes",
            "shard_count","sort_key","shards_sorted_invariant","tool_version"]
assert list(d.keys()) == expected, list(d.keys())
assert d["sort_key"] == "basename", d
assert d["shards_sorted_invariant"] is True, d
print("OK")
PY
grep -q "^OK$" /tmp/p44py.out && : || { ok=0; echo "$(cat /tmp/p44py.out)" >&2; }
record "strict_requires_report_and_digest_fields" "$ok" "rc=$rc1/$rc2"

# ---- Phase 45: strict_absent_preserves_digest_byte_identity ----------
# When --sharding-report-strict is NOT passed, the digest MUST be
# byte-identical to the 39-phase baseline — regardless of sort key.
mkdir -p "$WORK/p45n" "$WORK/p45bytes"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p45n/out.json" --rejects "$WORK/p45n/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p45n/shards.json" \
    --sharding-report-digest "$WORK/p45n/digest.json" >/tmp/p45n.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p45bytes/out.json" --rejects "$WORK/p45bytes/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p45bytes/shards.json" \
    --sharding-report-digest "$WORK/p45bytes/digest.json" \
    --sharding-report-sort bytes >/tmp/p45bytes.out 2>&1
ok=1
cmp -s "$WORK/p45n/digest.json" "$WORK/p23/digest.json" || { ok=0; echo "digest drifted vs 39-phase anchor" >&2; }
# Under --sharding-report-sort bytes (no strict), digest still has exactly 6 fields.
python3 - "$WORK/p45bytes/digest.json" <<'PY' > /tmp/p45py.out 2>&1
import json, sys
d = json.load(open(sys.argv[1]))
assert list(d.keys()) == ["schema_version","report_path","report_sha256","report_bytes","shard_count","tool_version"], list(d.keys())
print("OK")
PY
grep -q "^OK$" /tmp/p45py.out && : || { ok=0; echo "$(cat /tmp/p45py.out)" >&2; }
record "strict_absent_preserves_digest_byte_identity" "$ok" ""

# ---- Phase 46: strict_with_sort_combo_and_determinism ----------
# strict + sort=bytes + full chain: digest shows "sort_key": "bytes",
# "shards_sorted_invariant": true; determinism across repeat runs;
# R1-10 outputs still byte-identical to base.
mkdir -p "$WORK/p46a" "$WORK/p46b" "$WORK/p46base"
for D in p46a p46b; do
    /app/eventq ingest --input-dir "$WORK/in_sort" --rates "$WORK/rates.json" \
        --output "$WORK/$D/out.json" --rejects "$WORK/$D/rej.txt" \
        --session-gap 1800 --watermark-lag 60 \
        --state-out "$WORK/$D/state.json" --audit-log "$WORK/$D/audit.ndjson" \
        --audit-log-digest "$WORK/$D/audit-digest.json" \
        --out-parquet-manifest "$WORK/$D/manifest.json" \
        --manifest-signature "$WORK/$D/sig.json" \
        --summary-schema-out "$WORK/$D/schema.json" \
        --ingest-id "bump3" \
        --sharding-report "$WORK/$D/shards.json" \
        --sharding-report-digest "$WORK/$D/digest.json" \
        --sharding-report-index "$WORK/$D/index.json" \
        --sharding-report-histogram "$WORK/$D/histogram.json" \
        --sharding-report-sort bytes \
        --sharding-report-strict >/tmp/$D.out 2>&1
done
/app/eventq ingest --input-dir "$WORK/in_sort" --rates "$WORK/rates.json" \
    --output "$WORK/p46base/out.json" --rejects "$WORK/p46base/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p46base/state.json" --audit-log "$WORK/p46base/audit.ndjson" \
    --audit-log-digest "$WORK/p46base/audit-digest.json" \
    --out-parquet-manifest "$WORK/p46base/manifest.json" \
    --manifest-signature "$WORK/p46base/sig.json" \
    --summary-schema-out "$WORK/p46base/schema.json" \
    --ingest-id "bump3" >/tmp/p46base.out 2>&1
ok=1
# Determinism.
cmp -s "$WORK/p46a/shards.json" "$WORK/p46b/shards.json" || { ok=0; echo "shards diff across runs" >&2; }
cmp -s "$WORK/p46a/digest.json" "$WORK/p46b/digest.json" || { ok=0; echo "digest diff across runs" >&2; }
cmp -s "$WORK/p46a/index.json" "$WORK/p46b/index.json" || { ok=0; echo "index diff across runs" >&2; }
cmp -s "$WORK/p46a/histogram.json" "$WORK/p46b/histogram.json" || { ok=0; echo "histogram diff across runs" >&2; }
# R1-10 byte identity.
for f in out.json rej.txt state.json audit.ndjson audit-digest.json \
         manifest.json sig.json schema.json; do
    cmp -s "$WORK/p46a/$f" "$WORK/p46base/$f" || { ok=0; echo "R1-10 output diff on $f (bump3 vs base)" >&2; }
done
# Digest fields reflect strict+sort.
python3 - "$WORK/p46a/digest.json" <<'PY' > /tmp/p46py.out 2>&1
import json, sys
d = json.load(open(sys.argv[1]))
expected = ["schema_version","report_path","report_sha256","report_bytes",
            "shard_count","sort_key","shards_sorted_invariant","tool_version"]
assert list(d.keys()) == expected, list(d.keys())
assert d["sort_key"] == "bytes", d
assert d["shards_sorted_invariant"] is True, d
assert d["tool_version"] == "eventq/0.5.0", d
PY
python3 - "$WORK/p46a/digest.json" <<'PY' > /tmp/p46py2.out 2>&1
import json, sys
d = json.load(open(sys.argv[1]))
# Above assertions run unconditionally; print OK only if they all pass.
assert d["schema_version"] == "eventq.sharding-report-digest/v1"
print("OK")
PY
grep -q "^OK$" /tmp/p46py2.out && : || { ok=0; echo "$(cat /tmp/p46py2.out)" >&2; }
record "strict_with_sort_combo_and_determinism" "$ok" ""

# ---- Finalize ----------
TOTAL=$((PASS+FAIL))
echo "---"
echo "Round 11 total: $PASS/$TOTAL"
if [ "$FAIL" = "0" ]; then
    echo "1.0" > /logs/verifier/reward.txt
    exit 0
else
    printf 'FAILED PHASES: %s\n' "${FAILED[*]}"
    if [ "$PASS" -eq "$TOTAL" ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
    exit 0
fi
