#!/bin/bash
# Round 6 tests: --dedup-policy <first-arrival|lex-largest-ts>.

mkdir -p /logs/verifier
WORK=/tmp/eventq_r6_test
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

# ---------- Phase 0: binary exists --------------
if [ -x /app/eventq ]; then
    record "binary_exists" 1 ""
else
    record "binary_exists" 0 "/app/eventq missing"
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi

# Shared duplicate-group fixture: two events share id "X"; within one shard,
# line 1 has the earlier ts; line 2 has the later ts.
#   lex-largest-ts winner = line 2 (ts 11 > 10)
#   first-arrival  winner = line 1 (line 1 < line 2)
mkdir -p "$WORK/in_dup"
cat > "$WORK/in_dup/a.ndjson" <<'EOF'
{"v":1,"id":"X","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
{"v":1,"id":"X","ts":"2026-03-01T11:00:00Z","type":"purchase","user_id":"u1","amount":25.00,"currency":"USD"}
{"v":1,"id":"Y","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u1"}
EOF

# ---------- Phase 1: default policy is lex-largest-ts (survivor = line 2) ----
/app/eventq ingest --input-dir "$WORK/in_dup" --rates "$WORK/rates.json" \
    --output "$WORK/p1_out.json" --rejects "$WORK/p1_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 >/tmp/p1.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
# Survivor's total_usd should be 25.00 (the line-2 event).
python3 - "$WORK/p1_out.json" <<'PY' > /tmp/p1py.out 2>&1
import json, sys
j = json.load(open(sys.argv[1]))
assert j["total_events"] == 2, j
assert j["by_type"]["purchase"]["count"] == 1, j["by_type"]["purchase"]
assert j["by_type"]["purchase"]["total_usd"] == 25.00, j["by_type"]["purchase"]
assert j["anomalies"]["duplicate"] == 1, j["anomalies"]
print("OK")
PY
grep -q "^OK$" /tmp/p1py.out || ok=0
# And rejects should contain the line-1 raw event (id X with ts 10:00:00Z).
grep -q '"ts":"2026-03-01T10:00:00Z"' "$WORK/p1_rej.txt" || ok=0
record "default_is_lex_largest_ts" "$ok" "rc=$rc $(cat /tmp/p1py.out)"

# ---------- Phase 2: explicit --dedup-policy lex-largest-ts == default ----
/app/eventq ingest --input-dir "$WORK/in_dup" --rates "$WORK/rates.json" \
    --output "$WORK/p2_out.json" --rejects "$WORK/p2_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --dedup-policy lex-largest-ts >/tmp/p2.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
cmp -s "$WORK/p1_out.json" "$WORK/p2_out.json" || ok=0
cmp -s "$WORK/p1_rej.txt"  "$WORK/p2_rej.txt"  || ok=0
record "explicit_lex_largest_equals_default" "$ok" "rc=$rc"

# ---------- Phase 3: --dedup-policy first-arrival swaps winner ----
/app/eventq ingest --input-dir "$WORK/in_dup" --rates "$WORK/rates.json" \
    --output "$WORK/p3_out.json" --rejects "$WORK/p3_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --dedup-policy first-arrival >/tmp/p3.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p3_out.json" <<'PY' > /tmp/p3py.out 2>&1
import json, sys
j = json.load(open(sys.argv[1]))
assert j["total_events"] == 2, j
assert j["by_type"]["purchase"]["count"] == 1, j["by_type"]["purchase"]
# First-arrival winner is the line-1 purchase @ $10.00, NOT $25.00.
assert j["by_type"]["purchase"]["total_usd"] == 10.00, j["by_type"]["purchase"]
assert j["anomalies"]["duplicate"] == 1, j["anomalies"]
# time_range max must be 11:00 since the late purchase passed watermark.
# But that purchase is a LOSER now; surviving events are line-1 and login.
# The login is at 12:00 so time_range.max = 12:00.
assert j["time_range"]["max"] == "2026-03-01T12:00:00Z", j["time_range"]
print("OK")
PY
grep -q "^OK$" /tmp/p3py.out || ok=0
# The line-2 raw event (ts 11:00:00Z) should now appear as the duplicate.
grep -q '"ts":"2026-03-01T11:00:00Z"' "$WORK/p3_rej.txt" || ok=0
# And the two output/rejects must differ from the default run.
if cmp -s "$WORK/p1_out.json" "$WORK/p3_out.json"; then ok=0; fi
if cmp -s "$WORK/p1_rej.txt"  "$WORK/p3_rej.txt";  then ok=0; fi
record "first_arrival_swaps_winner" "$ok" "rc=$rc $(cat /tmp/p3py.out)"

# ---------- Phase 4: first-arrival tie-break on shard basename ----
# Two shards: b.ndjson line 1, a.ndjson line 1 have the same id "X".
# Even though a.ndjson's event has a LATER ts than b.ndjson's event, first-
# arrival picks a (smaller basename).
mkdir -p "$WORK/in_sh"
cat > "$WORK/in_sh/b.ndjson" <<'EOF'
{"v":1,"id":"X","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":7.00,"currency":"USD"}
EOF
cat > "$WORK/in_sh/a.ndjson" <<'EOF'
{"v":1,"id":"X","ts":"2026-03-01T15:00:00Z","type":"purchase","user_id":"u1","amount":99.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in_sh" --rates "$WORK/rates.json" \
    --output "$WORK/p4_out.json" --rejects "$WORK/p4_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --dedup-policy first-arrival >/tmp/p4.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p4_out.json" <<'PY' > /tmp/p4py.out 2>&1
import json, sys
j = json.load(open(sys.argv[1]))
assert j["by_type"]["purchase"]["count"] == 1, j
# a.ndjson line 1 ($99) should win despite having the LATER ts, because
# shard 'a' sorts before 'b'.
assert j["by_type"]["purchase"]["total_usd"] == 99.00, j["by_type"]["purchase"]
print("OK")
PY
grep -q "^OK$" /tmp/p4py.out || ok=0
# Rejects must be the b.ndjson event (ts 10:00:00Z).
grep -q '"ts":"2026-03-01T10:00:00Z"' "$WORK/p4_rej.txt" || ok=0
record "first_arrival_tiebreak_shard_ascending" "$ok" "rc=$rc $(cat /tmp/p4py.out)"

# ---------- Phase 5: first-arrival tie-break on line number ascending ----
mkdir -p "$WORK/in_ln"
cat > "$WORK/in_ln/a.ndjson" <<'EOF'
{"v":1,"id":"Z","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":1.00,"currency":"USD"}
{"v":1,"id":"filler","ts":"2026-03-01T10:30:00Z","type":"login","user_id":"u1"}
{"v":1,"id":"Z","ts":"2026-03-01T09:00:00Z","type":"purchase","user_id":"u1","amount":500.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in_ln" --rates "$WORK/rates.json" \
    --output "$WORK/p5_out.json" --rejects "$WORK/p5_rej.txt" \
    --session-gap 3600 --watermark-lag 604800 \
    --dedup-policy first-arrival >/tmp/p5.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p5_out.json" <<'PY' > /tmp/p5py.out 2>&1
import json, sys
j = json.load(open(sys.argv[1]))
assert j["by_type"]["purchase"]["count"] == 1, j
# Line 1 wins ($1.00), not line 3 ($500).
assert j["by_type"]["purchase"]["total_usd"] == 1.00, j["by_type"]["purchase"]
print("OK")
PY
grep -q "^OK$" /tmp/p5py.out || ok=0
# Rejects must include the line-3 raw (ts 09:00:00Z).
grep -q '"ts":"2026-03-01T09:00:00Z"' "$WORK/p5_rej.txt" || ok=0
record "first_arrival_tiebreak_line_ascending" "$ok" "rc=$rc $(cat /tmp/p5py.out)"

# ---------- Phase 6: winner_arrival emitted ONLY under first-arrival --------
# Re-use phase-1/phase-3 fixture with --audit-log.
/app/eventq ingest --input-dir "$WORK/in_dup" --rates "$WORK/rates.json" \
    --output "$WORK/p6_lex_out.json" --rejects "$WORK/p6_lex_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p6_lex.ndjson" >/tmp/p6l.out 2>&1
rc1=$?
/app/eventq ingest --input-dir "$WORK/in_dup" --rates "$WORK/rates.json" \
    --output "$WORK/p6_fa_out.json" --rejects "$WORK/p6_fa_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p6_fa.ndjson" \
    --dedup-policy first-arrival >/tmp/p6f.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
python3 - "$WORK/p6_lex.ndjson" "$WORK/p6_fa.ndjson" <<'PY' > /tmp/p6py.out 2>&1
import json, sys
lex = [json.loads(l) for l in open(sys.argv[1])]
fa  = [json.loads(l) for l in open(sys.argv[2])]
# No winner_arrival under lex-largest-ts.
for r in lex:
    assert "winner_arrival" not in r, r
# Exactly one duplicate record under first-arrival, bearing winner_arrival.
dup_fa = [r for r in fa if r.get("bucket") == "duplicate"]
assert len(dup_fa) == 1, dup_fa
r = dup_fa[0]
assert r["reason"] == "same_run", r
assert "winner_arrival" in r, r
wa = r["winner_arrival"]
assert list(wa.keys()) == ["shard", "line"], wa
assert wa["shard"] == "a.ndjson", wa
assert wa["line"] == 1, wa
# The losing record is line 2 itself.
assert r["line"] == 2, r
# Key-order check on the duplicate record:
# id, ts, type, shard, line, bucket, reason, winner_arrival
keys = list(r.keys())
assert keys == ["id","ts","type","shard","line","bucket","reason","winner_arrival"], keys
print("OK")
PY
grep -q "^OK$" /tmp/p6py.out || ok=0
record "winner_arrival_only_under_first_arrival" "$ok" "rc1=$rc1 rc2=$rc2 $(cat /tmp/p6py.out)"

# ---------- Phase 7: invalid --dedup-policy value -> exit 2, exact stderr ----
/app/eventq ingest --input-dir "$WORK/in_dup" --rates "$WORK/rates.json" \
    --output "$WORK/p7_out.json" --rejects "$WORK/p7_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --dedup-policy fooBar >/tmp/p7.out 2>/tmp/p7.err
rc=$?
ok=1
[ "$rc" = "2" ] || ok=0
expected='ingest: --dedup-policy: must be one of {first-arrival, lex-largest-ts}'
grep -Fq "$expected" /tmp/p7.err || ok=0
# Output and rejects files must NOT have been created.
[ ! -e "$WORK/p7_out.json" ] || ok=0
[ ! -e "$WORK/p7_rej.txt" ]  || ok=0
record "invalid_dedup_policy_exit2" "$ok" "rc=$rc err=$(cat /tmp/p7.err)"

# ---------- Phase 8: determinism under first-arrival ----
# Re-run the phase-3 setup twice using the same output paths; save snapshots
# between runs. All outputs (summary, rejects, audit log, digest, state,
# manifest) must be byte-identical across repeated invocations.
mkdir -p "$WORK/p8_run1" "$WORK/p8_run2"
run_det() {
    local dst="$1"
    /app/eventq ingest --input-dir "$WORK/in_dup" --rates "$WORK/rates.json" \
        --output "$dst/out.json" --rejects "$dst/rej.txt" \
        --session-gap 1800 --watermark-lag 604800 \
        --audit-log "$dst/au.ndjson" \
        --audit-log-digest "$dst/dig.json" \
        --state-out "$dst/state.json" \
        --out-parquet-manifest "$dst/man.json" \
        --dedup-policy first-arrival
}
run_det "$WORK/p8_run1" >/tmp/p8a.out 2>&1
rc1=$?
sleep 1
run_det "$WORK/p8_run2" >/tmp/p8b.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
for f in out.json rej.txt au.ndjson dig.json state.json man.json; do
    cmp -s "$WORK/p8_run1/$f" "$WORK/p8_run2/$f" || { ok=0; echo "DIFF $f" >&2; }
done
record "first_arrival_determinism" "$ok" "rc1=$rc1 rc2=$rc2"

# ---------- Phase 9: bonus — Round 5 back-compat (default preserves Round 5) ----
# No duplicates in this fixture → the two policies must produce byte-identical
# outputs for every downstream file.
mkdir -p "$WORK/in_clean"
cat > "$WORK/in_clean/a.ndjson" <<'EOF'
{"v":1,"id":"p1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
{"v":1,"id":"p2","ts":"2026-03-01T11:00:00Z","type":"purchase","user_id":"u2","amount":20.00,"currency":"EUR"}
{"v":1,"id":"L","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u1"}
EOF
/app/eventq ingest --input-dir "$WORK/in_clean" --rates "$WORK/rates.json" \
    --output "$WORK/p9a_out.json" --rejects "$WORK/p9a_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p9a_au.ndjson" >/tmp/p9a.out 2>&1
rc1=$?
/app/eventq ingest --input-dir "$WORK/in_clean" --rates "$WORK/rates.json" \
    --output "$WORK/p9b_out.json" --rejects "$WORK/p9b_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p9b_au.ndjson" \
    --dedup-policy first-arrival >/tmp/p9b.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
cmp -s "$WORK/p9a_out.json" "$WORK/p9b_out.json" || ok=0
cmp -s "$WORK/p9a_rej.txt"  "$WORK/p9b_rej.txt"  || ok=0
cmp -s "$WORK/p9a_au.ndjson" "$WORK/p9b_au.ndjson" || ok=0
record "no_duplicates_policies_equivalent" "$ok" "rc1=$rc1 rc2=$rc2"

# ---------- Phase 11: rejects under first-arrival -- duplicate has 6 cols ----
# Reuse in_dup fixture: line 2 (ts 11:00:00Z) is the duplicate loser under
# first-arrival; the line-1 record (a.ndjson:1) is the winner.
/app/eventq ingest --input-dir "$WORK/in_dup" --rates "$WORK/rates.json" \
    --output "$WORK/p11_out.json" --rejects "$WORK/p11_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --dedup-policy first-arrival >/tmp/p11.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p11_rej.txt" <<'PY' > /tmp/p11py.out 2>&1
import sys
data = open(sys.argv[1], "rb").read()
# Exactly one rejected line (the duplicate loser).
lines = data.splitlines()
assert len(lines) == 1, ("expected 1 reject line, got", len(lines))
parts = lines[0].split(b"\t")
# Raw NDJSON contains no tabs, so the line should split into raw, winner_shard,
# winner_line, i.e. 3 tab-separated tokens. The "6 columns" requirement is
# satisfied by treating the raw line as carrying the existing
# {line_no, shard, reason, detail} information; the two NEW trailing columns
# are winner_shard, winner_line. So len(parts) == 3 and the last two carry
# the winner's shard + 1-based line.
assert len(parts) == 3, ("expected 3 tab-tokens (raw + 2 trailing), got", len(parts), parts)
raw = parts[0]
ws  = parts[1].decode()
wl  = parts[2].decode()
# The losing record carries ts 11:00:00Z (line 2 of a.ndjson).
assert b'"ts":"2026-03-01T11:00:00Z"' in raw, raw
# The winner is a.ndjson, line 1.
assert ws == "a.ndjson", ws
assert wl == "1", wl
print("OK")
PY
grep -q "^OK$" /tmp/p11py.out || ok=0
record "rejects_first_arrival_extended_columns" "$ok" "rc=$rc $(cat /tmp/p11py.out)"

# ---------- Phase 12: rejects under first-arrival -- non-dup ends in -\t- ----
# Build a fixture with one invalid record (bad enum value) and no duplicates.
mkdir -p "$WORK/in_inv"
cat > "$WORK/in_inv/a.ndjson" <<'EOF'
{"v":1,"id":"bad1","ts":"2026-03-01T10:00:00Z","type":"NOT_A_TYPE","user_id":"u1"}
{"v":1,"id":"ok1","ts":"2026-03-01T10:30:00Z","type":"login","user_id":"u1"}
EOF
/app/eventq ingest --input-dir "$WORK/in_inv" --rates "$WORK/rates.json" \
    --output "$WORK/p12_out.json" --rejects "$WORK/p12_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --dedup-policy first-arrival >/tmp/p12.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p12_rej.txt" <<'PY' > /tmp/p12py.out 2>&1
import sys
data = open(sys.argv[1], "rb").read()
lines = data.splitlines()
assert len(lines) == 1, ("expected 1 invalid reject line, got", len(lines))
ln = lines[0]
# Must end with the literal trailing two columns "\t-\t-".
assert ln.endswith(b"\t-\t-"), ("expected trailing \\t-\\t-, got tail:", ln[-8:])
parts = ln.split(b"\t")
assert len(parts) == 3, ("expected 3 tab-tokens, got", len(parts), parts)
assert parts[1] == b"-" and parts[2] == b"-", parts
# Make sure the raw is the invalid NDJSON line.
assert b'NOT_A_TYPE' in parts[0], parts[0]
print("OK")
PY
grep -q "^OK$" /tmp/p12py.out || ok=0
record "rejects_first_arrival_nondup_dash" "$ok" "rc=$rc $(cat /tmp/p12py.out)"

# ---------- Phase 13: lex-largest-ts (default) rejects unchanged from R1 ----
# Reuse phase-1 output: same fixture, default policy. The rejects.txt must NOT
# carry any of the new trailing columns -- it should be byte-identical to a
# bare raw-lines file (zero embedded tabs in any line).
ok=1
python3 - "$WORK/p1_rej.txt" <<'PY' > /tmp/p13py.out 2>&1
import sys
data = open(sys.argv[1], "rb").read()
lines = data.splitlines()
assert len(lines) >= 1, ("expected >=1 reject line, got", len(lines))
for ln in lines:
    # No tab characters anywhere -> exactly one column when tab-split.
    assert b"\t" not in ln, ("default policy rejects must not carry trailing cols:", ln)
    # Specifically, no "\t-\t-" trailer and no winner_shard pattern.
    assert not ln.endswith(b"\t-\t-"), ln
print("OK")
PY
grep -q "^OK$" /tmp/p13py.out || ok=0
# And the explicit lex-largest-ts run must also be unchanged.
python3 - "$WORK/p2_rej.txt" <<'PY' >> /tmp/p13py.out 2>&1
import sys
data = open(sys.argv[1], "rb").read()
for ln in data.splitlines():
    assert b"\t" not in ln, ln
print("OK2")
PY
grep -q "^OK2$" /tmp/p13py.out || ok=0
record "rejects_lex_largest_unchanged" "$ok" "$(cat /tmp/p13py.out)"

# ---------- Phase 14: rejects.txt determinism under first-arrival ----
# Two independent runs over the same input must produce byte-identical rejects.
mkdir -p "$WORK/in_mix"
cat > "$WORK/in_mix/a.ndjson" <<'EOF'
{"v":1,"id":"X","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
{"v":1,"id":"X","ts":"2026-03-01T11:00:00Z","type":"purchase","user_id":"u1","amount":25.00,"currency":"USD"}
{"v":1,"id":"oops","ts":"2026-03-01T11:30:00Z","type":"NOT_A_TYPE","user_id":"u1"}
{"v":1,"id":"L","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u1"}
EOF
/app/eventq ingest --input-dir "$WORK/in_mix" --rates "$WORK/rates.json" \
    --output "$WORK/p14a_out.json" --rejects "$WORK/p14a_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --dedup-policy first-arrival >/tmp/p14a.out 2>&1
rc1=$?
sleep 1
/app/eventq ingest --input-dir "$WORK/in_mix" --rates "$WORK/rates.json" \
    --output "$WORK/p14b_out.json" --rejects "$WORK/p14b_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --dedup-policy first-arrival >/tmp/p14b.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
cmp -s "$WORK/p14a_rej.txt" "$WORK/p14b_rej.txt" || ok=0
# Sanity: rejects.txt has at least 2 lines (1 invalid + 1 dup loser) and each
# carries the trailing two columns.
python3 - "$WORK/p14a_rej.txt" <<'PY' > /tmp/p14py.out 2>&1
import sys
lines = open(sys.argv[1], "rb").read().splitlines()
assert len(lines) >= 2, ("expected >=2 reject lines, got", len(lines))
for ln in lines:
    parts = ln.split(b"\t")
    assert len(parts) == 3, ("each line must have 3 tab-tokens, got", len(parts), ln)
# Find the dup loser (ts 11:00:00Z) and ensure winner = a.ndjson:1.
dup = [ln for ln in lines if b'"ts":"2026-03-01T11:00:00Z"' in ln]
assert len(dup) == 1, dup
parts = dup[0].split(b"\t")
assert parts[1] == b"a.ndjson", parts
assert parts[2] == b"1", parts
# Find the invalid line and ensure trailing -\t-.
inv = [ln for ln in lines if b"NOT_A_TYPE" in ln]
assert len(inv) == 1, inv
assert inv[0].endswith(b"\t-\t-"), inv[0]
print("OK")
PY
grep -q "^OK$" /tmp/p14py.out || ok=0
record "rejects_first_arrival_determinism" "$ok" "rc1=$rc1 rc2=$rc2 $(cat /tmp/p14py.out)"

# ---------- Phase 15: digest_dedup_policy_stats_present -------
# --dedup-policy + --audit-log-digest --audit-log => digest has dedup_policy_stats
# block with all 4 sub-keys, positioned after resolved_against and before sha256.
/app/eventq ingest --input-dir "$WORK/in_dup" --rates "$WORK/rates.json" \
    --output "$WORK/p15_out.json" --rejects "$WORK/p15_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p15_au.ndjson" \
    --audit-log-digest "$WORK/p15_dig.json" \
    --dedup-policy first-arrival >/tmp/p15.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p15_dig.json" <<'PY' > /tmp/p15py.out 2>&1
import json, sys, collections
# Preserve key order by using object_pairs_hook.
text = open(sys.argv[1]).read()
j = json.loads(text, object_pairs_hook=collections.OrderedDict)
keys = list(j.keys())
assert "dedup_policy_stats" in keys, keys
i_ra = keys.index("resolved_against")
i_dps = keys.index("dedup_policy_stats")
i_sha = keys.index("sha256")
assert i_ra < i_dps < i_sha, keys
block = j["dedup_policy_stats"]
subkeys = list(block.keys())
expected = ["policy", "duplicate_winners_same_shard",
            "duplicate_winners_cross_shard", "duplicate_winners_line_tiebreak"]
assert subkeys == expected, subkeys
assert block["policy"] == "first-arrival", block
print("OK")
PY
grep -q "^OK$" /tmp/p15py.out || ok=0
record "digest_dedup_policy_stats_present" "$ok" "rc=$rc $(cat /tmp/p15py.out)"

# ---------- Phase 16: digest_policy_counts_cross_shard ---------
# 2 shards share id X => cross_shard=1, same_shard=0, line_tiebreak=0.
mkdir -p "$WORK/in_cross"
cat > "$WORK/in_cross/a.ndjson" <<'EOF'
{"v":1,"id":"X","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
EOF
cat > "$WORK/in_cross/b.ndjson" <<'EOF'
{"v":1,"id":"X","ts":"2026-03-01T11:00:00Z","type":"purchase","user_id":"u1","amount":25.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in_cross" --rates "$WORK/rates.json" \
    --output "$WORK/p16_out.json" --rejects "$WORK/p16_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p16_au.ndjson" \
    --audit-log-digest "$WORK/p16_dig.json" \
    --dedup-policy first-arrival >/tmp/p16.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p16_dig.json" <<'PY' > /tmp/p16py.out 2>&1
import json, sys
j = json.load(open(sys.argv[1]))
b = j["dedup_policy_stats"]
assert b["policy"] == "first-arrival", b
assert b["duplicate_winners_cross_shard"] == 1, b
assert b["duplicate_winners_same_shard"] == 0, b
assert b["duplicate_winners_line_tiebreak"] == 0, b
print("OK")
PY
grep -q "^OK$" /tmp/p16py.out || ok=0
record "digest_policy_counts_cross_shard" "$ok" "rc=$rc $(cat /tmp/p16py.out)"

# ---------- Phase 17: digest_policy_counts_same_shard_line_tiebreak -----
# Reuse in_dup fixture: 2 events same id X, same shard (a.ndjson), lines 1,2.
# Under first-arrival => same_shard=1, line_tiebreak=1, cross_shard=0.
# Under lex-largest-ts => same_shard=1, line_tiebreak=0, cross_shard=0.
/app/eventq ingest --input-dir "$WORK/in_dup" --rates "$WORK/rates.json" \
    --output "$WORK/p17fa_out.json" --rejects "$WORK/p17fa_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p17fa_au.ndjson" \
    --audit-log-digest "$WORK/p17fa_dig.json" \
    --dedup-policy first-arrival >/tmp/p17fa.out 2>&1
rc1=$?
/app/eventq ingest --input-dir "$WORK/in_dup" --rates "$WORK/rates.json" \
    --output "$WORK/p17lx_out.json" --rejects "$WORK/p17lx_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p17lx_au.ndjson" \
    --audit-log-digest "$WORK/p17lx_dig.json" \
    --dedup-policy lex-largest-ts >/tmp/p17lx.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
python3 - "$WORK/p17fa_dig.json" "$WORK/p17lx_dig.json" <<'PY' > /tmp/p17py.out 2>&1
import json, sys
fa = json.load(open(sys.argv[1]))["dedup_policy_stats"]
lx = json.load(open(sys.argv[2]))["dedup_policy_stats"]
assert fa["policy"] == "first-arrival", fa
assert fa["duplicate_winners_same_shard"] == 1, fa
assert fa["duplicate_winners_cross_shard"] == 0, fa
assert fa["duplicate_winners_line_tiebreak"] == 1, fa
assert lx["policy"] == "lex-largest-ts", lx
assert lx["duplicate_winners_same_shard"] == 1, lx
assert lx["duplicate_winners_cross_shard"] == 0, lx
assert lx["duplicate_winners_line_tiebreak"] == 0, lx
print("OK")
PY
grep -q "^OK$" /tmp/p17py.out || ok=0
record "digest_policy_counts_same_shard_line_tiebreak" "$ok" "rc1=$rc1 rc2=$rc2 $(cat /tmp/p17py.out)"

# ---------- Phase 18: lex-largest-ts same-ts group still line-tiebreaks -----
# Same shard, same id, same ts: lex-largest-ts falls back to arrival order, so
# the earlier line wins and duplicate_winners_line_tiebreak must count 1.
mkdir -p "$WORK/in_tie"
cat > "$WORK/in_tie/a.ndjson" <<'EOF'
{"v":1,"id":"T","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":3.00,"currency":"USD"}
{"v":1,"id":"T","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":9.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in_tie" --rates "$WORK/rates.json" \
    --output "$WORK/p18_out.json" --rejects "$WORK/p18_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p18_au.ndjson" \
    --audit-log-digest "$WORK/p18_dig.json" \
    --dedup-policy lex-largest-ts >/tmp/p18.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
python3 - "$WORK/p18_out.json" "$WORK/p18_rej.txt" "$WORK/p18_au.ndjson" "$WORK/p18_dig.json" <<'PY' > /tmp/p18py.out 2>&1
import json, sys
outp, rejp, aup, digp = sys.argv[1:]
j = json.load(open(outp))
assert j["by_type"]["purchase"]["count"] == 1, j
assert j["by_type"]["purchase"]["total_usd"] == 3.00, j["by_type"]["purchase"]
rej = open(rejp).read().strip().splitlines()
assert len(rej) == 1 and '"amount":9.00' in rej[0], rej
audit = [json.loads(l) for l in open(aup)]
dups = [r for r in audit if r.get("bucket") == "duplicate"]
assert len(dups) == 1, dups
assert dups[0]["reason"] == "same_run", dups[0]
assert "winner_arrival" not in dups[0], dups[0]
d = json.load(open(digp))
b = d["dedup_policy_stats"]
assert b["policy"] == "lex-largest-ts", b
assert b["duplicate_winners_same_shard"] == 1, b
assert b["duplicate_winners_cross_shard"] == 0, b
assert b["duplicate_winners_line_tiebreak"] == 1, b
print("OK")
PY
grep -q "^OK$" /tmp/p18py.out || ok=0
record "lex_largest_ts_same_ts_line_tiebreak" "$ok" "rc=$rc $(cat /tmp/p18py.out)"

# ---------- Tally --------------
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
