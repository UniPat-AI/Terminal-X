#!/bin/bash
# Round 8 tests: pure extension — --summary-schema-out <path> writes a
# DERIVED sidecar describing the shape of the current-run --output, with
# top-level keys schema_version, summary_schema, ingest_id, run_index,
# field_summary, strict_mode. summary_schema is derived from the emitted
# --output (key order preserved, types inferred, array element_type / object
# fields included). Each descriptor carries a `constraints` object with
# fixture-deterministic facts (non_negative for integers, rfc3339-utc-z
# format for ISO strings, field_count for objects, length + homogeneous for
# arrays), with one level of recursion into object.subfields and
# array.element_subfields. field_summary counts scalar/object/array top-level
# descriptors. --summary-schema-digest writes a 5-key companion sidecar, and
# the later Round 8 extensions --summary-schema-strict / --summary-schema-index
# are exercised below. Default-off; when all new flags are absent, every
# existing Round 1-7 output byte is preserved.

mkdir -p /logs/verifier
WORK=/tmp/eventq_r8_test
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

mkdir -p "$WORK/in_basic"
cat > "$WORK/in_basic/a.ndjson" <<'EOF'
{"v":1,"id":"e1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
{"v":1,"id":"e2","ts":"2026-03-01T10:30:00Z","type":"login","user_id":"u1"}
{"v":1,"id":"e3","ts":"2026-03-01T11:00:00Z","type":"purchase","user_id":"u2","amount":25.00,"currency":"USD"}
EOF

# A fixture where every line is invalid → survivors empty → by_hour is [].
mkdir -p "$WORK/in_empty"
cat > "$WORK/in_empty/z.ndjson" <<'EOF'
{"v":9,"id":"x1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":1.00,"currency":"USD"}
EOF

# ---------- Phase 0: binary_exists ----------
if [ -x /app/eventq ]; then
    record "binary_exists" 1 ""
else
    record "binary_exists" 0 "/app/eventq missing"
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi

# ---------- Phase 1: sidecar_created_when_flag_supplied ----------
mkdir -p "$WORK/p1"
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p1/out.json" --rejects "$WORK/p1/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p1/schema.json" >/tmp/p1.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
[ -f "$WORK/p1/schema.json" ] || { ok=0; echo "schema.json missing" >&2; }
[ ! -e "$WORK/p1/schema.json.tmp" ] || { ok=0; echo ".tmp leaked" >&2; }
record "sidecar_created_when_flag_supplied" "$ok" "rc=$rc"

# ---------- Phase 2: sidecar_top_level_keys_and_order ----------
ok=1
python3 - "$WORK/p1/schema.json" <<'PY' > /tmp/p2py.out 2>&1
import json, collections, sys
d = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
keys = list(d.keys())
assert keys == ["schema_version", "summary_schema", "ingest_id", "run_index", "field_summary", "strict_mode"], keys
assert d["strict_mode"] is False, d["strict_mode"]
print("OK")
PY
grep -q "^OK$" /tmp/p2py.out || ok=0
record "sidecar_top_level_keys_and_order" "$ok" "$(cat /tmp/p2py.out)"

# ---------- Phase 3: schema_version_literal ----------
ok=1
python3 - "$WORK/p1/schema.json" <<'PY' > /tmp/p3py.out 2>&1
import json, sys
d = json.load(open(sys.argv[1]))
assert d["schema_version"] == "eventq.summary-schema/v1", d["schema_version"]
print("OK")
PY
grep -q "^OK$" /tmp/p3py.out || ok=0
record "schema_version_literal" "$ok" "$(cat /tmp/p3py.out)"

# ---------- Phase 4: summary_schema_keys_match_emission_order ----------
ok=1
python3 - "$WORK/p1/out.json" "$WORK/p1/schema.json" <<'PY' > /tmp/p4py.out 2>&1
import json, collections, sys
out = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
schema = json.load(open(sys.argv[2]), object_pairs_hook=collections.OrderedDict)
emitted_keys = list(out.keys())
schema_keys  = list(schema["summary_schema"].keys())
assert emitted_keys == schema_keys, ("emit=%r schema=%r" % (emitted_keys, schema_keys))
assert emitted_keys != sorted(emitted_keys), "emission order coincidentally = sorted order; fixture is inadequate"
print("OK")
PY
grep -q "^OK$" /tmp/p4py.out || ok=0
record "summary_schema_keys_match_emission_order" "$ok" "$(cat /tmp/p4py.out)"

# ---------- Phase 5: summary_schema_types_correct_for_fixture ----------
ok=1
python3 - "$WORK/p1/schema.json" <<'PY' > /tmp/p5py.out 2>&1
import json, sys
s = json.load(open(sys.argv[1]))
ss = s["summary_schema"]
assert ss["total_events"]["type"] == "integer", ss["total_events"]
assert ss["unique_users"]["type"] == "integer", ss["unique_users"]
assert ss["by_type"]["type"]      == "object",  ss["by_type"]
assert ss["by_hour"]["type"]      == "array",   ss["by_hour"]
assert ss["sessions"]["type"]     == "object",  ss["sessions"]
assert ss["time_range"]["type"]   == "object",  ss["time_range"]
assert ss["anomalies"]["type"]    == "object",  ss["anomalies"]
print("OK")
PY
grep -q "^OK$" /tmp/p5py.out || ok=0
record "summary_schema_types_correct_for_fixture" "$ok" "$(cat /tmp/p5py.out)"

# ---------- Phase 6: by_hour_element_type_object_when_nonempty ----------
ok=1
python3 - "$WORK/p1/schema.json" <<'PY' > /tmp/p6py.out 2>&1
import json, collections, sys
s = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
by_hour = s["summary_schema"]["by_hour"]
# Key order: type, element_type, constraints.
assert list(by_hour.keys()) == ["type", "element_type", "constraints"], list(by_hour.keys())
assert by_hour["type"] == "array", by_hour
assert by_hour["element_type"] == "object", by_hour
print("OK")
PY
grep -q "^OK$" /tmp/p6py.out || ok=0
record "by_hour_element_type_object_when_nonempty" "$ok" "$(cat /tmp/p6py.out)"

# ---------- Phase 7: by_hour_element_type_null_when_empty ----------
mkdir -p "$WORK/p7"
/app/eventq ingest --input-dir "$WORK/in_empty" --rates "$WORK/rates.json" \
    --output "$WORK/p7/out.json" --rejects "$WORK/p7/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p7/schema.json" >/tmp/p7.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p7/out.json" "$WORK/p7/schema.json" <<'PY' > /tmp/p7py.out 2>&1
import json, collections, sys
out = json.load(open(sys.argv[1]))
assert out["by_hour"] == [], out["by_hour"]
s = json.load(open(sys.argv[2]), object_pairs_hook=collections.OrderedDict)
by_hour = s["summary_schema"]["by_hour"]
assert list(by_hour.keys()) == ["type", "element_type", "constraints"], list(by_hour.keys())
assert by_hour["type"] == "array"
assert by_hour["element_type"] is None, by_hour["element_type"]
print("OK")
PY
grep -q "^OK$" /tmp/p7py.out || ok=0
record "by_hour_element_type_null_when_empty" "$ok" "rc=$rc $(cat /tmp/p7py.out)"

# ---------- Phase 8: by_type_fields_ascii_sorted ----------
ok=1
python3 - "$WORK/p1/schema.json" <<'PY' > /tmp/p8py.out 2>&1
import json, collections, sys
s = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
bt = s["summary_schema"]["by_type"]
assert list(bt.keys()) == ["type", "fields", "constraints"], list(bt.keys())
assert bt["fields"] == ["chargeback", "login", "purchase", "refund", "signup"], bt["fields"]
print("OK")
PY
grep -q "^OK$" /tmp/p8py.out || ok=0
record "by_type_fields_ascii_sorted" "$ok" "$(cat /tmp/p8py.out)"

# ---------- Phase 9: sessions_fields_ascii_sorted ----------
ok=1
python3 - "$WORK/p1/schema.json" <<'PY' > /tmp/p9py.out 2>&1
import json, sys
s = json.load(open(sys.argv[1]))
f = s["summary_schema"]["sessions"]["fields"]
assert f == ["by_user", "total"], f
print("OK")
PY
grep -q "^OK$" /tmp/p9py.out || ok=0
record "sessions_fields_ascii_sorted" "$ok" "$(cat /tmp/p9py.out)"

# ---------- Phase 10: time_range_fields_ascii_sorted ----------
ok=1
python3 - "$WORK/p1/schema.json" <<'PY' > /tmp/p10py.out 2>&1
import json, sys
s = json.load(open(sys.argv[1]))
f = s["summary_schema"]["time_range"]["fields"]
assert f == ["max", "min"], f
print("OK")
PY
grep -q "^OK$" /tmp/p10py.out || ok=0
record "time_range_fields_ascii_sorted" "$ok" "$(cat /tmp/p10py.out)"

# ---------- Phase 11: anomalies_fields_ascii_sorted ----------
ok=1
python3 - "$WORK/p1/schema.json" <<'PY' > /tmp/p11py.out 2>&1
import json, sys
s = json.load(open(sys.argv[1]))
f = s["summary_schema"]["anomalies"]["fields"]
assert f == ["duplicate", "invalid", "late", "unresolved_chargeback"], f
print("OK")
PY
grep -q "^OK$" /tmp/p11py.out || ok=0
record "anomalies_fields_ascii_sorted" "$ok" "$(cat /tmp/p11py.out)"

# ---------- Phase 12: ingest_id_is_null_when_flag_absent ----------
ok=1
python3 - "$WORK/p1/schema.json" <<'PY' > /tmp/p12py.out 2>&1
import json, sys
s = json.load(open(sys.argv[1]))
assert s["ingest_id"] is None, s["ingest_id"]
print("OK")
PY
grep -q "^OK$" /tmp/p12py.out || ok=0
record "ingest_id_is_null_when_flag_absent" "$ok" "$(cat /tmp/p12py.out)"

# ---------- Phase 13: ingest_id_copies_flag_string ----------
mkdir -p "$WORK/p13"
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p13/out.json" --rejects "$WORK/p13/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --ingest-id run.r8.derived-schema_1 \
    --summary-schema-out "$WORK/p13/schema.json" >/tmp/p13.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p13/schema.json" <<'PY' > /tmp/p13py.out 2>&1
import json, sys
s = json.load(open(sys.argv[1]))
assert s["ingest_id"] == "run.r8.derived-schema_1", s["ingest_id"]
print("OK")
PY
grep -q "^OK$" /tmp/p13py.out || ok=0
record "ingest_id_copies_flag_string" "$ok" "rc=$rc $(cat /tmp/p13py.out)"

# ---------- Phase 14: run_index_defaults_to_1 ----------
ok=1
python3 - "$WORK/p1/schema.json" <<'PY' > /tmp/p14py.out 2>&1
import json, sys
s = json.load(open(sys.argv[1]))
assert s["run_index"] == 1, s["run_index"]
print("OK")
PY
grep -q "^OK$" /tmp/p14py.out || ok=0
record "run_index_defaults_to_1" "$ok" "$(cat /tmp/p14py.out)"

# ---------- Phase 15: run_index_increments_from_state_in ----------
mkdir -p "$WORK/p15a" "$WORK/p15b"
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p15a/out.json" --rejects "$WORK/p15a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p15a/state.json" \
    --summary-schema-out "$WORK/p15a/schema.json" >/tmp/p15a.out 2>&1
rca=$?
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p15b/out.json" --rejects "$WORK/p15b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-in "$WORK/p15a/state.json" \
    --state-out "$WORK/p15b/state.json" \
    --summary-schema-out "$WORK/p15b/schema.json" >/tmp/p15b.out 2>&1
rcb=$?
ok=1
[ "$rca" = "0" ] || ok=0
[ "$rcb" = "0" ] || ok=0
python3 - "$WORK/p15a/schema.json" "$WORK/p15b/schema.json" <<'PY' > /tmp/p15py.out 2>&1
import json, sys
a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
assert a["run_index"] == 1, a["run_index"]
assert b["run_index"] == 2, b["run_index"]
print("OK")
PY
grep -q "^OK$" /tmp/p15py.out || ok=0
record "run_index_increments_from_state_in" "$ok" "rca=$rca rcb=$rcb $(cat /tmp/p15py.out)"

# ---------- Phase 16: sidecar_has_trailing_newline ----------
ok=1
last_byte=$(tail -c 1 "$WORK/p1/schema.json" | od -An -c | tr -d ' ')
[ "$last_byte" = "\\n" ] || { ok=0; echo "last byte is [$last_byte]" >&2; }
record "sidecar_has_trailing_newline" "$ok" "last=$last_byte"

# ---------- Phase 17: flag_absent_no_sidecar_created ----------
mkdir -p "$WORK/p17"
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p17/out.json" --rejects "$WORK/p17/rej.txt" \
    --session-gap 1800 --watermark-lag 60 >/tmp/p17.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
[ ! -f "$WORK/p17/schema.json" ] || { ok=0; echo "schema.json unexpectedly created" >&2; }
if compgen -G "$WORK/p17/*schema*" > /dev/null; then
    ok=0
    echo "unexpected schema-looking file created" >&2
fi
record "flag_absent_no_sidecar_created" "$ok" "rc=$rc"

# ---------- Phase 18: flag_presence_does_not_change_output_bytes ----------
mkdir -p "$WORK/p18s" "$WORK/p18d"
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p18s/out.json" --rejects "$WORK/p18s/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p18s/au.ndjson" \
    --audit-log-digest "$WORK/p18s/dig.json" \
    --state-out "$WORK/p18s/state.json" \
    --summary-schema-out "$WORK/p18s/schema.json" >/tmp/p18s.out 2>&1
rc1=$?
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p18d/out.json" --rejects "$WORK/p18d/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p18d/au.ndjson" \
    --audit-log-digest "$WORK/p18d/dig.json" \
    --state-out "$WORK/p18d/state.json" >/tmp/p18d.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
for f in out.json rej.txt au.ndjson dig.json state.json; do
    cmp -s "$WORK/p18s/$f" "$WORK/p18d/$f" || { ok=0; echo "DIFF $f" >&2; }
done
[ -f "$WORK/p18s/schema.json" ] || { ok=0; echo "schema.json missing on -s side" >&2; }
[ ! -f "$WORK/p18d/schema.json" ] || { ok=0; echo "schema.json unexpectedly present on -d side" >&2; }
record "flag_presence_does_not_change_output_bytes" "$ok" "rc1=$rc1 rc2=$rc2"

# ---------- Phase 19: sidecar_deterministic_across_repeats ----------
mkdir -p "$WORK/p19a" "$WORK/p19b"
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p19a/out.json" --rejects "$WORK/p19a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p19a/schema.json" >/tmp/p19a.out 2>&1
rc1=$?
sleep 1
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p19b/out.json" --rejects "$WORK/p19b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p19b/schema.json" >/tmp/p19b.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
cmp -s "$WORK/p19a/schema.json" "$WORK/p19b/schema.json" || ok=0
record "sidecar_deterministic_across_repeats" "$ok" "rc1=$rc1 rc2=$rc2"

# ---------- Phase 20: empty_value_usage_error ----------
mkdir -p "$WORK/p20"
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p20/out.json" --rejects "$WORK/p20/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "" >/tmp/p20.out 2>/tmp/p20.err
rc=$?
ok=1
[ "$rc" = "2" ] || ok=0
expected='ingest: --summary-schema-out: value must be non-empty'
grep -Fq "$expected" /tmp/p20.err || ok=0
[ ! -e "$WORK/p20/out.json" ] || ok=0
[ ! -e "$WORK/p20/rej.txt" ]  || ok=0
record "empty_value_usage_error" "$ok" "rc=$rc err=$(cat /tmp/p20.err)"

# ---------- Phase 21: missing_parent_directory_usage_error ----------
mkdir -p "$WORK/p21"
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p21/out.json" --rejects "$WORK/p21/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p21/no_such_dir/schema.json" \
    >/tmp/p21.out 2>/tmp/p21.err
rc=$?
ok=1
[ "$rc" = "2" ] || ok=0
expected='ingest --summary-schema-out parent directory does not exist'
grep -Fq "$expected" /tmp/p21.err || ok=0
[ ! -e "$WORK/p21/out.json" ] || ok=0
[ ! -e "$WORK/p21/rej.txt" ]  || ok=0
record "missing_parent_directory_usage_error" "$ok" "rc=$rc err=$(cat /tmp/p21.err)"

# ---------- Phase 22: sidecar_coexists_with_full_flag_set ----------
mkdir -p "$WORK/p22"
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p22/out.json" --rejects "$WORK/p22/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p22/au.ndjson" \
    --audit-log-digest "$WORK/p22/dig.json" \
    --state-out "$WORK/p22/state.json" \
    --ingest-id run.r8.compose \
    --out-parquet-manifest "$WORK/p22/manifest.json" \
    --manifest-signature "$WORK/p22/sig.json" \
    --dedup-policy lex-largest-ts \
    --summary-schema-out "$WORK/p22/schema.json" >/tmp/p22.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
for f in out.json rej.txt au.ndjson dig.json state.json manifest.json sig.json schema.json; do
    [ -f "$WORK/p22/$f" ] || { ok=0; echo "missing $f" >&2; }
done
python3 - "$WORK/p22/schema.json" <<'PY' > /tmp/p22py.out 2>&1
import json, sys
s = json.load(open(sys.argv[1]))
assert s["ingest_id"] == "run.r8.compose", s["ingest_id"]
assert s["run_index"] == 1, s["run_index"]
assert s["schema_version"] == "eventq.summary-schema/v1"
print("OK")
PY
grep -q "^OK$" /tmp/p22py.out || ok=0
record "sidecar_coexists_with_full_flag_set" "$ok" "rc=$rc $(cat /tmp/p22py.out)"

# ---------- Phase 23: manifest_outputs_block_unchanged ----------
ok=1
python3 - "$WORK/p22/manifest.json" <<'PY' > /tmp/p23py.out 2>&1
import json, collections, sys
m = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
outs = m["outputs"]
keys = list(outs.keys())
expected = ["summary", "rejects", "state", "audit_log", "audit_digest"]
assert keys == expected, ("manifest.outputs keys changed:", keys)
assert "summary_schema" not in outs
assert "summary-schema" not in outs
print("OK")
PY
grep -q "^OK$" /tmp/p23py.out || ok=0
record "manifest_outputs_block_unchanged" "$ok" "$(cat /tmp/p23py.out)"

# ---------- Phase 24: audit_log_bytes_unchanged_by_flag ----------
ok=1
mkdir -p "$WORK/p24s" "$WORK/p24d"
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p24s/out.json" --rejects "$WORK/p24s/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p24s/au.ndjson" \
    --summary-schema-out "$WORK/p24s/schema.json" >/tmp/p24s.out 2>&1
rc1=$?
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p24d/out.json" --rejects "$WORK/p24d/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p24d/au.ndjson" >/tmp/p24d.out 2>&1
rc2=$?
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
cmp -s "$WORK/p24s/au.ndjson" "$WORK/p24d/au.ndjson" || { ok=0; echo "audit differs" >&2; }
cmp -s "$WORK/p24s/out.json"  "$WORK/p24d/out.json"  || { ok=0; echo "summary differs" >&2; }
record "audit_log_bytes_unchanged_by_flag" "$ok" "rc1=$rc1 rc2=$rc2"

# ---------- Phase 25: sidecar_differs_when_ingest_id_differs ----------
ok=1
sha_p1=$(sha256sum "$WORK/p1/schema.json" | awk '{print $1}')
sha_p13=$(sha256sum "$WORK/p13/schema.json" | awk '{print $1}')
if [ "$sha_p1" = "$sha_p13" ]; then
    ok=0
    echo "sidecar bytes identical despite different --ingest-id (sha=$sha_p1)" >&2
fi
record "sidecar_differs_when_ingest_id_differs" "$ok" "p1=$sha_p1 p13=$sha_p13"

# ---------- Phase 26: sidecar_differs_when_run_index_differs ----------
ok=1
sha_p15a=$(sha256sum "$WORK/p15a/schema.json" | awk '{print $1}')
sha_p15b=$(sha256sum "$WORK/p15b/schema.json" | awk '{print $1}')
if [ "$sha_p15a" = "$sha_p15b" ]; then
    ok=0
    echo "sidecar bytes identical despite run_index flip (sha=$sha_p15a)" >&2
fi
record "sidecar_differs_when_run_index_differs" "$ok" "a=$sha_p15a b=$sha_p15b"

# ---------- Phase 27: ingest_id_emitted_as_string_not_object ----------
ok=1
python3 - "$WORK/p13/schema.json" "$WORK/p1/schema.json" <<'PY' > /tmp/p27py.out 2>&1
import json, sys
a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
assert isinstance(a["ingest_id"], str) and a["ingest_id"] == "run.r8.derived-schema_1", a["ingest_id"]
assert b["ingest_id"] is None, b["ingest_id"]
print("OK")
PY
grep -q "^OK$" /tmp/p27py.out || ok=0
record "ingest_id_emitted_as_string_not_object" "$ok" "$(cat /tmp/p27py.out)"

# ---------- Phase 28: constraints_non_negative_on_top_level_integers ----------
# Top-level integer descriptors (total_events, unique_users) must carry
# constraints.non_negative = true (counts are always ≥ 0 for this fixture).
ok=1
python3 - "$WORK/p1/schema.json" <<'PY' > /tmp/p28py.out 2>&1
import json, collections, sys
s = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
te = s["summary_schema"]["total_events"]
uu = s["summary_schema"]["unique_users"]
assert list(te.keys()) == ["type", "constraints"], list(te.keys())
assert list(uu.keys()) == ["type", "constraints"], list(uu.keys())
assert te["constraints"] == {"non_negative": True}, te["constraints"]
assert uu["constraints"] == {"non_negative": True}, uu["constraints"]
print("OK")
PY
grep -q "^OK$" /tmp/p28py.out || ok=0
record "constraints_non_negative_on_top_level_integers" "$ok" "$(cat /tmp/p28py.out)"

# ---------- Phase 29: constraints_rfc3339_utc_z_format_on_time_range ----------
# time_range.min and time_range.max are RFC3339-UTC-Z strings. The
# constraints.subfields map must carry format="rfc3339-utc-z" for both.
ok=1
python3 - "$WORK/p1/schema.json" <<'PY' > /tmp/p29py.out 2>&1
import json, collections, sys
s = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
tr = s["summary_schema"]["time_range"]
c = tr["constraints"]
assert c["field_count"] == 2, c
sf = c["subfields"]
assert list(sf.keys()) == ["max", "min"], list(sf.keys())
for k in ("min", "max"):
    d = sf[k]
    assert d["type"] == "string", (k, d)
    assert d["constraints"] == {"format": "rfc3339-utc-z"}, (k, d["constraints"])
print("OK")
PY
grep -q "^OK$" /tmp/p29py.out || ok=0
record "constraints_rfc3339_utc_z_format_on_time_range" "$ok" "$(cat /tmp/p29py.out)"

# ---------- Phase 30: constraints_field_count_on_objects ----------
# by_type has 5 sub-keys; sessions has 2; time_range has 2; anomalies has 4.
ok=1
python3 - "$WORK/p1/schema.json" <<'PY' > /tmp/p30py.out 2>&1
import json, sys
s = json.load(open(sys.argv[1]))
ss = s["summary_schema"]
assert ss["by_type"]["constraints"]["field_count"] == 5, ss["by_type"]["constraints"]
assert ss["sessions"]["constraints"]["field_count"] == 2, ss["sessions"]["constraints"]
assert ss["time_range"]["constraints"]["field_count"] == 2, ss["time_range"]["constraints"]
assert ss["anomalies"]["constraints"]["field_count"] == 4, ss["anomalies"]["constraints"]
print("OK")
PY
grep -q "^OK$" /tmp/p30py.out || ok=0
record "constraints_field_count_on_objects" "$ok" "$(cat /tmp/p30py.out)"

# ---------- Phase 31: constraints_homogeneous_array_nonempty_and_empty ----------
# p1 fixture: by_hour has 2 object-element entries → homogeneous: true, length: 2.
# p7 fixture: survivors empty → by_hour = [] → homogeneous: true, length: 0.
ok=1
python3 - "$WORK/p1/schema.json" "$WORK/p7/schema.json" <<'PY' > /tmp/p31py.out 2>&1
import json, sys
a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
ac = a["summary_schema"]["by_hour"]["constraints"]
bc = b["summary_schema"]["by_hour"]["constraints"]
assert ac["homogeneous"] is True, ac
assert ac["length"] == 2, ac
assert bc["homogeneous"] is True, bc
assert bc["length"] == 0, bc
print("OK")
PY
grep -q "^OK$" /tmp/p31py.out || ok=0
record "constraints_homogeneous_array_nonempty_and_empty" "$ok" "$(cat /tmp/p31py.out)"

# ---------- Phase 32: constraints_element_subfields_on_by_hour ----------
# by_hour[0] is {hour, count, total_usd}. element_subfields must carry:
#   hour      → string with format=rfc3339-utc-z
#   count     → integer with non_negative=true
#   total_usd → number with {} constraints
ok=1
python3 - "$WORK/p1/schema.json" <<'PY' > /tmp/p32py.out 2>&1
import json, collections, sys
s = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
c = s["summary_schema"]["by_hour"]["constraints"]
esf = c["element_subfields"]
assert list(esf.keys()) == ["count", "hour", "total_usd"], list(esf.keys())
assert esf["hour"]["type"] == "string"
assert esf["hour"]["constraints"] == {"format": "rfc3339-utc-z"}, esf["hour"]
assert esf["count"]["type"] == "integer"
assert esf["count"]["constraints"] == {"non_negative": True}, esf["count"]
assert esf["total_usd"]["type"] == "number"
assert esf["total_usd"]["constraints"] == {}, esf["total_usd"]
print("OK")
PY
grep -q "^OK$" /tmp/p32py.out || ok=0
record "constraints_element_subfields_on_by_hour" "$ok" "$(cat /tmp/p32py.out)"

# ---------- Phase 33: field_summary_counts_match_fixture ----------
# total_events, unique_users → 2 scalar_fields
# by_type, sessions, time_range, anomalies → 4 object_fields
# by_hour → 1 array_field
ok=1
python3 - "$WORK/p1/schema.json" <<'PY' > /tmp/p33py.out 2>&1
import json, collections, sys
s = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
fs = s["field_summary"]
assert list(fs.keys()) == ["array_fields", "object_fields", "scalar_fields"], list(fs.keys())
assert fs["array_fields"] == 1, fs
assert fs["object_fields"] == 4, fs
assert fs["scalar_fields"] == 2, fs
print("OK")
PY
grep -q "^OK$" /tmp/p33py.out || ok=0
record "field_summary_counts_match_fixture" "$ok" "$(cat /tmp/p33py.out)"

# ---------- Phase 34: digest_sidecar_written_and_valid ----------
# With both flags supplied, the digest sidecar is written AFTER the schema
# sidecar is renamed into place; its schema_sha256 must equal sha256sum
# of the on-disk schema file.
mkdir -p "$WORK/p34"
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p34/out.json" --rejects "$WORK/p34/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p34/schema.json" \
    --summary-schema-digest "$WORK/p34/digest.json" >/tmp/p34.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
[ -f "$WORK/p34/schema.json" ] || { ok=0; echo "schema missing" >&2; }
[ -f "$WORK/p34/digest.json" ] || { ok=0; echo "digest missing" >&2; }
python3 - "$WORK/p34/schema.json" "$WORK/p34/digest.json" <<'PY' > /tmp/p34py.out 2>&1
import json, hashlib, os, collections, sys
schema_path = sys.argv[1]
digest_path = sys.argv[2]
raw = open(schema_path, "rb").read()
expected_sha = hashlib.sha256(raw).hexdigest()
expected_bytes = len(raw)
d = json.load(open(digest_path), object_pairs_hook=collections.OrderedDict)
keys = list(d.keys())
assert keys == ["schema_path", "schema_sha256", "schema_bytes", "field_count", "tool_version"], keys
assert d["schema_path"] == os.path.basename(schema_path), d["schema_path"]
assert d["schema_sha256"] == expected_sha, (d["schema_sha256"], expected_sha)
assert d["schema_bytes"] == expected_bytes, (d["schema_bytes"], expected_bytes)
assert d["field_count"] == 7, d["field_count"]
assert d["tool_version"] == "eventq/0.5.0", d["tool_version"]
print("OK")
PY
grep -q "^OK$" /tmp/p34py.out || ok=0
record "digest_sidecar_written_and_valid" "$ok" "rc=$rc $(cat /tmp/p34py.out)"

# ---------- Phase 35: digest_requires_summary_schema_out ----------
# --summary-schema-digest without --summary-schema-out → exit 2 with exact
# stderr; no output files created.
mkdir -p "$WORK/p35"
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p35/out.json" --rejects "$WORK/p35/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-digest "$WORK/p35/digest.json" >/tmp/p35.out 2>/tmp/p35.err
rc=$?
ok=1
[ "$rc" = "2" ] || ok=0
expected='ingest: --summary-schema-digest requires --summary-schema-out'
grep -Fq "$expected" /tmp/p35.err || ok=0
[ ! -e "$WORK/p35/out.json" ] || ok=0
[ ! -e "$WORK/p35/rej.txt" ]  || ok=0
[ ! -e "$WORK/p35/digest.json" ] || ok=0
record "digest_requires_summary_schema_out" "$ok" "rc=$rc err=$(cat /tmp/p35.err)"

# ---------- Phase 36: digest_missing_parent_dir_usage_error ----------
mkdir -p "$WORK/p36"
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p36/out.json" --rejects "$WORK/p36/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p36/schema.json" \
    --summary-schema-digest "$WORK/p36/no_such_dir/digest.json" \
    >/tmp/p36.out 2>/tmp/p36.err
rc=$?
ok=1
[ "$rc" = "2" ] || ok=0
expected='ingest --summary-schema-digest parent directory does not exist'
grep -Fq "$expected" /tmp/p36.err || ok=0
[ ! -e "$WORK/p36/out.json" ] || ok=0
[ ! -e "$WORK/p36/rej.txt" ]  || ok=0
[ ! -e "$WORK/p36/schema.json" ] || ok=0
record "digest_missing_parent_dir_usage_error" "$ok" "rc=$rc err=$(cat /tmp/p36.err)"

# ---------- Phase 37: inner_descriptor_key_order_object_array_scalar ----------
# Within each summary_schema value, key order MUST be exactly:
#   array:  type, element_type, constraints
#   object: type, fields, constraints
#   scalar: type, constraints
# This would fail if the implementation used map iteration.
ok=1
python3 - "$WORK/p1/schema.json" <<'PY' > /tmp/p37py.out 2>&1
import json, collections, sys
s = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
ss = s["summary_schema"]
# scalars
for k in ("total_events", "unique_users"):
    assert list(ss[k].keys()) == ["type", "constraints"], (k, list(ss[k].keys()))
# objects
for k in ("by_type", "sessions", "time_range", "anomalies"):
    assert list(ss[k].keys()) == ["type", "fields", "constraints"], (k, list(ss[k].keys()))
# arrays
assert list(ss["by_hour"].keys()) == ["type", "element_type", "constraints"], list(ss["by_hour"].keys())
# Nested object.subfields descriptors should also carry deterministic key order.
tr_sub = ss["time_range"]["constraints"]["subfields"]
for k in tr_sub:
    assert list(tr_sub[k].keys()) == ["type", "constraints"], (k, list(tr_sub[k].keys()))
print("OK")
PY
grep -q "^OK$" /tmp/p37py.out || ok=0
record "inner_descriptor_key_order_object_array_scalar" "$ok" "$(cat /tmp/p37py.out)"

# ---------- Phase 38: strict_mode_default_false_always_emitted ----------
# Top-level key order must be schema_version, summary_schema, ingest_id,
# run_index, field_summary, strict_mode; strict_mode=false by default.
ok=1
python3 - "$WORK/p1/schema.json" <<'PY' > /tmp/p38py.out 2>&1
import json, collections, sys
s = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
keys = list(s.keys())
assert keys == ["schema_version", "summary_schema", "ingest_id", "run_index", "field_summary", "strict_mode"], keys
assert s["strict_mode"] is False, s["strict_mode"]
print("OK")
PY
grep -q "^OK$" /tmp/p38py.out || ok=0
record "strict_mode_default_false_always_emitted" "$ok" "$(cat /tmp/p38py.out)"

# ---------- Phase 39: strict_flag_emits_strict_mode_true ----------
mkdir -p "$WORK/p39"
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p39/out.json" --rejects "$WORK/p39/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p39/schema.json" \
    --summary-schema-strict >/tmp/p39.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p39/schema.json" <<'PY' > /tmp/p39py.out 2>&1
import json, collections, sys
s = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
keys = list(s.keys())
assert keys == ["schema_version", "summary_schema", "ingest_id", "run_index", "field_summary", "strict_mode"], keys
assert s["strict_mode"] is True, s["strict_mode"]
print("OK")
PY
grep -q "^OK$" /tmp/p39py.out || ok=0
record "strict_flag_emits_strict_mode_true" "$ok" "rc=$rc $(cat /tmp/p39py.out)"

# ---------- Phase 40: strict_empty_array_element_type_unknown ----------
# Under --summary-schema-strict with an empty by_hour, element_type becomes
# {"type":"unknown"} (object) not null, and homogeneous is false.
mkdir -p "$WORK/p40"
/app/eventq ingest --input-dir "$WORK/in_empty" --rates "$WORK/rates.json" \
    --output "$WORK/p40/out.json" --rejects "$WORK/p40/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p40/schema.json" \
    --summary-schema-strict >/tmp/p40.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p40/out.json" "$WORK/p40/schema.json" <<'PY' > /tmp/p40py.out 2>&1
import json, collections, sys
out = json.load(open(sys.argv[1]))
assert out["by_hour"] == [], out["by_hour"]
s = json.load(open(sys.argv[2]), object_pairs_hook=collections.OrderedDict)
bh = s["summary_schema"]["by_hour"]
assert list(bh.keys()) == ["type", "element_type", "constraints"], list(bh.keys())
et = bh["element_type"]
assert isinstance(et, dict) and et == {"type": "unknown"}, et
c = bh["constraints"]
assert c["homogeneous"] is False, c
assert c["length"] == 0, c
print("OK")
PY
grep -q "^OK$" /tmp/p40py.out || ok=0
record "strict_empty_array_element_type_unknown" "$ok" "rc=$rc $(cat /tmp/p40py.out)"

# ---------- Phase 41: strict_zero_observed_on_zero_integer ----------
# Under --summary-schema-strict, top-level integer scalars whose observed
# value is exactly 0 gain constraints.zero_observed: true in addition to
# non_negative: true. in_empty rejects all events → total_events == 0,
# unique_users == 0.
ok=1
python3 - "$WORK/p40/out.json" "$WORK/p40/schema.json" <<'PY' > /tmp/p41py.out 2>&1
import json, collections, sys
out = json.load(open(sys.argv[1]))
assert out["total_events"] == 0, out["total_events"]
assert out["unique_users"] == 0, out["unique_users"]
s = json.load(open(sys.argv[2]), object_pairs_hook=collections.OrderedDict)
te = s["summary_schema"]["total_events"]["constraints"]
uu = s["summary_schema"]["unique_users"]["constraints"]
assert list(te.keys()) == ["non_negative", "zero_observed"], list(te.keys())
assert te["non_negative"] is True and te["zero_observed"] is True, te
assert uu["non_negative"] is True and uu["zero_observed"] is True, uu
print("OK")
PY
grep -q "^OK$" /tmp/p41py.out || ok=0
record "strict_zero_observed_on_zero_integer" "$ok" "$(cat /tmp/p41py.out)"

# ---------- Phase 42: strict_flag_without_schema_out_usage_error ----------
mkdir -p "$WORK/p42"
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p42/out.json" --rejects "$WORK/p42/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-strict >/tmp/p42.out 2>/tmp/p42.err
rc=$?
ok=1
[ "$rc" = "2" ] || ok=0
expected='ingest: --summary-schema-strict requires --summary-schema-out'
grep -Fq "$expected" /tmp/p42.err || ok=0
[ ! -e "$WORK/p42/out.json" ] || ok=0
[ ! -e "$WORK/p42/rej.txt" ]  || ok=0
record "strict_flag_without_schema_out_usage_error" "$ok" "rc=$rc err=$(cat /tmp/p42.err)"

# ---------- Phase 43: index_sidecar_basic_content ----------
# --summary-schema-index requires both --summary-schema-out and
# --summary-schema-digest. Emits a 2-space-indent JSON file with keys in
# order: entries, entry_count, generated_from, tool_version.
mkdir -p "$WORK/p43"
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p43/out.json" --rejects "$WORK/p43/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p43/schema.json" \
    --summary-schema-digest "$WORK/p43/digest.json" \
    --summary-schema-index "$WORK/p43/index.json" >/tmp/p43.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
[ -f "$WORK/p43/index.json" ] || { ok=0; echo "index missing" >&2; }
python3 - "$WORK/p43/index.json" <<'PY' > /tmp/p43py.out 2>&1
import json, collections, sys
d = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
keys = list(d.keys())
assert keys == ["entries", "entry_count", "generated_from", "tool_version"], keys
assert d["tool_version"] == "eventq/0.5.0", d["tool_version"]
assert d["generated_from"] == "schema.json", d["generated_from"]
assert d["entry_count"] == len(d["entries"]), (d["entry_count"], len(d["entries"]))
print("OK")
PY
grep -q "^OK$" /tmp/p43py.out || ok=0
record "index_sidecar_basic_content" "$ok" "rc=$rc $(cat /tmp/p43py.out)"

# ---------- Phase 44: index_array_elementsubfields_ascii_sorted_paths ----------
# by_hour is an array of objects with keys {count, hour, total_usd}. Index
# entries must include (in this exact order): $.by_hour, $.by_hour[*].count,
# $.by_hour[*].hour, $.by_hour[*].total_usd. No other array contributes
# sub-entries (sessions is an object, not an array at top-level).
ok=1
python3 - "$WORK/p43/index.json" <<'PY' > /tmp/p44py.out 2>&1
import json, collections, sys
d = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
ents = d["entries"]
paths = [e["path"] for e in ents]
# All top-level keys must be present first in emission order.
expected_tops = ["$.total_events", "$.unique_users", "$.by_type", "$.by_hour",
                 "$.sessions", "$.time_range", "$.anomalies"]
for p in expected_tops:
    assert p in paths, (p, paths)
# by_hour sub-entries must appear right after $.by_hour in ASCII order.
i = paths.index("$.by_hour")
sub = paths[i+1:i+4]
assert sub == ["$.by_hour[*].count", "$.by_hour[*].hour", "$.by_hour[*].total_usd"], sub
# Each sub-entry's name must match its subfield name (ASCII-sorted).
for e, nm in zip(ents[i+1:i+4], ["count", "hour", "total_usd"]):
    assert e["name"] == nm, (e, nm)
# Types of sub-entries.
name_to_type = {e["name"]: e["type"] for e in ents[i+1:i+4]}
assert name_to_type["count"] == "integer", name_to_type
assert name_to_type["hour"] == "string", name_to_type
assert name_to_type["total_usd"] == "number", name_to_type
print("OK")
PY
grep -q "^OK$" /tmp/p44py.out || ok=0
record "index_array_elementsubfields_ascii_sorted_paths" "$ok" "$(cat /tmp/p44py.out)"

# ---------- Phase 45: index_without_prereqs_usage_error ----------
# --summary-schema-index without --summary-schema-out AND
# --summary-schema-digest → exit 2 with exact stderr.
mkdir -p "$WORK/p45a" "$WORK/p45b"
# 45a: no --summary-schema-out and no --summary-schema-digest
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p45a/out.json" --rejects "$WORK/p45a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-index "$WORK/p45a/index.json" >/tmp/p45a.out 2>/tmp/p45a.err
rca=$?
# 45b: has --summary-schema-out but NOT --summary-schema-digest
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p45b/out.json" --rejects "$WORK/p45b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p45b/schema.json" \
    --summary-schema-index "$WORK/p45b/index.json" >/tmp/p45b.out 2>/tmp/p45b.err
rcb=$?
ok=1
expected='ingest: --summary-schema-index requires --summary-schema-out and --summary-schema-digest'
[ "$rca" = "2" ] || ok=0
grep -Fq "$expected" /tmp/p45a.err || ok=0
[ "$rcb" = "2" ] || ok=0
grep -Fq "$expected" /tmp/p45b.err || ok=0
[ ! -e "$WORK/p45a/out.json" ] || ok=0
[ ! -e "$WORK/p45a/index.json" ] || ok=0
[ ! -e "$WORK/p45b/out.json" ] || ok=0
[ ! -e "$WORK/p45b/schema.json" ] || ok=0
[ ! -e "$WORK/p45b/index.json" ] || ok=0
record "index_without_prereqs_usage_error" "$ok" "rca=$rca rcb=$rcb errA=$(cat /tmp/p45a.err)"

# ---------- Phase 46: index_missing_parent_dir_usage_error ----------
mkdir -p "$WORK/p46"
/app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
    --output "$WORK/p46/out.json" --rejects "$WORK/p46/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p46/schema.json" \
    --summary-schema-digest "$WORK/p46/digest.json" \
    --summary-schema-index "$WORK/p46/no_such_dir/index.json" \
    >/tmp/p46.out 2>/tmp/p46.err
rc=$?
ok=1
[ "$rc" = "2" ] || ok=0
expected='ingest --summary-schema-index parent directory does not exist'
grep -Fq "$expected" /tmp/p46.err || ok=0
[ ! -e "$WORK/p46/out.json" ] || ok=0
[ ! -e "$WORK/p46/schema.json" ] || ok=0
[ ! -e "$WORK/p46/digest.json" ] || ok=0
record "index_missing_parent_dir_usage_error" "$ok" "rc=$rc err=$(cat /tmp/p46.err)"

# ---------- Phase 47: three_sidecars_coexist_deterministically ----------
# Two runs with the same inputs + all three sidecars must produce
# byte-identical schema.json, digest.json, and index.json.
mkdir -p "$WORK/p47a" "$WORK/p47b"
for D in p47a p47b; do
    /app/eventq ingest --input-dir "$WORK/in_basic" --rates "$WORK/rates.json" \
        --output "$WORK/$D/out.json" --rejects "$WORK/$D/rej.txt" \
        --session-gap 1800 --watermark-lag 60 \
        --summary-schema-out "$WORK/$D/schema.json" \
        --summary-schema-digest "$WORK/$D/digest.json" \
        --summary-schema-index "$WORK/$D/index.json" >/tmp/${D}.out 2>&1
done
ok=1
for f in out.json rej.txt schema.json digest.json index.json; do
    cmp -s "$WORK/p47a/$f" "$WORK/p47b/$f" || { ok=0; echo "DIFF $f" >&2; }
done
# Also verify digest's sha matches schema on-disk.
sha=$(sha256sum "$WORK/p47a/schema.json" | awk '{print $1}')
python3 - "$WORK/p47a/digest.json" "$sha" <<'PY' > /tmp/p47py.out 2>&1
import json, sys
d = json.load(open(sys.argv[1]))
assert d["schema_sha256"] == sys.argv[2], (d["schema_sha256"], sys.argv[2])
print("OK")
PY
grep -q "^OK$" /tmp/p47py.out || ok=0
record "three_sidecars_coexist_deterministically" "$ok" "$(cat /tmp/p47py.out)"

# ---------- Finalize ----------
TOTAL=$((PASS+FAIL))
echo "---"
echo "Round 8 total: $PASS/$TOTAL"
if [ "$FAIL" = "0" ]; then
    echo "1.0" > /logs/verifier/reward.txt
    exit 0
else
    printf 'FAILED PHASES: %s\n' "${FAILED[*]}"
    if [ "$PASS" -eq "$TOTAL" ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
    exit 0
fi
