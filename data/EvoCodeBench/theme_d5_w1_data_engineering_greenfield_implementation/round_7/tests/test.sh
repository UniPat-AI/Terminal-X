#!/bin/bash
# Round 7 tests: corrections — structured `cutoff` object + RFC3339-UTC-Z
# value; optional `--strict-late-audit` flag adds `watermark_lag_seconds` +
# `late_by_seconds`; digest gains `late_cutoff_stats` block between
# `duplicate_reasons` and `resolved_against`.

mkdir -p /logs/verifier
WORK=/tmp/eventq_r7_test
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

# Late-event fixture:
#   line 1: ts 12:00:00Z -> accepted, advances watermark max = 12:00:00
#   line 2: ts 09:00:00Z -> with --watermark-lag 60, cutoff = 11:59:00;
#                           09:00:00 < 11:59:00 => LATE
#   line 3: ts 12:30:00Z -> accepted (ok)
mkdir -p "$WORK/in_late"
cat > "$WORK/in_late/a.ndjson" <<'EOF'
{"v":1,"id":"p1","ts":"2026-03-01T12:00:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
{"v":1,"id":"p2","ts":"2026-03-01T09:00:00Z","type":"purchase","user_id":"u1","amount":20.00,"currency":"USD"}
{"v":1,"id":"p3","ts":"2026-03-01T12:30:00Z","type":"purchase","user_id":"u1","amount":30.00,"currency":"USD"}
EOF

# ---------- Phase 0: binary exists ----------
if [ -x /app/eventq ]; then
    record "binary_exists" 1 ""
else
    record "binary_exists" 0 "/app/eventq missing"
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi

# ---------- Phase 1: cutoff_format_is_rfc3339_utc ----------
/app/eventq ingest --input-dir "$WORK/in_late" --rates "$WORK/rates.json" \
    --output "$WORK/p1_out.json" --rejects "$WORK/p1_rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p1_au.ndjson" >/tmp/p1.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p1_au.ndjson" <<'PY' > /tmp/p1py.out 2>&1
import json, re, sys
late = [json.loads(l) for l in open(sys.argv[1]) if '"bucket": "late"' in l]
assert len(late) == 1, ("expected exactly 1 late record, got", len(late))
r = late[0]
assert "cutoff" in r, r
c = r["cutoff"]
assert isinstance(c, dict), ("cutoff is not a JSON object:", c)
assert "value" in c and "epoch_seconds" in c, c
val = c["value"]
pat = re.compile(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$')
assert pat.match(val), ("cutoff.value fails RFC3339-UTC-Z:", val)
assert len(val) == 20, (len(val), val)
assert isinstance(c["epoch_seconds"], int), type(c["epoch_seconds"])
print("OK")
PY
grep -q "^OK$" /tmp/p1py.out || ok=0
record "cutoff_format_is_rfc3339_utc" "$ok" "rc=$rc $(cat /tmp/p1py.out)"

# ---------- Phase 2: cutoff_matches_expected_value ----------
ok=1
python3 - "$WORK/p1_au.ndjson" <<'PY' > /tmp/p2py.out 2>&1
import json, sys
late = [json.loads(l) for l in open(sys.argv[1]) if '"bucket": "late"' in l]
assert len(late) == 1, late
c = late[0]["cutoff"]
assert c["value"] == "2026-03-01T11:59:00Z", c
assert late[0]["ts"] == "2026-03-01T09:00:00Z", late[0]["ts"]
print("OK")
PY
grep -q "^OK$" /tmp/p2py.out || ok=0
record "cutoff_matches_expected_value" "$ok" "$(cat /tmp/p2py.out)"

# ---------- Phase 3: no_strict_flag_no_new_keys (back-compat) ----------
# Without --strict-late-audit, the `late` record carries exactly 7 keys in
# order: id, ts, type, shard, line, bucket, cutoff. (cutoff is an object now.)
ok=1
python3 - "$WORK/p1_au.ndjson" <<'PY' > /tmp/p3py.out 2>&1
import json, collections, sys
late = []
for l in open(sys.argv[1]):
    if '"bucket": "late"' in l:
        late.append(json.loads(l, object_pairs_hook=collections.OrderedDict))
assert len(late) == 1, late
r = late[0]
keys = list(r.keys())
expected = ["id", "ts", "type", "shard", "line", "bucket", "cutoff"]
assert keys == expected, ("unexpected key order under default:", keys)
assert "watermark_lag_seconds" not in r, r
assert "late_by_seconds" not in r, r
print("OK")
PY
grep -q "^OK$" /tmp/p3py.out || ok=0
record "no_strict_flag_no_new_keys" "$ok" "$(cat /tmp/p3py.out)"

# ---------- Phase 4: strict_late_audit_adds_two_keys (exact 9 keys in order) ----------
/app/eventq ingest --input-dir "$WORK/in_late" --rates "$WORK/rates.json" \
    --output "$WORK/p4_out.json" --rejects "$WORK/p4_rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p4_au.ndjson" \
    --strict-late-audit >/tmp/p4.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p4_au.ndjson" <<'PY' > /tmp/p4py.out 2>&1
import json, collections, sys
late = []
for l in open(sys.argv[1]):
    if '"bucket": "late"' in l:
        late.append(json.loads(l, object_pairs_hook=collections.OrderedDict))
assert len(late) == 1, late
r = late[0]
keys = list(r.keys())
expected = ["id", "ts", "type", "shard", "line", "bucket",
            "cutoff", "watermark_lag_seconds", "late_by_seconds"]
assert keys == expected, ("unexpected key order under --strict-late-audit:", keys)
print("OK")
PY
grep -q "^OK$" /tmp/p4py.out || ok=0
record "strict_late_audit_adds_two_keys" "$ok" "rc=$rc $(cat /tmp/p4py.out)"

# ---------- Phase 5: strict_late_audit_watermark_lag_correct ----------
ok=1
python3 - "$WORK/p4_au.ndjson" <<'PY' > /tmp/p5py.out 2>&1
import json, sys
late = [json.loads(l) for l in open(sys.argv[1]) if '"bucket": "late"' in l]
assert len(late) == 1, late
r = late[0]
assert r["watermark_lag_seconds"] == 60, r
assert isinstance(r["watermark_lag_seconds"], int), type(r["watermark_lag_seconds"])
print("OK")
PY
grep -q "^OK$" /tmp/p5py.out || ok=0
record "strict_late_audit_watermark_lag_correct" "$ok" "$(cat /tmp/p5py.out)"

# ---------- Phase 6: strict_late_audit_late_by_seconds_correct ----------
# cutoff = 11:59:00Z, event_ts = 09:00:00Z -> late_by_seconds = 10740
ok=1
python3 - "$WORK/p4_au.ndjson" <<'PY' > /tmp/p6py.out 2>&1
import json, sys
late = [json.loads(l) for l in open(sys.argv[1]) if '"bucket": "late"' in l]
assert len(late) == 1, late
r = late[0]
assert r["late_by_seconds"] == 10740, ("expected 10740 got", r["late_by_seconds"])
assert isinstance(r["late_by_seconds"], int), type(r["late_by_seconds"])
assert r["late_by_seconds"] > 0, r
print("OK")
PY
grep -q "^OK$" /tmp/p6py.out || ok=0
record "strict_late_audit_late_by_seconds_correct" "$ok" "$(cat /tmp/p6py.out)"

# ---------- Phase 7: strict_requires_audit_log ----------
/app/eventq ingest --input-dir "$WORK/in_late" --rates "$WORK/rates.json" \
    --output "$WORK/p7_out.json" --rejects "$WORK/p7_rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --strict-late-audit >/tmp/p7.out 2>/tmp/p7.err
rc=$?
ok=1
[ "$rc" = "2" ] || ok=0
expected='ingest: --strict-late-audit requires --audit-log'
grep -Fq "$expected" /tmp/p7.err || ok=0
[ ! -e "$WORK/p7_out.json" ] || ok=0
[ ! -e "$WORK/p7_rej.txt" ]  || ok=0
record "strict_requires_audit_log" "$ok" "rc=$rc err=$(cat /tmp/p7.err)"

# ---------- Phase 8: determinism_under_strict ----------
mkdir -p "$WORK/p8_run1" "$WORK/p8_run2"
run_det() {
    local dst="$1"
    /app/eventq ingest --input-dir "$WORK/in_late" --rates "$WORK/rates.json" \
        --output "$dst/out.json" --rejects "$dst/rej.txt" \
        --session-gap 1800 --watermark-lag 60 \
        --audit-log "$dst/au.ndjson" \
        --audit-log-digest "$dst/dig.json" \
        --state-out "$dst/state.json" \
        --strict-late-audit
}
run_det "$WORK/p8_run1" >/tmp/p8a.out 2>&1
rc1=$?
sleep 1
run_det "$WORK/p8_run2" >/tmp/p8b.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
for f in out.json rej.txt au.ndjson dig.json state.json; do
    cmp -s "$WORK/p8_run1/$f" "$WORK/p8_run2/$f" || { ok=0; echo "DIFF $f" >&2; }
done
record "determinism_under_strict" "$ok" "rc1=$rc1 rc2=$rc2"

# ---------- Phase 9: round6_backcompat_under_default ----------
# Two default (no --strict-late-audit) runs must agree on every non-audit
# output. (Round 6 --dedup-policy lex-largest-ts default-vs-implicit parity.)
mkdir -p "$WORK/p9a" "$WORK/p9b"
/app/eventq ingest --input-dir "$WORK/in_late" --rates "$WORK/rates.json" \
    --output "$WORK/p9a/out.json" --rejects "$WORK/p9a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p9a/au.ndjson" \
    --state-out "$WORK/p9a/state.json" >/tmp/p9a.out 2>&1
rc1=$?
/app/eventq ingest --input-dir "$WORK/in_late" --rates "$WORK/rates.json" \
    --output "$WORK/p9b/out.json" --rejects "$WORK/p9b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p9b/au.ndjson" \
    --state-out "$WORK/p9b/state.json" \
    --dedup-policy lex-largest-ts >/tmp/p9b.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
cmp -s "$WORK/p9a/out.json"   "$WORK/p9b/out.json"   || ok=0
cmp -s "$WORK/p9a/rej.txt"    "$WORK/p9b/rej.txt"    || ok=0
cmp -s "$WORK/p9a/au.ndjson"  "$WORK/p9b/au.ndjson"  || ok=0
cmp -s "$WORK/p9a/state.json" "$WORK/p9b/state.json" || ok=0
record "round6_backcompat_under_default" "$ok" "rc1=$rc1 rc2=$rc2"

# ---------- Phase 10: strict_vs_default_only_audit_differs ----------
mkdir -p "$WORK/p10s" "$WORK/p10d"
/app/eventq ingest --input-dir "$WORK/in_late" --rates "$WORK/rates.json" \
    --output "$WORK/p10s/out.json" --rejects "$WORK/p10s/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p10s/au.ndjson" \
    --audit-log-digest "$WORK/p10s/dig.json" \
    --state-out "$WORK/p10s/state.json" \
    --strict-late-audit >/tmp/p10s.out 2>&1
rc1=$?
/app/eventq ingest --input-dir "$WORK/in_late" --rates "$WORK/rates.json" \
    --output "$WORK/p10d/out.json" --rejects "$WORK/p10d/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p10d/au.ndjson" \
    --audit-log-digest "$WORK/p10d/dig.json" \
    --state-out "$WORK/p10d/state.json" >/tmp/p10d.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
cmp -s "$WORK/p10s/out.json"   "$WORK/p10d/out.json"   || ok=0
cmp -s "$WORK/p10s/rej.txt"    "$WORK/p10d/rej.txt"    || ok=0
cmp -s "$WORK/p10s/state.json" "$WORK/p10d/state.json" || ok=0
if cmp -s "$WORK/p10s/au.ndjson" "$WORK/p10d/au.ndjson"; then
    ok=0
    echo "audit log unexpectedly byte-identical between strict and default" >&2
fi
record "strict_vs_default_only_audit_differs" "$ok" "rc1=$rc1 rc2=$rc2"

# ---------- Phase 11: strict_zero_late_records_noop ----------
mkdir -p "$WORK/in_nolate"
cat > "$WORK/in_nolate/a.ndjson" <<'EOF'
{"v":1,"id":"a1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
{"v":1,"id":"a2","ts":"2026-03-01T11:00:00Z","type":"login","user_id":"u1"}
EOF
/app/eventq ingest --input-dir "$WORK/in_nolate" --rates "$WORK/rates.json" \
    --output "$WORK/p11s_out.json" --rejects "$WORK/p11s_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p11s_au.ndjson" \
    --strict-late-audit >/tmp/p11s.out 2>&1
rc1=$?
/app/eventq ingest --input-dir "$WORK/in_nolate" --rates "$WORK/rates.json" \
    --output "$WORK/p11d_out.json" --rejects "$WORK/p11d_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p11d_au.ndjson" >/tmp/p11d.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
cmp -s "$WORK/p11s_au.ndjson" "$WORK/p11d_au.ndjson" || ok=0
record "strict_zero_late_records_noop" "$ok" "rc1=$rc1 rc2=$rc2"

# ---------- Phase 13: cutoff_is_structured_object ----------
# Late record's cutoff is {value, epoch_seconds} in THAT order.
ok=1
python3 - "$WORK/p1_au.ndjson" <<'PY' > /tmp/p13py.out 2>&1
import json, collections, sys
for line in open(sys.argv[1]):
    if '"bucket": "late"' in line:
        rec = json.loads(line, object_pairs_hook=collections.OrderedDict)
        c = rec["cutoff"]
        assert isinstance(c, collections.OrderedDict), type(c)
        assert list(c.keys()) == ["value", "epoch_seconds"], list(c.keys())
        assert isinstance(c["value"], str), c
        assert isinstance(c["epoch_seconds"], int) and not isinstance(c["epoch_seconds"], bool), c
        print("OK")
        break
else:
    raise AssertionError("no late record")
PY
grep -q "^OK$" /tmp/p13py.out || ok=0
record "cutoff_is_structured_object" "$ok" "$(cat /tmp/p13py.out)"

# ---------- Phase 14: cutoff_epoch_matches ----------
# epoch_seconds == parsed UTC of cutoff.value
ok=1
python3 - "$WORK/p1_au.ndjson" <<'PY' > /tmp/p14py.out 2>&1
import json, sys, calendar, time
for line in open(sys.argv[1]):
    if '"bucket": "late"' in line:
        rec = json.loads(line)
        c = rec["cutoff"]
        tm = time.strptime(c["value"], "%Y-%m-%dT%H:%M:%SZ")
        ep = calendar.timegm(tm)
        assert c["epoch_seconds"] == ep, ("mismatch", c, ep)
        # Expected cutoff is 2026-03-01T11:59:00Z.
        assert c["value"] == "2026-03-01T11:59:00Z", c
        print("OK")
        break
else:
    raise AssertionError("no late record")
PY
grep -q "^OK$" /tmp/p14py.out || ok=0
record "cutoff_epoch_matches" "$ok" "$(cat /tmp/p14py.out)"

# ---------- Phase 15: digest_late_cutoff_stats_present ----------
# Digest key order: after duplicate_reasons, before resolved_against.
mkdir -p "$WORK/p15"
/app/eventq ingest --input-dir "$WORK/in_late" --rates "$WORK/rates.json" \
    --output "$WORK/p15/out.json" --rejects "$WORK/p15/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p15/au.ndjson" \
    --audit-log-digest "$WORK/p15/dig.json" >/tmp/p15.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p15/dig.json" <<'PY' > /tmp/p15py.out 2>&1
import json, collections, sys
d = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
keys = list(d.keys())
assert "late_cutoff_stats" in keys, keys
i_dup = keys.index("duplicate_reasons")
i_stats = keys.index("late_cutoff_stats")
i_ra = keys.index("resolved_against")
assert i_dup < i_stats < i_ra, ("order wrong:", keys)
block = d["late_cutoff_stats"]
assert isinstance(block, collections.OrderedDict), type(block)
assert list(block.keys()) == ["count", "min_cutoff_epoch", "max_cutoff_epoch"], list(block.keys())
print("OK")
PY
grep -q "^OK$" /tmp/p15py.out || ok=0
record "digest_late_cutoff_stats_present" "$ok" "rc=$rc $(cat /tmp/p15py.out)"

# ---------- Phase 16: digest_late_cutoff_stats_count_zero_when_none ----------
# No late events fixture -> count=0, min=0, max=0.
mkdir -p "$WORK/p16"
/app/eventq ingest --input-dir "$WORK/in_nolate" --rates "$WORK/rates.json" \
    --output "$WORK/p16/out.json" --rejects "$WORK/p16/rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p16/au.ndjson" \
    --audit-log-digest "$WORK/p16/dig.json" >/tmp/p16.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p16/dig.json" <<'PY' > /tmp/p16py.out 2>&1
import json, sys
d = json.load(open(sys.argv[1]))
b = d["late_cutoff_stats"]
assert b["count"] == 0, b
assert b["min_cutoff_epoch"] == 0, b
assert b["max_cutoff_epoch"] == 0, b
# Sanity: bucket_counts.late should also be 0.
assert d["bucket_counts"]["late"] == 0, d["bucket_counts"]
print("OK")
PY
grep -q "^OK$" /tmp/p16py.out || ok=0
record "digest_late_cutoff_stats_count_zero_when_none" "$ok" "rc=$rc $(cat /tmp/p16py.out)"

# ---------- Phase 17: digest_late_cutoff_stats_values ----------
# Fixture with 2 late records at different cutoffs -> count=2, min/max accurate.
# Build a fixture where watermark advances across two different max_ts points
# so the two late records see different cutoffs.
#   line 1: 2026-03-01T10:00:00Z accepted (max_ts = 10:00:00)
#   line 2: 2026-03-01T09:00:00Z -> late (cutoff = 10:00:00 - 60 = 09:59:00Z
#                                         -> 1740823140)
#   line 3: 2026-03-01T12:00:00Z accepted (max_ts = 12:00:00)
#   line 4: 2026-03-01T09:30:00Z -> late (cutoff = 12:00:00 - 60 = 11:59:00Z
#                                         -> 1740833940)
mkdir -p "$WORK/in_2late"
cat > "$WORK/in_2late/a.ndjson" <<'EOF'
{"v":1,"id":"q1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
{"v":1,"id":"q2","ts":"2026-03-01T09:00:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
{"v":1,"id":"q3","ts":"2026-03-01T12:00:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
{"v":1,"id":"q4","ts":"2026-03-01T09:30:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
EOF
mkdir -p "$WORK/p17"
/app/eventq ingest --input-dir "$WORK/in_2late" --rates "$WORK/rates.json" \
    --output "$WORK/p17/out.json" --rejects "$WORK/p17/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p17/au.ndjson" \
    --audit-log-digest "$WORK/p17/dig.json" >/tmp/p17.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p17/au.ndjson" "$WORK/p17/dig.json" <<'PY' > /tmp/p17py.out 2>&1
import json, sys, calendar, time
au = sys.argv[1]
dig = sys.argv[2]
lates = []
for l in open(au):
    if '"bucket": "late"' in l:
        r = json.loads(l)
        lates.append(r["cutoff"]["epoch_seconds"])
assert len(lates) == 2, ("expected 2 late, got", len(lates), lates)
exp_min = min(lates)
exp_max = max(lates)
d = json.load(open(dig))
b = d["late_cutoff_stats"]
assert b["count"] == 2, b
assert b["min_cutoff_epoch"] == exp_min, (b, exp_min)
assert b["max_cutoff_epoch"] == exp_max, (b, exp_max)
# min != max (two different cutoff windows)
assert b["min_cutoff_epoch"] != b["max_cutoff_epoch"], b
# Sanity check: decoded cutoff value strings parse back to the epochs.
for l in open(au):
    if '"bucket": "late"' in l:
        r = json.loads(l)
        c = r["cutoff"]
        tm = time.strptime(c["value"], "%Y-%m-%dT%H:%M:%SZ")
        assert calendar.timegm(tm) == c["epoch_seconds"], c
print("OK")
PY
grep -q "^OK$" /tmp/p17py.out || ok=0
record "digest_late_cutoff_stats_values" "$ok" "rc=$rc $(cat /tmp/p17py.out)"

# ---------- Phase 18: rotate_flag_validation_low ----------
# --audit-log-rotate-bytes < 4096 => exit 2 with exact stderr line.
/app/eventq ingest --input-dir "$WORK/in_late" --rates "$WORK/rates.json" \
    --output "$WORK/p18_out.json" --rejects "$WORK/p18_rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p18_au.ndjson" \
    --audit-log-rotate-bytes 1024 >/tmp/p18.out 2>/tmp/p18.err
rc=$?
ok=1
[ "$rc" = "2" ] || ok=0
expected='ingest: --audit-log-rotate-bytes: must be a positive integer >= 4096'
grep -Fq "$expected" /tmp/p18.err || ok=0
[ ! -e "$WORK/p18_out.json" ] || ok=0
[ ! -e "$WORK/p18_rej.txt" ]  || ok=0
[ ! -e "$WORK/p18_au.ndjson" ] || ok=0
record "rotate_flag_validation_low" "$ok" "rc=$rc err=$(cat /tmp/p18.err)"

# ---------- Phase 19: rotate_flag_requires_audit_log ----------
/app/eventq ingest --input-dir "$WORK/in_late" --rates "$WORK/rates.json" \
    --output "$WORK/p19_out.json" --rejects "$WORK/p19_rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log-rotate-bytes 8192 >/tmp/p19.out 2>/tmp/p19.err
rc=$?
ok=1
[ "$rc" = "2" ] || ok=0
expected='ingest: --audit-log-rotate-bytes requires --audit-log'
grep -Fq "$expected" /tmp/p19.err || ok=0
[ ! -e "$WORK/p19_out.json" ] || ok=0
[ ! -e "$WORK/p19_rej.txt" ]  || ok=0
record "rotate_flag_requires_audit_log" "$ok" "rc=$rc err=$(cat /tmp/p19.err)"

# ---------- Phase 20: rotate_basic_two_segments ----------
# Build a fixture whose audit log exceeds 4096 bytes so rotation splits it
# into >=2 segments at rotate_bytes=4096. Each accepted record renders to
# roughly 140 bytes; 200 events => ~28 KB of audit.
mkdir -p "$WORK/in_bulk"
python3 - <<'PY' > "$WORK/in_bulk/a.ndjson"
for i in range(200):
    hh = 10 + (i // 60) % 12
    mm = i % 60
    print('{"v":1,"id":"b%04d","ts":"2026-03-01T%02d:%02d:00Z","type":"purchase","user_id":"u1","amount":%.2f,"currency":"USD"}' % (i, hh, mm, 1 + i*0.01))
PY
mkdir -p "$WORK/p20"
/app/eventq ingest --input-dir "$WORK/in_bulk" --rates "$WORK/rates.json" \
    --output "$WORK/p20/out.json" --rejects "$WORK/p20/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p20/au.ndjson" \
    --audit-log-rotate-bytes 4096 >/tmp/p20.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
# Main file exists.
[ -e "$WORK/p20/au.ndjson" ] || { ok=0; echo "main audit log missing" >&2; }
# At least one rotated segment .1 exists.
[ -e "$WORK/p20/au.ndjson.1" ] || { ok=0; echo "rotated segment .1 missing" >&2; }
# Main file size should be <= rotate_bytes (4096).
main_sz=$(wc -c < "$WORK/p20/au.ndjson" 2>/dev/null || echo 0)
[ "$main_sz" -le 4096 ] || { ok=0; echo "main segment size $main_sz > 4096" >&2; }
# All segments are NDJSON (last byte is \n when non-empty).
last_char_main=$(tail -c 1 "$WORK/p20/au.ndjson" | od -An -c | tr -d ' ')
[ "$last_char_main" = "\\n" ] || { ok=0; echo "main does not end with newline: [$last_char_main]" >&2; }
last_char_1=$(tail -c 1 "$WORK/p20/au.ndjson.1" | od -An -c | tr -d ' ')
[ "$last_char_1" = "\\n" ] || { ok=0; echo ".1 does not end with newline: [$last_char_1]" >&2; }
# Rotated segment .1 must contain older (lower line numbers) records than main.
# Verify last line of .1's line number < first line of main.
first_line_main=$(head -n1 "$WORK/p20/au.ndjson" | python3 -c "import sys,json; print(json.loads(sys.stdin.read())['line'])")
last_line_1=$(tail -n1 "$WORK/p20/au.ndjson.1" | python3 -c "import sys,json; print(json.loads(sys.stdin.read())['line'])")
python3 -c "import sys; sys.exit(0 if int(sys.argv[1]) > int(sys.argv[2]) else 1)" "$first_line_main" "$last_line_1" \
    || { ok=0; echo "main first line $first_line_main not newer than .1 last line $last_line_1" >&2; }
# Total records across segments equals records with no rotation.
mkdir -p "$WORK/p20d"
/app/eventq ingest --input-dir "$WORK/in_bulk" --rates "$WORK/rates.json" \
    --output "$WORK/p20d/out.json" --rejects "$WORK/p20d/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p20d/au.ndjson" >/tmp/p20d.out 2>&1
total_rot=$(cat "$WORK/p20/au.ndjson"* | wc -l)
total_norot=$(wc -l < "$WORK/p20d/au.ndjson")
[ "$total_rot" = "$total_norot" ] || { ok=0; echo "record count mismatch rot=$total_rot norot=$total_norot" >&2; }
# Non-audit outputs must be identical to the non-rotated run.
cmp -s "$WORK/p20/out.json" "$WORK/p20d/out.json" || { ok=0; echo "out.json differs" >&2; }
cmp -s "$WORK/p20/rej.txt"  "$WORK/p20d/rej.txt"  || { ok=0; echo "rej.txt differs" >&2; }
# Concatenation of rotated (.1, .2, ..., main) in chronological order equals
# the non-rotated audit-log bytes.
segs=$(ls "$WORK/p20/au.ndjson".* 2>/dev/null | sort -t. -k3,3n)
cat $segs "$WORK/p20/au.ndjson" > "$WORK/p20_concat.ndjson"
cmp -s "$WORK/p20_concat.ndjson" "$WORK/p20d/au.ndjson" || { ok=0; echo "concat of segs != norot audit" >&2; }
record "rotate_basic_two_segments" "$ok" "rc=$rc main=$main_sz"

# ---------- Phase 21: rotate_digest_sha256_segments ----------
mkdir -p "$WORK/p21"
/app/eventq ingest --input-dir "$WORK/in_bulk" --rates "$WORK/rates.json" \
    --output "$WORK/p21/out.json" --rejects "$WORK/p21/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p21/au.ndjson" \
    --audit-log-digest "$WORK/p21/dig.json" \
    --audit-log-rotate-bytes 4096 >/tmp/p21.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p21/dig.json" "$WORK/p21/au.ndjson" <<'PY' > /tmp/p21py.out 2>&1
import json, os, hashlib, sys, collections
dig_path = sys.argv[1]
main_au = sys.argv[2]
d = json.load(open(dig_path), object_pairs_hook=collections.OrderedDict)
keys = list(d.keys())
# audit_log must be an array; sha256 must be absent; sha256_segments must be present.
assert isinstance(d["audit_log"], list), ("audit_log not array:", type(d["audit_log"]))
assert "sha256" not in keys, ("sha256 still present:", keys)
assert "sha256_segments" in keys, keys
# Array length matches segment count and order (newest first).
main_base = os.path.basename(main_au)
basenames = d["audit_log"]
assert basenames[0] == main_base, ("newest not first:", basenames)
# Remaining entries are <base>.1, <base>.2, ... in ascending numeric order.
for i, bn in enumerate(basenames[1:], start=1):
    assert bn == f"{main_base}.{i}", ("basename order wrong:", bn, i)
# sha256_segments same length and matches per-segment on-disk sha256.
segs = d["sha256_segments"]
assert isinstance(segs, list), type(segs)
assert len(segs) == len(basenames), (len(segs), len(basenames))
d_dir = os.path.dirname(main_au)
for bn, expected_hex in zip(basenames, segs):
    p = os.path.join(d_dir, bn)
    data = open(p, "rb").read()
    actual_hex = hashlib.sha256(data).hexdigest()
    assert actual_hex == expected_hex, (bn, actual_hex, expected_hex)
# Must have rotated into >=2 segments to exercise array form.
assert len(basenames) >= 2, ("expected >=2 segments, got", basenames)
print("OK")
PY
grep -q "^OK$" /tmp/p21py.out || ok=0
record "rotate_digest_sha256_segments" "$ok" "rc=$rc $(cat /tmp/p21py.out)"

# ---------- Phase 22: rotate_no_flag_backcompat ----------
# Without --audit-log-rotate-bytes, digest bytes are byte-for-byte equal to
# the pre-rotation shape (jobs_24 output): audit_log is a single string,
# sha256 is a single hex string, no sha256_segments key, and main audit
# file is the sole NDJSON file on disk.
mkdir -p "$WORK/p22"
/app/eventq ingest --input-dir "$WORK/in_late" --rates "$WORK/rates.json" \
    --output "$WORK/p22/out.json" --rejects "$WORK/p22/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p22/au.ndjson" \
    --audit-log-digest "$WORK/p22/dig.json" >/tmp/p22.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p22/dig.json" <<'PY' > /tmp/p22py.out 2>&1
import json, sys, collections
d = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
keys = list(d.keys())
# audit_log must be a plain string, sha256 must be a plain hex string.
assert isinstance(d["audit_log"], str), ("audit_log not string:", type(d["audit_log"]))
assert isinstance(d["sha256"], str), ("sha256 not string:", type(d["sha256"]))
assert len(d["sha256"]) == 64, d["sha256"]
assert "sha256_segments" not in keys, ("sha256_segments leaked:", keys)
# The value ends with a trailing newline per Round 3 spec for single-file form.
print("OK")
PY
grep -q "^OK$" /tmp/p22py.out || ok=0
# No rotated segment files were created.
[ ! -e "$WORK/p22/au.ndjson.1" ] || { ok=0; echo "unexpected .1 segment" >&2; }
# Compare byte-for-byte with a second baseline run (stability + jobs_24 parity
# is exercised on the digest shape only; absolute bytes depend on sha256).
mkdir -p "$WORK/p22b"
/app/eventq ingest --input-dir "$WORK/in_late" --rates "$WORK/rates.json" \
    --output "$WORK/p22b/out.json" --rejects "$WORK/p22b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p22b/au.ndjson" \
    --audit-log-digest "$WORK/p22b/dig.json" >/tmp/p22b.out 2>&1
rc2=$?
[ "$rc2" = "0" ] || ok=0
cmp -s "$WORK/p22/dig.json"  "$WORK/p22b/dig.json"  || { ok=0; echo "dig differs between runs" >&2; }
cmp -s "$WORK/p22/au.ndjson" "$WORK/p22b/au.ndjson" || { ok=0; echo "au differs between runs" >&2; }
record "rotate_no_flag_backcompat" "$ok" "rc=$rc $(cat /tmp/p22py.out)"

# ---------- Phase 22b: rotate_manifest_tracks_main_segment_only ----------
# Under rotation, manifest/signature remain defined: manifest outputs.audit_log
# describes only the main --audit-log path (newest segment), while rotated side
# segments are not listed as separate manifest outputs.
mkdir -p "$WORK/p22m"
/app/eventq ingest --input-dir "$WORK/in_bulk" --rates "$WORK/rates.json" \
    --output "$WORK/p22m/out.json" --rejects "$WORK/p22m/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --audit-log "$WORK/p22m/au.ndjson" \
    --audit-log-digest "$WORK/p22m/dig.json" \
    --audit-log-rotate-bytes 4096 \
    --out-parquet-manifest "$WORK/p22m/manifest.json" \
    --manifest-signature "$WORK/p22m/sig.json" >/tmp/p22m.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p22m/manifest.json" "$WORK/p22m/sig.json" "$WORK/p22m/au.ndjson" "$WORK/p22m/dig.json" <<'PY' > /tmp/p22mpy.out 2>&1
import json, sys, os, hashlib, collections
mpath, spath, aupath, digpath = sys.argv[1:]
mtxt = open(mpath).read()
m = json.loads(mtxt, object_pairs_hook=collections.OrderedDict)
outs = m["outputs"]
assert outs["audit_log"]["path"] == os.path.basename(aupath), outs["audit_log"]
adata = open(aupath, "rb").read()
assert outs["audit_log"]["bytes"] == len(adata), outs["audit_log"]
assert outs["audit_log"]["sha256"] == hashlib.sha256(adata).hexdigest(), outs["audit_log"]
assert outs["audit_log"]["sha256_short"] == outs["audit_log"]["sha256"][:12], outs["audit_log"]
ddata = open(digpath, "rb").read()
assert outs["audit_digest"]["path"] == os.path.basename(digpath), outs["audit_digest"]
assert outs["audit_digest"]["bytes"] == len(ddata), outs["audit_digest"]
assert outs["audit_digest"]["sha256"] == hashlib.sha256(ddata).hexdigest(), outs["audit_digest"]
assert outs["audit_digest"]["sha256_short"] == outs["audit_digest"]["sha256"][:12], outs["audit_digest"]
assert os.path.exists(aupath + ".1"), "expected rotated side segment"
assert '"au.ndjson.1"' not in mtxt, "rotated side segment should not be a separate manifest output"
s = json.load(open(spath), object_pairs_hook=collections.OrderedDict)
mbytes = open(mpath, "rb").read()
assert s["manifest_path"] == os.path.basename(mpath), s
assert s["manifest_sha256"] == hashlib.sha256(mbytes).hexdigest(), s
assert s["manifest_bytes"] == len(mbytes), s
print("OK")
PY
grep -q "^OK$" /tmp/p22mpy.out || ok=0
record "rotate_manifest_tracks_main_segment_only" "$ok" "rc=$rc $(cat /tmp/p22mpy.out)"

# ---------- Phase 23: pending_has_first_seen_epoch ----------
# Produce a pending purchase (purchase with no chargeback) and verify
# state-out JSON carries first_seen_epoch integer immediately after ts.
mkdir -p "$WORK/in_p23"
cat > "$WORK/in_p23/a.ndjson" <<'EOF'
{"v":1,"id":"pp1","ts":"2026-03-01T08:00:00Z","type":"purchase","user_id":"u9","amount":15.00,"currency":"USD"}
EOF
mkdir -p "$WORK/p23"
/app/eventq ingest --input-dir "$WORK/in_p23" --rates "$WORK/rates.json" \
    --output "$WORK/p23/out.json" --rejects "$WORK/p23/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p23/state.json" >/tmp/p23.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p23/state.json" <<'PY' > /tmp/p23py.out 2>&1
import json, collections, sys, re
raw = open(sys.argv[1]).read()
d = json.loads(raw, object_pairs_hook=collections.OrderedDict)
pp = d["pending_purchases"]
assert len(pp) >= 1, ("no pending entries:", pp)
entry = pp[0]
keys = list(entry.keys())
# first_seen_epoch must be present.
assert "first_seen_epoch" in keys, ("missing first_seen_epoch:", keys)
# Position: immediately after ts.
i_ts = keys.index("ts")
i_fse = keys.index("first_seen_epoch")
assert i_fse == i_ts + 1, ("first_seen_epoch not right after ts:", keys)
# Integer type, not bool.
assert isinstance(entry["first_seen_epoch"], int) and not isinstance(entry["first_seen_epoch"], bool), entry
# Value = unix seconds from ts (2026-03-01T08:00:00Z -> 1772524800).
import calendar, time
tm = time.strptime(entry["ts"], "%Y-%m-%dT%H:%M:%SZ")
assert entry["first_seen_epoch"] == calendar.timegm(tm), (entry, calendar.timegm(tm))
print("OK")
PY
grep -q "^OK$" /tmp/p23py.out || ok=0
record "pending_has_first_seen_epoch" "$ok" "rc=$rc $(cat /tmp/p23py.out)"

# ---------- Phase 24: legacy_state_loads_without_key ----------
# Hand-craft a legacy state.json that lacks first_seen_epoch on pending entries;
# load it by default (no --state-strict). Run should succeed and emitted
# state-out gains the key.
mkdir -p "$WORK/p24"
cat > "$WORK/p24/state_in.json" <<'EOF'
{
  "version": 1,
  "watermark": {
    "has_max": true,
    "max_ts": "2026-03-01T08:00:00Z"
  },
  "seen_ids": [
    "pp1"
  ],
  "pending_purchases": [
    {
      "id": "pp1",
      "ts": "2026-03-01T08:00:00Z",
      "user": "u9",
      "usd": 15.00,
      "origin_run": 1
    }
  ],
  "open_sessions": [],
  "run_index": 1
}
EOF
# Feed an empty input dir (legal if there's at least one file; create a
# trivial unrelated file that parses but produces nothing).
mkdir -p "$WORK/in_p24"
cat > "$WORK/in_p24/a.ndjson" <<'EOF'
{"v":1,"id":"other1","ts":"2026-03-01T09:00:00Z","type":"login","user_id":"u9"}
EOF
/app/eventq ingest --input-dir "$WORK/in_p24" --rates "$WORK/rates.json" \
    --output "$WORK/p24/out.json" --rejects "$WORK/p24/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-in "$WORK/p24/state_in.json" \
    --state-out "$WORK/p24/state_out.json" >/tmp/p24.out 2>/tmp/p24.err
rc=$?
ok=1
[ "$rc" = "0" ] || { ok=0; echo "exit=$rc err=$(cat /tmp/p24.err)" >&2; }
python3 - "$WORK/p24/state_out.json" <<'PY' > /tmp/p24py.out 2>&1
import json, collections, sys, calendar, time
d = json.load(open(sys.argv[1]), object_pairs_hook=collections.OrderedDict)
pp = d["pending_purchases"]
assert len(pp) >= 1, pp
e = pp[0]
keys = list(e.keys())
assert "first_seen_epoch" in keys, keys
i_ts = keys.index("ts")
i_fse = keys.index("first_seen_epoch")
assert i_fse == i_ts + 1, keys
tm = time.strptime(e["ts"], "%Y-%m-%dT%H:%M:%SZ")
assert e["first_seen_epoch"] == calendar.timegm(tm), e
print("OK")
PY
grep -q "^OK$" /tmp/p24py.out || ok=0
record "legacy_state_loads_without_key" "$ok" "rc=$rc $(cat /tmp/p24py.out)"

# ---------- Phase 25: strict_mode_rejects_legacy_state ----------
# Same legacy state + --state-strict => exit 2 + exact stderr.
/app/eventq ingest --input-dir "$WORK/in_p24" --rates "$WORK/rates.json" \
    --output "$WORK/p25_out.json" --rejects "$WORK/p25_rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-in "$WORK/p24/state_in.json" \
    --state-out "$WORK/p25_state_out.json" \
    --state-strict >/tmp/p25.out 2>/tmp/p25.err
rc=$?
ok=1
[ "$rc" = "2" ] || ok=0
expected='ingest: --state-strict: state pending entry missing first_seen_epoch'
grep -Fq "$expected" /tmp/p25.err || ok=0
record "strict_mode_rejects_legacy_state" "$ok" "rc=$rc err=$(cat /tmp/p25.err)"

# ---------- Phase 26: first_seen_epoch_determinism ----------
# Two state-emitting runs produce byte-identical state-out.
mkdir -p "$WORK/p26a" "$WORK/p26b"
run_det26() {
    local dst="$1"
    /app/eventq ingest --input-dir "$WORK/in_p23" --rates "$WORK/rates.json" \
        --output "$dst/out.json" --rejects "$dst/rej.txt" \
        --session-gap 1800 --watermark-lag 60 \
        --state-out "$dst/state.json"
}
run_det26 "$WORK/p26a" >/tmp/p26a.out 2>&1
rc1=$?
sleep 1
run_det26 "$WORK/p26b" >/tmp/p26b.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
cmp -s "$WORK/p26a/state.json" "$WORK/p26b/state.json" || { ok=0; echo "state.json differs across runs" >&2; }
record "first_seen_epoch_determinism" "$ok" "rc1=$rc1 rc2=$rc2"

# ---------- Tally ----------
TOTAL=$((PASS+FAIL))
if [ "$TOTAL" = "0" ]; then
    echo "no phases executed"
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi
echo "passed $PASS / $TOTAL"
if [ "$FAIL" = "0" ]; then
    echo "1.0" > /logs/verifier/reward.txt
    exit 0
else
    printf '%s\n' "${FAILED[@]}"
    if [ "$PASS" -eq "$TOTAL" ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
    exit 0
fi
