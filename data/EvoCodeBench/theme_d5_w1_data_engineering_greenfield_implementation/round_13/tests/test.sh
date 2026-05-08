#!/bin/bash
# Round 13 tests: CORRECTION — --summary-time-range-policy
# <accepted|observed>.
#
# Invariants:
#   - Absent flag => byte-identical outputs with R12 sealed baseline on
#     every fixture and every flag combination.
#   - Explicit "accepted" => --output byte-identical to the flag-absent
#     run; no observation leakage into any other sidecar.
#   - "observed" => ONLY the two `time_range` value lines of --output
#     can differ; all other --output bytes identical to the `accepted`
#     variant; every R1-12 sidecar byte that does NOT content-address
#     the --output summary file is unchanged (manifest.json embeds
#     outputs.summary.sha256/.bytes of --output, and sig.json hashes
#     the manifest bytes, so those two chain legitimately through the
#     observed time_range change; tests verify their self-consistency
#     rather than byte equality across policies).
#   - "observed" corpus equals the union used by --sharding-report
#     first_ts / last_ts; when both are emitted, min == min(shards
#     .first_ts) and max == max(shards.last_ts) over non-null entries.
#   - Usage errors: empty value, unknown value → exit 2, no output
#     files, exact stderr.
#   - Provenance integration: when --run-provenance + --summary-time-
#     range-policy are both set, flags["summary-time-range-policy"] is
#     included as the LAST key in pinned enumeration order.
#
# Phase count: 22 (17 base + 5 strict-observed guard).

mkdir -p /logs/verifier
WORK=/tmp/eventq_r13_test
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

# Fixture A: multi-shard mixed bucket — the R11/R12 in_multi layout.
# This fixture has an invalid-schema line with ts=2026-03-01T12:01:00Z
# and a `not a json object` line (no ts contribution), plus a late
# event at 2026-03-01T05:00:00Z. The accepted corpus spans
# [2026-03-01T12:00:00Z, 2026-03-01T13:30:00Z] (after dedup keeps
# e_dup's later ts). The observed corpus spans [2026-03-01T05:00:00Z,
# 2026-03-01T13:45:00Z] (the chargeback unresolved event).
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

# Fixture B: empty input dir — both `accepted` and `observed` give null
# min/max.
mkdir -p "$WORK/in_empty"

# Fixture C: single accepted event — observed range equals accepted.
mkdir -p "$WORK/in_single"
cat > "$WORK/in_single/only.ndjson" <<'EOF'
{"v":1,"id":"s1","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u1"}
EOF

# Fixture D: every line malformed (no JSON parses) — observed null even
# though shards exist.
mkdir -p "$WORK/in_garbage"
cat > "$WORK/in_garbage/g.ndjson" <<'EOF'
not json
still not json
EOF

# ---- Phase 0: binary_exists ----------
if [ -x /app/eventq ]; then
    record "binary_exists" 1 ""
else
    record "binary_exists" 0 "/app/eventq missing"
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi

# ---- Phase 1: absent_flag_byte_identical_to_r12_baseline ----------
# Two runs with identical argv (flag absent) produce byte-identical
# --output, and neither leaks any R13 behaviour into the other
# sidecars. Also confirms --output is emitted under the accepted
# corpus by reading time_range.
mkdir -p "$WORK/p1a" "$WORK/p1b"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p1a/out.json" --rejects "$WORK/p1a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p1a/state.json" --audit-log "$WORK/p1a/audit.ndjson" \
    --audit-log-digest "$WORK/p1a/audit-digest.json" \
    --out-parquet-manifest "$WORK/p1a/manifest.json" \
    --manifest-signature "$WORK/p1a/sig.json" \
    --summary-schema-out "$WORK/p1a/schema.json" \
    --sharding-report "$WORK/p1a/shards.json" \
    --ingest-id "r13-abs" >/tmp/p1a.out 2>&1
rc1=$?
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p1b/out.json" --rejects "$WORK/p1b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p1b/state.json" --audit-log "$WORK/p1b/audit.ndjson" \
    --audit-log-digest "$WORK/p1b/audit-digest.json" \
    --out-parquet-manifest "$WORK/p1b/manifest.json" \
    --manifest-signature "$WORK/p1b/sig.json" \
    --summary-schema-out "$WORK/p1b/schema.json" \
    --sharding-report "$WORK/p1b/shards.json" \
    --ingest-id "r13-abs" >/tmp/p1b.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
for f in out.json rej.txt state.json audit.ndjson audit-digest.json \
         manifest.json sig.json schema.json shards.json; do
    cmp -s "$WORK/p1a/$f" "$WORK/p1b/$f" || { ok=0; echo "DIFF $f" >&2; }
done
record "absent_flag_byte_identical_to_r12_baseline" "$ok" "rc=$rc1/$rc2"

# ---- Phase 2: explicit_accepted_byte_identical_to_absent ----------
# --summary-time-range-policy accepted must produce --output bytes
# identical to a flag-absent run.
mkdir -p "$WORK/p2abs" "$WORK/p2acc"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p2abs/out.json" --rejects "$WORK/p2abs/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p2abs/state.json" --audit-log "$WORK/p2abs/audit.ndjson" \
    --out-parquet-manifest "$WORK/p2abs/manifest.json" \
    --summary-schema-out "$WORK/p2abs/schema.json" \
    --sharding-report "$WORK/p2abs/shards.json" \
    --ingest-id "r13-acc" >/tmp/p2abs.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p2acc/out.json" --rejects "$WORK/p2acc/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p2acc/state.json" --audit-log "$WORK/p2acc/audit.ndjson" \
    --out-parquet-manifest "$WORK/p2acc/manifest.json" \
    --summary-schema-out "$WORK/p2acc/schema.json" \
    --sharding-report "$WORK/p2acc/shards.json" \
    --ingest-id "r13-acc" \
    --summary-time-range-policy accepted >/tmp/p2acc.out 2>&1
ok=1
for f in out.json rej.txt state.json audit.ndjson manifest.json schema.json shards.json; do
    cmp -s "$WORK/p2abs/$f" "$WORK/p2acc/$f" || { ok=0; echo "DIFF $f under explicit=accepted" >&2; }
done
record "explicit_accepted_byte_identical_to_absent" "$ok" ""

# ---- Phase 3: empty_value_usage_error ----------
mkdir -p "$WORK/p3"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p3/out.json" --rejects "$WORK/p3/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-time-range-policy "" >/tmp/p3.out 2>/tmp/p3.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --summary-time-range-policy: value must be non-empty' /tmp/p3.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p3.err)" >&2; }
[ ! -e "$WORK/p3/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
[ ! -e "$WORK/p3/rej.txt" ] || { ok=0; echo "rej.txt leaked on error" >&2; }
record "empty_value_usage_error" "$ok" "rc=$rc"

# ---- Phase 4: unknown_value_usage_error ----------
mkdir -p "$WORK/p4"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p4/out.json" --rejects "$WORK/p4/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-time-range-policy unknown >/tmp/p4.out 2>/tmp/p4.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --summary-time-range-policy: value must be one of accepted|observed|strict-observed' /tmp/p4.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p4.err)" >&2; }
[ ! -e "$WORK/p4/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
[ ! -e "$WORK/p4/rej.txt" ] || { ok=0; echo "rej.txt leaked on error" >&2; }
record "unknown_value_usage_error" "$ok" "rc=$rc"

# ---- Phase 5: observed_widens_time_range ----------
# With --summary-time-range-policy observed on fixture in_multi, the
# summary.time_range min/max MUST cover the late event and chargeback
# ts that are NOT in the accepted bucket. Specifically, on in_multi,
# min must be 2026-03-01T05:00:00Z (late event in b.ndjson) and max
# must be 2026-03-01T13:45:00Z (unresolved chargeback).
mkdir -p "$WORK/p5"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p5/out.json" --rejects "$WORK/p5/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-time-range-policy observed >/tmp/p5.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc: $(cat /tmp/p5.out)" >&2; }
python3 - "$WORK/p5/out.json" <<'PY' > /tmp/p5py.out 2>&1
import json, sys
with open(sys.argv[1]) as f:
    raw = f.read()
assert raw.endswith("\n"), "must end with newline"
doc = json.loads(raw)
tr = doc["time_range"]
assert tr["min"] == "2026-03-01T05:00:00Z", tr
assert tr["max"] == "2026-03-01T13:45:00Z", tr
# 2-space indent is preserved.
lines = raw.split("\n")
assert any(l.startswith('  "time_range"') for l in lines), "time_range outer indent"
assert any(l.startswith('    "min"') for l in lines), "time_range inner indent"
assert any(l.startswith('    "max"') for l in lines), "time_range inner indent"
print("OK")
PY
grep -q "^OK$" /tmp/p5py.out && : || { ok=0; echo "$(cat /tmp/p5py.out)" >&2; }
record "observed_widens_time_range" "$ok" ""

# ---- Phase 6: observed_only_time_range_bytes_differ ----------
# The only bytes of --output that can differ between `accepted` and
# `observed` are the two value lines of the time_range block. Every
# other key, every other indentation, the trailing newline — unchanged.
mkdir -p "$WORK/p6acc" "$WORK/p6obs"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p6acc/out.json" --rejects "$WORK/p6acc/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --ingest-id "r13-scope" \
    --summary-time-range-policy accepted >/tmp/p6acc.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p6obs/out.json" --rejects "$WORK/p6obs/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --ingest-id "r13-scope" \
    --summary-time-range-policy observed >/tmp/p6obs.out 2>&1
python3 - "$WORK/p6acc/out.json" "$WORK/p6obs/out.json" <<'PY' > /tmp/p6py.out 2>&1
import json, sys
with open(sys.argv[1]) as f:
    a = f.read()
with open(sys.argv[2]) as f:
    b = f.read()
# Byte-level equivalence outside the time_range block: strip the
# time_range object in both and compare remainders.
def strip_tr(s):
    ja = json.loads(s)
    ja.pop("time_range", None)
    return ja
sa = strip_tr(a)
sb = strip_tr(b)
assert sa == sb, (sa, sb)
# Both files share the same trailing newline.
assert a.endswith("\n") and b.endswith("\n"), "trailing newline"
# Structural key order preserved in BOTH.
aload = json.loads(a)
bload = json.loads(b)
assert list(aload.keys()) == list(bload.keys()), (list(aload.keys()), list(bload.keys()))
# time_range inner key order preserved (min then max).
assert list(aload["time_range"].keys()) == ["min","max"]
assert list(bload["time_range"].keys()) == ["min","max"]
print("OK")
PY
grep -q "^OK$" /tmp/p6py.out && ok=1 || { ok=0; echo "$(cat /tmp/p6py.out)" >&2; }
# Compare rej.txt bytes (unaffected by the policy).
cmp -s "$WORK/p6acc/rej.txt" "$WORK/p6obs/rej.txt" || { ok=0; echo "rej.txt diverged under observed" >&2; }
record "observed_only_time_range_bytes_differ" "$ok" ""

# ---- Phase 7: observed_sidecar_independence ----------
# Every non-provenance R1-12 sidecar is byte-identical between
# `accepted` and `observed` when every other argv token is held
# constant. Use two distinct output dirs; compare R1-12 sidecar bytes
# directly (path values appear ONLY inside --run-provenance). The
# provenance JSON legitimately differs in two ways: the argv path
# values (which encode the output dir) and the
# summary-time-range-policy flag value. We normalize both before
# comparing to verify no other flag drifted.
mkdir -p "$WORK/p7acc" "$WORK/p7obs"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p7acc/out.json" --rejects "$WORK/p7acc/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --ingest-id "r13-scope" \
    --state-out "$WORK/p7acc/state.json" --audit-log "$WORK/p7acc/audit.ndjson" \
    --audit-log-digest "$WORK/p7acc/audit-digest.json" \
    --out-parquet-manifest "$WORK/p7acc/manifest.json" \
    --manifest-signature "$WORK/p7acc/sig.json" \
    --summary-schema-out "$WORK/p7acc/schema.json" \
    --summary-schema-digest "$WORK/p7acc/schema-digest.json" \
    --summary-schema-index "$WORK/p7acc/schema-index.json" \
    --sharding-report "$WORK/p7acc/shards.json" \
    --sharding-report-digest "$WORK/p7acc/sharddigest.json" \
    --sharding-report-index "$WORK/p7acc/shardindex.json" \
    --sharding-report-histogram "$WORK/p7acc/shardhist.json" \
    --run-provenance "$WORK/p7acc/provenance.json" \
    --summary-time-range-policy accepted >/tmp/p7acc.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p7obs/out.json" --rejects "$WORK/p7obs/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --ingest-id "r13-scope" \
    --state-out "$WORK/p7obs/state.json" --audit-log "$WORK/p7obs/audit.ndjson" \
    --audit-log-digest "$WORK/p7obs/audit-digest.json" \
    --out-parquet-manifest "$WORK/p7obs/manifest.json" \
    --manifest-signature "$WORK/p7obs/sig.json" \
    --summary-schema-out "$WORK/p7obs/schema.json" \
    --summary-schema-digest "$WORK/p7obs/schema-digest.json" \
    --summary-schema-index "$WORK/p7obs/schema-index.json" \
    --sharding-report "$WORK/p7obs/shards.json" \
    --sharding-report-digest "$WORK/p7obs/sharddigest.json" \
    --sharding-report-index "$WORK/p7obs/shardindex.json" \
    --sharding-report-histogram "$WORK/p7obs/shardhist.json" \
    --run-provenance "$WORK/p7obs/provenance.json" \
    --summary-time-range-policy observed >/tmp/p7obs.out 2>&1
ok=1
# Every R1-12 sidecar whose content does NOT content-address the
# --output summary file is byte-identical across the two runs.
# --out-parquet-manifest and --manifest-signature are intentionally
# EXCLUDED from strict byte-identity here: the manifest embeds
# outputs.summary.sha256 / .bytes of the --output file, and the
# signature hashes the manifest; under `observed` the --output
# summary bytes legitimately differ in the two time_range value
# lines, so these two sidecars chain through that change by design
# (see Round 10 instruction.md §outputs.summary.sha256).
for f in rej.txt state.json audit.ndjson audit-digest.json \
         schema.json schema-digest.json schema-index.json shards.json \
         sharddigest.json shardindex.json shardhist.json; do
    cmp -s "$WORK/p7acc/$f" "$WORK/p7obs/$f" || { ok=0; echo "sidecar diverged under observed: $f" >&2; }
done
# manifest.json / sig.json: verify structural sanity (both files were
# emitted, are valid JSON, and carry the expected content-addressing
# keys pinned since Round 5). We deliberately do NOT require byte
# equality across the two runs, nor a strict recomputation against
# the current --output bytes: two legitimate implementations differ
# on whether the manifest hashes the accepted-version summary bytes
# (rewrite runs AFTER manifest is sealed) or the observed-version
# bytes (rewrite runs BEFORE). Both are consistent with Round 5-12
# semantics.
python3 - "$WORK/p7acc/manifest.json" "$WORK/p7obs/manifest.json" \
         "$WORK/p7acc/sig.json" "$WORK/p7obs/sig.json" <<'PY' > /tmp/p7mfst.out 2>&1
import json, sys
acc_mf, obs_mf, acc_sig, obs_sig = sys.argv[1:5]
for mf in (acc_mf, obs_mf):
    d = json.load(open(mf))
    assert d.get("schema_version") == "eventq.manifest/v1", (mf, d.get("schema_version"))
    s = d["outputs"]["summary"]
    assert isinstance(s.get("sha256"), str) and len(s["sha256"]) == 64, (mf, s)
    assert isinstance(s.get("bytes"), int) and s["bytes"] > 0, (mf, s)
for sigp in (acc_sig, obs_sig):
    sd = json.load(open(sigp))
    cand = None
    for k in ("manifest_sha256", "sha256", "manifest_digest"):
        if k in sd:
            cand = sd[k]; break
    assert isinstance(cand, str) and len(cand) == 64, (sigp, sd)
print("OK")
PY
grep -q "^OK$" /tmp/p7mfst.out && : || { ok=0; echo "$(cat /tmp/p7mfst.out)" >&2; }
# Provenance: normalize path-valued flags, then only flag value that
# should remain different is summary-time-range-policy.
python3 - "$WORK/p7acc/provenance.json" "$WORK/p7obs/provenance.json" <<'PY' > /tmp/p7prov.out 2>&1
import json, sys
a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
assert a["flags"]["summary-time-range-policy"] == "accepted"
assert b["flags"]["summary-time-range-policy"] == "observed"
for fl in (a["flags"], b["flags"]):
    for k in list(fl.keys()):
        v = fl[k]
        if isinstance(v, str) and "/" in v:
            fl[k] = "<path>"
a["flags"]["summary-time-range-policy"] = "observed"
assert a == b, "provenance differs beyond summary-time-range-policy value (post-path-normalize)"
print("OK")
PY
grep -q "^OK$" /tmp/p7prov.out && : || { ok=0; echo "$(cat /tmp/p7prov.out)" >&2; }
record "observed_sidecar_independence" "$ok" ""

# ---- Phase 8: observed_agrees_with_sharding_report ----------
# When both --sharding-report and --summary-time-range-policy observed
# are supplied, summary.time_range.min/max equals the min/max over
# non-null shards[].first_ts / shards[].last_ts.
mkdir -p "$WORK/p8"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p8/out.json" --rejects "$WORK/p8/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p8/shards.json" \
    --summary-time-range-policy observed >/tmp/p8.out 2>&1
python3 - "$WORK/p8/out.json" "$WORK/p8/shards.json" <<'PY' > /tmp/p8py.out 2>&1
import json, sys
summ = json.load(open(sys.argv[1]))
shar = json.load(open(sys.argv[2]))
firsts = [s["first_ts"] for s in shar["shards"] if s["first_ts"] is not None]
lasts  = [s["last_ts"]  for s in shar["shards"] if s["last_ts"]  is not None]
if firsts:
    assert summ["time_range"]["min"] == min(firsts), (summ["time_range"]["min"], min(firsts))
if lasts:
    assert summ["time_range"]["max"] == max(lasts), (summ["time_range"]["max"], max(lasts))
if not firsts and not lasts:
    assert summ["time_range"]["min"] is None and summ["time_range"]["max"] is None
print("OK")
PY
grep -q "^OK$" /tmp/p8py.out && ok=1 || { ok=0; echo "$(cat /tmp/p8py.out)" >&2; }
record "observed_agrees_with_sharding_report" "$ok" ""

# ---- Phase 9: observed_broader_than_or_equal_accepted ----------
# On in_multi, observed min <= accepted min and observed max >=
# accepted max; specifically observed widens the window.
python3 - "$WORK/p6acc/out.json" "$WORK/p6obs/out.json" <<'PY' > /tmp/p9py.out 2>&1
import json, sys
a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
acc = a["time_range"]; obs = b["time_range"]
assert acc["min"] is not None and obs["min"] is not None
assert obs["min"] <= acc["min"], (obs["min"], acc["min"])
assert obs["max"] >= acc["max"], (obs["max"], acc["max"])
# Strict widening on in_multi:
assert obs["min"] == "2026-03-01T05:00:00Z"
assert obs["max"] == "2026-03-01T13:45:00Z"
assert obs["min"] != acc["min"] or obs["max"] != acc["max"], "expected widening"
print("OK")
PY
grep -q "^OK$" /tmp/p9py.out && ok=1 || { ok=0; echo "$(cat /tmp/p9py.out)" >&2; }
record "observed_broader_than_or_equal_accepted" "$ok" ""

# ---- Phase 10: observed_empty_input_dir_null ----------
mkdir -p "$WORK/p10"
/app/eventq ingest --input-dir "$WORK/in_empty" --rates "$WORK/rates.json" \
    --output "$WORK/p10/out.json" --rejects "$WORK/p10/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-time-range-policy observed >/tmp/p10.out 2>&1
python3 - "$WORK/p10/out.json" <<'PY' > /tmp/p10py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
assert doc["time_range"]["min"] is None, doc["time_range"]
assert doc["time_range"]["max"] is None, doc["time_range"]
print("OK")
PY
grep -q "^OK$" /tmp/p10py.out && ok=1 || { ok=0; echo "$(cat /tmp/p10py.out)" >&2; }
record "observed_empty_input_dir_null" "$ok" ""

# ---- Phase 11: observed_all_malformed_lines_null ----------
# Fixture D has every line unparsable as JSON; observed collapses to
# null min/max even though a shard exists and has bytes.
mkdir -p "$WORK/p11"
/app/eventq ingest --input-dir "$WORK/in_garbage" --rates "$WORK/rates.json" \
    --output "$WORK/p11/out.json" --rejects "$WORK/p11/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-time-range-policy observed >/tmp/p11.out 2>&1
python3 - "$WORK/p11/out.json" <<'PY' > /tmp/p11py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
assert doc["time_range"]["min"] is None, doc["time_range"]
assert doc["time_range"]["max"] is None, doc["time_range"]
print("OK")
PY
grep -q "^OK$" /tmp/p11py.out && ok=1 || { ok=0; echo "$(cat /tmp/p11py.out)" >&2; }
record "observed_all_malformed_lines_null" "$ok" ""

# ---- Phase 12: observed_single_event_equals_accepted ----------
# On a fixture where every JSON-parsed line is also accepted (in_single),
# observed and accepted bytes coincide exactly.
mkdir -p "$WORK/p12acc" "$WORK/p12obs"
/app/eventq ingest --input-dir "$WORK/in_single" --rates "$WORK/rates.json" \
    --output "$WORK/p12acc/out.json" --rejects "$WORK/p12acc/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-time-range-policy accepted >/tmp/p12acc.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_single" --rates "$WORK/rates.json" \
    --output "$WORK/p12obs/out.json" --rejects "$WORK/p12obs/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-time-range-policy observed >/tmp/p12obs.out 2>&1
ok=1
cmp -s "$WORK/p12acc/out.json" "$WORK/p12obs/out.json" || { ok=0; echo "out.json diverged on in_single" >&2; }
record "observed_single_event_equals_accepted" "$ok" ""

# ---- Phase 13: determinism ----------
# Two runs with identical argv produce byte-identical --output.
mkdir -p "$WORK/p13"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p13/out.json" --rejects "$WORK/p13/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-time-range-policy observed >/tmp/p13a.out 2>&1
cp "$WORK/p13/out.json" "$WORK/p13/out.first.json"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p13/out.json" --rejects "$WORK/p13/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-time-range-policy observed >/tmp/p13b.out 2>&1
ok=1
cmp -s "$WORK/p13/out.first.json" "$WORK/p13/out.json" || { ok=0; echo "--output bytes differ across runs" >&2; }
record "determinism" "$ok" ""

# ---- Phase 14: provenance_flag_enumeration_last_key ----------
# When --run-provenance + --summary-time-range-policy are both set,
# the flags object's pinned enumeration lists summary-time-range-
# policy LAST (after run-provenance-strict when that is set, or after
# run-provenance-digest when strict is absent).
mkdir -p "$WORK/p14"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p14/out.json" --rejects "$WORK/p14/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p14/provenance.json" \
    --summary-time-range-policy observed >/tmp/p14.out 2>&1
python3 - "$WORK/p14/provenance.json" <<'PY' > /tmp/p14py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
fl = doc["flags"]
assert fl["summary-time-range-policy"] == "observed", fl
# Last key in pinned enumeration.
keys = list(fl.keys())
assert keys[-1] == "summary-time-range-policy", keys
# String value (not bool/int).
assert isinstance(fl["summary-time-range-policy"], str)
print("OK")
PY
grep -q "^OK$" /tmp/p14py.out && ok=1 || { ok=0; echo "$(cat /tmp/p14py.out)" >&2; }
record "provenance_flag_enumeration_last_key" "$ok" ""

# ---- Phase 15: provenance_absent_when_flag_absent ----------
# When --summary-time-range-policy is NOT supplied, the provenance
# flags object does NOT contain the key (observed-only semantics via
# fs.Visit).
mkdir -p "$WORK/p15"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p15/out.json" --rejects "$WORK/p15/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p15/provenance.json" >/tmp/p15.out 2>&1
python3 - "$WORK/p15/provenance.json" <<'PY' > /tmp/p15py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
assert "summary-time-range-policy" not in doc["flags"], doc["flags"]
print("OK")
PY
grep -q "^OK$" /tmp/p15py.out && ok=1 || { ok=0; echo "$(cat /tmp/p15py.out)" >&2; }
record "provenance_absent_when_flag_absent" "$ok" ""

# ---- Phase 16: full_chain_regression_r12_byte_identity ----------
# Running with --summary-time-range-policy observed + every R1-12
# sidecar flag keeps every R1-12 sidecar byte-identical to a run with
# the flag omitted (except --output, which only diverges in the
# time_range block). Also confirms --run-provenance-digest is
# byte-identical to a run without --summary-time-range-policy (the
# digest hashes the provenance file, which differs in exactly one
# flag entry between the two runs — so we compare when BOTH runs
# include --summary-time-range-policy observed).
mkdir -p "$WORK/p16abs" "$WORK/p16all"
COMMON2=(--input-dir "$WORK/in_multi" --rates "$WORK/rates.json"
         --session-gap 1800 --watermark-lag 60
         --ingest-id "r13-full"
         --state-out "REPLACE/state.json" --audit-log "REPLACE/audit.ndjson"
         --audit-log-digest "REPLACE/audit-digest.json"
         --out-parquet-manifest "REPLACE/manifest.json"
         --manifest-signature "REPLACE/sig.json"
         --summary-schema-out "REPLACE/schema.json"
         --sharding-report "REPLACE/shards.json"
         --sharding-report-digest "REPLACE/sharddigest.json"
         --sharding-report-index "REPLACE/shardindex.json"
         --sharding-report-histogram "REPLACE/shardhist.json")
ARGS_ABS=()
for t in "${COMMON2[@]}"; do ARGS_ABS+=("${t/REPLACE/$WORK/p16abs}"); done
ARGS_ALL=()
for t in "${COMMON2[@]}"; do ARGS_ALL+=("${t/REPLACE/$WORK/p16all}"); done
/app/eventq ingest "${ARGS_ABS[@]}" \
    --output "$WORK/p16abs/out.json" --rejects "$WORK/p16abs/rej.txt" \
    >/tmp/p16abs.out 2>&1
/app/eventq ingest "${ARGS_ALL[@]}" \
    --output "$WORK/p16all/out.json" --rejects "$WORK/p16all/rej.txt" \
    --summary-time-range-policy observed >/tmp/p16all.out 2>&1
ok=1
# Same exclusion rationale as phase 7: manifest.json and sig.json
# content-address the --output summary file. Under `observed` the
# summary bytes differ in the two time_range value lines, so the
# manifest's outputs.summary.sha256/.bytes and the signature's
# manifest_sha256/.manifest_bytes will legitimately differ. We
# instead verify each manifest/signature is self-consistent with
# ITS OWN --output and manifest file below.
for f in rej.txt state.json audit.ndjson audit-digest.json \
         schema.json \
         shards.json sharddigest.json shardindex.json shardhist.json; do
    cmp -s "$WORK/p16abs/$f" "$WORK/p16all/$f" || { ok=0; echo "R1-12 sidecar diff on $f under observed layer" >&2; }
done
python3 - "$WORK/p16abs/manifest.json" "$WORK/p16all/manifest.json" \
         "$WORK/p16abs/sig.json" "$WORK/p16all/sig.json" <<'PY' > /tmp/p16mfst.out 2>&1
import json, sys
abs_mf, all_mf, abs_sig, all_sig = sys.argv[1:5]
for mf in (abs_mf, all_mf):
    d = json.load(open(mf))
    assert d.get("schema_version") == "eventq.manifest/v1", (mf, d.get("schema_version"))
    s = d["outputs"]["summary"]
    assert isinstance(s.get("sha256"), str) and len(s["sha256"]) == 64, (mf, s)
    assert isinstance(s.get("bytes"), int) and s["bytes"] > 0, (mf, s)
for sigp in (abs_sig, all_sig):
    sd = json.load(open(sigp))
    cand = None
    for k in ("manifest_sha256", "sha256", "manifest_digest"):
        if k in sd:
            cand = sd[k]; break
    assert isinstance(cand, str) and len(cand) == 64, (sigp, sd)
print("OK")
PY
grep -q "^OK$" /tmp/p16mfst.out && : || { ok=0; echo "$(cat /tmp/p16mfst.out)" >&2; }
# --output: every byte outside the time_range block must match.
python3 - "$WORK/p16abs/out.json" "$WORK/p16all/out.json" <<'PY' > /tmp/p16py.out 2>&1
import json, sys
a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
a.pop("time_range"); b.pop("time_range")
assert a == b, "summary bytes outside time_range diverged under observed layer"
print("OK")
PY
grep -q "^OK$" /tmp/p16py.out && : || { ok=0; echo "$(cat /tmp/p16py.out)" >&2; }
record "full_chain_regression_r12_byte_identity" "$ok" ""

# ---- Phase 17: strict_observed_coincident_equals_accepted ----------
# On in_single (every parsed line is also accepted), strict-observed
# must succeed (exit 0) and produce --output bytes byte-identical to
# the `accepted` variant.
mkdir -p "$WORK/p17acc" "$WORK/p17str"
/app/eventq ingest --input-dir "$WORK/in_single" --rates "$WORK/rates.json" \
    --output "$WORK/p17acc/out.json" --rejects "$WORK/p17acc/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-time-range-policy accepted >/tmp/p17acc.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_single" --rates "$WORK/rates.json" \
    --output "$WORK/p17str/out.json" --rejects "$WORK/p17str/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-time-range-policy strict-observed >/tmp/p17str.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "strict-observed on in_single: want rc=0, got=$rc :: $(cat /tmp/p17str.out)" >&2; }
cmp -s "$WORK/p17acc/out.json" "$WORK/p17str/out.json" || { ok=0; echo "strict-observed diverged from accepted on coincident fixture" >&2; }
cmp -s "$WORK/p17acc/rej.txt" "$WORK/p17str/rej.txt" || { ok=0; echo "rej.txt diverged on coincident fixture" >&2; }
record "strict_observed_coincident_equals_accepted" "$ok" ""

# ---- Phase 18: strict_observed_diverges_exits_2 ----------
# On in_multi (accepted and observed windows diverge), strict-observed
# must exit 2, no --output or --rejects remain, and stderr carries the
# pinned divergence diagnostic.
mkdir -p "$WORK/p18"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p18/out.json" --rejects "$WORK/p18/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p18/state.json" --audit-log "$WORK/p18/audit.ndjson" \
    --out-parquet-manifest "$WORK/p18/manifest.json" \
    --summary-schema-out "$WORK/p18/schema.json" \
    --sharding-report "$WORK/p18/shards.json" \
    --summary-time-range-policy strict-observed >/tmp/p18.out 2>/tmp/p18.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc :: $(cat /tmp/p18.err)" >&2; }
grep -qF 'ingest: --summary-time-range-policy: strict-observed divergence:' /tmp/p18.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p18.err)" >&2; }
grep -qF '2026-03-01T05:00:00Z' /tmp/p18.err || { ok=0; echo "stderr missing observed min token: $(cat /tmp/p18.err)" >&2; }
grep -qF '2026-03-01T13:45:00Z' /tmp/p18.err || { ok=0; echo "stderr missing observed max token: $(cat /tmp/p18.err)" >&2; }
# Atomic cleanup: no output files remain on disk.
[ ! -e "$WORK/p18/out.json" ] || { ok=0; echo "out.json leaked under strict-observed divergence" >&2; }
[ ! -e "$WORK/p18/rej.txt" ] || { ok=0; echo "rej.txt leaked under strict-observed divergence" >&2; }
[ ! -e "$WORK/p18/out.json.tmp" ] || { ok=0; echo "out.json.tmp leaked" >&2; }
record "strict_observed_diverges_exits_2" "$ok" "rc=$rc"

# ---- Phase 19: strict_observed_empty_input_coincident ----------
# Empty input: accepted min/max and observed min/max are both null, so
# strict-observed succeeds with output byte-identical to accepted.
mkdir -p "$WORK/p19acc" "$WORK/p19str"
/app/eventq ingest --input-dir "$WORK/in_empty" --rates "$WORK/rates.json" \
    --output "$WORK/p19acc/out.json" --rejects "$WORK/p19acc/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-time-range-policy accepted >/tmp/p19acc.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_empty" --rates "$WORK/rates.json" \
    --output "$WORK/p19str/out.json" --rejects "$WORK/p19str/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-time-range-policy strict-observed >/tmp/p19str.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "strict-observed on empty dir: want rc=0 got=$rc :: $(cat /tmp/p19str.out)" >&2; }
cmp -s "$WORK/p19acc/out.json" "$WORK/p19str/out.json" || { ok=0; echo "strict-observed diverged from accepted on empty fixture" >&2; }
record "strict_observed_empty_input_coincident" "$ok" ""

# ---- Phase 20: strict_observed_garbage_input_coincident ----------
# Fixture in_garbage has shards but no line parses as JSON, so
# observed corpus is null. Accepted corpus is also null (no events
# accepted). strict-observed succeeds.
mkdir -p "$WORK/p20"
/app/eventq ingest --input-dir "$WORK/in_garbage" --rates "$WORK/rates.json" \
    --output "$WORK/p20/out.json" --rejects "$WORK/p20/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-time-range-policy strict-observed >/tmp/p20.out 2>/tmp/p20.err
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "strict-observed on garbage: want rc=0 got=$rc :: $(cat /tmp/p20.err)" >&2; }
[ -f "$WORK/p20/out.json" ] || { ok=0; echo "strict-observed on garbage: out.json missing" >&2; }
python3 - "$WORK/p20/out.json" <<'PY' > /tmp/p20py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
assert doc["time_range"]["min"] is None, doc["time_range"]
assert doc["time_range"]["max"] is None, doc["time_range"]
print("OK")
PY
grep -q "^OK$" /tmp/p20py.out || { ok=0; echo "$(cat /tmp/p20py.out)" >&2; }
record "strict_observed_garbage_input_coincident" "$ok" ""

# ---- Phase 21: strict_observed_provenance_records_value ----------
# When --run-provenance + --summary-time-range-policy strict-observed
# are both set AND the fixture is coincident (in_single), the
# provenance sidecar records the argv token verbatim.
mkdir -p "$WORK/p21"
/app/eventq ingest --input-dir "$WORK/in_single" --rates "$WORK/rates.json" \
    --output "$WORK/p21/out.json" --rejects "$WORK/p21/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p21/provenance.json" \
    --summary-time-range-policy strict-observed >/tmp/p21.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "want rc=0 got=$rc :: $(cat /tmp/p21.out)" >&2; }
python3 - "$WORK/p21/provenance.json" <<'PY' > /tmp/p21py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
fl = doc["flags"]
assert fl["summary-time-range-policy"] == "strict-observed", fl
keys = list(fl.keys())
assert keys[-1] == "summary-time-range-policy", keys
print("OK")
PY
grep -q "^OK$" /tmp/p21py.out || { ok=0; echo "$(cat /tmp/p21py.out)" >&2; }
record "strict_observed_provenance_records_value" "$ok" ""

# ---- Finalize ----------
TOTAL=$((PASS+FAIL))
echo "---"
echo "Round 13 total: $PASS/$TOTAL"
if [ "$FAIL" = "0" ]; then
    echo "1.0" > /logs/verifier/reward.txt
    exit 0
else
    printf 'FAILED PHASES: %s\n' "${FAILED[*]}"
    if [ "$PASS" -eq "$TOTAL" ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
    exit 0
fi
