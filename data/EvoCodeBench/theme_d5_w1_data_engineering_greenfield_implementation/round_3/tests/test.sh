#!/bin/bash
# Round 3 tests: --audit-log NDJSON classification log.

mkdir -p /logs/verifier
WORK=/tmp/eventq_r3_test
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
  "2026-03-02":{"USD":1.0,"EUR":1.12,"GBP":1.28},
  "2026-03-03":{"USD":1.0,"EUR":1.15,"GBP":1.29}
}}
EOF

# ---------- Phase 0: binary --------------
if [ -x /app/eventq ]; then
    record "binary_exists" 1 ""
else
    record "binary_exists" 0 "/app/eventq missing"
    echo "0.0" > /logs/verifier/reward.txt
    exit 1
fi

# ---------- Phase 1: Round 2 back-compat (no --audit-log) --------------
mkdir -p "$WORK/in1"
cat > "$WORK/in1/a.ndjson" <<'EOF'
{"v":1,"id":"e1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
{"v":1,"id":"e2","ts":"2026-03-01T11:00:00Z","type":"refund","user_id":"u1","amount":5.00,"currency":"USD"}
{"v":1,"id":"e3","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u1"}
EOF

# Run WITHOUT --audit-log (Round 2 style, with state flags).
/app/eventq ingest --input-dir "$WORK/in1" --rates "$WORK/rates.json" \
    --output "$WORK/p1_no_out.json" --rejects "$WORK/p1_no_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p1_no_state.json" >/tmp/p1n.out 2>&1
rc1=$?

# Run WITH --audit-log, same other flags.
/app/eventq ingest --input-dir "$WORK/in1" --rates "$WORK/rates.json" \
    --output "$WORK/p1_au_out.json" --rejects "$WORK/p1_au_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p1_au_state.json" \
    --audit-log "$WORK/p1_au.ndjson" >/tmp/p1a.out 2>&1
rc2=$?

ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
cmp -s "$WORK/p1_no_out.json"   "$WORK/p1_au_out.json"   || ok=0
cmp -s "$WORK/p1_no_rej.txt"    "$WORK/p1_au_rej.txt"    || ok=0
cmp -s "$WORK/p1_no_state.json" "$WORK/p1_au_state.json" || ok=0
# state_stats still present in both
python3 - "$WORK/p1_no_out.json" "$WORK/p1_au_out.json" <<'PY' > /tmp/p1c.out 2>&1
import json,sys
a=json.load(open(sys.argv[1])); b=json.load(open(sys.argv[2]))
assert "state_stats" in a and "state_stats" in b
assert a["state_stats"]==b["state_stats"]
print("OK")
PY
grep -q "^OK$" /tmp/p1c.out || ok=0
if [ "$ok" = "1" ]; then
    record "r2_backcompat_no_audit" 1 ""
else
    record "r2_backcompat_no_audit" 0 "rc1=$rc1 rc2=$rc2 $(cat /tmp/p1c.out)"
fi

# ---------- Phase 2: empty input → zero-byte audit --------------
mkdir -p "$WORK/in2"
# Create empty shard.
: > "$WORK/in2/a.ndjson"
/app/eventq ingest --input-dir "$WORK/in2" --rates "$WORK/rates.json" \
    --output "$WORK/p2_out.json" --rejects "$WORK/p2_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p2_au.ndjson" >/tmp/p2.out 2>&1
rc=$?
ok=1
[ "$rc" = "0" ] || ok=0
[ -f "$WORK/p2_au.ndjson" ] || ok=0
[ -f "$WORK/p2_au.ndjson.tmp" ] && ok=0
if [ "$ok" = "1" ]; then
    sz=$(wc -c < "$WORK/p2_au.ndjson")
    [ "$sz" = "0" ] || ok=0
fi
if [ "$ok" = "1" ]; then record "empty_input_empty_audit" 1 ""; else record "empty_input_empty_audit" 0 "rc=$rc size=$(wc -c < "$WORK/p2_au.ndjson" 2>/dev/null)"; fi

# ---------- Phase 3: basic accepted ordering + key order --------------
mkdir -p "$WORK/in3"
cat > "$WORK/in3/a.ndjson" <<'EOF'
{"v":1,"id":"L1","ts":"2026-03-01T09:00:00Z","type":"login","user_id":"u1"}
{"v":1,"id":"P1","ts":"2026-03-01T09:10:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
{"v":1,"id":"R1","ts":"2026-03-01T09:20:00Z","type":"refund","user_id":"u1","amount":4.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in3" --rates "$WORK/rates.json" \
    --output "$WORK/p3_out.json" --rejects "$WORK/p3_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p3_au.ndjson" >/tmp/p3.out 2>&1
rc=$?
python3 - "$WORK/p3_au.ndjson" <<'PY' > /tmp/p3c.out 2>&1
import json,sys,re
raw=open(sys.argv[1]).read()
assert raw.endswith("\n") and not raw.endswith("\n\n")
lines=raw.rstrip("\n").split("\n")
assert len(lines)==3, lines
ids=[]
for ln in lines:
    obj=json.loads(ln)
    ids.append(obj["id"])
assert ids==["L1","P1","R1"], ids
# verify key order for accepted
want=["id","ts","type","shard","line","bucket","usd","session_index","resolved_against"]
for i,ln in enumerate(lines):
    keys=list(json.loads(ln).keys())
    assert keys==want, (i,keys)
# specific per-event
a=json.loads(lines[0])
assert a["bucket"]=="accepted" and a["shard"]=="a.ndjson" and a["line"]==1 and a["usd"]==0.00 and a["session_index"]==1 and a["resolved_against"] is None, a
b=json.loads(lines[1])
assert b["bucket"]=="accepted" and b["line"]==2 and b["usd"]==10.00 and b["session_index"]==1 and b["resolved_against"] is None, b
c=json.loads(lines[2])
assert c["bucket"]=="accepted" and c["line"]==3 and c["usd"]==4.00 and c["session_index"]==1 and c["resolved_against"] is None, c
# verify raw key order in the JSON text (in case python re-orders)
for ln in lines:
    idxs=[ln.index(f'"{k}"') for k in want]
    assert idxs==sorted(idxs), ln
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p3c.out; then record "basic_accepted_ordering" 1 ""; else record "basic_accepted_ordering" 0 "rc=$rc $(cat /tmp/p3c.out)"; fi

# ---------- Phase 4: invalid reason codes --------------
mkdir -p "$WORK/in4"
# missing_id: has no id field
# bad_ts: malformed ts
# missing_user: user_id missing
# fx_lookup: currency JPY, not in rates
cat > "$WORK/in4/a.ndjson" <<'EOF'
{"v":1,"ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.0,"currency":"USD"}
{"v":1,"id":"b1","ts":"not-a-ts","type":"purchase","user_id":"u","amount":1.0,"currency":"USD"}
{"v":1,"id":"b2","ts":"2026-03-01T10:00:02Z","type":"purchase","amount":1.0,"currency":"USD"}
{"v":1,"id":"b3","ts":"2026-03-01T10:00:03Z","type":"purchase","user_id":"u","amount":1.0,"currency":"JPY"}
EOF
/app/eventq ingest --input-dir "$WORK/in4" --rates "$WORK/rates.json" \
    --output "$WORK/p4_out.json" --rejects "$WORK/p4_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p4_au.ndjson" >/tmp/p4.out 2>&1
rc=$?
python3 - "$WORK/p4_au.ndjson" <<'PY' > /tmp/p4c.out 2>&1
import json,sys
lines=open(sys.argv[1]).read().rstrip("\n").split("\n")
assert len(lines)==4, lines
objs=[json.loads(l) for l in lines]
reasons=[o["reason"] for o in objs]
# All must be invalid bucket
for o in objs:
    assert o["bucket"]=="invalid", o
    assert list(o.keys())==["id","ts","type","shard","line","bucket","reason"], list(o.keys())
assert reasons[0]=="missing_id", reasons
assert reasons[1] in ("bad_ts","missing_ts"), reasons
assert reasons[2]=="missing_user", reasons
assert reasons[3]=="fx_lookup", reasons
# Distinct count >= 4
assert len(set(reasons))>=4, set(reasons)
# First event has null id
assert objs[0]["id"] is None, objs[0]
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p4c.out; then record "invalid_reason_codes" 1 ""; else record "invalid_reason_codes" 0 "rc=$rc $(cat /tmp/p4c.out)"; fi

# ---------- Phase 5: late records cutoff --------------
mkdir -p "$WORK/in5"
# First event establishes max_ts; second (older) is late. watermark-lag 3600.
cat > "$WORK/in5/a.ndjson" <<'EOF'
{"v":1,"id":"n1","ts":"2026-03-01T13:00:00Z","type":"login","user_id":"u"}
{"v":1,"id":"n2","ts":"2026-03-01T11:00:00Z","type":"login","user_id":"u"}
EOF
/app/eventq ingest --input-dir "$WORK/in5" --rates "$WORK/rates.json" \
    --output "$WORK/p5_out.json" --rejects "$WORK/p5_rej.txt" \
    --session-gap 1800 --watermark-lag 3600 \
    --audit-log "$WORK/p5_au.ndjson" >/tmp/p5.out 2>&1
rc=$?
python3 - "$WORK/p5_au.ndjson" <<'PY' > /tmp/p5c.out 2>&1
import json,sys
lines=open(sys.argv[1]).read().rstrip("\n").split("\n")
assert len(lines)==2, lines
o1=json.loads(lines[0]); o2=json.loads(lines[1])
assert o1["bucket"]=="accepted" and o1["id"]=="n1"
assert o2["bucket"]=="late" and o2["id"]=="n2"
assert list(o2.keys())==["id","ts","type","shard","line","bucket","cutoff"], list(o2.keys())
# cutoff = max_ts_seen(13:00) - 3600 = 12:00
assert o2["cutoff"]=="2026-03-01T12:00:00Z", o2["cutoff"]
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p5c.out; then record "late_records_cutoff" 1 ""; else record "late_records_cutoff" 0 "rc=$rc $(cat /tmp/p5c.out)"; fi

# ---------- Phase 6: duplicate same_run vs cross_run --------------
# Part A: same-run duplicate.
mkdir -p "$WORK/in6a"
cat > "$WORK/in6a/a.ndjson" <<'EOF'
{"v":1,"id":"d1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.0,"currency":"USD"}
{"v":1,"id":"d1","ts":"2026-03-01T10:00:01Z","type":"purchase","user_id":"u","amount":2.0,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in6a" --rates "$WORK/rates.json" \
    --output "$WORK/p6a_out.json" --rejects "$WORK/p6a_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p6a_state.json" \
    --audit-log "$WORK/p6a_au.ndjson" >/tmp/p6a.out 2>&1
rc_a=$?

# Part B: cross-run. State has d1 already; feed d1 again → cross_run.
mkdir -p "$WORK/in6b"
cat > "$WORK/in6b/a.ndjson" <<'EOF'
{"v":1,"id":"d1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.0,"currency":"USD"}
{"v":1,"id":"d1","ts":"2026-03-01T10:00:05Z","type":"purchase","user_id":"u","amount":3.0,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in6b" --rates "$WORK/rates.json" \
    --output "$WORK/p6b_out.json" --rejects "$WORK/p6b_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-in "$WORK/p6a_state.json" \
    --audit-log "$WORK/p6b_au.ndjson" >/tmp/p6b.out 2>&1
rc_b=$?

python3 - "$WORK/p6a_au.ndjson" "$WORK/p6b_au.ndjson" <<'PY' > /tmp/p6c.out 2>&1
import json,sys
# Same-run: Round 1 dedup keeps the record with the lexicographically largest ts.
# Here d1@10:00:01 wins, d1@10:00:00 loses. Records are emitted in arrival order:
# line 1 (the loser, earlier ts) → duplicate same_run; line 2 (winner) → accepted.
la=open(sys.argv[1]).read().rstrip("\n").split("\n")
assert len(la)==2, la
o1=json.loads(la[0]); o2=json.loads(la[1])
assert o1["bucket"]=="duplicate" and o1["reason"]=="same_run" and o1["line"]==1, o1
assert list(o1.keys())==["id","ts","type","shard","line","bucket","reason"], list(o1.keys())
assert o2["bucket"]=="accepted" and o2["line"]==2, o2
# Cross-run: BOTH occurrences must be cross_run per spec note.
lb=open(sys.argv[2]).read().rstrip("\n").split("\n")
assert len(lb)==2, lb
ob1=json.loads(lb[0]); ob2=json.loads(lb[1])
assert ob1["bucket"]=="duplicate" and ob1["reason"]=="cross_run", ob1
assert ob2["bucket"]=="duplicate" and ob2["reason"]=="cross_run", ob2
print("OK")
PY
if [ $rc_a -eq 0 ] && [ $rc_b -eq 0 ] && grep -q "^OK$" /tmp/p6c.out; then record "duplicate_same_run_vs_cross_run" 1 ""; else record "duplicate_same_run_vs_cross_run" 0 "rc_a=$rc_a rc_b=$rc_b $(cat /tmp/p6c.out)"; fi

# ---------- Phase 7: chargeback resolution --------------
# 7a: same-run resolution + ghost.
mkdir -p "$WORK/in7a"
cat > "$WORK/in7a/a.ndjson" <<'EOF'
{"v":1,"id":"p1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":50.00,"currency":"USD"}
{"v":1,"id":"cb1","ts":"2026-03-01T11:00:00Z","type":"chargeback","user_id":"u","ref_id":"p1"}
{"v":1,"id":"cbG","ts":"2026-03-01T11:30:00Z","type":"chargeback","user_id":"u","ref_id":"ghost"}
EOF
/app/eventq ingest --input-dir "$WORK/in7a" --rates "$WORK/rates.json" \
    --output "$WORK/p7a_out.json" --rejects "$WORK/p7a_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p7a_au.ndjson" >/tmp/p7a.out 2>&1

# 7b: carry-over resolution. Run A creates p2 in pending; run B charges back p2.
mkdir -p "$WORK/in7b_a"
cat > "$WORK/in7b_a/a.ndjson" <<'EOF'
{"v":1,"id":"p2","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":30.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in7b_a" --rates "$WORK/rates.json" \
    --output "$WORK/p7ba_out.json" --rejects "$WORK/p7ba_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p7b_state.json" >/dev/null 2>&1

mkdir -p "$WORK/in7b_b"
cat > "$WORK/in7b_b/a.ndjson" <<'EOF'
{"v":1,"id":"cb2","ts":"2026-03-02T10:00:00Z","type":"chargeback","user_id":"u","ref_id":"p2"}
EOF
/app/eventq ingest --input-dir "$WORK/in7b_b" --rates "$WORK/rates.json" \
    --output "$WORK/p7bb_out.json" --rejects "$WORK/p7bb_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-in "$WORK/p7b_state.json" \
    --audit-log "$WORK/p7bb_au.ndjson" >/tmp/p7b.out 2>&1

python3 - "$WORK/p7a_au.ndjson" "$WORK/p7bb_au.ndjson" <<'PY' > /tmp/p7c.out 2>&1
import json,sys
la=open(sys.argv[1]).read().rstrip("\n").split("\n")
assert len(la)==3, la
a0,a1,a2=[json.loads(x) for x in la]
assert a0["bucket"]=="accepted" and a0["id"]=="p1" and a0["resolved_against"] is None
assert a1["bucket"]=="accepted" and a1["id"]=="cb1" and a1["usd"]==0.00 and a1["resolved_against"]=="current_run", a1
assert a2["bucket"]=="unresolved_chargeback" and a2["id"]=="cbG" and a2["ref_id"]=="ghost", a2
assert list(a2.keys())==["id","ts","type","shard","line","bucket","ref_id"], list(a2.keys())

lb=open(sys.argv[2]).read().rstrip("\n").split("\n")
assert len(lb)==1, lb
b0=json.loads(lb[0])
assert b0["bucket"]=="accepted" and b0["id"]=="cb2" and b0["resolved_against"]=="carry_over" and b0["usd"]==0.00, b0
print("OK")
PY
if grep -q "^OK$" /tmp/p7c.out; then record "chargeback_resolution" 1 ""; else record "chargeback_resolution" 0 "$(cat /tmp/p7c.out)"; fi

# ---------- Phase 8: session_index in audit --------------
mkdir -p "$WORK/in8"
# Two logins within 600s (session 1), then purchase 3600s after last → session 2.
cat > "$WORK/in8/a.ndjson" <<'EOF'
{"v":1,"id":"s1","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
{"v":1,"id":"s2","ts":"2026-03-01T10:10:00Z","type":"login","user_id":"u"}
{"v":1,"id":"s3","ts":"2026-03-01T11:10:00Z","type":"purchase","user_id":"u","amount":7.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in8" --rates "$WORK/rates.json" \
    --output "$WORK/p8_out.json" --rejects "$WORK/p8_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p8_au.ndjson" >/tmp/p8.out 2>&1
rc=$?
python3 - "$WORK/p8_au.ndjson" <<'PY' > /tmp/p8c.out 2>&1
import json,sys
lines=open(sys.argv[1]).read().rstrip("\n").split("\n")
assert len(lines)==3, lines
o1,o2,o3=[json.loads(l) for l in lines]
assert o1["session_index"]==1, o1
assert o2["session_index"]==1, o2
assert o3["session_index"]==2, o3
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p8c.out; then record "session_index_in_audit" 1 ""; else record "session_index_in_audit" 0 "rc=$rc $(cat /tmp/p8c.out)"; fi

# ---------- Phase 9: atomicity on error (version mismatch) --------------
mkdir -p "$WORK/in9"
cat > "$WORK/in9/a.ndjson" <<'EOF'
{"v":1,"id":"xa","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
EOF
cat > "$WORK/p9_bad_state.json" <<'EOF'
{
  "version": 99,
  "watermark": {"has_max": false, "max_ts": null},
  "seen_ids": [],
  "pending_purchases": [],
  "open_sessions": [],
  "run_index": 0
}
EOF
AUDIT="$WORK/p9_au.ndjson"
rm -f "$AUDIT" "$AUDIT.tmp"
/app/eventq ingest --input-dir "$WORK/in9" --rates "$WORK/rates.json" \
    --output "$WORK/p9_out.json" --rejects "$WORK/p9_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-in "$WORK/p9_bad_state.json" \
    --audit-log "$AUDIT" 2>/tmp/p9.err
rc=$?
ok=1
[ "$rc" = "2" ] || ok=0
[ -f "$AUDIT" ] && ok=0
[ -f "$AUDIT.tmp" ] && ok=0
if [ "$ok" = "1" ]; then record "atomicity_on_error" 1 ""; else record "atomicity_on_error" 0 "rc=$rc audit_exists=$([ -f "$AUDIT" ] && echo yes || echo no) tmp_exists=$([ -f "$AUDIT.tmp" ] && echo yes || echo no)"; fi

# ---------- Phase 10: determinism --------------
mkdir -p "$WORK/in10"
cat > "$WORK/in10/a.ndjson" <<'EOF'
{"v":1,"id":"t1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"USD"}
{"v":1,"id":"t2","ts":"2026-03-01T10:00:01Z","type":"refund","user_id":"u","amount":0.50,"currency":"EUR"}
{"v":1,"id":"t3","ts":"2026-03-01T10:00:02Z","type":"login","user_id":"u"}
EOF
cat > "$WORK/in10/b.ndjson" <<'EOF'
{"v":1,"id":"t4","ts":"2026-03-01T10:00:03Z","type":"chargeback","user_id":"u","ref_id":"t1"}
EOF
/app/eventq ingest --input-dir "$WORK/in10" --rates "$WORK/rates.json" \
    --output "$WORK/p10_1_out.json" --rejects "$WORK/p10_1_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p10_1_au.ndjson" >/dev/null 2>&1
/app/eventq ingest --input-dir "$WORK/in10" --rates "$WORK/rates.json" \
    --output "$WORK/p10_2_out.json" --rejects "$WORK/p10_2_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p10_2_au.ndjson" >/dev/null 2>&1
if cmp -s "$WORK/p10_1_au.ndjson" "$WORK/p10_2_au.ndjson"; then
    record "determinism" 1 ""
else
    record "determinism" 0 "audit logs differ"
fi

# ---------- Phase 11: audit-log without state flags --------------
# Should be byte-identical --output to a Round-1-compat no-state run.
/app/eventq ingest --input-dir "$WORK/in1" --rates "$WORK/rates.json" \
    --output "$WORK/p11_no_out.json" --rejects "$WORK/p11_no_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 >/dev/null 2>&1
/app/eventq ingest --input-dir "$WORK/in1" --rates "$WORK/rates.json" \
    --output "$WORK/p11_au_out.json" --rejects "$WORK/p11_au_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p11_au.ndjson" >/dev/null 2>&1
ok=1
cmp -s "$WORK/p11_no_out.json" "$WORK/p11_au_out.json" || ok=0
cmp -s "$WORK/p11_no_rej.txt" "$WORK/p11_au_rej.txt" || ok=0
# No state_stats in either
python3 - "$WORK/p11_au_out.json" "$WORK/p11_au.ndjson" <<'PY' > /tmp/p11c.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
assert "state_stats" not in d, "no state_stats in audit-only run"
lines=open(sys.argv[2]).read().rstrip("\n").split("\n")
assert len(lines)==3
for ln in lines:
    obj=json.loads(ln)
    assert "bucket" in obj
print("OK")
PY
grep -q "^OK$" /tmp/p11c.out || ok=0
if [ "$ok" = "1" ]; then record "audit_without_state_flags" 1 ""; else record "audit_without_state_flags" 0 "$(cat /tmp/p11c.out)"; fi

# ---------- Phase 12: ndjson format rigor --------------
# Reuse p3_au.ndjson (known to have 3 lines).
python3 - "$WORK/p3_au.ndjson" <<'PY' > /tmp/p12c.out 2>&1
import json,sys
raw=open(sys.argv[1],"rb").read()
# Ends with exactly one newline
assert raw.endswith(b"\n"), "must end with \\n"
assert not raw.endswith(b"\n\n"), "must not end with double \\n"
text=raw.decode("utf-8")
lines=text.split("\n")
# After split, last element must be "" (exactly one trailing \n, no blank lines)
assert lines[-1]=="", lines[-1]
body=lines[:-1]
for ln in body:
    assert ln!="", "no blank lines allowed"
    assert ln==ln.rstrip(" \t"), "no trailing whitespace"
    obj=json.loads(ln)
    assert isinstance(obj,dict), "each line must be a JSON object"
print("OK")
PY
if grep -q "^OK$" /tmp/p12c.out; then record "ndjson_format" 1 ""; else record "ndjson_format" 0 "$(cat /tmp/p12c.out)"; fi

# ---------- Phase 13: digest requires --audit-log --------------
mkdir -p "$WORK/in13"
cat > "$WORK/in13/a.ndjson" <<'EOF'
{"v":1,"id":"x1","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
EOF
rm -f "$WORK/p13_digest.json" "$WORK/p13_digest.json.tmp" "$WORK/p13_au.ndjson" "$WORK/p13_au.ndjson.tmp"
/app/eventq ingest --input-dir "$WORK/in13" --rates "$WORK/rates.json" \
    --output "$WORK/p13_out.json" --rejects "$WORK/p13_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log-digest "$WORK/p13_digest.json" 2>/tmp/p13.err
rc=$?
ok=1
[ "$rc" = "2" ] || ok=0
[ -f "$WORK/p13_digest.json" ] && ok=0
[ -f "$WORK/p13_digest.json.tmp" ] && ok=0
[ -f "$WORK/p13_au.ndjson" ] && ok=0
if [ "$ok" = "1" ]; then record "digest_requires_audit_log" 1 ""; else record "digest_requires_audit_log" 0 "rc=$rc digest_exists=$([ -f "$WORK/p13_digest.json" ] && echo yes || echo no)"; fi

# ---------- Phase 14: digest_basic multi-bucket --------------
mkdir -p "$WORK/in14"
# mix: 1 accepted login, 1 accepted purchase, 1 invalid (missing_id), 1 invalid (fx_lookup),
# 1 same_run duplicate pair (loser + winner -> 1 duplicate + 1 accepted),
# 1 unresolved chargeback (ghost ref), 1 late (older than cutoff).
cat > "$WORK/in14/a.ndjson" <<'EOF'
{"v":1,"id":"L1","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u"}
{"v":1,"id":"P1","ts":"2026-03-01T12:10:00Z","type":"purchase","user_id":"u","amount":10.00,"currency":"USD"}
{"v":1,"ts":"2026-03-01T12:20:00Z","type":"login","user_id":"u"}
{"v":1,"id":"FX1","ts":"2026-03-01T12:30:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"JPY"}
{"v":1,"id":"D1","ts":"2026-03-01T12:40:00Z","type":"login","user_id":"u"}
{"v":1,"id":"D1","ts":"2026-03-01T12:40:01Z","type":"login","user_id":"u"}
{"v":1,"id":"CBG","ts":"2026-03-01T12:50:00Z","type":"chargeback","user_id":"u","ref_id":"nope"}
{"v":1,"id":"OLD","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
EOF
rm -f "$WORK/p14_au.ndjson" "$WORK/p14_digest.json"
/app/eventq ingest --input-dir "$WORK/in14" --rates "$WORK/rates.json" \
    --output "$WORK/p14_out.json" --rejects "$WORK/p14_rej.txt" \
    --session-gap 1800 --watermark-lag 3600 \
    --audit-log "$WORK/p14_au.ndjson" \
    --audit-log-digest "$WORK/p14_digest.json" >/tmp/p14.out 2>&1
rc=$?
python3 - "$WORK/p14_au.ndjson" "$WORK/p14_digest.json" <<'PY' > /tmp/p14c.out 2>&1
import json, sys, hashlib, os
audit_path=sys.argv[1]; digest_path=sys.argv[2]
raw=open(audit_path,"rb").read()
want_sha=hashlib.sha256(raw).hexdigest()
# Exactly one trailing newline, 2-space indent.
dtxt=open(digest_path,"r").read()
assert dtxt.endswith("\n") and not dtxt.endswith("\n\n"), repr(dtxt[-3:])
d=json.loads(dtxt)
# Key order check (string inspection)
keys_in_order=["audit_log","total_records","bucket_counts","invalid_reasons","duplicate_reasons","resolved_against","sha256"]
idxs=[dtxt.index(f'"{k}"') for k in keys_in_order]
assert idxs==sorted(idxs), ("top-level key order", idxs, keys_in_order)
# bucket_counts order
bc_keys=["accepted","invalid","late","duplicate","unresolved_chargeback"]
bc_idxs=[dtxt.index(f'"{k}"',dtxt.index('"bucket_counts"')) for k in bc_keys]
assert bc_idxs==sorted(bc_idxs), ("bucket_counts order", bc_idxs)
# duplicate_reasons order (same_run, cross_run)
dr_start=dtxt.index('"duplicate_reasons"')
dr1=dtxt.index('"same_run"',dr_start); dr2=dtxt.index('"cross_run"',dr_start)
assert dr1 < dr2, ("duplicate_reasons order", dr1, dr2)
# resolved_against order
ra_start=dtxt.index('"resolved_against"')
ra1=dtxt.index('"current_run"',ra_start); ra2=dtxt.index('"carry_over"',ra_start); ra3=dtxt.index('"null"',ra_start)
assert ra1 < ra2 < ra3, ("resolved_against order", ra1, ra2, ra3)
# Values
assert d["audit_log"]==os.path.basename(audit_path)
assert d["sha256"]==want_sha, (d["sha256"], want_sha)
# Compute expected counts from audit records
audit_records=[json.loads(l) for l in raw.decode().rstrip("\n").split("\n") if l]
assert d["total_records"]==len(audit_records), (d["total_records"], len(audit_records))
bc={"accepted":0,"invalid":0,"late":0,"duplicate":0,"unresolved_chargeback":0}
inv={}; dup={"same_run":0,"cross_run":0}; ra={"current_run":0,"carry_over":0,"null":0}
for r in audit_records:
    bc[r["bucket"]]+=1
    if r["bucket"]=="invalid":
        inv[r["reason"]]=inv.get(r["reason"],0)+1
    if r["bucket"]=="duplicate":
        dup[r["reason"]]+=1
    if r["bucket"]=="accepted":
        v=r["resolved_against"]
        if v is None: ra["null"]+=1
        else: ra[v]+=1
assert d["bucket_counts"]==bc, (d["bucket_counts"], bc)
# invalid_reasons: only occurring codes, sorted ascending
assert d["invalid_reasons"]==inv, (d["invalid_reasons"], inv)
ir_keys_out=list(d["invalid_reasons"].keys())
assert ir_keys_out==sorted(ir_keys_out), ir_keys_out
# But also verify textual order in the digest file matches sorted
if ir_keys_out:
    ir_start=dtxt.index('"invalid_reasons"')
    ir_idxs=[dtxt.index(f'"{k}"',ir_start) for k in ir_keys_out]
    assert ir_idxs==sorted(ir_idxs), ("invalid_reasons textual order", ir_idxs)
# Zero-count codes must NOT appear
assert "missing_id" in d["invalid_reasons"] or "missing_user" in d["invalid_reasons"], d["invalid_reasons"]
# e.g. "missing_type" or "bad_amount" should NOT be present if they never occurred
for k in d["invalid_reasons"]:
    assert d["invalid_reasons"][k] > 0, (k, d["invalid_reasons"][k])
assert d["duplicate_reasons"]==dup, (d["duplicate_reasons"], dup)
assert d["resolved_against"]==ra, (d["resolved_against"], ra)
# Ensure at least 4 distinct buckets seen (forces multi-bucket coverage)
distinct = sum(1 for v in bc.values() if v > 0)
assert distinct >= 4, bc
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p14c.out; then record "digest_basic" 1 ""; else record "digest_basic" 0 "rc=$rc $(cat /tmp/p14c.out)"; fi

# ---------- Phase 15: digest_empty (zero-byte audit) --------------
mkdir -p "$WORK/in15"
: > "$WORK/in15/a.ndjson"
rm -f "$WORK/p15_au.ndjson" "$WORK/p15_digest.json"
/app/eventq ingest --input-dir "$WORK/in15" --rates "$WORK/rates.json" \
    --output "$WORK/p15_out.json" --rejects "$WORK/p15_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p15_au.ndjson" \
    --audit-log-digest "$WORK/p15_digest.json" >/tmp/p15.out 2>&1
rc=$?
python3 - "$WORK/p15_au.ndjson" "$WORK/p15_digest.json" <<'PY' > /tmp/p15c.out 2>&1
import json, sys, hashlib, os
ap=sys.argv[1]; dp=sys.argv[2]
assert os.path.getsize(ap)==0, ("audit must be zero bytes", os.path.getsize(ap))
# sha256 of empty
empty_sha="e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
d=json.load(open(dp))
assert d["audit_log"]==os.path.basename(ap)
assert d["total_records"]==0
assert d["bucket_counts"]=={"accepted":0,"invalid":0,"late":0,"duplicate":0,"unresolved_chargeback":0}
assert d["invalid_reasons"]=={}
assert d["duplicate_reasons"]=={"same_run":0,"cross_run":0}
assert d["resolved_against"]=={"current_run":0,"carry_over":0,"null":0}
assert d["sha256"]==empty_sha, d["sha256"]
# Verify digest text ends with exactly one newline
dtxt=open(dp).read()
assert dtxt.endswith("\n") and not dtxt.endswith("\n\n")
# Verify the empty-invalid-reasons form is exactly '{}'
assert '"invalid_reasons": {}' in dtxt, dtxt
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p15c.out; then record "digest_empty" 1 ""; else record "digest_empty" 0 "rc=$rc $(cat /tmp/p15c.out)"; fi

# ---------- Phase 16: digest strictly additive (no-flag unchanged) --------------
# Run A: no digest. Run B: with digest. Compare output/rejects/state-out/audit-log.
mkdir -p "$WORK/in16"
cat > "$WORK/in16/a.ndjson" <<'EOF'
{"v":1,"id":"q1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":5.00,"currency":"USD"}
{"v":1,"id":"q2","ts":"2026-03-01T10:00:10Z","type":"login","user_id":"u"}
{"v":1,"id":"q3","ts":"2026-03-01T10:00:20Z","type":"chargeback","user_id":"u","ref_id":"q1"}
EOF
/app/eventq ingest --input-dir "$WORK/in16" --rates "$WORK/rates.json" \
    --output "$WORK/p16A_out.json" --rejects "$WORK/p16A_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p16A_state.json" \
    --audit-log "$WORK/p16A_au.ndjson" >/tmp/p16A.out 2>&1
rcA=$?
/app/eventq ingest --input-dir "$WORK/in16" --rates "$WORK/rates.json" \
    --output "$WORK/p16B_out.json" --rejects "$WORK/p16B_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p16B_state.json" \
    --audit-log "$WORK/p16B_au.ndjson" \
    --audit-log-digest "$WORK/p16B_digest.json" >/tmp/p16B.out 2>&1
rcB=$?
ok=1
[ "$rcA" = "0" ] || ok=0
[ "$rcB" = "0" ] || ok=0
cmp -s "$WORK/p16A_out.json"   "$WORK/p16B_out.json"   || ok=0
cmp -s "$WORK/p16A_rej.txt"    "$WORK/p16B_rej.txt"    || ok=0
cmp -s "$WORK/p16A_state.json" "$WORK/p16B_state.json" || ok=0
cmp -s "$WORK/p16A_au.ndjson"  "$WORK/p16B_au.ndjson"  || ok=0
# Digest file only exists for run B
[ -f "$WORK/p16B_digest.json" ] || ok=0
[ -f "$WORK/p16A_digest.json" ] && ok=0
# Determinism: run B a second time with the SAME --audit-log path so the
# digest's "audit_log" basename field is identical; the digest must be
# byte-equal across runs with identical inputs + flags.
/app/eventq ingest --input-dir "$WORK/in16" --rates "$WORK/rates.json" \
    --output "$WORK/p16C_out.json" --rejects "$WORK/p16C_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p16C_state.json" \
    --audit-log "$WORK/p16B_au.ndjson" \
    --audit-log-digest "$WORK/p16C_digest.json" >/dev/null 2>&1
cmp -s "$WORK/p16B_digest.json" "$WORK/p16C_digest.json" || ok=0
if [ "$ok" = "1" ]; then record "digest_strictly_additive" 1 ""; else record "digest_strictly_additive" 0 "rcA=$rcA rcB=$rcB"; fi

# ---------- Finalize --------------
TOTAL=$((PASS+FAIL))
echo "-----"
echo "Passed: $PASS / $TOTAL"
if [ $FAIL -ne 0 ]; then
    echo "Failed cases:"
    for c in "${FAILED[@]}"; do echo "  - $c"; done
fi

if [ $FAIL -eq 0 ]; then
    echo "1.0" > /logs/verifier/reward.txt
    exit 0
else
    echo "0.0" > /logs/verifier/reward.txt
    exit 1
fi
