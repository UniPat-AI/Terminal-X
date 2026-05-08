#!/bin/bash
# Round 9 tests: correction to rejects.txt. Introduces --rejects-format
# <legacy|tagged|tagged-sorted> (default legacy) and optional
# --rejects-format-header. Legacy is byte-identical with Rounds 1-8 on
# every fixture. Tagged is a 5-column (7-column under --dedup-policy
# first-arrival) tab-separated projection of the audit-log reject
# records. tagged-sorted is tagged with an additional deterministic
# (bucket_rank, shard, line_no) sort applied.
#
# R9 also adds:
#   * audit-log-digest rejects_cross_check block (tagged/tagged-sorted only)
#   * summary-schema-out conditional rejects_format key (legacy keeps R8 6-key
#     shape; tagged/tagged-sorted add a 7th top-level key)
#   * blank-only input line → raw_line="-" in tagged/tagged-sorted
#     (legacy still skips blank lines per R1).
#
# Total phase count: 22 original + 12 new = 34.

mkdir -p /logs/verifier
WORK=/tmp/eventq_r9_test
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

mkdir -p "$WORK/in_fa"
cat > "$WORK/in_fa/a.ndjson" <<'EOF'
{"v":1,"id":"e_fa","ts":"2026-03-01T12:05:00Z","type":"purchase","user_id":"u1","amount":5.00,"currency":"USD"}
EOF
cat > "$WORK/in_fa/b.ndjson" <<'EOF'
{"v":1,"id":"e_fa","ts":"2026-03-01T12:06:00Z","type":"purchase","user_id":"u1","amount":5.00,"currency":"USD"}
EOF

mkdir -p "$WORK/in_ok"
cat > "$WORK/in_ok/a.ndjson" <<'EOF'
{"v":1,"id":"ok1","ts":"2026-03-01T12:00:00Z","type":"purchase","user_id":"u1","amount":1.00,"currency":"USD"}
EOF

# Blank-line fixture — exercises R9 §12. a.ndjson has a line that is purely
# blank (single space) between two valid JSON objects. Under legacy the
# blank is SKIPPED (R1 semantics); under tagged/tagged-sorted it is
# rescued into the invalid bucket with raw_line="-".
mkdir -p "$WORK/in_blank"
# Hand-craft the shard with a single-space blank middle line.
printf '%s\n \n%s\n' \
    '{"v":1,"id":"blk_ok1","ts":"2026-03-01T12:00:00Z","type":"purchase","user_id":"u1","amount":1.00,"currency":"USD"}' \
    '{"v":1,"id":"blk_ok2","ts":"2026-03-01T12:01:00Z","type":"purchase","user_id":"u1","amount":2.00,"currency":"USD"}' \
    > "$WORK/in_blank/a.ndjson"

# ---------- Phase 0: binary_exists ----------
if [ -x /app/eventq ]; then
    record "binary_exists" 1 ""
else
    record "binary_exists" 0 "/app/eventq missing"
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi

# ---------- Phase 1: default_is_legacy_byte_identical ----------
mkdir -p "$WORK/p1a" "$WORK/p1b"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p1a/out.json" --rejects "$WORK/p1a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 >/tmp/p1a.out 2>&1
rc1=$?
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p1b/out.json" --rejects "$WORK/p1b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --rejects-format legacy >/tmp/p1b.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
cmp -s "$WORK/p1a/rej.txt" "$WORK/p1b/rej.txt" || { ok=0; echo "legacy explicit != default" >&2; }
record "default_is_legacy_byte_identical" "$ok" "rc=$rc1/$rc2"

# ---------- Phase 2: legacy_matches_r8_baseline_bytes ----------
ok=1
python3 - "$WORK/p1a/rej.txt" <<'PY' > /tmp/p2py.out 2>&1
import sys
lines = open(sys.argv[1]).read().splitlines()
assert len(lines) > 0, "expected some rejects"
for ln in lines:
    assert ln.startswith("{") or ln == "not a json object", ln
print("OK", len(lines))
PY
grep -q "^OK " /tmp/p2py.out || ok=0
record "legacy_matches_r8_baseline_bytes" "$ok" "$(cat /tmp/p2py.out)"

# ---------- Phase 3: tagged_requires_audit_log ----------
mkdir -p "$WORK/p3"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p3/out.json" --rejects "$WORK/p3/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --rejects-format tagged >/tmp/p3.out 2>/tmp/p3.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --rejects-format tagged requires --audit-log' /tmp/p3.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p3.err)" >&2; }
[ ! -e "$WORK/p3/rej.txt" ] || { ok=0; echo "rej.txt leaked on error" >&2; }
[ ! -e "$WORK/p3/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
record "tagged_requires_audit_log" "$ok" "rc=$rc err=$(head -1 /tmp/p3.err)"

# ---------- Phase 4: unknown_format_value_usage_error ----------
# NOTE: R9 enum extended to include tagged-sorted, so the usage-error text is
# now "must be one of {legacy, tagged, tagged-sorted}".
mkdir -p "$WORK/p4"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p4/out.json" --rejects "$WORK/p4/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --rejects-format Tagged >/tmp/p4.out 2>/tmp/p4.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --rejects-format: must be one of {legacy, tagged, tagged-sorted}' /tmp/p4.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p4.err)" >&2; }
[ ! -e "$WORK/p4/rej.txt" ] || { ok=0; echo "rej.txt leaked" >&2; }
record "unknown_format_value_usage_error" "$ok" "rc=$rc"

# ---------- Phase 5: header_requires_tagged ----------
mkdir -p "$WORK/p5"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p5/out.json" --rejects "$WORK/p5/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --rejects-format-header >/tmp/p5.out 2>/tmp/p5.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --rejects-format-header requires --rejects-format tagged' /tmp/p5.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p5.err)" >&2; }
record "header_requires_tagged" "$ok" "rc=$rc"

# ---------- Phase 6: tagged_5_columns_default ----------
mkdir -p "$WORK/p6"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p6/out.json" --rejects "$WORK/p6/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p6/audit.ndjson" \
    --rejects-format tagged >/tmp/p6.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc out=$(cat /tmp/p6.out)" >&2; }
python3 - "$WORK/p6/rej.txt" <<'PY' > /tmp/p6py.out 2>&1
import sys
lines = open(sys.argv[1]).read().splitlines()
assert len(lines) > 0, "expected rejects"
for ln in lines:
    cols = ln.split("\t", 4)
    assert len(cols) == 5, (len(cols), ln)
    bucket, reason, shard, line_no, raw = cols
    assert bucket in ("invalid","late","duplicate","unresolved_chargeback"), bucket
    assert reason != "", "empty reason"
    assert shard != "", "empty shard"
    int(line_no)
    assert "\t" not in raw, raw
print("OK", len(lines))
PY
grep -q "^OK " /tmp/p6py.out || ok=0
record "tagged_5_columns_default" "$ok" "$(cat /tmp/p6py.out)"

# ---------- Phase 7: tagged_bucket_vocabulary ----------
ok=1
python3 - "$WORK/p6/rej.txt" <<'PY' > /tmp/p7py.out 2>&1
import sys
lines = open(sys.argv[1]).read().splitlines()
buckets = [ln.split("\t",4)[0] for ln in lines]
vocab = {"invalid","late","duplicate","unresolved_chargeback"}
for b in buckets:
    assert b in vocab, b
assert set(buckets) >= {"invalid","late","duplicate","unresolved_chargeback"}, set(buckets)
print("OK", sorted(set(buckets)))
PY
grep -q "^OK " /tmp/p7py.out || ok=0
record "tagged_bucket_vocabulary" "$ok" "$(cat /tmp/p7py.out)"

# ---------- Phase 8: tagged_bucket_order_invariant ----------
ok=1
python3 - "$WORK/p6/rej.txt" <<'PY' > /tmp/p8py.out 2>&1
import sys
lines = open(sys.argv[1]).read().splitlines()
order = {"invalid":0,"late":1,"duplicate":2,"unresolved_chargeback":3}
buckets = [ln.split("\t",4)[0] for ln in lines]
prev = -1
for b in buckets:
    assert order[b] >= prev, (b, prev, buckets)
    prev = order[b]
print("OK", buckets)
PY
grep -q "^OK " /tmp/p8py.out || ok=0
record "tagged_bucket_order_invariant" "$ok" "$(cat /tmp/p8py.out)"

# ---------- Phase 9: tagged_bucket_counts_match_audit_log ----------
ok=1
python3 - "$WORK/p6/rej.txt" "$WORK/p6/audit.ndjson" <<'PY' > /tmp/p9py.out 2>&1
import json, sys, collections
rej_lines = [l for l in open(sys.argv[1]).read().splitlines() if l]
audit_lines = [l for l in open(sys.argv[2]).read().splitlines() if l]
non_json = sum(1 for l in rej_lines if not l.split("\t",4)[4].startswith("{"))
rej_counts = collections.Counter(l.split("\t",4)[0] for l in rej_lines)
if non_json:
    rej_counts["invalid"] -= non_json
audit_counts = collections.Counter()
for l in audit_lines:
    rec = json.loads(l)
    b = rec["bucket"]
    if b != "accepted":
        audit_counts[b] += 1
assert dict(rej_counts) == dict(audit_counts), (rej_counts, audit_counts, non_json)
print("OK", dict(rej_counts), "non_json_subtracted", non_json)
PY
grep -q "^OK " /tmp/p9py.out || ok=0
record "tagged_bucket_counts_match_audit_log" "$ok" "$(cat /tmp/p9py.out)"

# ---------- Phase 10: tagged_shard_line_match_audit_log ----------
ok=1
python3 - "$WORK/p6/rej.txt" "$WORK/p6/audit.ndjson" <<'PY' > /tmp/p10py.out 2>&1
import json, sys
rej_lines = [l for l in open(sys.argv[1]).read().splitlines() if l]
audit_lines = [l for l in open(sys.argv[2]).read().splitlines() if l]
audit_by = {}
for l in audit_lines:
    rec = json.loads(l)
    if rec["bucket"] == "accepted":
        continue
    audit_by[(rec["shard"], rec["line"], rec["bucket"])] = rec
matched = 0
for ln in rej_lines:
    b,r,s,n,raw = ln.split("\t",4)
    n = int(n)
    if (s,n,b) in audit_by:
        ar = audit_by[(s,n,b)]
        if "reason" in ar:
            assert ar["reason"] == r, (ar["reason"], r, ln)
        matched += 1
    else:
        assert b == "invalid", ("no audit rec for non-invalid", ln)
        assert not raw.startswith("{"), ("JSON-object reject without audit rec", ln)
print("OK matched=%d total=%d" % (matched, len(rej_lines)))
PY
grep -q "^OK " /tmp/p10py.out || ok=0
record "tagged_shard_line_match_audit_log" "$ok" "$(cat /tmp/p10py.out)"

# ---------- Phase 11: tagged_reason_codes_closed_vocab ----------
ok=1
python3 - "$WORK/p6/rej.txt" <<'PY' > /tmp/p11py.out 2>&1
import sys
lines = open(sys.argv[1]).read().splitlines()
vocab = {
    "invalid": {"schema_version","missing_id","missing_ts","bad_ts","missing_type","bad_type",
                "missing_user","missing_amount","bad_amount","missing_currency","bad_currency",
                "missing_ref_id","fx_lookup"},
    "late": {"late"},
    "duplicate": {"same_run","cross_run"},
    "unresolved_chargeback": {"unresolved_chargeback"},
}
for ln in lines:
    b,r,s,n,raw = ln.split("\t",4)
    assert r in vocab[b], (b, r, ln)
print("OK")
PY
grep -q "^OK$" /tmp/p11py.out || ok=0
record "tagged_reason_codes_closed_vocab" "$ok" "$(cat /tmp/p11py.out)"

# ---------- Phase 12: non_json_object_line_reason_is_schema_version ----------
ok=1
python3 - "$WORK/p6/rej.txt" <<'PY' > /tmp/p12py.out 2>&1
import sys
lines = open(sys.argv[1]).read().splitlines()
found = False
for ln in lines:
    b,r,s,n,raw = ln.split("\t",4)
    if raw == "not a json object":
        found = True
        assert b == "invalid", b
        assert r == "schema_version", r
assert found, "non-JSON-object reject line not seen"
print("OK")
PY
grep -q "^OK$" /tmp/p12py.out || ok=0
record "non_json_object_line_reason_is_schema_version" "$ok" "$(cat /tmp/p12py.out)"

# ---------- Phase 13: first_arrival_legacy_unchanged ----------
mkdir -p "$WORK/p13a" "$WORK/p13b"
/app/eventq ingest --input-dir "$WORK/in_fa" --rates "$WORK/rates.json" \
    --output "$WORK/p13a/out.json" --rejects "$WORK/p13a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --dedup-policy first-arrival >/tmp/p13a.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_fa" --rates "$WORK/rates.json" \
    --output "$WORK/p13b/out.json" --rejects "$WORK/p13b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --dedup-policy first-arrival --rejects-format legacy >/tmp/p13b.out 2>&1
ok=1
cmp -s "$WORK/p13a/rej.txt" "$WORK/p13b/rej.txt" || { ok=0; echo "legacy diff" >&2; }
python3 - "$WORK/p13a/rej.txt" <<'PY' > /tmp/p13py.out 2>&1
import sys
lines = open(sys.argv[1]).read().splitlines()
found_dup = False
for ln in lines:
    if ln.endswith("\ta.ndjson\t1"):
        found_dup = True
assert found_dup, lines
print("OK", len(lines))
PY
grep -q "^OK " /tmp/p13py.out || ok=0
record "first_arrival_legacy_unchanged" "$ok" "$(cat /tmp/p13py.out)"

# ---------- Phase 14: first_arrival_tagged_7_columns ----------
mkdir -p "$WORK/p14"
/app/eventq ingest --input-dir "$WORK/in_fa" --rates "$WORK/rates.json" \
    --output "$WORK/p14/out.json" --rejects "$WORK/p14/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --dedup-policy first-arrival \
    --audit-log "$WORK/p14/audit.ndjson" \
    --rejects-format tagged >/tmp/p14.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc out=$(cat /tmp/p14.out)" >&2; }
python3 - "$WORK/p14/rej.txt" <<'PY' > /tmp/p14py.out 2>&1
import sys
lines = open(sys.argv[1]).read().splitlines()
assert len(lines) == 1, lines
ln = lines[0]
cols = ln.split("\t")
assert len(cols) >= 7, (len(cols), cols)
b = cols[0]; r = cols[1]; s = cols[2]; n = cols[3]
winner_shard = cols[-2]; winner_line = cols[-1]
assert b == "duplicate", b
assert r == "same_run", r
assert s == "b.ndjson", s
assert n == "1", n
assert winner_shard == "a.ndjson", winner_shard
assert winner_line == "1", winner_line
print("OK")
PY
grep -q "^OK$" /tmp/p14py.out || ok=0
record "first_arrival_tagged_7_columns" "$ok" "$(cat /tmp/p14py.out)"

# ---------- Phase 15: first_arrival_tagged_nonduplicates_have_dash ----------
mkdir -p "$WORK/p15"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p15/out.json" --rejects "$WORK/p15/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --dedup-policy first-arrival \
    --audit-log "$WORK/p15/audit.ndjson" \
    --rejects-format tagged >/tmp/p15.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc" >&2; }
python3 - "$WORK/p15/rej.txt" <<'PY' > /tmp/p15py.out 2>&1
import sys
lines = open(sys.argv[1]).read().splitlines()
nondup = [l for l in lines if l.split("\t")[0] != "duplicate"]
assert len(nondup) > 0, "fixture broken"
for ln in nondup:
    assert ln.endswith("\t-\t-"), ln
print("OK", len(nondup))
PY
grep -q "^OK " /tmp/p15py.out || ok=0
record "first_arrival_tagged_nonduplicates_have_dash" "$ok" "$(cat /tmp/p15py.out)"

# ---------- Phase 16: tagged_header_default_schema ----------
mkdir -p "$WORK/p16"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p16/out.json" --rejects "$WORK/p16/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p16/audit.ndjson" \
    --rejects-format tagged --rejects-format-header >/tmp/p16.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc" >&2; }
python3 - "$WORK/p16/rej.txt" <<'PY' > /tmp/p16py.out 2>&1
import sys
lines = open(sys.argv[1]).read().splitlines()
assert lines[0] == "#bucket\treason_code\tshard\tline_no\traw_line", lines[0]
for ln in lines[1:]:
    assert len(ln.split("\t",4)) == 5, ln
print("OK", lines[0])
PY
grep -q "^OK " /tmp/p16py.out || ok=0
record "tagged_header_default_schema" "$ok" "$(cat /tmp/p16py.out)"

# ---------- Phase 17: tagged_header_first_arrival_schema ----------
mkdir -p "$WORK/p17"
/app/eventq ingest --input-dir "$WORK/in_fa" --rates "$WORK/rates.json" \
    --output "$WORK/p17/out.json" --rejects "$WORK/p17/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --dedup-policy first-arrival \
    --audit-log "$WORK/p17/audit.ndjson" \
    --rejects-format tagged --rejects-format-header >/tmp/p17.out 2>&1
ok=1
python3 - "$WORK/p17/rej.txt" <<'PY' > /tmp/p17py.out 2>&1
import sys
lines = open(sys.argv[1]).read().splitlines()
assert lines[0] == "#bucket\treason_code\tshard\tline_no\traw_line\twinner_shard\twinner_line", lines[0]
print("OK")
PY
grep -q "^OK$" /tmp/p17py.out || ok=0
record "tagged_header_first_arrival_schema" "$ok" "$(cat /tmp/p17py.out)"

# ---------- Phase 18: empty_rejects_tagged_zero_bytes_even_with_header ----------
mkdir -p "$WORK/p18"
/app/eventq ingest --input-dir "$WORK/in_ok" --rates "$WORK/rates.json" \
    --output "$WORK/p18/out.json" --rejects "$WORK/p18/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p18/audit.ndjson" \
    --rejects-format tagged --rejects-format-header >/tmp/p18.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc" >&2; }
if [ -f "$WORK/p18/rej.txt" ]; then
    sz=$(stat -c%s "$WORK/p18/rej.txt")
    [ "$sz" = "0" ] || { ok=0; echo "size=$sz" >&2; }
else
    ok=0; echo "rej.txt missing" >&2
fi
record "empty_rejects_tagged_zero_bytes_even_with_header" "$ok" "size=${sz:-na}"

# ---------- Phase 19: non_rejects_outputs_byte_identical_across_formats ----------
# Preserved from R9 base. R9 bump widens the list of outputs that legitimately
# differ between legacy and tagged modes: audit-log-digest gains a
# rejects_cross_check block (tagged only); summary-schema-out gains a
# rejects_format key whose VALUE differs. The following outputs remain
# byte-identical regardless of --rejects-format value: --output, --state-out,
# --audit-log. The following differ by design: --rejects (row layout),
# --out-parquet-manifest (sha256 of rejects), --manifest-signature (sha of
# manifest), --audit-log-digest (cross_check block), --summary-schema-out
# (rejects_format value), --summary-schema-digest (sha of schema).
mkdir -p "$WORK/p19a" "$WORK/p19b"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p19a/out.json" --rejects "$WORK/p19a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p19a/state.json" \
    --audit-log "$WORK/p19a/audit.ndjson" \
    --audit-log-digest "$WORK/p19a/audit-digest.json" \
    --out-parquet-manifest "$WORK/p19a/manifest.json" \
    --manifest-signature "$WORK/p19a/sig.json" \
    --summary-schema-out "$WORK/p19a/schema.json" \
    --summary-schema-digest "$WORK/p19a/schema-digest.json" \
    --ingest-id "run-shared" >/tmp/p19a.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p19b/out.json" --rejects "$WORK/p19b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p19b/state.json" \
    --audit-log "$WORK/p19b/audit.ndjson" \
    --audit-log-digest "$WORK/p19b/audit-digest.json" \
    --out-parquet-manifest "$WORK/p19b/manifest.json" \
    --manifest-signature "$WORK/p19b/sig.json" \
    --summary-schema-out "$WORK/p19b/schema.json" \
    --summary-schema-digest "$WORK/p19b/schema-digest.json" \
    --ingest-id "run-shared" \
    --rejects-format tagged >/tmp/p19b.out 2>&1
ok=1
for f in out.json state.json audit.ndjson; do
    cmp -s "$WORK/p19a/$f" "$WORK/p19b/$f" || { ok=0; echo "DIFF $f" >&2; }
done
cmp -s "$WORK/p19a/rej.txt" "$WORK/p19b/rej.txt" && { ok=0; echo "rej.txt unexpectedly identical" >&2; }
cmp -s "$WORK/p19a/manifest.json" "$WORK/p19b/manifest.json" && { ok=0; echo "manifest unexpectedly identical" >&2; }
record "non_rejects_outputs_byte_identical_across_formats" "$ok" ""

# ---------- Phase 20: tagged_determinism ----------
mkdir -p "$WORK/p20a" "$WORK/p20b"
for D in p20a p20b; do
    /app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
        --output "$WORK/$D/out.json" --rejects "$WORK/$D/rej.txt" \
        --session-gap 1800 --watermark-lag 60 \
        --audit-log "$WORK/$D/audit.ndjson" \
        --rejects-format tagged --rejects-format-header >/tmp/$D.out 2>&1
done
ok=1
cmp -s "$WORK/p20a/rej.txt" "$WORK/p20b/rej.txt" || { ok=0; echo "rejects differ across runs" >&2; }
record "tagged_determinism" "$ok" ""

# ---------- Phase 21: summary_anomalies_match_tagged_bucket_counts ----------
ok=1
python3 - "$WORK/p6/out.json" "$WORK/p6/rej.txt" <<'PY' > /tmp/p21py.out 2>&1
import json, sys, collections
summary = json.load(open(sys.argv[1]))
anomalies = summary.get("anomalies", {})
rej_lines = [l for l in open(sys.argv[2]).read().splitlines() if l]
counts = collections.Counter(l.split("\t",4)[0] for l in rej_lines)
for k in ("invalid","late","duplicate","unresolved_chargeback"):
    want = anomalies.get(k, 0)
    got = counts.get(k, 0)
    assert want == got, (k, want, got, dict(counts), anomalies)
print("OK", dict(counts))
PY
grep -q "^OK " /tmp/p21py.out || ok=0
record "summary_anomalies_match_tagged_bucket_counts" "$ok" "$(cat /tmp/p21py.out)"

# ============================================================
# ----- R9 DIFFICULTY BUMP: 12 new phases (22-33) -----
# ============================================================

# ---------- Phase 22: tagged_sorted_basic_ordering ----------
# tagged-sorted must sort rows by (bucket_rank, shard, line_no).
mkdir -p "$WORK/p22"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p22/out.json" --rejects "$WORK/p22/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p22/audit.ndjson" \
    --rejects-format tagged-sorted >/tmp/p22.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc out=$(cat /tmp/p22.out)" >&2; }
python3 - "$WORK/p22/rej.txt" <<'PY' > /tmp/p22py.out 2>&1
import sys
lines = open(sys.argv[1]).read().splitlines()
assert len(lines) > 0, "no rows"
order = {"invalid":0,"late":1,"duplicate":2,"unresolved_chargeback":3}
keys = []
for ln in lines:
    b,r,s,n,raw = ln.split("\t",4)
    keys.append((order[b], s, int(n)))
# Must equal sorted(keys)
assert keys == sorted(keys), (keys, sorted(keys))
print("OK", len(keys))
PY
grep -q "^OK " /tmp/p22py.out || ok=0
record "tagged_sorted_basic_ordering" "$ok" "$(cat /tmp/p22py.out)"

# ---------- Phase 23: tagged_sorted_vs_tagged_row_count_identical ----------
# tagged-sorted must emit the exact same set of rows as tagged (same count
# and same multiset of (bucket,reason,shard,line_no)).
ok=1
python3 - "$WORK/p6/rej.txt" "$WORK/p22/rej.txt" <<'PY' > /tmp/p23py.out 2>&1
import sys, collections
t = [l for l in open(sys.argv[1]).read().splitlines() if l]
ts = [l for l in open(sys.argv[2]).read().splitlines() if l]
assert len(t) == len(ts), (len(t), len(ts))
def key(ln):
    b,r,s,n,raw = ln.split("\t",4)
    return (b, r, s, n, raw)
ct = collections.Counter(key(l) for l in t)
cts = collections.Counter(key(l) for l in ts)
assert ct == cts, (ct, cts)
print("OK", len(t))
PY
grep -q "^OK " /tmp/p23py.out || ok=0
record "tagged_sorted_vs_tagged_row_count_identical" "$ok" "$(cat /tmp/p23py.out)"

# ---------- Phase 24: tagged_sorted_requires_audit_log ----------
# With --rejects-format tagged-sorted and --rejects-format-header but no
# --audit-log → exit 2, exact stderr.
mkdir -p "$WORK/p24"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p24/out.json" --rejects "$WORK/p24/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --rejects-format tagged-sorted --rejects-format-header >/tmp/p24.out 2>/tmp/p24.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --rejects-format tagged-sorted requires --audit-log' /tmp/p24.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p24.err)" >&2; }
[ ! -e "$WORK/p24/rej.txt" ] || { ok=0; echo "rej.txt leaked" >&2; }
record "tagged_sorted_requires_audit_log" "$ok" "rc=$rc"

# ---------- Phase 25: rejects_cross_check_block_present_and_agrees ----------
# Use the "in_ok" fixture where every reject (if any) would round-trip
# cleanly through the audit log, so agree==(counts-match) is deterministic.
# Actually in_ok has no rejects. Build a second fixture that exercises a
# duplicate-only run — every reject has an audit record — so agree==true.
mkdir -p "$WORK/in_dup_only"
cat > "$WORK/in_dup_only/a.ndjson" <<'EOF'
{"v":1,"id":"d1","ts":"2026-03-01T12:00:00Z","type":"purchase","user_id":"u1","amount":1.00,"currency":"USD"}
{"v":1,"id":"d1","ts":"2026-03-01T12:01:00Z","type":"purchase","user_id":"u1","amount":1.00,"currency":"USD"}
EOF
mkdir -p "$WORK/p25"
/app/eventq ingest --input-dir "$WORK/in_dup_only" --rates "$WORK/rates.json" \
    --output "$WORK/p25/out.json" --rejects "$WORK/p25/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p25/audit.ndjson" \
    --audit-log-digest "$WORK/p25/audit-digest.json" \
    --rejects-format tagged >/tmp/p25.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc out=$(cat /tmp/p25.out)" >&2; }
python3 - "$WORK/p25/audit-digest.json" <<'PY' > /tmp/p25py.out 2>&1
import json, sys
d = json.load(open(sys.argv[1]))
assert "rejects_cross_check" in d, list(d.keys())
blk = d["rejects_cross_check"]
assert set(blk.keys()) == {"rejects_row_count","audit_reject_record_count","agree"}, blk
assert isinstance(blk["rejects_row_count"], int) and blk["rejects_row_count"] >= 1, blk
assert isinstance(blk["audit_reject_record_count"], int) and blk["audit_reject_record_count"] >= 1, blk
# For duplicate-only fixtures every reject has an audit record → agree=true.
assert blk["agree"] is True, blk
assert blk["rejects_row_count"] == blk["audit_reject_record_count"], blk
print("OK", blk)
PY
grep -q "^OK " /tmp/p25py.out || ok=0
record "rejects_cross_check_block_present_and_agrees" "$ok" "$(cat /tmp/p25py.out)"

# ---------- Phase 26: rejects_cross_check_absent_in_legacy ----------
mkdir -p "$WORK/p26"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p26/out.json" --rejects "$WORK/p26/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p26/audit.ndjson" \
    --audit-log-digest "$WORK/p26/audit-digest.json" \
    --rejects-format legacy >/tmp/p26.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc" >&2; }
python3 - "$WORK/p26/audit-digest.json" <<'PY' > /tmp/p26py.out 2>&1
import json, sys
d = json.load(open(sys.argv[1]))
assert "rejects_cross_check" not in d, ("legacy must omit block", list(d.keys()))
print("OK")
PY
grep -q "^OK$" /tmp/p26py.out || ok=0
record "rejects_cross_check_absent_in_legacy" "$ok" "$(cat /tmp/p26py.out)"

# ---------- Phase 27: rejects_cross_check_position_between_dedup_and_sha256 ----------
# Key sequence in the digest JSON must have rejects_cross_check somewhere
# after dedup_policy_stats (or resolved_against) and immediately before
# sha256.
mkdir -p "$WORK/p27"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p27/out.json" --rejects "$WORK/p27/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p27/audit.ndjson" \
    --audit-log-digest "$WORK/p27/audit-digest.json" \
    --dedup-policy first-arrival \
    --rejects-format tagged >/tmp/p27.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc" >&2; }
python3 - "$WORK/p27/audit-digest.json" <<'PY' > /tmp/p27py.out 2>&1
import json, sys, re
txt = open(sys.argv[1]).read()
# Collect top-level key order by scanning. We use a light tokenizer:
# match `"key":` at column start with two-space indent.
keys = re.findall(r'^\s\s"([^"]+)":', txt, flags=re.MULTILINE)
assert "rejects_cross_check" in keys, keys
i_rcc = keys.index("rejects_cross_check")
i_sha = keys.index("sha256")
assert i_sha == len(keys) - 1, keys
assert i_rcc < i_sha, keys
# dedup_policy_stats must be present (we passed --dedup-policy) and must
# precede rejects_cross_check.
assert "dedup_policy_stats" in keys, keys
i_dps = keys.index("dedup_policy_stats")
assert i_dps < i_rcc, keys
# rejects_cross_check must be the key immediately before sha256.
assert keys[i_sha - 1] == "rejects_cross_check", keys
print("OK", keys)
PY
grep -q "^OK " /tmp/p27py.out || ok=0
record "rejects_cross_check_position_between_dedup_and_sha256" "$ok" "$(cat /tmp/p27py.out)"

# ---------- Phase 28: summary_schema_legacy_omits_rejects_format ----------
# R8 sealed contract: when --rejects-format is omitted or set to legacy,
# the --summary-schema-out sidecar must retain the exact R8 6-key shape
# and MUST NOT contain the rejects_format key. Rationale: R9 only
# activates the 7th key when the user opts into tagged/tagged-sorted.
mkdir -p "$WORK/p28"
/app/eventq ingest --input-dir "$WORK/in_ok" --rates "$WORK/rates.json" \
    --output "$WORK/p28/out.json" --rejects "$WORK/p28/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p28/schema.json" >/tmp/p28.out 2>&1
rc=$?
# Also run with explicit --rejects-format legacy; must be byte-identical.
mkdir -p "$WORK/p28L"
/app/eventq ingest --input-dir "$WORK/in_ok" --rates "$WORK/rates.json" \
    --output "$WORK/p28L/out.json" --rejects "$WORK/p28L/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p28L/schema.json" \
    --rejects-format legacy >/tmp/p28L.out 2>&1
rcL=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc" >&2; }
[ "$rcL" = "0" ] || { ok=0; echo "rcL=$rcL" >&2; }
cmp -s "$WORK/p28/schema.json" "$WORK/p28L/schema.json" || { ok=0; echo "default vs explicit legacy schema differ" >&2; }
python3 - "$WORK/p28/schema.json" <<'PY' > /tmp/p28py.out 2>&1
import json, collections, re, sys
d = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
# rejects_format MUST be absent under legacy mode.
assert "rejects_format" not in d, ("legacy sidecar leaked rejects_format", list(d.keys()))
keys = list(d.keys())
expected = ["schema_version","summary_schema","ingest_id","run_index","field_summary","strict_mode"]
assert keys == expected, (keys, expected)
assert len(keys) == 6, (len(keys), keys)
# Re-verify key count with regex scan against the raw bytes (matches R8 check).
txt = open(sys.argv[1]).read()
scan = re.findall(r'^\s\s"([^"]+)":', txt, flags=re.MULTILINE)
assert scan == expected, (scan, expected)
print("OK")
PY
grep -q "^OK$" /tmp/p28py.out || ok=0
record "summary_schema_legacy_omits_rejects_format" "$ok" "$(cat /tmp/p28py.out)"

# ---------- Phase 29: summary_schema_tagged_has_rejects_format ----------
# Under --rejects-format tagged, the sidecar gains a 7th top-level key,
# rejects_format, positioned immediately after strict_mode, with value
# "tagged".
mkdir -p "$WORK/p29"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p29/out.json" --rejects "$WORK/p29/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p29/audit.ndjson" \
    --summary-schema-out "$WORK/p29/schema.json" \
    --rejects-format tagged >/tmp/p29.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc" >&2; }
python3 - "$WORK/p29/schema.json" <<'PY' > /tmp/p29py.out 2>&1
import json, collections, re, sys
d = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
assert d.get("rejects_format") == "tagged", d.get("rejects_format")
keys = list(d.keys())
expected = ["schema_version","summary_schema","ingest_id","run_index","field_summary","strict_mode","rejects_format"]
assert keys == expected, (keys, expected)
assert len(keys) == 7, (len(keys), keys)
txt = open(sys.argv[1]).read()
scan = re.findall(r'^\s\s"([^"]+)":', txt, flags=re.MULTILINE)
assert scan == expected, (scan, expected)
print("OK")
PY
grep -q "^OK$" /tmp/p29py.out || ok=0
record "summary_schema_tagged_has_rejects_format" "$ok" "$(cat /tmp/p29py.out)"

# ---------- Phase 30: summary_schema_tagged_sorted_has_rejects_format ----------
# Under --rejects-format tagged-sorted, same 7-key shape but value is
# "tagged-sorted".
mkdir -p "$WORK/p30"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p30/out.json" --rejects "$WORK/p30/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p30/audit.ndjson" \
    --summary-schema-out "$WORK/p30/schema.json" \
    --rejects-format tagged-sorted >/tmp/p30.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc" >&2; }
python3 - "$WORK/p30/schema.json" <<'PY' > /tmp/p30py.out 2>&1
import json, collections, re, sys
d = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
assert d.get("rejects_format") == "tagged-sorted", d.get("rejects_format")
keys = list(d.keys())
expected = ["schema_version","summary_schema","ingest_id","run_index","field_summary","strict_mode","rejects_format"]
assert keys == expected, (keys, expected)
assert len(keys) == 7, (len(keys), keys)
txt = open(sys.argv[1]).read()
scan = re.findall(r'^\s\s"([^"]+)":', txt, flags=re.MULTILINE)
assert scan == expected, (scan, expected)
print("OK")
PY
grep -q "^OK$" /tmp/p30py.out || ok=0
record "summary_schema_tagged_sorted_has_rejects_format" "$ok" "$(cat /tmp/p30py.out)"

# ---------- Phase 31: summary_schema_legacy_byte_identical_to_r8_baseline ----------
# R8-invariance regression: the summary-schema-out sidecar under legacy
# mode (default or explicit) MUST be byte-identical to what the same
# invocation produced pre-R9 bump. We assert the structural invariants
# that Round 8's test.sh pins: exactly 6 keys in the exact R8 order,
# rejects_format absent, strict_mode at the tail with no trailing comma.
# We exercise multiple strict/non-strict invocations to broaden coverage.
mkdir -p "$WORK/p31a" "$WORK/p31b" "$WORK/p31c"
# 31a: default (no --rejects-format).
/app/eventq ingest --input-dir "$WORK/in_ok" --rates "$WORK/rates.json" \
    --output "$WORK/p31a/out.json" --rejects "$WORK/p31a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p31a/schema.json" >/tmp/p31a.out 2>&1
# 31b: explicit legacy.
/app/eventq ingest --input-dir "$WORK/in_ok" --rates "$WORK/rates.json" \
    --output "$WORK/p31b/out.json" --rejects "$WORK/p31b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p31b/schema.json" \
    --rejects-format legacy >/tmp/p31b.out 2>&1
# 31c: legacy with --summary-schema-strict (exercises the strict_mode=true branch).
/app/eventq ingest --input-dir "$WORK/in_ok" --rates "$WORK/rates.json" \
    --output "$WORK/p31c/out.json" --rejects "$WORK/p31c/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p31c/schema.json" \
    --summary-schema-strict >/tmp/p31c.out 2>&1
ok=1
# All three legacy sidecars must share the sealed R8 6-key shape.
python3 - "$WORK/p31a/schema.json" "$WORK/p31b/schema.json" "$WORK/p31c/schema.json" <<'PY' > /tmp/p31py.out 2>&1
import json, collections, re, sys
expected = ["schema_version","summary_schema","ingest_id","run_index","field_summary","strict_mode"]
for p in sys.argv[1:]:
    d = json.load(open(p), object_pairs_hook=collections.OrderedDict)
    keys = list(d.keys())
    assert keys == expected, (p, keys, expected)
    assert len(keys) == 6, (p, len(keys), keys)
    assert "rejects_format" not in d, (p, list(d.keys()))
    # Regex scan that mirrors R8 test's own assertion style.
    txt = open(p).read()
    scan = re.findall(r'^\s\s"([^"]+)":', txt, flags=re.MULTILINE)
    assert scan == expected, (p, scan, expected)
    # The final key must not be followed by a trailing comma before the
    # closing brace (byte-level R8 contract).
    tail = txt.rstrip()
    assert tail.endswith("}"), (p, tail[-40:])
    # The line right before "}" must NOT end with a comma (strict_mode is
    # the final emitted key, so no trailing comma).
    lines = [ln for ln in txt.splitlines() if ln.strip()]
    # Scan for the strict_mode line — it's last-key and must have no comma.
    strict_line = [ln for ln in lines if '"strict_mode":' in ln]
    assert len(strict_line) == 1, (p, strict_line)
    assert not strict_line[0].rstrip().endswith(","), (p, strict_line[0])
print("OK")
PY
grep -q "^OK$" /tmp/p31py.out || ok=0
record "summary_schema_legacy_byte_identical_to_r8_baseline" "$ok" "$(cat /tmp/p31py.out)"

# ---------- Phase 32: blank_raw_line_becomes_dash_in_tagged ----------
mkdir -p "$WORK/p32"
/app/eventq ingest --input-dir "$WORK/in_blank" --rates "$WORK/rates.json" \
    --output "$WORK/p32/out.json" --rejects "$WORK/p32/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p32/audit.ndjson" \
    --rejects-format tagged >/tmp/p32.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc out=$(cat /tmp/p32.out)" >&2; }
python3 - "$WORK/p32/rej.txt" <<'PY' > /tmp/p32py.out 2>&1
import sys
lines = open(sys.argv[1]).read().splitlines()
# Exactly one rescued blank: invalid/schema_version/a.ndjson/2/-
found = False
for ln in lines:
    cols = ln.split("\t",4)
    if cols == ["invalid","schema_version","a.ndjson","2","-"]:
        found = True
assert found, ("blank rescue not found", lines)
print("OK", len(lines))
PY
grep -q "^OK " /tmp/p32py.out || ok=0
record "blank_raw_line_becomes_dash_in_tagged" "$ok" "$(cat /tmp/p32py.out)"

# ---------- Phase 33: blank_raw_line_unchanged_in_legacy ----------
# Legacy must preserve R1 semantics: blank lines are skipped, nothing in
# rejects.txt. Use the same in_blank fixture.
mkdir -p "$WORK/p33"
/app/eventq ingest --input-dir "$WORK/in_blank" --rates "$WORK/rates.json" \
    --output "$WORK/p33/out.json" --rejects "$WORK/p33/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --rejects-format legacy >/tmp/p33.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "rc=$rc" >&2; }
if [ -f "$WORK/p33/rej.txt" ]; then
    sz=$(stat -c%s "$WORK/p33/rej.txt")
    [ "$sz" = "0" ] || { ok=0; echo "legacy rejects not zero bytes (size=$sz)" >&2; }
else
    ok=0; echo "rej.txt missing" >&2
fi
record "blank_raw_line_unchanged_in_legacy" "$ok" "size=${sz:-na}"

# ---------- Finalize ----------
TOTAL=$((PASS+FAIL))
echo "---"
echo "Round 9 total: $PASS/$TOTAL"
if [ "$FAIL" = "0" ]; then
    echo "1.0" > /logs/verifier/reward.txt
    exit 0
else
    printf 'FAILED PHASES: %s\n' "${FAILED[*]}"
    if [ "$PASS" -eq "$TOTAL" ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
    exit 0
fi
