#!/bin/bash
# Round 5 tests: manifest (--out-parquet-manifest + --ingest-id).
# Round 1-4 phases are ported verbatim to confirm no regressions when the new
# flags are absent.

mkdir -p /logs/verifier
WORK=/tmp/eventq_r5_test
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
    exit 0
fi

# ---------- Phase 1: Round 2 back-compat (no --audit-log) --------------
mkdir -p "$WORK/in1"
cat > "$WORK/in1/a.ndjson" <<'EOF'
{"v":1,"id":"e1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
{"v":1,"id":"e2","ts":"2026-03-01T11:00:00Z","type":"refund","user_id":"u1","amount":5.00,"currency":"USD"}
{"v":1,"id":"e3","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u1"}
EOF

/app/eventq ingest --input-dir "$WORK/in1" --rates "$WORK/rates.json" \
    --output "$WORK/p1_no_out.json" --rejects "$WORK/p1_no_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p1_no_state.json" >/tmp/p1n.out 2>&1
rc1=$?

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
if [ "$ok" = "1" ]; then record "empty_input_empty_audit" 1 ""; else record "empty_input_empty_audit" 0 "rc=$rc"; fi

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
want_login=["id","ts","type","shard","line","bucket","usd","session_index","resolved_against"]
want_mon=["id","ts","type","shard","line","bucket","usd","session_index","resolved_against","fx_fallback_days"]
keys0=list(json.loads(lines[0]).keys())
assert keys0==want_login, keys0
for i in (1,2):
    keys=list(json.loads(lines[i]).keys())
    assert keys==want_mon, (i, keys)
a=json.loads(lines[0])
assert a["bucket"]=="accepted" and a["shard"]=="a.ndjson" and a["line"]==1 and a["usd"]==0.00 and a["session_index"]==1 and a["resolved_against"] is None, a
assert "fx_fallback_days" not in a, a
b=json.loads(lines[1])
assert b["bucket"]=="accepted" and b["line"]==2 and b["usd"]==10.00 and b["session_index"]==1 and b["resolved_against"] is None, b
assert b["fx_fallback_days"]==0, b
c=json.loads(lines[2])
assert c["bucket"]=="accepted" and c["line"]==3 and c["usd"]==4.00 and c["session_index"]==1 and c["resolved_against"] is None, c
assert c["fx_fallback_days"]==0, c
for ln in lines:
    obj=json.loads(ln)
    keys=list(obj.keys())
    idxs=[ln.index(f'"{k}"') for k in keys]
    assert idxs==sorted(idxs), ln
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p3c.out; then record "basic_accepted_ordering" 1 ""; else record "basic_accepted_ordering" 0 "rc=$rc $(cat /tmp/p3c.out)"; fi

# ---------- Phase 4: invalid reason codes --------------
mkdir -p "$WORK/in4"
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
for o in objs:
    assert o["bucket"]=="invalid", o
    assert list(o.keys())==["id","ts","type","shard","line","bucket","reason"], list(o.keys())
assert reasons[0]=="missing_id", reasons
assert reasons[1] in ("bad_ts","missing_ts"), reasons
assert reasons[2]=="missing_user", reasons
assert reasons[3]=="fx_unknown_currency", reasons
assert "fx_lookup" not in reasons, reasons
assert len(set(reasons))>=4, set(reasons)
assert objs[0]["id"] is None, objs[0]
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p4c.out; then record "invalid_reason_codes" 1 ""; else record "invalid_reason_codes" 0 "rc=$rc $(cat /tmp/p4c.out)"; fi

# ---------- Phase 5: late records cutoff --------------
mkdir -p "$WORK/in5"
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
assert o2["cutoff"]=="2026-03-01T12:00:00Z", o2["cutoff"]
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p5c.out; then record "late_records_cutoff" 1 ""; else record "late_records_cutoff" 0 "rc=$rc $(cat /tmp/p5c.out)"; fi

# ---------- Phase 6: duplicate same_run vs cross_run --------------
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
la=open(sys.argv[1]).read().rstrip("\n").split("\n")
assert len(la)==2, la
o1=json.loads(la[0]); o2=json.loads(la[1])
assert o1["bucket"]=="duplicate" and o1["reason"]=="same_run" and o1["line"]==1, o1
assert list(o1.keys())==["id","ts","type","shard","line","bucket","reason"], list(o1.keys())
assert o2["bucket"]=="accepted" and o2["line"]==2, o2
lb=open(sys.argv[2]).read().rstrip("\n").split("\n")
assert len(lb)==2, lb
ob1=json.loads(lb[0]); ob2=json.loads(lb[1])
assert ob1["bucket"]=="duplicate" and ob1["reason"]=="cross_run", ob1
assert ob2["bucket"]=="duplicate" and ob2["reason"]=="cross_run", ob2
print("OK")
PY
if [ $rc_a -eq 0 ] && [ $rc_b -eq 0 ] && grep -q "^OK$" /tmp/p6c.out; then record "duplicate_same_run_vs_cross_run" 1 ""; else record "duplicate_same_run_vs_cross_run" 0 "rc_a=$rc_a rc_b=$rc_b $(cat /tmp/p6c.out)"; fi

# ---------- Phase 7: chargeback resolution --------------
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

# ---------- Phase 9: atomicity on error --------------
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
if [ "$ok" = "1" ]; then record "atomicity_on_error" 1 ""; else record "atomicity_on_error" 0 "rc=$rc"; fi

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
python3 - "$WORK/p3_au.ndjson" <<'PY' > /tmp/p12c.out 2>&1
import json,sys
raw=open(sys.argv[1],"rb").read()
assert raw.endswith(b"\n")
assert not raw.endswith(b"\n\n")
text=raw.decode("utf-8")
lines=text.split("\n")
assert lines[-1]==""
body=lines[:-1]
for ln in body:
    assert ln!=""
    assert ln==ln.rstrip(" \t")
    obj=json.loads(ln)
    assert isinstance(obj,dict)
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
if [ "$ok" = "1" ]; then record "digest_requires_audit_log" 1 ""; else record "digest_requires_audit_log" 0 "rc=$rc"; fi

# ---------- Phase 14: digest_basic multi-bucket --------------
mkdir -p "$WORK/in14"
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
dtxt=open(digest_path,"r").read()
assert dtxt.endswith("\n") and not dtxt.endswith("\n\n")
d=json.loads(dtxt)
keys_in_order=["audit_log","total_records","bucket_counts","invalid_reasons","duplicate_reasons","resolved_against","fx_fallback_stats","rates_digest","sha256"]
idxs=[dtxt.index(f'"{k}"') for k in keys_in_order]
assert idxs==sorted(idxs), ("top-level key order", idxs)
assert isinstance(d.get("rates_digest"), str) and len(d["rates_digest"])==64, d.get("rates_digest")
bc_keys=["accepted","invalid","late","duplicate","unresolved_chargeback"]
bc_idxs=[dtxt.index(f'"{k}"',dtxt.index('"bucket_counts"')) for k in bc_keys]
assert bc_idxs==sorted(bc_idxs)
dr_start=dtxt.index('"duplicate_reasons"')
dr1=dtxt.index('"same_run"',dr_start); dr2=dtxt.index('"cross_run"',dr_start)
assert dr1 < dr2
ra_start=dtxt.index('"resolved_against"')
ra1=dtxt.index('"current_run"',ra_start); ra2=dtxt.index('"carry_over"',ra_start); ra3=dtxt.index('"null"',ra_start)
assert ra1 < ra2 < ra3
assert d["audit_log"]==os.path.basename(audit_path)
assert d["sha256"]==want_sha
audit_records=[json.loads(l) for l in raw.decode().rstrip("\n").split("\n") if l]
assert d["total_records"]==len(audit_records)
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
assert d["bucket_counts"]==bc
assert d["invalid_reasons"]==inv
assert "fx_lookup" not in d["invalid_reasons"], d["invalid_reasons"]
assert "fx_unknown_currency" in d["invalid_reasons"], d["invalid_reasons"]
ir_keys_out=list(d["invalid_reasons"].keys())
assert ir_keys_out==sorted(ir_keys_out)
if ir_keys_out:
    ir_start=dtxt.index('"invalid_reasons"')
    ir_idxs=[dtxt.index(f'"{k}"',ir_start) for k in ir_keys_out]
    assert ir_idxs==sorted(ir_idxs)
for k in d["invalid_reasons"]:
    assert d["invalid_reasons"][k] > 0
assert d["duplicate_reasons"]==dup
assert d["resolved_against"]==ra
fx=d["fx_fallback_stats"]
assert set(fx.keys())=={"total_monetary","exact_day","fallback","max_fallback_abs_days"}, fx
assert fx["total_monetary"]==1 and fx["exact_day"]==1 and fx["fallback"]==0 and fx["max_fallback_abs_days"]==0, fx
fs_start=dtxt.index('"fx_fallback_stats"')
fx_idxs=[dtxt.index(f'"{k}"', fs_start) for k in ["total_monetary","exact_day","fallback","max_fallback_abs_days"]]
assert fx_idxs==sorted(fx_idxs)
distinct = sum(1 for v in bc.values() if v > 0)
assert distinct >= 4
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p14c.out; then record "digest_basic" 1 ""; else record "digest_basic" 0 "rc=$rc $(cat /tmp/p14c.out)"; fi

# ---------- Phase 15: digest_empty --------------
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
assert os.path.getsize(ap)==0
empty_sha="e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
d=json.load(open(dp))
assert d["audit_log"]==os.path.basename(ap)
assert d["total_records"]==0
assert d["bucket_counts"]=={"accepted":0,"invalid":0,"late":0,"duplicate":0,"unresolved_chargeback":0}
assert d["invalid_reasons"]=={}
assert d["duplicate_reasons"]=={"same_run":0,"cross_run":0}
assert d["resolved_against"]=={"current_run":0,"carry_over":0,"null":0}
assert d["fx_fallback_stats"]=={"total_monetary":0,"exact_day":0,"fallback":0,"max_fallback_abs_days":0}
assert d["sha256"]==empty_sha
dtxt=open(dp).read()
assert dtxt.endswith("\n") and not dtxt.endswith("\n\n")
assert '"invalid_reasons": {}' in dtxt
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p15c.out; then record "digest_empty" 1 ""; else record "digest_empty" 0 "rc=$rc $(cat /tmp/p15c.out)"; fi

# ---------- Phase 16: digest strictly additive --------------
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
[ -f "$WORK/p16B_digest.json" ] || ok=0
[ -f "$WORK/p16A_digest.json" ] && ok=0
/app/eventq ingest --input-dir "$WORK/in16" --rates "$WORK/rates.json" \
    --output "$WORK/p16C_out.json" --rejects "$WORK/p16C_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p16C_state.json" \
    --audit-log "$WORK/p16B_au.ndjson" \
    --audit-log-digest "$WORK/p16C_digest.json" >/dev/null 2>&1
cmp -s "$WORK/p16B_digest.json" "$WORK/p16C_digest.json" || ok=0
if [ "$ok" = "1" ]; then record "digest_strictly_additive" 1 ""; else record "digest_strictly_additive" 0 "rcA=$rcA rcB=$rcB"; fi

# ---------- Phase 18: fx_unknown_currency vs fx_no_rate_for_date --------------
cat > "$WORK/rates18.json" <<'EOF'
{"base":"USD","days":{
  "2026-03-01":{"USD":1.0,"EUR":1.10},
  "2026-03-02":{"USD":1.0}
}}
EOF
mkdir -p "$WORK/in18"
cat > "$WORK/in18/a.ndjson" <<'EOF'
{"v":1,"id":"j1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.0,"currency":"JPY"}
{"v":1,"id":"e2","ts":"2026-03-02T10:00:00Z","type":"purchase","user_id":"u","amount":2.0,"currency":"EUR"}
{"v":1,"id":"e1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":3.0,"currency":"EUR"}
EOF
rm -f "$WORK/p18_au.ndjson"
/app/eventq ingest --input-dir "$WORK/in18" --rates "$WORK/rates18.json" \
    --output "$WORK/p18_out.json" --rejects "$WORK/p18_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p18_au.ndjson" >/tmp/p18.out 2>&1
rc=$?
python3 - "$WORK/p18_au.ndjson" <<'PY' > /tmp/p18c.out 2>&1
import json,sys
lines=open(sys.argv[1]).read().rstrip("\n").split("\n")
assert len(lines)==3, lines
objs=[json.loads(l) for l in lines]
assert objs[0]["id"]=="j1" and objs[0]["reason"]=="fx_unknown_currency", objs[0]
assert objs[1]["id"]=="e2" and objs[1]["reason"]=="fx_no_rate_for_date", objs[1]
assert objs[2]["id"]=="e1" and objs[2]["bucket"]=="accepted", objs[2]
for o in objs:
    if o["bucket"]=="invalid":
        assert o["reason"]!="fx_lookup", o
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p18c.out; then record "fx_unknown_currency_vs_no_rate" 1 ""; else record "fx_unknown_currency_vs_no_rate" 0 "rc=$rc $(cat /tmp/p18c.out)"; fi

# ---------- Phase 19: rates_strict_bad_rate --------------
cat > "$WORK/rates19.json" <<'EOF'
{"base":"USD","days":{
  "2026-03-01":{"USD":1.0,"EUR":0.0}
}}
EOF
mkdir -p "$WORK/in19"
cat > "$WORK/in19/a.ndjson" <<'EOF'
{"v":1,"id":"z1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.0,"currency":"EUR"}
EOF
rm -f "$WORK/p19A_au.ndjson"
/app/eventq ingest --input-dir "$WORK/in19" --rates "$WORK/rates19.json" \
    --output "$WORK/p19A_out.json" --rejects "$WORK/p19A_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p19A_au.ndjson" >/tmp/p19A.out 2>&1
rcA=$?
rm -f "$WORK/p19B_au.ndjson"
/app/eventq ingest --input-dir "$WORK/in19" --rates "$WORK/rates19.json" \
    --output "$WORK/p19B_out.json" --rejects "$WORK/p19B_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --rates-strict \
    --audit-log "$WORK/p19B_au.ndjson" >/tmp/p19B.out 2>&1
rcB=$?
python3 - "$WORK/p19A_au.ndjson" "$WORK/p19B_au.ndjson" <<'PY' > /tmp/p19c.out 2>&1
import json,sys
la=open(sys.argv[1]).read().rstrip("\n").split("\n")
lb=open(sys.argv[2]).read().rstrip("\n").split("\n")
oa=json.loads(la[0])
assert oa["bucket"]=="invalid" and oa["reason"]=="fx_no_rate_for_date", oa
ob=json.loads(lb[0])
assert ob["bucket"]=="invalid" and ob["reason"]=="fx_bad_rate", ob
print("OK")
PY
if [ $rcA -eq 0 ] && [ $rcB -eq 0 ] && grep -q "^OK$" /tmp/p19c.out; then record "rates_strict_bad_rate" 1 ""; else record "rates_strict_bad_rate" 0 "rcA=$rcA rcB=$rcB $(cat /tmp/p19c.out)"; fi

# ---------- Phase 20: rates_strict_backcompat --------------
mkdir -p "$WORK/in20"
cat > "$WORK/in20/a.ndjson" <<'EOF'
{"v":1,"id":"a1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":5.00,"currency":"USD"}
{"v":1,"id":"a2","ts":"2026-03-01T10:00:10Z","type":"purchase","user_id":"u","amount":7.00,"currency":"EUR"}
{"v":1,"id":"a3","ts":"2026-03-01T10:00:20Z","type":"login","user_id":"u"}
EOF
/app/eventq ingest --input-dir "$WORK/in20" --rates "$WORK/rates.json" \
    --output "$WORK/p20_no_out.json" --rejects "$WORK/p20_no_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p20_no_state.json" \
    --audit-log "$WORK/p20_no_au.ndjson" >/tmp/p20n.out 2>&1
rcn=$?
/app/eventq ingest --input-dir "$WORK/in20" --rates "$WORK/rates.json" \
    --output "$WORK/p20_st_out.json" --rejects "$WORK/p20_st_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --rates-strict \
    --state-out "$WORK/p20_st_state.json" \
    --audit-log "$WORK/p20_st_au.ndjson" >/tmp/p20s.out 2>&1
rcs=$?
ok=1
[ "$rcn" = "0" ] || ok=0
[ "$rcs" = "0" ] || ok=0
cmp -s "$WORK/p20_no_out.json"   "$WORK/p20_st_out.json"   || ok=0
cmp -s "$WORK/p20_no_rej.txt"    "$WORK/p20_st_rej.txt"    || ok=0
cmp -s "$WORK/p20_no_state.json" "$WORK/p20_st_state.json" || ok=0
cmp -s "$WORK/p20_no_au.ndjson"  "$WORK/p20_st_au.ndjson"  || ok=0
if [ "$ok" = "1" ]; then record "rates_strict_backcompat" 1 ""; else record "rates_strict_backcompat" 0 "rcn=$rcn rcs=$rcs"; fi

# ---------- Phase 21: digest_includes_new_reasons --------------
cat > "$WORK/rates21.json" <<'EOF'
{"base":"USD","days":{
  "2026-03-01":{"USD":1.0,"EUR":1.10,"GBP":0.0},
  "2026-03-02":{"USD":1.0}
}}
EOF
mkdir -p "$WORK/in21"
cat > "$WORK/in21/a.ndjson" <<'EOF'
{"v":1,"id":"j1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.0,"currency":"JPY"}
{"v":1,"id":"e2","ts":"2026-03-02T10:00:00Z","type":"purchase","user_id":"u","amount":2.0,"currency":"EUR"}
{"v":1,"id":"g1","ts":"2026-03-01T10:00:01Z","type":"purchase","user_id":"u","amount":3.0,"currency":"GBP"}
{"v":1,"id":"g2","ts":"2026-03-01T10:00:02Z","type":"purchase","user_id":"u","amount":4.0,"currency":"GBP"}
EOF
rm -f "$WORK/p21_au.ndjson" "$WORK/p21_digest.json"
/app/eventq ingest --input-dir "$WORK/in21" --rates "$WORK/rates21.json" \
    --output "$WORK/p21_out.json" --rejects "$WORK/p21_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --rates-strict \
    --audit-log "$WORK/p21_au.ndjson" \
    --audit-log-digest "$WORK/p21_digest.json" >/tmp/p21.out 2>&1
rc=$?
python3 - "$WORK/p21_au.ndjson" "$WORK/p21_digest.json" <<'PY' > /tmp/p21c.out 2>&1
import json,sys
audit=open(sys.argv[1]).read().rstrip("\n").split("\n")
recs=[json.loads(l) for l in audit if l]
by_id={r["id"]:r for r in recs}
assert by_id["j1"]["reason"]=="fx_unknown_currency"
assert by_id["e2"]["reason"]=="fx_no_rate_for_date"
assert by_id["g1"]["reason"]=="fx_bad_rate"
assert by_id["g2"]["reason"]=="fx_bad_rate"
dtxt=open(sys.argv[2]).read()
d=json.loads(dtxt)
inv=d["invalid_reasons"]
assert set(inv.keys())=={"fx_unknown_currency","fx_no_rate_for_date","fx_bad_rate"}, inv
assert inv["fx_unknown_currency"]==1 and inv["fx_no_rate_for_date"]==1 and inv["fx_bad_rate"]==2
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p21c.out; then record "digest_includes_new_reasons" 1 ""; else record "digest_includes_new_reasons" 0 "rc=$rc $(cat /tmp/p21c.out)"; fi

# ---------- Phase 22: rates_staleness_fallback --------------
cat > "$WORK/rates22.json" <<'EOF'
{"base":"USD","days":{
  "2026-03-01":{"USD":1.0,"EUR":1.10},
  "2026-03-02":{"USD":1.0},
  "2026-03-03":{"USD":1.0,"EUR":1.15}
}}
EOF
mkdir -p "$WORK/in22"
cat > "$WORK/in22/a.ndjson" <<'EOF'
{"v":1,"id":"f1","ts":"2026-03-02T10:00:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"EUR"}
EOF
rm -f "$WORK/p22A_au.ndjson"
/app/eventq ingest --input-dir "$WORK/in22" --rates "$WORK/rates22.json" \
    --output "$WORK/p22A_out.json" --rejects "$WORK/p22A_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p22A_au.ndjson" >/tmp/p22A.out 2>&1
rcA=$?
rm -f "$WORK/p22B_au.ndjson"
/app/eventq ingest --input-dir "$WORK/in22" --rates "$WORK/rates22.json" \
    --output "$WORK/p22B_out.json" --rejects "$WORK/p22B_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --rates-max-staleness 86400 \
    --audit-log "$WORK/p22B_au.ndjson" >/tmp/p22B.out 2>&1
rcB=$?
rm -f "$WORK/p22C_au.ndjson"
/app/eventq ingest --input-dir "$WORK/in22" --rates "$WORK/rates22.json" \
    --output "$WORK/p22C_out.json" --rejects "$WORK/p22C_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --rates-max-staleness 3600 \
    --audit-log "$WORK/p22C_au.ndjson" >/tmp/p22C.out 2>&1
rcC=$?
python3 - "$WORK/p22A_au.ndjson" "$WORK/p22B_au.ndjson" "$WORK/p22C_au.ndjson" <<'PY' > /tmp/p22c.out 2>&1
import json,sys
la=open(sys.argv[1]).read().rstrip("\n").split("\n")
oa=json.loads(la[0])
assert oa["bucket"]=="invalid" and oa["reason"]=="fx_no_rate_for_date", oa
lb=open(sys.argv[2]).read().rstrip("\n").split("\n")
ob=json.loads(lb[0])
assert ob["bucket"]=="accepted" and ob["fx_fallback_days"]==-1, ob
assert ob["usd"]==1.10, ob
lc=open(sys.argv[3]).read().rstrip("\n").split("\n")
oc=json.loads(lc[0])
assert oc["bucket"]=="invalid" and oc["reason"]=="fx_no_rate_for_date", oc
print("OK")
PY
if [ $rcA -eq 0 ] && [ $rcB -eq 0 ] && [ $rcC -eq 0 ] && grep -q "^OK$" /tmp/p22c.out; then
    record "rates_staleness_fallback" 1 ""
else
    record "rates_staleness_fallback" 0 "rcA=$rcA rcB=$rcB rcC=$rcC $(cat /tmp/p22c.out)"
fi

# ---------- Phase 23: rates_staleness_tie_earlier --------------
/app/eventq ingest --input-dir "$WORK/in22" --rates "$WORK/rates22.json" \
    --output "$WORK/p23_out.json" --rejects "$WORK/p23_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --rates-max-staleness 172800 \
    --audit-log "$WORK/p23_au.ndjson" >/tmp/p23.out 2>&1
rc=$?
python3 - "$WORK/p23_au.ndjson" <<'PY' > /tmp/p23c.out 2>&1
import json,sys
lines=open(sys.argv[1]).read().rstrip("\n").split("\n")
o=json.loads(lines[0])
assert o["bucket"]=="accepted" and o["fx_fallback_days"]==-1 and o["usd"]==1.10, o
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p23c.out; then
    record "rates_staleness_tie_earlier" 1 ""
else
    record "rates_staleness_tie_earlier" 0 "rc=$rc $(cat /tmp/p23c.out)"
fi

# ---------- Phase 24: digest_fx_fallback_stats --------------
mkdir -p "$WORK/in24"
cat > "$WORK/in24/a.ndjson" <<'EOF'
{"v":1,"id":"ex1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"EUR"}
{"v":1,"id":"fb1","ts":"2026-03-02T10:00:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"EUR"}
{"v":1,"id":"us1","ts":"2026-03-01T11:00:00Z","type":"purchase","user_id":"u","amount":5.00,"currency":"USD"}
EOF
rm -f "$WORK/p24_au.ndjson" "$WORK/p24_digest.json"
/app/eventq ingest --input-dir "$WORK/in24" --rates "$WORK/rates22.json" \
    --output "$WORK/p24_out.json" --rejects "$WORK/p24_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --rates-max-staleness 86400 \
    --audit-log "$WORK/p24_au.ndjson" \
    --audit-log-digest "$WORK/p24_digest.json" >/tmp/p24.out 2>&1
rc=$?
python3 - "$WORK/p24_au.ndjson" "$WORK/p24_digest.json" <<'PY' > /tmp/p24c.out 2>&1
import json,sys,hashlib
audit=open(sys.argv[1],"rb").read()
recs=[json.loads(l) for l in audit.decode().rstrip("\n").split("\n") if l]
by_id={r["id"]:r for r in recs}
assert by_id["ex1"]["fx_fallback_days"]==0
assert by_id["fb1"]["fx_fallback_days"]==-1
assert by_id["us1"]["fx_fallback_days"]==0
d=json.load(open(sys.argv[2]))
fx=d["fx_fallback_stats"]
assert fx["total_monetary"]==3 and fx["exact_day"]==2 and fx["fallback"]==1 and fx["max_fallback_abs_days"]==1, fx
assert d["sha256"]==hashlib.sha256(audit).hexdigest()
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p24c.out; then
    record "digest_fx_fallback_stats" 1 ""
else
    record "digest_fx_fallback_stats" 0 "rc=$rc $(cat /tmp/p24c.out)"
fi

# ---------- Phase 25: rates_preflight_rejects_bad_day_key --------------
cat > "$WORK/rates25.json" <<'EOF'
{"base":"USD","days":{
  "2026-3-1":{"USD":1.0,"EUR":1.10}
}}
EOF
mkdir -p "$WORK/in25"
cat > "$WORK/in25/a.ndjson" <<'EOF'
{"v":1,"id":"x","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
EOF
/app/eventq ingest --input-dir "$WORK/in25" --rates "$WORK/rates25.json" \
    --output "$WORK/p25_out.json" --rejects "$WORK/p25_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p25_au.ndjson" >/tmp/p25.out 2>/tmp/p25.err
rc=$?
ok=1
[ "$rc" = "2" ] || ok=0
grep -q "invalid day key 2026-3-1" /tmp/p25.err || ok=0
[ -f "$WORK/p25_au.ndjson" ] && ok=0
if [ "$ok" = "1" ]; then record "rates_preflight_rejects_bad_day_key" 1 ""; else record "rates_preflight_rejects_bad_day_key" 0 "rc=$rc $(cat /tmp/p25.err)"; fi

# ---------- Phase 26: rates_preflight_rejects_non_numeric --------------
cat > "$WORK/rates26.json" <<'EOF'
{"base":"USD","days":{
  "2026-03-01":{"USD":1.0,"EUR":"1.0"}
}}
EOF
mkdir -p "$WORK/in26"
cat > "$WORK/in26/a.ndjson" <<'EOF'
{"v":1,"id":"x","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
EOF
/app/eventq ingest --input-dir "$WORK/in26" --rates "$WORK/rates26.json" \
    --output "$WORK/p26_out.json" --rejects "$WORK/p26_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p26_au.ndjson" >/tmp/p26.out 2>/tmp/p26.err
rc=$?
ok=1
[ "$rc" = "2" ] || ok=0
grep -q "non-numeric rate for 2026-03-01/EUR" /tmp/p26.err || ok=0
[ -f "$WORK/p26_au.ndjson" ] && ok=0
if [ "$ok" = "1" ]; then record "rates_preflight_rejects_non_numeric" 1 ""; else record "rates_preflight_rejects_non_numeric" 0 "rc=$rc $(cat /tmp/p26.err)"; fi

# ---------- Phase 27: rates_preflight_rejects_bad_base --------------
cat > "$WORK/rates27a.json" <<'EOF'
{"days":{
  "2026-03-01":{"USD":1.0,"EUR":1.10}
}}
EOF
mkdir -p "$WORK/in27"
cat > "$WORK/in27/a.ndjson" <<'EOF'
{"v":1,"id":"x","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
EOF
/app/eventq ingest --input-dir "$WORK/in27" --rates "$WORK/rates27a.json" \
    --output "$WORK/p27a_out.json" --rejects "$WORK/p27a_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p27a_au.ndjson" >/tmp/p27a.out 2>/tmp/p27a.err
rca=$?
cat > "$WORK/rates27b.json" <<'EOF'
{"base":"USD","days":{
  "2026-03-01":{"USD":1.0,"EUR":1.10},
  "2026-03-02":{"USD":0.99,"EUR":1.12}
}}
EOF
/app/eventq ingest --input-dir "$WORK/in27" --rates "$WORK/rates27b.json" \
    --output "$WORK/p27b_out.json" --rejects "$WORK/p27b_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p27b_au.ndjson" >/tmp/p27b.out 2>/tmp/p27b.err
rcb=$?
ok=1
[ "$rca" = "2" ] || ok=0
[ "$rcb" = "2" ] || ok=0
grep -qE "base (required|currency)" /tmp/p27a.err || ok=0
grep -q "base currency USD must have rate 1.0 on day 2026-03-02" /tmp/p27b.err || ok=0
[ -f "$WORK/p27a_au.ndjson" ] && ok=0
[ -f "$WORK/p27b_au.ndjson" ] && ok=0
if [ "$ok" = "1" ]; then record "rates_preflight_rejects_bad_base" 1 ""; else record "rates_preflight_rejects_bad_base" 0 "rca=$rca rcb=$rcb"; fi

# ---------- Phase 28: rates_digest_canonical --------------
cat > "$WORK/rates28_A.json" <<'EOF'
{"base":"USD","days":{
  "2026-03-01":{"USD":1.0,"EUR":1.10,"GBP":1.27},
  "2026-03-02":{"USD":1.0,"EUR":1.12,"GBP":1.28}
}}
EOF
cat > "$WORK/rates28_B.json" <<'EOF'
{"base":"USD","days":{
  "2026-03-02":{"GBP":1.28,"EUR":1.12,"USD":1.0},
  "2026-03-01":{"GBP":1.27,"USD":1.0,"EUR":1.10}
}}
EOF
mkdir -p "$WORK/in28"
cat > "$WORK/in28/a.ndjson" <<'EOF'
{"v":1,"id":"z","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
EOF
rm -f "$WORK/p28A_au.ndjson" "$WORK/p28A_digest.json" "$WORK/p28B_au.ndjson" "$WORK/p28B_digest.json"
/app/eventq ingest --input-dir "$WORK/in28" --rates "$WORK/rates28_A.json" \
    --output "$WORK/p28A_out.json" --rejects "$WORK/p28A_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p28A_au.ndjson" \
    --audit-log-digest "$WORK/p28A_digest.json" >/tmp/p28A.out 2>&1
rcA=$?
/app/eventq ingest --input-dir "$WORK/in28" --rates "$WORK/rates28_B.json" \
    --output "$WORK/p28B_out.json" --rejects "$WORK/p28B_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p28B_au.ndjson" \
    --audit-log-digest "$WORK/p28B_digest.json" >/tmp/p28B.out 2>&1
rcB=$?
python3 - "$WORK/p28A_digest.json" "$WORK/p28B_digest.json" <<'PY' > /tmp/p28c.out 2>&1
import json, sys, hashlib
a=json.load(open(sys.argv[1])); b=json.load(open(sys.argv[2]))
assert a["rates_digest"]==b["rates_digest"]
lines=[
  "base=USD",
  "2026-03-01:EUR=1.1",
  "2026-03-01:GBP=1.27",
  "2026-03-01:USD=1",
  "2026-03-02:EUR=1.12",
  "2026-03-02:GBP=1.28",
  "2026-03-02:USD=1",
]
canon = ("\n".join(lines)+"\n").encode()
assert a["rates_digest"]==hashlib.sha256(canon).hexdigest()
print("OK")
PY
ok=1
[ "$rcA" = "0" ] || ok=0
[ "$rcB" = "0" ] || ok=0
grep -q "^OK$" /tmp/p28c.out || ok=0
if [ "$ok" = "1" ]; then record "rates_digest_canonical" 1 ""; else record "rates_digest_canonical" 0 "rcA=$rcA rcB=$rcB"; fi

# =========================================================================
# Round 5 new phases
# =========================================================================

# ---------- Phase 29: ingest_id_valid_chars --------------
# A run with --ingest-id and no manifest flag must produce byte-identical
# --output/--rejects/--state-out compared to a run without --ingest-id.
# Use identical output basenames in two parallel subdirectories so the
# audit-log digest's embedded `audit_log` path doesn't cause a spurious diff.
mkdir -p "$WORK/in29" "$WORK/p29n" "$WORK/p29i"
cat > "$WORK/in29/a.ndjson" <<'EOF'
{"v":1,"id":"q1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":5.00,"currency":"USD"}
{"v":1,"id":"q2","ts":"2026-03-01T10:00:10Z","type":"login","user_id":"u"}
EOF
(cd "$WORK/p29n" && /app/eventq ingest --input-dir "$WORK/in29" --rates "$WORK/rates.json" \
    --output out.json --rejects rej.txt \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out state.json \
    --audit-log au.ndjson \
    --audit-log-digest digest.json) >/tmp/p29n.out 2>&1
rcn=$?
(cd "$WORK/p29i" && /app/eventq ingest --input-dir "$WORK/in29" --rates "$WORK/rates.json" \
    --output out.json --rejects rej.txt \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out state.json \
    --audit-log au.ndjson \
    --audit-log-digest digest.json \
    --ingest-id "run.2026-04-19_abc-123") >/tmp/p29i.out 2>&1
rci=$?
ok=1
[ "$rcn" = "0" ] || ok=0
[ "$rci" = "0" ] || ok=0
cmp -s "$WORK/p29n/out.json"    "$WORK/p29i/out.json"    || ok=0
cmp -s "$WORK/p29n/rej.txt"     "$WORK/p29i/rej.txt"     || ok=0
cmp -s "$WORK/p29n/state.json"  "$WORK/p29i/state.json"  || ok=0
cmp -s "$WORK/p29n/au.ndjson"   "$WORK/p29i/au.ndjson"   || ok=0
cmp -s "$WORK/p29n/digest.json" "$WORK/p29i/digest.json" || ok=0
# Also make sure no manifest file leaked (neither run passed --out-parquet-manifest).
[ -f "$WORK/p29i/manifest.json" ] && ok=0
if [ "$ok" = "1" ]; then record "ingest_id_valid_chars" 1 ""; else record "ingest_id_valid_chars" 0 "rcn=$rcn rci=$rci"; fi

# ---------- Phase 30: ingest_id_rejects_bad_chars --------------
# A variety of invalid --ingest-id values should exit 2 with the documented
# stderr and produce no output files.
mkdir -p "$WORK/in30"
cat > "$WORK/in30/a.ndjson" <<'EOF'
{"v":1,"id":"x","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
EOF
test_bad_id() {
    local name="$1"; shift
    local value="$1"; shift
    rm -f "$WORK/p30_${name}_out.json" "$WORK/p30_${name}_rej.txt" \
          "$WORK/p30_${name}_out.json.tmp" "$WORK/p30_${name}_rej.txt.tmp"
    /app/eventq ingest --input-dir "$WORK/in30" --rates "$WORK/rates.json" \
        --output "$WORK/p30_${name}_out.json" --rejects "$WORK/p30_${name}_rej.txt" \
        --session-gap 1800 --watermark-lag 604800 \
        --ingest-id "$value" >/tmp/p30_${name}.out 2>/tmp/p30_${name}.err
    local rc=$?
    local ok=1
    [ "$rc" = "2" ] || ok=0
    grep -q "ingest: --ingest-id: invalid" /tmp/p30_${name}.err || ok=0
    # The error should include the regex fragment.
    grep -q "^\\[A-Za-z0-9\\]\\[A-Za-z0-9_.:-\\]\\*\\$" /tmp/p30_${name}.err >/dev/null 2>&1 || \
        grep -q "A-Za-z0-9" /tmp/p30_${name}.err || ok=0
    echo "$ok"
}
all_ok=1
# Leading dash.
r=$(test_bad_id "leading_dash" "-abc"); [ "$r" = "1" ] || all_ok=0
# Leading dot.
r=$(test_bad_id "leading_dot" ".abc"); [ "$r" = "1" ] || all_ok=0
# Leading underscore.
r=$(test_bad_id "leading_underscore" "_abc"); [ "$r" = "1" ] || all_ok=0
# Space inside.
r=$(test_bad_id "space_inside" "abc def"); [ "$r" = "1" ] || all_ok=0
# Slash inside.
r=$(test_bad_id "slash_inside" "abc/def"); [ "$r" = "1" ] || all_ok=0
# Empty.
r=$(test_bad_id "empty" ""); [ "$r" = "1" ] || all_ok=0
# Too long (129 chars).
LONG=$(python3 -c "print('a'*129)")
r=$(test_bad_id "too_long" "$LONG"); [ "$r" = "1" ] || all_ok=0
if [ "$all_ok" = "1" ]; then record "ingest_id_rejects_bad_chars" 1 ""; else record "ingest_id_rejects_bad_chars" 0 "one or more bad values did not produce the expected usage error"; fi

# ---------- Phase 31: manifest_basic --------------
# Run with --out-parquet-manifest + --ingest-id + --audit-log +
# --audit-log-digest + --state-out. Validate schema, key order, sha256s, and
# shard sort order. Multi-shard input with mixed outcomes.
mkdir -p "$WORK/in31"
cat > "$WORK/in31/alpha.ndjson" <<'EOF'
{"v":1,"id":"P1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":5.00,"currency":"USD"}
{"v":1,"id":"B1","ts":"not-a-ts","type":"login","user_id":"u"}
{"v":1,"id":"L1","ts":"2026-03-01T10:05:00Z","type":"login","user_id":"u"}
EOF
cat > "$WORK/in31/beta.ndjson" <<'EOF'
{"v":1,"id":"P2","ts":"2026-03-01T10:10:00Z","type":"purchase","user_id":"u","amount":7.00,"currency":"EUR"}
EOF
rm -f "$WORK/p31_"*
/app/eventq ingest --input-dir "$WORK/in31" --rates "$WORK/rates.json" \
    --output "$WORK/p31_out.json" --rejects "$WORK/p31_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p31_state.json" \
    --audit-log "$WORK/p31_au.ndjson" \
    --audit-log-digest "$WORK/p31_digest.json" \
    --ingest-id "run.2026-04-19_abc-123" \
    --out-parquet-manifest "$WORK/p31_manifest.json" >/tmp/p31.out 2>&1
rc=$?
python3 - "$WORK/p31_manifest.json" "$WORK/in31/alpha.ndjson" "$WORK/in31/beta.ndjson" \
         "$WORK/p31_out.json" "$WORK/p31_rej.txt" "$WORK/p31_state.json" \
         "$WORK/p31_au.ndjson" "$WORK/p31_digest.json" <<'PY' > /tmp/p31c.out 2>&1
import json, sys, hashlib, os

mpath = sys.argv[1]
alpha_path, beta_path = sys.argv[2], sys.argv[3]
summary_path, rejects_path = sys.argv[4], sys.argv[5]
state_path = sys.argv[6]
audit_path, digest_path = sys.argv[7], sys.argv[8]

mtxt = open(mpath).read()
assert mtxt.endswith("\n") and not mtxt.endswith("\n\n"), "manifest must end with a single newline"

m = json.loads(mtxt)
# Top-level key order.
want_keys = ["schema_version","ingest_id","run_index","rates_digest","input_shards","outputs","window"]
idxs = [mtxt.index(f'"{k}"') for k in want_keys]
assert idxs == sorted(idxs), (want_keys, idxs)
assert list(m.keys()) == want_keys, list(m.keys())

# schema_version fixed literal.
assert m["schema_version"] == "eventq.manifest/v1", m["schema_version"]

# ingest_id is the exact string.
assert m["ingest_id"] == "run.2026-04-19_abc-123", m["ingest_id"]
# run_index is 1 (no --state-in).
assert m["run_index"] == 1, m["run_index"]
# rates_digest: 64-char hex.
assert isinstance(m["rates_digest"], str) and len(m["rates_digest"]) == 64, m["rates_digest"]
int(m["rates_digest"], 16)  # hex check

# input_shards: sorted by basename ascending, each with correct fields.
shards = m["input_shards"]
assert [s["shard"] for s in shards] == ["alpha.ndjson", "beta.ndjson"], shards
for s, path in zip(shards, [alpha_path, beta_path]):
    data = open(path, "rb").read()
    want_sha = hashlib.sha256(data).hexdigest()
    assert s["sha256"] == want_sha, s
    assert s["bytes"] == len(data), s
    # events_total = non-blank lines.
    nonblank = sum(1 for ln in data.decode().splitlines() if ln.strip())
    assert s["events_total"] == nonblank, (s, nonblank)
# alpha has 3 lines: P1 (accepted), B1 (invalid bad_ts), L1 (accepted) => 2 accepted.
# beta has 1 line: P2 (accepted) => 1 accepted.
assert shards[0]["events_accepted"] == 2, shards[0]
assert shards[1]["events_accepted"] == 1, shards[1]
# Inner key order.
for s in shards:
    # Inner dict's keys should appear in the manifest text in this order:
    start = mtxt.index(f'"shard": "{s["shard"]}"')
    chunk = mtxt[start:start+400]
    inner_keys = ["shard","sha256","bytes","events_total","events_accepted"]
    ii = [chunk.index(f'"{k}"') for k in inner_keys]
    assert ii == sorted(ii), (s, ii)

# outputs block: exactly five keys in order.
outs = m["outputs"]
assert list(outs.keys()) == ["summary","rejects","state","audit_log","audit_digest"], list(outs.keys())
# Key order in text too.
out_start = mtxt.index('"outputs"')
out_keys_txt = ["summary","rejects","state","audit_log","audit_digest"]
out_idxs = [mtxt.index(f'"{k}"', out_start) for k in out_keys_txt]
assert out_idxs == sorted(out_idxs), out_idxs

def check_entry(entry, path):
    assert isinstance(entry, dict), entry
    assert list(entry.keys()) == ["path","sha256","sha256_short","bytes"], list(entry.keys())
    data = open(path, "rb").read()
    assert entry["path"] == os.path.basename(path), entry
    assert entry["bytes"] == len(data), entry
    assert entry["sha256"] == hashlib.sha256(data).hexdigest(), entry
    assert entry["sha256_short"] == entry["sha256"][:12], entry
    assert len(entry["sha256_short"]) == 12, entry

check_entry(outs["summary"], summary_path)
check_entry(outs["rejects"], rejects_path)
check_entry(outs["state"], state_path)
check_entry(outs["audit_log"], audit_path)
check_entry(outs["audit_digest"], digest_path)

# window block.
win = m["window"]
assert list(win.keys()) == ["min_ts","max_ts","events_accepted_total","events_rejected_total","bucket_counts"], list(win.keys())
# Accepted total = 3; invalid=1 (B1), all others 0 -> rejected total = 1.
assert win["events_accepted_total"] == 3, win
assert win["events_rejected_total"] == 1, win
# min_ts/max_ts from the three accepted events.
assert win["min_ts"] == "2026-03-01T10:00:00Z", win
assert win["max_ts"] == "2026-03-01T10:10:00Z", win

# rates_digest must equal the audit-digest's rates_digest.
dd = json.load(open(digest_path))
assert m["rates_digest"] == dd["rates_digest"], (m["rates_digest"], dd["rates_digest"])
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p31c.out; then record "manifest_basic" 1 ""; else record "manifest_basic" 0 "rc=$rc $(cat /tmp/p31c.out)"; fi

# ---------- Phase 32: manifest_no_optional_outputs --------------
# Run without --state-out / --audit-log / --audit-log-digest: manifest has
# null for those three keys; summary and rejects populated.
mkdir -p "$WORK/in32"
cat > "$WORK/in32/a.ndjson" <<'EOF'
{"v":1,"id":"L1","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
EOF
rm -f "$WORK/p32_"*
/app/eventq ingest --input-dir "$WORK/in32" --rates "$WORK/rates.json" \
    --output "$WORK/p32_out.json" --rejects "$WORK/p32_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --out-parquet-manifest "$WORK/p32_manifest.json" >/tmp/p32.out 2>&1
rc=$?
python3 - "$WORK/p32_manifest.json" "$WORK/p32_out.json" "$WORK/p32_rej.txt" <<'PY' > /tmp/p32c.out 2>&1
import json, sys, hashlib, os
m = json.load(open(sys.argv[1]))
# ingest_id is null (flag not set).
assert m["ingest_id"] is None, m["ingest_id"]
# run_index = 1.
assert m["run_index"] == 1, m["run_index"]
# Optional outputs are null.
outs = m["outputs"]
assert outs["state"] is None, outs
assert outs["audit_log"] is None, outs
assert outs["audit_digest"] is None, outs
# Summary and rejects are populated.
s = outs["summary"]
assert list(s.keys()) == ["path","sha256","sha256_short","bytes"]
data_sum = open(sys.argv[2], "rb").read()
assert s["sha256"] == hashlib.sha256(data_sum).hexdigest()
assert s["sha256_short"] == s["sha256"][:12]
assert s["bytes"] == len(data_sum)
r = outs["rejects"]
data_rej = open(sys.argv[3], "rb").read()
assert r["sha256"] == hashlib.sha256(data_rej).hexdigest()
assert r["sha256_short"] == r["sha256"][:12]
assert r["bytes"] == len(data_rej)
# Window: 1 accepted event.
assert m["window"]["events_accepted_total"] == 1
assert m["window"]["events_rejected_total"] == 0
assert m["window"]["min_ts"] == "2026-03-01T10:00:00Z"
assert m["window"]["max_ts"] == "2026-03-01T10:00:00Z"
# Also verify key order remains intact.
mtxt = open(sys.argv[1]).read()
for k in ["summary","rejects","state","audit_log","audit_digest"]:
    assert f'"{k}"' in mtxt
# Specifically, null entries render as literal null (no trailing .tmp etc).
assert '"state": null' in mtxt
assert '"audit_log": null' in mtxt
assert '"audit_digest": null' in mtxt
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p32c.out; then record "manifest_no_optional_outputs" 1 ""; else record "manifest_no_optional_outputs" 0 "rc=$rc $(cat /tmp/p32c.out)"; fi

# ---------- Phase 33: manifest_determinism --------------
# Two runs with identical inputs must produce byte-identical manifests.
# The manifest records output paths by basename, so keep basenames identical
# across the two runs by placing them in sibling subdirectories.
mkdir -p "$WORK/in33" "$WORK/p33_1" "$WORK/p33_2"
cat > "$WORK/in33/a.ndjson" <<'EOF'
{"v":1,"id":"p","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"EUR"}
{"v":1,"id":"l","ts":"2026-03-01T10:00:01Z","type":"login","user_id":"u"}
EOF
cat > "$WORK/in33/b.ndjson" <<'EOF'
{"v":1,"id":"c","ts":"2026-03-01T10:00:02Z","type":"chargeback","user_id":"u","ref_id":"p"}
EOF
(cd "$WORK/p33_1" && /app/eventq ingest --input-dir "$WORK/in33" --rates "$WORK/rates.json" \
    --output out.json --rejects rej.txt \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out state.json \
    --audit-log au.ndjson \
    --audit-log-digest digest.json \
    --ingest-id "det.run" \
    --out-parquet-manifest manifest.json) >/dev/null 2>&1
(cd "$WORK/p33_2" && /app/eventq ingest --input-dir "$WORK/in33" --rates "$WORK/rates.json" \
    --output out.json --rejects rej.txt \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out state.json \
    --audit-log au.ndjson \
    --audit-log-digest digest.json \
    --ingest-id "det.run" \
    --out-parquet-manifest manifest.json) >/dev/null 2>&1
if cmp -s "$WORK/p33_1/manifest.json" "$WORK/p33_2/manifest.json"; then
    record "manifest_determinism" 1 ""
else
    record "manifest_determinism" 0 "manifest files differ"
fi

# ---------- Phase 34: manifest_strictly_additive --------------
# Run A without manifest flag, run B with it. --output/--rejects/--state-out/
# --audit-log/--audit-log-digest bytes must be identical between runs; the
# manifest only exists in run B.  Use identical output basenames in parallel
# subdirectories so the audit-digest's embedded `audit_log` path matches.
mkdir -p "$WORK/in34" "$WORK/p34A" "$WORK/p34B"
cat > "$WORK/in34/a.ndjson" <<'EOF'
{"v":1,"id":"x1","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
{"v":1,"id":"x2","ts":"2026-03-01T10:10:00Z","type":"purchase","user_id":"u","amount":3.00,"currency":"USD"}
EOF
(cd "$WORK/p34A" && /app/eventq ingest --input-dir "$WORK/in34" --rates "$WORK/rates.json" \
    --output out.json --rejects rej.txt \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out state.json \
    --audit-log au.ndjson \
    --audit-log-digest digest.json) >/dev/null 2>&1
rcA=$?
(cd "$WORK/p34B" && /app/eventq ingest --input-dir "$WORK/in34" --rates "$WORK/rates.json" \
    --output out.json --rejects rej.txt \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out state.json \
    --audit-log au.ndjson \
    --audit-log-digest digest.json \
    --ingest-id "additive" \
    --out-parquet-manifest manifest.json) >/dev/null 2>&1
rcB=$?
ok=1
[ "$rcA" = "0" ] || ok=0
[ "$rcB" = "0" ] || ok=0
cmp -s "$WORK/p34A/out.json"    "$WORK/p34B/out.json"    || ok=0
cmp -s "$WORK/p34A/rej.txt"     "$WORK/p34B/rej.txt"     || ok=0
cmp -s "$WORK/p34A/state.json"  "$WORK/p34B/state.json"  || ok=0
cmp -s "$WORK/p34A/au.ndjson"   "$WORK/p34B/au.ndjson"   || ok=0
cmp -s "$WORK/p34A/digest.json" "$WORK/p34B/digest.json" || ok=0
# Run A must not have a manifest; run B must.
[ -f "$WORK/p34A/manifest.json" ] && ok=0
[ -f "$WORK/p34B/manifest.json" ] || ok=0
# No stray .tmp files.
[ -f "$WORK/p34B/manifest.json.tmp" ] && ok=0
if [ "$ok" = "1" ]; then record "manifest_strictly_additive" 1 ""; else record "manifest_strictly_additive" 0 "rcA=$rcA rcB=$rcB"; fi

# ---------- Phase 35: manifest_schema_version_first --------------
# schema_version must be the very first key in the manifest, preceding
# ingest_id and everything else, with the exact fixed literal value.
mkdir -p "$WORK/in35"
cat > "$WORK/in35/a.ndjson" <<'EOF'
{"v":1,"id":"sv1","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
EOF
rm -f "$WORK/p35_"*
/app/eventq ingest --input-dir "$WORK/in35" --rates "$WORK/rates.json" \
    --output "$WORK/p35_out.json" --rejects "$WORK/p35_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --out-parquet-manifest "$WORK/p35_manifest.json" >/tmp/p35.out 2>&1
rc=$?
python3 - "$WORK/p35_manifest.json" <<'PY' > /tmp/p35c.out 2>&1
import json, sys
mtxt = open(sys.argv[1]).read()
# Must start with "{\n" then "  \"schema_version\": \"eventq.manifest/v1\","
assert mtxt.startswith("{\n"), repr(mtxt[:40])
first_key_line = mtxt.split("\n", 2)[1]
assert first_key_line == '  "schema_version": "eventq.manifest/v1",', repr(first_key_line)
m = json.loads(mtxt)
assert list(m.keys())[0] == "schema_version", list(m.keys())
assert m["schema_version"] == "eventq.manifest/v1", m["schema_version"]
# schema_version must appear before ingest_id in the text.
assert mtxt.index('"schema_version"') < mtxt.index('"ingest_id"')
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p35c.out; then record "manifest_schema_version_first" 1 ""; else record "manifest_schema_version_first" 0 "rc=$rc $(cat /tmp/p35c.out)"; fi

# ---------- Phase 36: manifest_schema_version_literal --------------
# The manifest body must contain the exact string literal on its own line.
if grep -qx '  "schema_version": "eventq.manifest/v1",' "$WORK/p35_manifest.json"; then
    record "manifest_schema_version_literal" 1 ""
else
    record "manifest_schema_version_literal" 0 "schema_version literal line not found verbatim"
fi

# ---------- Phase 37: manifest_key_order_with_schema --------------
# The ordered sequence of top-level keys in a fully-populated manifest must
# be exactly schema_version,ingest_id,run_index,rates_digest,input_shards,
# outputs,window.
mkdir -p "$WORK/in37"
cat > "$WORK/in37/a.ndjson" <<'EOF'
{"v":1,"id":"ko1","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
{"v":1,"id":"ko2","ts":"2026-03-01T10:10:00Z","type":"purchase","user_id":"u","amount":4.00,"currency":"USD"}
EOF
rm -f "$WORK/p37_"*
/app/eventq ingest --input-dir "$WORK/in37" --rates "$WORK/rates.json" \
    --output "$WORK/p37_out.json" --rejects "$WORK/p37_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p37_state.json" \
    --audit-log "$WORK/p37_au.ndjson" \
    --audit-log-digest "$WORK/p37_digest.json" \
    --ingest-id "keyorder.v1" \
    --out-parquet-manifest "$WORK/p37_manifest.json" >/tmp/p37.out 2>&1
rc=$?
got=$(grep -oE '^  "[a-z_]+":' "$WORK/p37_manifest.json" | sed 's/^  "//; s/":$//' | tr '\n' ',' | sed 's/,$//')
want="schema_version,ingest_id,run_index,rates_digest,input_shards,outputs,window"
if [ $rc -eq 0 ] && [ "$got" = "$want" ]; then
    record "manifest_key_order_with_schema" 1 ""
else
    record "manifest_key_order_with_schema" 0 "rc=$rc got=$got want=$want"
fi

# ---------- Phase 38: manifest_window_bucket_counts_present --------------
# Parse the Phase 37 manifest (already produced above with 1 login + 1
# purchase, 2 accepted, 0 rejects) and assert window.bucket_counts exists,
# has exactly the five ASCII-sorted keys, integer values, and appears in the
# manifest text in that order.
python3 - "$WORK/p37_manifest.json" <<'PY' > /tmp/p38c.out 2>&1
import json,sys
mtxt=open(sys.argv[1]).read()
m=json.loads(mtxt)
win=m["window"]
assert "bucket_counts" in win, list(win.keys())
bc=win["bucket_counts"]
want=["accepted","duplicate","invalid","late","unresolved_chargeback"]
assert list(bc.keys())==want, list(bc.keys())
for k,v in bc.items():
    assert isinstance(v,int), (k,v)
    assert v>=0, (k,v)
# window key order in text.
win_start=mtxt.index('"window"')
win_keys=["min_ts","max_ts","events_accepted_total","events_rejected_total","bucket_counts"]
win_idxs=[mtxt.index(f'"{k}"',win_start) for k in win_keys]
assert win_idxs==sorted(win_idxs), win_idxs
# bucket_counts inner key order in text (ASCII-sorted).
bc_start=mtxt.index('"bucket_counts"',win_start)
bc_idxs=[mtxt.index(f'"{k}"',bc_start) for k in want]
assert bc_idxs==sorted(bc_idxs), bc_idxs
# Sanity: accepted == events_accepted_total, sum of non-accepted == rejected.
assert bc["accepted"]==win["events_accepted_total"]
assert bc["duplicate"]+bc["invalid"]+bc["late"]+bc["unresolved_chargeback"]==win["events_rejected_total"]
print("OK")
PY
if grep -q "^OK$" /tmp/p38c.out; then record "manifest_window_bucket_counts_present" 1 ""; else record "manifest_window_bucket_counts_present" 0 "$(cat /tmp/p38c.out)"; fi

# ---------- Phase 39: manifest_window_bucket_counts_values --------------
# Generate a fixture with known per-bucket tallies (current-run only):
#   accepted: 4  (P1 purchase, L1 login, CB1 chargeback resolving P1,
#                 and D1 at 12:30:01 — the later-TS winner of the dedup pair)
#   invalid: 1   (B1 with non-ISO ts => bad_ts)
#   late: 1      (OLD prior to watermark cutoff)
#   duplicate: 1 (D1 at 12:30:00 loses same_run to the 12:30:01 copy)
#   unresolved_chargeback: 1 (CBG refers to a ghost id)
# Use --watermark-lag 3600 so OLD (10:00:00) is late vs watermark max 12:50:00.
mkdir -p "$WORK/in39"
cat > "$WORK/in39/a.ndjson" <<'EOF'
{"v":1,"id":"P1","ts":"2026-03-01T12:00:00Z","type":"purchase","user_id":"u","amount":5.00,"currency":"USD"}
{"v":1,"id":"L1","ts":"2026-03-01T12:10:00Z","type":"login","user_id":"u"}
{"v":1,"id":"CB1","ts":"2026-03-01T12:20:00Z","type":"chargeback","user_id":"u","ref_id":"P1"}
{"v":1,"id":"B1","ts":"not-a-ts","type":"login","user_id":"u"}
{"v":1,"id":"D1","ts":"2026-03-01T12:30:00Z","type":"login","user_id":"u"}
{"v":1,"id":"D1","ts":"2026-03-01T12:30:01Z","type":"login","user_id":"u"}
{"v":1,"id":"CBG","ts":"2026-03-01T12:40:00Z","type":"chargeback","user_id":"u","ref_id":"ghost"}
{"v":1,"id":"OLD","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
EOF
rm -f "$WORK/p39_"*
/app/eventq ingest --input-dir "$WORK/in39" --rates "$WORK/rates.json" \
    --output "$WORK/p39_out.json" --rejects "$WORK/p39_rej.txt" \
    --session-gap 1800 --watermark-lag 3600 \
    --out-parquet-manifest "$WORK/p39_manifest.json" >/tmp/p39.out 2>&1
rc=$?
python3 - "$WORK/p39_manifest.json" <<'PY' > /tmp/p39c.out 2>&1
import json,sys
m=json.load(open(sys.argv[1]))
win=m["window"]
bc=win["bucket_counts"]
want=["accepted","duplicate","invalid","late","unresolved_chargeback"]
assert list(bc.keys())==want, list(bc.keys())
expected={"accepted":4,"duplicate":1,"invalid":1,"late":1,"unresolved_chargeback":1}
assert bc==expected, (bc, expected)
assert win["events_accepted_total"]==4, win
assert win["events_rejected_total"]==4, win
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p39c.out; then record "manifest_window_bucket_counts_values" 1 ""; else record "manifest_window_bucket_counts_values" 0 "rc=$rc $(cat /tmp/p39c.out)"; fi

# ---------- Phase 40: manifest_window_bucket_counts_empty_input --------------
# Empty input must still emit all 5 bucket_counts keys, each == 0.
mkdir -p "$WORK/in40"
: > "$WORK/in40/a.ndjson"
rm -f "$WORK/p40_"*
/app/eventq ingest --input-dir "$WORK/in40" --rates "$WORK/rates.json" \
    --output "$WORK/p40_out.json" --rejects "$WORK/p40_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --out-parquet-manifest "$WORK/p40_manifest.json" >/tmp/p40.out 2>&1
rc=$?
python3 - "$WORK/p40_manifest.json" <<'PY' > /tmp/p40c.out 2>&1
import json,sys
mtxt=open(sys.argv[1]).read()
m=json.loads(mtxt)
win=m["window"]
assert win["min_ts"] is None and win["max_ts"] is None, win
assert win["events_accepted_total"]==0 and win["events_rejected_total"]==0, win
bc=win["bucket_counts"]
want=["accepted","duplicate","invalid","late","unresolved_chargeback"]
assert list(bc.keys())==want, list(bc.keys())
for k in want:
    assert bc[k]==0, (k, bc)
# Key order in text preserved.
win_start=mtxt.index('"window"')
win_keys=["min_ts","max_ts","events_accepted_total","events_rejected_total","bucket_counts"]
win_idxs=[mtxt.index(f'"{k}"',win_start) for k in win_keys]
assert win_idxs==sorted(win_idxs), win_idxs
# Still ends with single trailing newline.
assert mtxt.endswith("\n") and not mtxt.endswith("\n\n")
# No stray .tmp file.
import os
assert not os.path.exists(sys.argv[1]+".tmp")
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p40c.out; then record "manifest_window_bucket_counts_empty_input" 1 ""; else record "manifest_window_bucket_counts_empty_input" 0 "rc=$rc $(cat /tmp/p40c.out)"; fi

# ---------- Phase 41: manifest_output_sha256_short_present --------------
# All outputs (summary, rejects, and the optional state/audit_log/audit_digest
# when present) must carry a `sha256_short` field that is the lowercase-hex
# first-12 chars of the already-emitted `sha256`.
mkdir -p "$WORK/in41"
cat > "$WORK/in41/a.ndjson" <<'EOF'
{"v":1,"id":"s1","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
{"v":1,"id":"s2","ts":"2026-03-01T10:10:00Z","type":"purchase","user_id":"u","amount":4.00,"currency":"USD"}
EOF
rm -f "$WORK/p41_"*
/app/eventq ingest --input-dir "$WORK/in41" --rates "$WORK/rates.json" \
    --output "$WORK/p41_out.json" --rejects "$WORK/p41_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p41_state.json" \
    --audit-log "$WORK/p41_au.ndjson" \
    --audit-log-digest "$WORK/p41_digest.json" \
    --ingest-id "shortsha" \
    --out-parquet-manifest "$WORK/p41_manifest.json" >/tmp/p41.out 2>&1
rc=$?
python3 - "$WORK/p41_manifest.json" <<'PY' > /tmp/p41c.out 2>&1
import json,sys,re
m=json.load(open(sys.argv[1]))
outs=m["outputs"]
for name in ["summary","rejects","state","audit_log","audit_digest"]:
    e=outs[name]
    assert isinstance(e,dict), (name, e)
    assert "sha256_short" in e, (name, e)
    short=e["sha256_short"]
    assert isinstance(short, str) and len(short)==12, (name, short)
    assert re.fullmatch(r"[0-9a-f]{12}", short), (name, short)
    assert short == e["sha256"][:12], (name, e)
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p41c.out; then record "manifest_output_sha256_short_present" 1 ""; else record "manifest_output_sha256_short_present" 0 "rc=$rc $(cat /tmp/p41c.out)"; fi

# ---------- Phase 42: manifest_output_key_order --------------
# Inside each output object the keys must appear in the exact order
# path, sha256, sha256_short, bytes.
python3 - "$WORK/p41_manifest.json" <<'PY' > /tmp/p42c.out 2>&1
import json,sys
mtxt=open(sys.argv[1]).read()
m=json.loads(mtxt)
want=["path","sha256","sha256_short","bytes"]
for name in ["summary","rejects","state","audit_log","audit_digest"]:
    e=m["outputs"][name]
    assert list(e.keys())==want, (name, list(e.keys()))
# Also check the on-disk text order for each output block.
for name in ["summary","rejects","state","audit_log","audit_digest"]:
    anchor=mtxt.index(f'"{name}"')
    # Seek forward to the opening brace of this entry and isolate a small slice
    brace=mtxt.index("{", anchor)
    end=mtxt.index("}", brace)
    chunk=mtxt[brace:end]
    idxs=[chunk.index(f'"{k}"') for k in want]
    assert idxs==sorted(idxs), (name, idxs, chunk)
print("OK")
PY
if grep -q "^OK$" /tmp/p42c.out; then record "manifest_output_key_order" 1 ""; else record "manifest_output_key_order" 0 "$(cat /tmp/p42c.out)"; fi

# ---------- Phase 43: signature_missing_manifest_flag --------------
# --manifest-signature without --out-parquet-manifest must exit 2 with the
# exact stderr line.
mkdir -p "$WORK/in43"
cat > "$WORK/in43/a.ndjson" <<'EOF'
{"v":1,"id":"x","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
EOF
rm -f "$WORK/p43_sig.json" "$WORK/p43_out.json" "$WORK/p43_rej.txt"
/app/eventq ingest --input-dir "$WORK/in43" --rates "$WORK/rates.json" \
    --output "$WORK/p43_out.json" --rejects "$WORK/p43_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --manifest-signature "$WORK/p43_sig.json" >/tmp/p43.out 2>/tmp/p43.err
rc=$?
ok=1
[ "$rc" = "2" ] || ok=0
want_line="ingest: --manifest-signature requires --out-parquet-manifest"
grep -Fq "$want_line" /tmp/p43.err || ok=0
[ -f "$WORK/p43_sig.json" ] && ok=0
[ -f "$WORK/p43_sig.json.tmp" ] && ok=0
if [ "$ok" = "1" ]; then record "signature_missing_manifest_flag" 1 ""; else record "signature_missing_manifest_flag" 0 "rc=$rc $(cat /tmp/p43.err)"; fi

# ---------- Phase 44: signature_basic --------------
# Signature must have 5 keys in the documented order; manifest_sha256/bytes
# agree with the manifest file; signed_at_utc equals window.max_ts;
# tool_version is the fixed literal.
mkdir -p "$WORK/in44"
cat > "$WORK/in44/a.ndjson" <<'EOF'
{"v":1,"id":"L1","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
{"v":1,"id":"P1","ts":"2026-03-01T10:30:00Z","type":"purchase","user_id":"u","amount":9.00,"currency":"USD"}
EOF
rm -f "$WORK/p44_"*
/app/eventq ingest --input-dir "$WORK/in44" --rates "$WORK/rates.json" \
    --output "$WORK/p44_out.json" --rejects "$WORK/p44_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p44_state.json" \
    --audit-log "$WORK/p44_au.ndjson" \
    --audit-log-digest "$WORK/p44_digest.json" \
    --ingest-id "sig.basic" \
    --out-parquet-manifest "$WORK/p44_manifest.json" \
    --manifest-signature "$WORK/p44_sig.json" >/tmp/p44.out 2>&1
rc=$?
python3 - "$WORK/p44_manifest.json" "$WORK/p44_sig.json" <<'PY' > /tmp/p44c.out 2>&1
import json,sys,hashlib,os,re
mpath=sys.argv[1]; spath=sys.argv[2]
mbytes=open(mpath,"rb").read()
stxt=open(spath).read()
assert stxt.endswith("\n") and not stxt.endswith("\n\n"), repr(stxt[-6:])
# Pretty-printed with 2-space indent: every non-brace line begins with "  ".
for ln in stxt.split("\n"):
    if ln.strip() in ("{","}",""):
        continue
    assert ln.startswith("  "), repr(ln)
s=json.loads(stxt)
want_keys=["manifest_path","manifest_sha256","manifest_bytes","signed_at_utc","tool_version"]
assert list(s.keys())==want_keys, list(s.keys())
# Text ordering.
idxs=[stxt.index(f'"{k}"') for k in want_keys]
assert idxs==sorted(idxs), idxs
# manifest_path is basename only.
assert s["manifest_path"]==os.path.basename(mpath), s["manifest_path"]
# manifest_sha256 matches manifest bytes.
assert s["manifest_sha256"]==hashlib.sha256(mbytes).hexdigest(), s
assert re.fullmatch(r"[0-9a-f]{64}", s["manifest_sha256"]), s["manifest_sha256"]
# manifest_bytes agrees with file size.
assert s["manifest_bytes"]==len(mbytes), s
# signed_at_utc == manifest window.max_ts (non-null here).
m=json.loads(mbytes.decode())
assert m["window"]["max_ts"] is not None, m["window"]
assert s["signed_at_utc"]==m["window"]["max_ts"], (s["signed_at_utc"], m["window"]["max_ts"])
# tool_version fixed literal.
assert s["tool_version"]=="eventq/0.5.0", s["tool_version"]
# No stray .tmp.
assert not os.path.exists(spath+".tmp")
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p44c.out; then record "signature_basic" 1 ""; else record "signature_basic" 0 "rc=$rc $(cat /tmp/p44c.out)"; fi

# ---------- Phase 45: signature_deterministic --------------
# Same input, two runs in sibling dirs with the same basenames must produce a
# byte-identical signature file.
mkdir -p "$WORK/in45" "$WORK/p45_1" "$WORK/p45_2"
cat > "$WORK/in45/a.ndjson" <<'EOF'
{"v":1,"id":"d1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"EUR"}
{"v":1,"id":"d2","ts":"2026-03-01T10:10:00Z","type":"login","user_id":"u"}
EOF
(cd "$WORK/p45_1" && /app/eventq ingest --input-dir "$WORK/in45" --rates "$WORK/rates.json" \
    --output out.json --rejects rej.txt \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out state.json \
    --audit-log au.ndjson \
    --audit-log-digest digest.json \
    --ingest-id "det.sig" \
    --out-parquet-manifest manifest.json \
    --manifest-signature sig.json) >/dev/null 2>&1
(cd "$WORK/p45_2" && /app/eventq ingest --input-dir "$WORK/in45" --rates "$WORK/rates.json" \
    --output out.json --rejects rej.txt \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out state.json \
    --audit-log au.ndjson \
    --audit-log-digest digest.json \
    --ingest-id "det.sig" \
    --out-parquet-manifest manifest.json \
    --manifest-signature sig.json) >/dev/null 2>&1
if cmp -s "$WORK/p45_1/sig.json" "$WORK/p45_2/sig.json" && cmp -s "$WORK/p45_1/manifest.json" "$WORK/p45_2/manifest.json"; then
    record "signature_deterministic" 1 ""
else
    record "signature_deterministic" 0 "signature or manifest differs"
fi

# ---------- Phase 46: signature_empty_max_ts_fallback --------------
# Empty input => window.max_ts is JSON null; signed_at_utc must fall back to
# the fixed literal "1970-01-01T00:00:00Z".
mkdir -p "$WORK/in46"
: > "$WORK/in46/a.ndjson"
rm -f "$WORK/p46_"*
/app/eventq ingest --input-dir "$WORK/in46" --rates "$WORK/rates.json" \
    --output "$WORK/p46_out.json" --rejects "$WORK/p46_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --out-parquet-manifest "$WORK/p46_manifest.json" \
    --manifest-signature "$WORK/p46_sig.json" >/tmp/p46.out 2>&1
rc=$?
python3 - "$WORK/p46_manifest.json" "$WORK/p46_sig.json" <<'PY' > /tmp/p46c.out 2>&1
import json,sys
m=json.load(open(sys.argv[1]))
assert m["window"]["max_ts"] is None, m["window"]
s=json.load(open(sys.argv[2]))
assert s["signed_at_utc"]=="1970-01-01T00:00:00Z", s["signed_at_utc"]
assert s["tool_version"]=="eventq/0.5.0", s["tool_version"]
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p46c.out; then record "signature_empty_max_ts_fallback" 1 ""; else record "signature_empty_max_ts_fallback" 0 "rc=$rc $(cat /tmp/p46c.out)"; fi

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
    exit 0
fi
