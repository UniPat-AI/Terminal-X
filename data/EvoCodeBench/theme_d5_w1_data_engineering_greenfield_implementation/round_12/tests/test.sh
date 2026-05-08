#!/bin/bash
# Round 12 tests: EXTENSION — --run-provenance + --run-provenance-digest
# + --run-provenance-strict sidecars.
#
# Invariants:
#   - Absent all three flags => byte-identical outputs with R11 baseline
#     AND byte-identical to the 20-phase R12 baseline.
#   - Present --run-provenance => deterministic pretty-printed JSON file
#     with a fixed key order, observed-flags enumeration in pinned order,
#     pinned inputs_fingerprint (sha256 of concatenated shard sha256 hex
#     strings in basename order), and shard_count.
#   - Present --run-provenance-digest => content-addressed companion
#     sidecar; requires --run-provenance.
#   - Present --run-provenance-strict => provenance JSON gains
#     argv_sha256 (path-independent) + env_fingerprint (redacted
#     EVENTQ_* name-set); empty input dir rejected as usage error.
#   - Composes freely with R1-11 flags (session-policy, dedup-policy,
#     sharding-report-sort, ...).
#   - R1-11 outputs are byte-identical to runs with all three new flags
#     omitted. 20-phase R12 provenance bytes are byte-identical to
#     strict-absent runs with the same remaining argv.
#
# Phase count: 29.

mkdir -p /logs/verifier
WORK=/tmp/eventq_r12_test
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

# Fixture A: multi-shard mixed bucket — same layout as R11's in_multi.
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

# Fixture B: empty input dir (zero shards) — inputs_fingerprint pinned.
mkdir -p "$WORK/in_empty"

# Fixture C: single shard.
mkdir -p "$WORK/in_single"
cat > "$WORK/in_single/only.ndjson" <<'EOF'
{"v":1,"id":"s1","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u1"}
EOF

# ---- Phase 0: binary_exists ----------
if [ -x /app/eventq ]; then
    record "binary_exists" 1 ""
else
    record "binary_exists" 0 "/app/eventq missing"
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi

# ---- Phase 1: absent_flag_is_byte_identical_r11_baseline ----------
# Two runs with identical flag set (both omit --run-provenance) produce
# byte-identical R1-11 outputs and neither creates a provenance file.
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
    --ingest-id "r12-abs" >/tmp/p1a.out 2>&1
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
    --ingest-id "r12-abs" >/tmp/p1b.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
for f in out.json rej.txt state.json audit.ndjson audit-digest.json \
         manifest.json sig.json schema.json shards.json; do
    cmp -s "$WORK/p1a/$f" "$WORK/p1b/$f" || { ok=0; echo "DIFF $f" >&2; }
done
[ ! -e "$WORK/p1a/provenance.json" ] || { ok=0; echo "provenance leaked in absent run" >&2; }
[ ! -e "$WORK/p1b/provenance.json" ] || { ok=0; echo "provenance leaked in absent run" >&2; }
record "absent_flag_is_byte_identical_r11_baseline" "$ok" "rc=$rc1/$rc2"

# ---- Phase 2: present_flag_does_not_change_r11_outputs ----------
mkdir -p "$WORK/p2a" "$WORK/p2b"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p2a/out.json" --rejects "$WORK/p2a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p2a/state.json" --audit-log "$WORK/p2a/audit.ndjson" \
    --audit-log-digest "$WORK/p2a/audit-digest.json" \
    --out-parquet-manifest "$WORK/p2a/manifest.json" \
    --manifest-signature "$WORK/p2a/sig.json" \
    --summary-schema-out "$WORK/p2a/schema.json" \
    --sharding-report "$WORK/p2a/shards.json" \
    --ingest-id "r12-pres" >/tmp/p2a.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p2b/out.json" --rejects "$WORK/p2b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p2b/state.json" --audit-log "$WORK/p2b/audit.ndjson" \
    --audit-log-digest "$WORK/p2b/audit-digest.json" \
    --out-parquet-manifest "$WORK/p2b/manifest.json" \
    --manifest-signature "$WORK/p2b/sig.json" \
    --summary-schema-out "$WORK/p2b/schema.json" \
    --sharding-report "$WORK/p2b/shards.json" \
    --ingest-id "r12-pres" \
    --run-provenance "$WORK/p2b/provenance.json" >/tmp/p2b.out 2>&1
ok=1
for f in out.json rej.txt state.json audit.ndjson audit-digest.json \
         manifest.json sig.json schema.json shards.json; do
    cmp -s "$WORK/p2a/$f" "$WORK/p2b/$f" || { ok=0; echo "DIFF $f" >&2; }
done
[ -f "$WORK/p2b/provenance.json" ] || { ok=0; echo "provenance.json missing" >&2; }
[ ! -e "$WORK/p2a/provenance.json" ] || { ok=0; echo "provenance.json leaked in absent run" >&2; }
record "present_flag_does_not_change_r11_outputs" "$ok" ""

# ---- Phase 3: provenance_empty_value_usage_error ----------
mkdir -p "$WORK/p3"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p3/out.json" --rejects "$WORK/p3/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "" >/tmp/p3.out 2>/tmp/p3.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --run-provenance: value must be non-empty' /tmp/p3.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p3.err)" >&2; }
[ ! -e "$WORK/p3/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
[ ! -e "$WORK/p3/rej.txt" ] || { ok=0; echo "rej.txt leaked on error" >&2; }
record "provenance_empty_value_usage_error" "$ok" "rc=$rc"

# ---- Phase 4: provenance_parent_dir_missing_usage_error ----------
mkdir -p "$WORK/p4"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p4/out.json" --rejects "$WORK/p4/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p4/doesnotexist/provenance.json" >/tmp/p4.out 2>/tmp/p4.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest --run-provenance parent directory does not exist' /tmp/p4.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p4.err)" >&2; }
[ ! -e "$WORK/p4/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
record "provenance_parent_dir_missing_usage_error" "$ok" "rc=$rc"

# ---- Phase 5: provenance_file_shape ----------
mkdir -p "$WORK/p5"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p5/out.json" --rejects "$WORK/p5/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p5/provenance.json" >/tmp/p5.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc: $(cat /tmp/p5.out)" >&2; }
[ -f "$WORK/p5/provenance.json" ] || { ok=0; echo "provenance.json missing" >&2; }
python3 - "$WORK/p5/provenance.json" <<'PY' > /tmp/p5py.out 2>&1
import json, sys
with open(sys.argv[1]) as f:
    raw = f.read()
assert raw.endswith("\n"), "must end with newline"
doc = json.loads(raw)
assert list(doc.keys()) == ["schema_version","tool_version","flags","inputs_fingerprint","shard_count"], list(doc.keys())
assert doc["schema_version"] == "eventq.run-provenance/v1", doc
assert doc["tool_version"] == "eventq/0.5.0", doc
assert isinstance(doc["flags"], dict), doc
assert isinstance(doc["inputs_fingerprint"], str) and len(doc["inputs_fingerprint"]) == 64, doc
assert isinstance(doc["shard_count"], int) and doc["shard_count"] == 2, doc
# 2-space indent check: second line must begin with two spaces.
lines = raw.split("\n")
assert lines[0] == "{"
assert lines[1].startswith('  "schema_version"'), lines[1]
print("OK")
PY
grep -q "^OK$" /tmp/p5py.out && : || { ok=0; echo "$(cat /tmp/p5py.out)" >&2; }
record "provenance_file_shape" "$ok" ""

# ---- Phase 6: provenance_flags_object_enumerates_only_observed ----------
python3 - "$WORK/p5/provenance.json" <<'PY' > /tmp/p6py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
fl = doc["flags"]
# Keys explicitly set in Phase 5's argv:
#   input-dir, rates, output, rejects, session-gap, watermark-lag,
#   run-provenance
expected = {"input-dir","rates","output","rejects","session-gap","watermark-lag","run-provenance"}
assert set(fl.keys()) == expected, (set(fl.keys()), expected)
# Flags NOT passed MUST be absent (no defaults).
for absent in ("state-in","state-out","ingest-id","audit-log","out-parquet-manifest",
               "sharding-report","pending-ttl","max-open-sessions","state-strict",
               "dedup-policy","session-policy","rejects-format"):
    assert absent not in fl, absent
# Integers for session-gap and watermark-lag.
assert fl["session-gap"] == 1800, fl
assert fl["watermark-lag"] == 60, fl
# String-valued input-dir echoes the argv token verbatim.
assert fl["input-dir"].endswith("in_multi"), fl["input-dir"]
assert fl["run-provenance"].endswith("provenance.json"), fl["run-provenance"]
print("OK")
PY
grep -q "^OK$" /tmp/p6py.out && ok=1 || { ok=0; echo "$(cat /tmp/p6py.out)" >&2; }
record "provenance_flags_object_enumerates_only_observed" "$ok" ""

# ---- Phase 7: provenance_inputs_fingerprint_matches_concat ----------
python3 - "$WORK/p5/provenance.json" "$WORK/in_multi" <<'PY' > /tmp/p7py.out 2>&1
import json, sys, os, hashlib
doc = json.load(open(sys.argv[1]))
indir = sys.argv[2]
names = sorted(os.listdir(indir))
concat = b""
for n in names:
    with open(os.path.join(indir, n), "rb") as f:
        concat += hashlib.sha256(f.read()).hexdigest().encode("ascii")
want = hashlib.sha256(concat).hexdigest()
assert doc["inputs_fingerprint"] == want, (doc["inputs_fingerprint"], want)
assert doc["shard_count"] == len(names), (doc["shard_count"], len(names))
print("OK")
PY
grep -q "^OK$" /tmp/p7py.out && ok=1 || { ok=0; echo "$(cat /tmp/p7py.out)" >&2; }
record "provenance_inputs_fingerprint_matches_concat" "$ok" ""

# ---- Phase 8: empty_input_dir_pinned_fingerprint ----------
mkdir -p "$WORK/p8"
/app/eventq ingest --input-dir "$WORK/in_empty" --rates "$WORK/rates.json" \
    --output "$WORK/p8/out.json" --rejects "$WORK/p8/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p8/provenance.json" >/tmp/p8.out 2>&1
python3 - "$WORK/p8/provenance.json" <<'PY' > /tmp/p8py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
assert doc["shard_count"] == 0, doc
# sha256("") pinned literal.
assert doc["inputs_fingerprint"] == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", doc
print("OK")
PY
grep -q "^OK$" /tmp/p8py.out && ok=1 || { ok=0; echo "$(cat /tmp/p8py.out)" >&2; }
record "empty_input_dir_pinned_fingerprint" "$ok" ""

# ---- Phase 9: flags_enum_order_is_pinned_independent_of_argv ----------
# Pass flags in two different argv orders; provenance.flags keys must
# appear in the pinned enumeration order regardless.
mkdir -p "$WORK/p9a" "$WORK/p9b"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p9a/out.json" --rejects "$WORK/p9a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --ingest-id "pinned" \
    --out-parquet-manifest "$WORK/p9a/manifest.json" \
    --sharding-report "$WORK/p9a/shards.json" \
    --run-provenance "$WORK/p9a/provenance.json" >/tmp/p9a.out 2>&1
# Reversed flag order on argv.
/app/eventq ingest \
    --run-provenance "$WORK/p9b/provenance.json" \
    --sharding-report "$WORK/p9b/shards.json" \
    --out-parquet-manifest "$WORK/p9b/manifest.json" \
    --ingest-id "pinned" \
    --watermark-lag 60 --session-gap 1800 \
    --rejects "$WORK/p9b/rej.txt" --output "$WORK/p9b/out.json" \
    --rates "$WORK/rates.json" --input-dir "$WORK/in_multi" >/tmp/p9b.out 2>&1
python3 - "$WORK/p9a/provenance.json" "$WORK/p9b/provenance.json" <<'PY' > /tmp/p9py.out 2>&1
import json, sys
a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
# Keys must be identical set AND identical order.
assert list(a["flags"].keys()) == list(b["flags"].keys()), (list(a["flags"].keys()), list(b["flags"].keys()))
# Pinned enumeration: input-dir, rates, output, rejects, session-gap,
# watermark-lag, ingest-id, out-parquet-manifest, sharding-report,
# run-provenance.
expected = ["input-dir","rates","output","rejects","session-gap","watermark-lag",
            "ingest-id","out-parquet-manifest","sharding-report","run-provenance"]
assert list(a["flags"].keys()) == expected, list(a["flags"].keys())
print("OK")
PY
grep -q "^OK$" /tmp/p9py.out && ok=1 || { ok=0; echo "$(cat /tmp/p9py.out)" >&2; }
record "flags_enum_order_is_pinned_independent_of_argv" "$ok" ""

# ---- Phase 10: determinism ----------
# Two runs with IDENTICAL argv (same output paths) must produce
# byte-identical provenance files. We collect the first run's
# provenance into a saved copy, then overwrite it with the second run.
mkdir -p "$WORK/p10"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p10/out.json" --rejects "$WORK/p10/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p10/provenance.json" >/tmp/p10a.out 2>&1
cp "$WORK/p10/provenance.json" "$WORK/p10/provenance.first.json"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p10/out.json" --rejects "$WORK/p10/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p10/provenance.json" >/tmp/p10b.out 2>&1
ok=1
cmp -s "$WORK/p10/provenance.first.json" "$WORK/p10/provenance.json" || { ok=0; echo "provenance differs across runs with identical argv" >&2; }
record "determinism" "$ok" ""

# ---- Phase 11: digest_without_provenance_usage_error ----------
mkdir -p "$WORK/p11"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p11/out.json" --rejects "$WORK/p11/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance-digest "$WORK/p11/digest.json" >/tmp/p11.out 2>/tmp/p11.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --run-provenance-digest requires --run-provenance' /tmp/p11.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p11.err)" >&2; }
[ ! -e "$WORK/p11/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
[ ! -e "$WORK/p11/digest.json" ] || { ok=0; echo "digest.json leaked on error" >&2; }
record "digest_without_provenance_usage_error" "$ok" "rc=$rc"

# ---- Phase 12: digest_empty_value_usage_error ----------
mkdir -p "$WORK/p12"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p12/out.json" --rejects "$WORK/p12/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p12/provenance.json" \
    --run-provenance-digest "" >/tmp/p12.out 2>/tmp/p12.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --run-provenance-digest: value must be non-empty' /tmp/p12.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p12.err)" >&2; }
[ ! -e "$WORK/p12/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
[ ! -e "$WORK/p12/provenance.json" ] || { ok=0; echo "provenance.json leaked on error" >&2; }
record "digest_empty_value_usage_error" "$ok" "rc=$rc"

# ---- Phase 13: digest_parent_dir_missing_usage_error ----------
mkdir -p "$WORK/p13"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p13/out.json" --rejects "$WORK/p13/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p13/provenance.json" \
    --run-provenance-digest "$WORK/p13/nowhere/digest.json" >/tmp/p13.out 2>/tmp/p13.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest --run-provenance-digest parent directory does not exist' /tmp/p13.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p13.err)" >&2; }
[ ! -e "$WORK/p13/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
[ ! -e "$WORK/p13/provenance.json" ] || { ok=0; echo "provenance.json leaked on error" >&2; }
record "digest_parent_dir_missing_usage_error" "$ok" "rc=$rc"

# ---- Phase 14: digest_shape_and_content ----------
mkdir -p "$WORK/p14"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p14/out.json" --rejects "$WORK/p14/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p14/provenance.json" \
    --run-provenance-digest "$WORK/p14/digest.json" >/tmp/p14.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc: $(cat /tmp/p14.out)" >&2; }
[ -f "$WORK/p14/digest.json" ] || { ok=0; echo "digest.json missing" >&2; }
python3 - "$WORK/p14/provenance.json" "$WORK/p14/digest.json" <<'PY' > /tmp/p14py.out 2>&1
import json, sys, hashlib, os
pp, dp = sys.argv[1], sys.argv[2]
with open(pp, "rb") as f:
    pbytes = f.read()
with open(dp) as f:
    raw = f.read()
assert raw.endswith("\n"), "digest must end with newline"
d = json.loads(raw)
assert list(d.keys()) == ["schema_version","provenance_path","provenance_sha256","provenance_bytes","tool_version"], list(d.keys())
assert d["schema_version"] == "eventq.run-provenance-digest/v1", d
assert d["provenance_path"] == "provenance.json", d
assert d["provenance_sha256"] == hashlib.sha256(pbytes).hexdigest()
assert d["provenance_bytes"] == len(pbytes)
assert d["tool_version"] == "eventq/0.5.0", d
# 2-space indent.
lines = raw.split("\n")
assert lines[0] == "{"
assert lines[1].startswith('  "schema_version"'), lines[1]
print("OK")
PY
grep -q "^OK$" /tmp/p14py.out && : || { ok=0; echo "$(cat /tmp/p14py.out)" >&2; }
# Digest flag does NOT change provenance bytes. Use IDENTICAL argv
# between the two runs except for the digest flag value. Both runs
# share the same --run-provenance path so the argv token recorded in
# `flags["run-provenance"]` matches; strip the observed
# `flags["run-provenance-digest"]` (the only legitimate difference)
# before comparing.
mkdir -p "$WORK/p14comp"
cp "$WORK/p14/provenance.json" "$WORK/p14comp/with_digest.json"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p14/out.json" --rejects "$WORK/p14/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p14/provenance.json" >/tmp/p14c.out 2>&1
cp "$WORK/p14/provenance.json" "$WORK/p14comp/without_digest.json"
python3 - "$WORK/p14comp/with_digest.json" "$WORK/p14comp/without_digest.json" <<'PY' > /tmp/p14cmp.out 2>&1
import json, sys
a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
# The only difference should be `flags["run-provenance-digest"]` key.
a["flags"].pop("run-provenance-digest", None)
assert a == b, (a, b)
print("OK")
PY
grep -q "^OK$" /tmp/p14cmp.out && : || { ok=0; echo "provenance diverges beyond the digest-flag key: $(cat /tmp/p14cmp.out)" >&2; }
record "digest_shape_and_content" "$ok" ""

# ---- Phase 15: boolean_flag_serialization ----------
# --state-strict is a bare boolean; value in provenance.flags should be
# JSON true. --rejects-format-header likewise.
mkdir -p "$WORK/p15"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p15/out.json" --rejects "$WORK/p15/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-strict \
    --run-provenance "$WORK/p15/provenance.json" >/tmp/p15.out 2>&1
python3 - "$WORK/p15/provenance.json" <<'PY' > /tmp/p15py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
fl = doc["flags"]
assert "state-strict" in fl, fl
assert fl["state-strict"] is True, fl
# Non-passed boolean flags absent from object.
assert "rates-strict" not in fl, fl
assert "strict-late-audit" not in fl, fl
print("OK")
PY
grep -q "^OK$" /tmp/p15py.out && ok=1 || { ok=0; echo "$(cat /tmp/p15py.out)" >&2; }
record "boolean_flag_serialization" "$ok" ""

# ---- Phase 16: integer_flag_serialization ----------
mkdir -p "$WORK/p16"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p16/out.json" --rejects "$WORK/p16/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --pending-ttl 900 --max-open-sessions 128 \
    --run-provenance "$WORK/p16/provenance.json" >/tmp/p16.out 2>&1
python3 - "$WORK/p16/provenance.json" <<'PY' > /tmp/p16py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
fl = doc["flags"]
assert fl["session-gap"] == 1800, fl
assert fl["watermark-lag"] == 60, fl
assert fl["pending-ttl"] == 900, fl
assert fl["max-open-sessions"] == 128, fl
for k in ("session-gap","watermark-lag","pending-ttl","max-open-sessions"):
    assert isinstance(fl[k], int) and not isinstance(fl[k], bool), (k, fl[k], type(fl[k]))
print("OK")
PY
grep -q "^OK$" /tmp/p16py.out && ok=1 || { ok=0; echo "$(cat /tmp/p16py.out)" >&2; }
record "integer_flag_serialization" "$ok" ""

# ---- Phase 17: fingerprint_independent_of_sharding_sort ----------
# Even under --sharding-report-sort bytes, inputs_fingerprint uses basename order.
mkdir -p "$WORK/p17a" "$WORK/p17b"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p17a/out.json" --rejects "$WORK/p17a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p17a/shards.json" \
    --run-provenance "$WORK/p17a/provenance.json" >/tmp/p17a.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p17b/out.json" --rejects "$WORK/p17b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --sharding-report "$WORK/p17b/shards.json" \
    --sharding-report-sort bytes \
    --run-provenance "$WORK/p17b/provenance.json" >/tmp/p17b.out 2>&1
python3 - "$WORK/p17a/provenance.json" "$WORK/p17b/provenance.json" <<'PY' > /tmp/p17py.out 2>&1
import json, sys
a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
assert a["inputs_fingerprint"] == b["inputs_fingerprint"], (a["inputs_fingerprint"], b["inputs_fingerprint"])
assert a["shard_count"] == b["shard_count"] == 2
# a omits sharding-report-sort, b includes it.
assert "sharding-report-sort" not in a["flags"], a["flags"]
assert b["flags"]["sharding-report-sort"] == "bytes", b["flags"]
print("OK")
PY
grep -q "^OK$" /tmp/p17py.out && ok=1 || { ok=0; echo "$(cat /tmp/p17py.out)" >&2; }
record "fingerprint_independent_of_sharding_sort" "$ok" ""

# ---- Phase 18: single_shard_fingerprint ----------
mkdir -p "$WORK/p18"
/app/eventq ingest --input-dir "$WORK/in_single" --rates "$WORK/rates.json" \
    --output "$WORK/p18/out.json" --rejects "$WORK/p18/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p18/provenance.json" >/tmp/p18.out 2>&1
python3 - "$WORK/p18/provenance.json" "$WORK/in_single/only.ndjson" <<'PY' > /tmp/p18py.out 2>&1
import json, sys, hashlib
doc = json.load(open(sys.argv[1]))
with open(sys.argv[2], "rb") as f:
    h = hashlib.sha256(f.read()).hexdigest()
want = hashlib.sha256(h.encode("ascii")).hexdigest()
assert doc["shard_count"] == 1, doc
assert doc["inputs_fingerprint"] == want, (doc["inputs_fingerprint"], want)
print("OK")
PY
grep -q "^OK$" /tmp/p18py.out && ok=1 || { ok=0; echo "$(cat /tmp/p18py.out)" >&2; }
record "single_shard_fingerprint" "$ok" ""

# ---- Phase 19: full_chain_regression_and_r11_byte_identity ----------
# Running with BOTH new flags + every R1-11 sidecar flag must keep
# R1-11 outputs byte-identical to a run with both new flags omitted.
mkdir -p "$WORK/p19all" "$WORK/p19base"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p19all/out.json" --rejects "$WORK/p19all/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p19all/state.json" --audit-log "$WORK/p19all/audit.ndjson" \
    --audit-log-digest "$WORK/p19all/audit-digest.json" \
    --out-parquet-manifest "$WORK/p19all/manifest.json" \
    --manifest-signature "$WORK/p19all/sig.json" \
    --summary-schema-out "$WORK/p19all/schema.json" \
    --sharding-report "$WORK/p19all/shards.json" \
    --sharding-report-digest "$WORK/p19all/sharddigest.json" \
    --sharding-report-index "$WORK/p19all/shardindex.json" \
    --sharding-report-histogram "$WORK/p19all/shardhist.json" \
    --ingest-id "r12-full" \
    --run-provenance "$WORK/p19all/provenance.json" \
    --run-provenance-digest "$WORK/p19all/provdigest.json" >/tmp/p19all.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p19base/out.json" --rejects "$WORK/p19base/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p19base/state.json" --audit-log "$WORK/p19base/audit.ndjson" \
    --audit-log-digest "$WORK/p19base/audit-digest.json" \
    --out-parquet-manifest "$WORK/p19base/manifest.json" \
    --manifest-signature "$WORK/p19base/sig.json" \
    --summary-schema-out "$WORK/p19base/schema.json" \
    --sharding-report "$WORK/p19base/shards.json" \
    --sharding-report-digest "$WORK/p19base/sharddigest.json" \
    --sharding-report-index "$WORK/p19base/shardindex.json" \
    --sharding-report-histogram "$WORK/p19base/shardhist.json" \
    --ingest-id "r12-full" >/tmp/p19base.out 2>&1
ok=1
for f in out.json rej.txt state.json audit.ndjson audit-digest.json \
         manifest.json sig.json schema.json shards.json sharddigest.json \
         shardindex.json shardhist.json; do
    cmp -s "$WORK/p19all/$f" "$WORK/p19base/$f" || { ok=0; echo "R1-11 output diff on $f (all vs base)" >&2; }
done
[ -f "$WORK/p19all/provenance.json" ] || { ok=0; echo "provenance.json missing in all-flags run" >&2; }
[ -f "$WORK/p19all/provdigest.json" ] || { ok=0; echo "provdigest.json missing in all-flags run" >&2; }
[ ! -e "$WORK/p19base/provenance.json" ] || { ok=0; echo "provenance.json leaked in base run" >&2; }
[ ! -e "$WORK/p19base/provdigest.json" ] || { ok=0; echo "provdigest.json leaked in base run" >&2; }
record "full_chain_regression_and_r11_byte_identity" "$ok" ""

# ---- Phase 20: strict_without_provenance_usage_error ----------
mkdir -p "$WORK/p20"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p20/out.json" --rejects "$WORK/p20/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance-strict >/tmp/p20.out 2>/tmp/p20.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --run-provenance-strict requires --run-provenance' /tmp/p20.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p20.err)" >&2; }
[ ! -e "$WORK/p20/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
[ ! -e "$WORK/p20/rej.txt" ] || { ok=0; echo "rej.txt leaked on error" >&2; }
record "strict_without_provenance_usage_error" "$ok" "rc=$rc"

# ---- Phase 21: strict_present_shape_has_argv_and_env ----------
mkdir -p "$WORK/p21"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p21/out.json" --rejects "$WORK/p21/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p21/provenance.json" \
    --run-provenance-strict >/tmp/p21.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc: $(cat /tmp/p21.out)" >&2; }
python3 - "$WORK/p21/provenance.json" <<'PY' > /tmp/p21py.out 2>&1
import json, sys
with open(sys.argv[1]) as f:
    raw = f.read()
assert raw.endswith("\n"), "must end with newline"
doc = json.loads(raw)
# Strict-mode key order: 7 keys including argv_sha256 + env_fingerprint.
expected = ["schema_version","tool_version","flags","inputs_fingerprint",
            "shard_count","argv_sha256","env_fingerprint"]
assert list(doc.keys()) == expected, list(doc.keys())
assert isinstance(doc["argv_sha256"], str) and len(doc["argv_sha256"]) == 64, doc["argv_sha256"]
assert isinstance(doc["env_fingerprint"], str) and len(doc["env_fingerprint"]) == 64, doc["env_fingerprint"]
# run-provenance-strict MUST appear inside the flags object, value true.
assert doc["flags"]["run-provenance-strict"] is True, doc["flags"]
# Pinned enumeration order places run-provenance-strict LAST among the
# observed boolean flags (after run-provenance, run-provenance-digest).
keys = list(doc["flags"].keys())
assert keys[-1] == "run-provenance-strict", keys
# 2-space indent preserved on new lines.
lines = raw.split("\n")
assert lines[0] == "{"
assert any(l.startswith('  "argv_sha256"') for l in lines), lines
assert any(l.startswith('  "env_fingerprint"') for l in lines), lines
print("OK")
PY
grep -q "^OK$" /tmp/p21py.out && : || { ok=0; echo "$(cat /tmp/p21py.out)" >&2; }
record "strict_present_shape_has_argv_and_env" "$ok" ""

# ---- Phase 22: strict_rejects_empty_input_dir ----------
mkdir -p "$WORK/p22"
/app/eventq ingest --input-dir "$WORK/in_empty" --rates "$WORK/rates.json" \
    --output "$WORK/p22/out.json" --rejects "$WORK/p22/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p22/provenance.json" \
    --run-provenance-strict >/tmp/p22.out 2>/tmp/p22.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest --run-provenance-strict: input-dir has no conforming shards' /tmp/p22.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p22.err)" >&2; }
[ ! -e "$WORK/p22/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
[ ! -e "$WORK/p22/provenance.json" ] || { ok=0; echo "provenance.json leaked on error" >&2; }
# Without --run-provenance-strict the same empty dir is still accepted
# (unchanged 20-phase baseline behaviour).
mkdir -p "$WORK/p22b"
/app/eventq ingest --input-dir "$WORK/in_empty" --rates "$WORK/rates.json" \
    --output "$WORK/p22b/out.json" --rejects "$WORK/p22b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p22b/provenance.json" >/tmp/p22b.out 2>&1
rc2=$?
[ "$rc2" = "0" ] || { ok=0; echo "non-strict empty rc=$rc2" >&2; }
[ -f "$WORK/p22b/provenance.json" ] || { ok=0; echo "non-strict provenance.json missing on empty dir" >&2; }
record "strict_rejects_empty_input_dir" "$ok" "rc=$rc"

# ---- Phase 23: strict_argv_sha256_independent_of_path_values ----------
# Two runs with identical non-path argv tokens but different path-
# valued flags MUST produce identical argv_sha256. We reuse in_multi
# (and a copy to different path) with the same session-gap etc.
mkdir -p "$WORK/p23a" "$WORK/p23b"
cp -r "$WORK/in_multi" "$WORK/in_multi_alt"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p23a/out.json" --rejects "$WORK/p23a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p23a/provenance.json" \
    --run-provenance-strict >/tmp/p23a.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi_alt" --rates "$WORK/rates.json" \
    --output "$WORK/p23b/out.json" --rejects "$WORK/p23b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p23b/provenance.json" \
    --run-provenance-strict >/tmp/p23b.out 2>&1
python3 - "$WORK/p23a/provenance.json" "$WORK/p23b/provenance.json" <<'PY' > /tmp/p23py.out 2>&1
import json, sys
a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
# argv_sha256 must match despite --input-dir / --output / --rejects /
# --run-provenance differing.
assert a["argv_sha256"] == b["argv_sha256"], (a["argv_sha256"], b["argv_sha256"])
# Sanity: path-valued flag values in flags[] DO differ.
assert a["flags"]["input-dir"] != b["flags"]["input-dir"], (a["flags"], b["flags"])
print("OK")
PY
grep -q "^OK$" /tmp/p23py.out && ok=1 || { ok=0; echo "$(cat /tmp/p23py.out)" >&2; }
record "strict_argv_sha256_independent_of_path_values" "$ok" ""

# ---- Phase 24: strict_argv_sha256_depends_on_non_path_values ----------
# Change a non-path argv token (session-gap) and argv_sha256 MUST
# change.
mkdir -p "$WORK/p24a" "$WORK/p24b"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p24a/out.json" --rejects "$WORK/p24a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p24a/provenance.json" \
    --run-provenance-strict >/tmp/p24a.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p24b/out.json" --rejects "$WORK/p24b/rej.txt" \
    --session-gap 3600 --watermark-lag 60 \
    --run-provenance "$WORK/p24b/provenance.json" \
    --run-provenance-strict >/tmp/p24b.out 2>&1
python3 - "$WORK/p24a/provenance.json" "$WORK/p24b/provenance.json" <<'PY' > /tmp/p24py.out 2>&1
import json, sys
a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
assert a["argv_sha256"] != b["argv_sha256"], (a["argv_sha256"], b["argv_sha256"])
# Sanity: env_fingerprint is unchanged across these two runs.
assert a["env_fingerprint"] == b["env_fingerprint"], (a["env_fingerprint"], b["env_fingerprint"])
print("OK")
PY
grep -q "^OK$" /tmp/p24py.out && ok=1 || { ok=0; echo "$(cat /tmp/p24py.out)" >&2; }
record "strict_argv_sha256_depends_on_non_path_values" "$ok" ""

# ---- Phase 25: strict_env_fingerprint_pinned_on_empty_eventq_env ----------
# Run inside a clean environment with no EVENTQ_* variables => sha256
# of empty.
mkdir -p "$WORK/p25"
env -i PATH=/usr/local/go/bin:/usr/local/bin:/usr/bin:/bin \
    /app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p25/out.json" --rejects "$WORK/p25/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p25/provenance.json" \
    --run-provenance-strict >/tmp/p25.out 2>&1
python3 - "$WORK/p25/provenance.json" <<'PY' > /tmp/p25py.out 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
# sha256("") pinned literal.
assert doc["env_fingerprint"] == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", doc["env_fingerprint"]
print("OK")
PY
grep -q "^OK$" /tmp/p25py.out && ok=1 || { ok=0; echo "$(cat /tmp/p25py.out)" >&2; }
record "strict_env_fingerprint_pinned_on_empty_eventq_env" "$ok" ""

# ---- Phase 26: strict_env_fingerprint_includes_sorted_eventq_names ----------
# Set two EVENTQ_* vars and verify env_fingerprint matches
# sha256("EVENTQ_BAR\nEVENTQ_FOO\n") irrespective of export order.
mkdir -p "$WORK/p26a" "$WORK/p26b"
env -i PATH=/usr/local/go/bin:/usr/local/bin:/usr/bin:/bin \
    EVENTQ_FOO=aaa EVENTQ_BAR=bbb \
    /app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p26a/out.json" --rejects "$WORK/p26a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p26a/provenance.json" \
    --run-provenance-strict >/tmp/p26a.out 2>&1
env -i PATH=/usr/local/go/bin:/usr/local/bin:/usr/bin:/bin \
    EVENTQ_BAR=bbb EVENTQ_FOO=aaa \
    /app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p26b/out.json" --rejects "$WORK/p26b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p26b/provenance.json" \
    --run-provenance-strict >/tmp/p26b.out 2>&1
python3 - "$WORK/p26a/provenance.json" "$WORK/p26b/provenance.json" <<'PY' > /tmp/p26py.out 2>&1
import json, sys, hashlib
a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
want = hashlib.sha256(b"EVENTQ_BAR\nEVENTQ_FOO\n").hexdigest()
assert a["env_fingerprint"] == want, (a["env_fingerprint"], want)
assert b["env_fingerprint"] == want, (b["env_fingerprint"], want)
assert a["env_fingerprint"] == b["env_fingerprint"]
print("OK")
PY
grep -q "^OK$" /tmp/p26py.out && ok=1 || { ok=0; echo "$(cat /tmp/p26py.out)" >&2; }
record "strict_env_fingerprint_includes_sorted_eventq_names" "$ok" ""

# ---- Phase 27: strict_env_fingerprint_redacts_values ----------
# Two runs with identical EVENTQ_* name-sets but different VALUES MUST
# produce identical env_fingerprint (values redacted).
mkdir -p "$WORK/p27a" "$WORK/p27b"
env -i PATH=/usr/local/go/bin:/usr/local/bin:/usr/bin:/bin \
    EVENTQ_API_KEY=secret_xxx EVENTQ_REGION=us-east-1 \
    /app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p27a/out.json" --rejects "$WORK/p27a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p27a/provenance.json" \
    --run-provenance-strict >/tmp/p27a.out 2>&1
env -i PATH=/usr/local/go/bin:/usr/local/bin:/usr/bin:/bin \
    EVENTQ_API_KEY=different_secret_yyy EVENTQ_REGION=eu-west-2 \
    /app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p27b/out.json" --rejects "$WORK/p27b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --run-provenance "$WORK/p27b/provenance.json" \
    --run-provenance-strict >/tmp/p27b.out 2>&1
python3 - "$WORK/p27a/provenance.json" "$WORK/p27b/provenance.json" <<'PY' > /tmp/p27py.out 2>&1
import json, sys
a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
assert a["env_fingerprint"] == b["env_fingerprint"], (a["env_fingerprint"], b["env_fingerprint"])
print("OK")
PY
grep -q "^OK$" /tmp/p27py.out && ok=1 || { ok=0; echo "$(cat /tmp/p27py.out)" >&2; }
record "strict_env_fingerprint_redacts_values" "$ok" ""

# ---- Phase 28: default_off_20phase_byte_identity_regression ----------
# The 20-phase R12 baseline must remain byte-identical under the new
# flag layer: two runs with IDENTICAL non-strict argv (so all path
# values in the `flags` object are identical), one WITHOUT the strict
# flag at all and one with --run-provenance-strict=false, MUST
# produce provenance files that differ ONLY by the extra
# `flags["run-provenance-strict"]: false` key.
mkdir -p "$WORK/p28"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p28/out.json" --rejects "$WORK/p28/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --ingest-id "r12-reg" \
    --run-provenance "$WORK/p28/provenance.json" >/tmp/p28abs.out 2>&1
cp "$WORK/p28/provenance.json" "$WORK/p28/prov_abs.json"
cp "$WORK/p28/out.json" "$WORK/p28/out_abs.json"
cp "$WORK/p28/rej.txt" "$WORK/p28/rej_abs.txt"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p28/out.json" --rejects "$WORK/p28/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --ingest-id "r12-reg" \
    --run-provenance "$WORK/p28/provenance.json" \
    --run-provenance-strict=false >/tmp/p28false.out 2>&1
cp "$WORK/p28/provenance.json" "$WORK/p28/prov_false.json"
python3 - "$WORK/p28/prov_abs.json" "$WORK/p28/prov_false.json" <<'PY' > /tmp/p28py.out 2>&1
import json, sys
a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
# Top-level key list for BOTH cases is the 5-key default (no
# argv_sha256, no env_fingerprint) — strict is not enabled.
expected = ["schema_version","tool_version","flags","inputs_fingerprint","shard_count"]
assert list(a.keys()) == expected, list(a.keys())
assert list(b.keys()) == expected, list(b.keys())
# `flags["run-provenance-strict"]` appears in `b` (observed via
# fs.Visit with value false) but NOT in `a`.
assert "run-provenance-strict" not in a["flags"], a["flags"]
assert b["flags"]["run-provenance-strict"] is False, b["flags"]
# Strip the one legitimate difference; everything else must match.
bflags = dict(b["flags"])
bflags.pop("run-provenance-strict")
assert a["flags"] == bflags, (a["flags"], bflags)
# Same inputs_fingerprint and shard_count.
assert a["inputs_fingerprint"] == b["inputs_fingerprint"], (a["inputs_fingerprint"], b["inputs_fingerprint"])
assert a["shard_count"] == b["shard_count"]
print("OK")
PY
grep -q "^OK$" /tmp/p28py.out && ok=1 || { ok=0; echo "$(cat /tmp/p28py.out)" >&2; }
# Also assert that R1-11 outputs (out.json, rej.txt) are byte-identical
# across these two runs.
cmp -s "$WORK/p28/out_abs.json" "$WORK/p28/out.json" || { ok=0; echo "R1-11 diff on out.json under strict=false layer" >&2; }
cmp -s "$WORK/p28/rej_abs.txt" "$WORK/p28/rej.txt" || { ok=0; echo "R1-11 diff on rej.txt under strict=false layer" >&2; }
record "default_off_20phase_byte_identity_regression" "$ok" ""

# ---- Finalize ----------
TOTAL=$((PASS+FAIL))
echo "---"
echo "Round 12 total: $PASS/$TOTAL"
if [ "$FAIL" = "0" ]; then
    echo "1.0" > /logs/verifier/reward.txt
    exit 0
else
    printf 'FAILED PHASES: %s\n' "${FAILED[*]}"
    if [ "$PASS" -eq "$TOTAL" ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
    exit 0
fi
