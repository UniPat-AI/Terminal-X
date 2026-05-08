#!/bin/bash
# Round 4 tests: fx_lookup split (correction) + --rates-strict (extension).

mkdir -p /logs/verifier
WORK=/tmp/eventq_r4_test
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
# login at line 1: no fx_fallback_days.
keys0=list(json.loads(lines[0]).keys())
assert keys0==want_login, keys0
# purchase at line 2, refund at line 3: fx_fallback_days appended.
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

# ---------- Phase 4: invalid reason codes (updated for Round 4 split) --------------
mkdir -p "$WORK/in4"
# missing_id / bad_ts / missing_user / fx_unknown_currency (JPY not in rates).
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
# Round 4: JPY is an unknown currency (never appears in rates) -> fx_unknown_currency.
assert reasons[3]=="fx_unknown_currency", reasons
# fx_lookup must NOT appear in Round 4 audit logs.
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

# ---------- Phase 14: digest_basic multi-bucket (updated: fx_unknown_currency) --------------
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
# fx_lookup must NOT appear under Round 4.
assert "fx_lookup" not in d["invalid_reasons"], d["invalid_reasons"]
# Round 4: JPY rejected as fx_unknown_currency (JPY is not in any day's rates).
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
# fx_fallback_stats: all four keys present, integers; this input has no --rates-max-staleness,
# so fallback is always 0 and max_fallback_abs_days is 0. P1 is the one accepted purchase.
fx=d["fx_fallback_stats"]
assert set(fx.keys())=={"total_monetary","exact_day","fallback","max_fallback_abs_days"}, fx
assert fx["total_monetary"]==1 and fx["exact_day"]==1 and fx["fallback"]==0 and fx["max_fallback_abs_days"]==0, fx
fs_start=dtxt.index('"fx_fallback_stats"')
for k in ["total_monetary","exact_day","fallback","max_fallback_abs_days"]:
    assert dtxt.index(f'"{k}"', fs_start) > fs_start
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

# =========================================================================
# Round 4 new phases
# =========================================================================

# ---------- Phase 18: fx_unknown_currency vs fx_no_rate_for_date --------------
# Rates layout: day 2026-03-01 has USD + EUR; day 2026-03-02 has only USD.
# JPY never appears in any day -> fx_unknown_currency.
# EUR on 2026-03-02 IS a known currency but has no entry that day -> fx_no_rate_for_date.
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
# Arrival order: j1 (JPY, 2026-03-01), e2 (EUR, 2026-03-02), e1 (EUR, 2026-03-01).
# j1: JPY never appears anywhere -> fx_unknown_currency.
assert objs[0]["id"]=="j1"
assert objs[0]["bucket"]=="invalid"
assert objs[0]["reason"]=="fx_unknown_currency", objs[0]
# e2: EUR is known (appears on 2026-03-01) but missing on 2026-03-02 -> fx_no_rate_for_date.
assert objs[1]["id"]=="e2"
assert objs[1]["bucket"]=="invalid"
assert objs[1]["reason"]=="fx_no_rate_for_date", objs[1]
# e1: EUR on 2026-03-01 has rate 1.10 -> accepted.
assert objs[2]["id"]=="e1"
assert objs[2]["bucket"]=="accepted"
# fx_lookup must not appear anywhere.
for o in objs:
    if o["bucket"]=="invalid":
        assert o["reason"]!="fx_lookup", o
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p18c.out; then record "fx_unknown_currency_vs_no_rate" 1 ""; else record "fx_unknown_currency_vs_no_rate" 0 "rc=$rc $(cat /tmp/p18c.out)"; fi

# ---------- Phase 19: rates_strict_bad_rate --------------
# rates.json with EUR=0 on 2026-03-01. USD stays 1.0.
# Without --rates-strict: fx_no_rate_for_date.
# With --rates-strict: fx_bad_rate.
cat > "$WORK/rates19.json" <<'EOF'
{"base":"USD","days":{
  "2026-03-01":{"USD":1.0,"EUR":0.0}
}}
EOF
mkdir -p "$WORK/in19"
cat > "$WORK/in19/a.ndjson" <<'EOF'
{"v":1,"id":"z1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.0,"currency":"EUR"}
EOF

# Run A: no --rates-strict.
rm -f "$WORK/p19A_au.ndjson"
/app/eventq ingest --input-dir "$WORK/in19" --rates "$WORK/rates19.json" \
    --output "$WORK/p19A_out.json" --rejects "$WORK/p19A_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p19A_au.ndjson" >/tmp/p19A.out 2>&1
rcA=$?

# Run B: --rates-strict.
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
# Run A without --rates-strict: EUR rate is 0 -> treated as fx_no_rate_for_date
# (the rate entry exists but is unusable; spec says without strict, bad rate maps
# to fx_no_rate_for_date).
assert len(la)==1, la
oa=json.loads(la[0])
assert oa["bucket"]=="invalid", oa
assert oa["reason"]=="fx_no_rate_for_date", oa
# Run B with --rates-strict: -> fx_bad_rate.
assert len(lb)==1, lb
ob=json.loads(lb[0])
assert ob["bucket"]=="invalid", ob
assert ob["reason"]=="fx_bad_rate", ob
print("OK")
PY
if [ $rcA -eq 0 ] && [ $rcB -eq 0 ] && grep -q "^OK$" /tmp/p19c.out; then record "rates_strict_bad_rate" 1 ""; else record "rates_strict_bad_rate" 0 "rcA=$rcA rcB=$rcB $(cat /tmp/p19c.out)"; fi

# ---------- Phase 20: rates_strict_backcompat (flag off = same bytes) --------------
# --rates-strict with no events that would be affected must produce byte-identical
# --output/--rejects/--state-out vs a run without the flag.
mkdir -p "$WORK/in20"
cat > "$WORK/in20/a.ndjson" <<'EOF'
{"v":1,"id":"a1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":5.00,"currency":"USD"}
{"v":1,"id":"a2","ts":"2026-03-01T10:00:10Z","type":"purchase","user_id":"u","amount":7.00,"currency":"EUR"}
{"v":1,"id":"a3","ts":"2026-03-01T10:00:20Z","type":"login","user_id":"u"}
EOF

# Run without flag.
/app/eventq ingest --input-dir "$WORK/in20" --rates "$WORK/rates.json" \
    --output "$WORK/p20_no_out.json" --rejects "$WORK/p20_no_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p20_no_state.json" \
    --audit-log "$WORK/p20_no_au.ndjson" >/tmp/p20n.out 2>&1
rcn=$?

# Run with --rates-strict.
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
# Audit log also byte-identical when flag doesn't trigger any rejection.
cmp -s "$WORK/p20_no_au.ndjson"  "$WORK/p20_st_au.ndjson"  || ok=0
if [ "$ok" = "1" ]; then record "rates_strict_backcompat" 1 ""; else record "rates_strict_backcompat" 0 "rcn=$rcn rcs=$rcs"; fi

# ---------- Phase 21: digest_includes_new_reasons --------------
# Use a rates file that triggers all three new codes in one run (under --rates-strict):
#   fx_unknown_currency: JPY (never in rates)
#   fx_no_rate_for_date: EUR on 2026-03-02 (EUR known on 2026-03-01 only)
#   fx_bad_rate: GBP=NaN-like -> use 0 as a bad rate on 2026-03-01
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
# Verify each event's reason.
by_id={r["id"]:r for r in recs}
assert by_id["j1"]["bucket"]=="invalid" and by_id["j1"]["reason"]=="fx_unknown_currency"
assert by_id["e2"]["bucket"]=="invalid" and by_id["e2"]["reason"]=="fx_no_rate_for_date"
assert by_id["g1"]["bucket"]=="invalid" and by_id["g1"]["reason"]=="fx_bad_rate"
assert by_id["g2"]["bucket"]=="invalid" and by_id["g2"]["reason"]=="fx_bad_rate"
# Digest.
dtxt=open(sys.argv[2]).read()
d=json.loads(dtxt)
inv=d["invalid_reasons"]
# Exactly these three codes in the histogram.
assert set(inv.keys())=={"fx_unknown_currency","fx_no_rate_for_date","fx_bad_rate"}, inv
assert inv["fx_unknown_currency"]==1
assert inv["fx_no_rate_for_date"]==1
assert inv["fx_bad_rate"]==2
# Keys sorted ascending.
assert list(inv.keys())==sorted(inv.keys())
# fx_lookup must not appear.
assert "fx_lookup" not in inv
# Alphabetical order: fx_bad_rate < fx_no_rate_for_date < fx_unknown_currency.
ir_start=dtxt.index('"invalid_reasons"')
i_bad=dtxt.index('"fx_bad_rate"',ir_start)
i_no=dtxt.index('"fx_no_rate_for_date"',ir_start)
i_unk=dtxt.index('"fx_unknown_currency"',ir_start)
assert i_bad < i_no < i_unk, (i_bad, i_no, i_unk)
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p21c.out; then record "digest_includes_new_reasons" 1 ""; else record "digest_includes_new_reasons" 0 "rc=$rc $(cat /tmp/p21c.out)"; fi

# ---------- Phase 22: rates_staleness_fallback --------------
# EUR only on 2026-03-01 and 2026-03-03 (D1 and D3, not D2).
# Event on 2026-03-02 in EUR:
#   - With --rates-max-staleness 86400 -> D1 (fx_fallback_days=-1) accepted.
#   - Without --rates-max-staleness -> fx_no_rate_for_date.
#   - With --rates-max-staleness 3600 -> too small -> fx_no_rate_for_date.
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

# Run A: no staleness.
rm -f "$WORK/p22A_au.ndjson"
/app/eventq ingest --input-dir "$WORK/in22" --rates "$WORK/rates22.json" \
    --output "$WORK/p22A_out.json" --rejects "$WORK/p22A_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --audit-log "$WORK/p22A_au.ndjson" >/tmp/p22A.out 2>&1
rcA=$?

# Run B: --rates-max-staleness 86400 (1 day).
rm -f "$WORK/p22B_au.ndjson"
/app/eventq ingest --input-dir "$WORK/in22" --rates "$WORK/rates22.json" \
    --output "$WORK/p22B_out.json" --rejects "$WORK/p22B_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --rates-max-staleness 86400 \
    --audit-log "$WORK/p22B_au.ndjson" >/tmp/p22B.out 2>&1
rcB=$?

# Run C: --rates-max-staleness 3600 (too small).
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
assert len(la)==1, la
oa=json.loads(la[0])
assert oa["bucket"]=="invalid" and oa["reason"]=="fx_no_rate_for_date", oa
lb=open(sys.argv[2]).read().rstrip("\n").split("\n")
assert len(lb)==1, lb
ob=json.loads(lb[0])
assert ob["bucket"]=="accepted", ob
assert ob["fx_fallback_days"]==-1, ob
# Rate used = 1.10 (from 2026-03-01) * amount 1.00 -> usd=1.10.
assert ob["usd"]==1.10, ob
lc=open(sys.argv[3]).read().rstrip("\n").split("\n")
assert len(lc)==1, lc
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
# Same rates22 layout (EUR on D1 and D3, not D2). With --rates-max-staleness 172800
# (allows +-2d), D1 and D3 are equidistant; tie goes to D1 (earlier).
# fx_fallback_days must be -1, not +1.
/app/eventq ingest --input-dir "$WORK/in22" --rates "$WORK/rates22.json" \
    --output "$WORK/p23_out.json" --rejects "$WORK/p23_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --rates-max-staleness 172800 \
    --audit-log "$WORK/p23_au.ndjson" >/tmp/p23.out 2>&1
rc=$?
python3 - "$WORK/p23_au.ndjson" <<'PY' > /tmp/p23c.out 2>&1
import json,sys
lines=open(sys.argv[1]).read().rstrip("\n").split("\n")
assert len(lines)==1, lines
o=json.loads(lines[0])
assert o["bucket"]=="accepted", o
assert o["fx_fallback_days"]==-1, o  # earlier day wins on tie.
assert o["usd"]==1.10, o  # used D1 rate 1.10.
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p23c.out; then
    record "rates_staleness_tie_earlier" 1 ""
else
    record "rates_staleness_tie_earlier" 0 "rc=$rc $(cat /tmp/p23c.out)"
fi

# ---------- Phase 24: digest_fx_fallback_stats --------------
# Multi-event input: one exact-day EUR, one fallback EUR (day 2), one exact-day
# USD. With --rates-max-staleness 86400:
#   e_exact (D1 EUR, rate 1.10) -> accepted, fx_fallback_days=0
#   e_fb    (D2 EUR, fallback -> D1) -> accepted, fx_fallback_days=-1
#   u_exact (D1 USD)            -> accepted, fx_fallback_days=0
# Digest fx_fallback_stats: total_monetary=3, exact_day=2, fallback=1,
# max_fallback_abs_days=1.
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
lines=audit.decode().rstrip("\n").split("\n")
recs=[json.loads(l) for l in lines if l]
by_id={r["id"]:r for r in recs}
assert by_id["ex1"]["bucket"]=="accepted" and by_id["ex1"]["fx_fallback_days"]==0, by_id["ex1"]
assert by_id["fb1"]["bucket"]=="accepted" and by_id["fb1"]["fx_fallback_days"]==-1, by_id["fb1"]
assert by_id["us1"]["bucket"]=="accepted" and by_id["us1"]["fx_fallback_days"]==0, by_id["us1"]
d=json.load(open(sys.argv[2]))
fx=d["fx_fallback_stats"]
assert fx["total_monetary"]==3, fx
assert fx["exact_day"]==2, fx
assert fx["fallback"]==1, fx
assert fx["max_fallback_abs_days"]==1, fx
# sha256 still matches audit bytes.
assert d["sha256"]==hashlib.sha256(audit).hexdigest()
# Top-level key order includes fx_fallback_stats and rates_digest between resolved_against and sha256.
dtxt=open(sys.argv[2]).read()
keys_in_order=["audit_log","total_records","bucket_counts","invalid_reasons","duplicate_reasons","resolved_against","fx_fallback_stats","rates_digest","sha256"]
idxs=[dtxt.index(f'"{k}"') for k in keys_in_order]
assert idxs==sorted(idxs), idxs
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p24c.out; then
    record "digest_fx_fallback_stats" 1 ""
else
    record "digest_fx_fallback_stats" 0 "rc=$rc $(cat /tmp/p24c.out)"
fi

# ---------- Phase 25: rates_preflight_rejects_bad_day_key --------------
# Day key "2026-3-1" is not zero-padded -> preflight rejects with exit 2.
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
# Rate value "1.0" as a JSON string -> preflight rejects with exit 2.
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
# (a) base missing -> exit 2.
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

# (b) USD rate != 1.0 on some day -> exit 2.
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
# (a) error mentions base required/base field
grep -qE "base (required|currency)" /tmp/p27a.err || ok=0
# (b) error mentions base currency USD must have rate 1.0 on day 2026-03-02
grep -q "base currency USD must have rate 1.0 on day 2026-03-02" /tmp/p27b.err || ok=0
[ -f "$WORK/p27a_au.ndjson" ] && ok=0
[ -f "$WORK/p27b_au.ndjson" ] && ok=0
if [ "$ok" = "1" ]; then record "rates_preflight_rejects_bad_base" 1 ""; else record "rates_preflight_rejects_bad_base" 0 "rca=$rca rcb=$rcb a=$(cat /tmp/p27a.err) b=$(cat /tmp/p27b.err)"; fi

# ---------- Phase 28: rates_digest_canonical --------------
# Two runs with the same logical rates but different JSON key ordering within
# a day should produce identical rates_digest. Compute the expected digest in
# python and compare.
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
a=json.load(open(sys.argv[1]))
b=json.load(open(sys.argv[2]))
assert "rates_digest" in a and "rates_digest" in b
assert a["rates_digest"]==b["rates_digest"], (a["rates_digest"], b["rates_digest"])
# Expected canonical bytes:
# base=USD\n
# 2026-03-01:EUR=1.1\n 2026-03-01:GBP=1.27\n 2026-03-01:USD=1\n
# 2026-03-02:EUR=1.12\n 2026-03-02:GBP=1.28\n 2026-03-02:USD=1\n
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
want = hashlib.sha256(canon).hexdigest()
assert a["rates_digest"]==want, (a["rates_digest"], want)
print("OK")
PY
ok=1
[ "$rcA" = "0" ] || ok=0
[ "$rcB" = "0" ] || ok=0
grep -q "^OK$" /tmp/p28c.out || ok=0
if [ "$ok" = "1" ]; then record "rates_digest_canonical" 1 ""; else record "rates_digest_canonical" 0 "rcA=$rcA rcB=$rcB $(cat /tmp/p28c.out)"; fi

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
