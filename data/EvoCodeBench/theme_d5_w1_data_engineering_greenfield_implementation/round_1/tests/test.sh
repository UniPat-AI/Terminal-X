#!/bin/bash
# Round 1 tests for eventq.

mkdir -p /logs/verifier
WORK=/tmp/eventq_r1_test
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

# Standard day-partitioned FX.
cat > "$WORK/rates.json" <<'EOF'
{"base":"USD","days":{
  "2026-03-01":{"USD":1.0,"EUR":1.10,"GBP":1.27,"JPY":0.0067},
  "2026-03-02":{"USD":1.0,"EUR":1.12,"GBP":1.28,"JPY":0.0068}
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

/app/eventq >/tmp/u.out 2>&1
rc=$?
if [ $rc -eq 2 ]; then record "exit2_no_sub" 1 ""; else record "exit2_no_sub" 0 "rc=$rc"; fi

# ---------- Phase 1: multi-shard happy path --------------
mkdir -p "$WORK/in1"
# Shard A
cat > "$WORK/in1/a.ndjson" <<'EOF'
{"v":1,"id":"e1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
{"v":1,"id":"e3","ts":"2026-03-01T11:15:00Z","type":"refund","user_id":"u1","amount":5.00,"currency":"GBP"}
{"v":1,"id":"e4","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"u1"}
EOF
# Shard B - note different order so sort matters
cat > "$WORK/in1/b.ndjson" <<'EOF'
{"v":2,"id":"e2","ts":"2026-03-01T10:30:00Z","event_type":"purchase","actor":"u2","amount_cents":1000,"currency":"EUR"}
{"v":2,"id":"e5","ts":"2026-03-01T13:45:00Z","event_type":"signup","actor":"u3"}
EOF
# Dotfile and non-ndjson should be ignored.
echo 'bogus not ndjson' > "$WORK/in1/ignore.txt"
cat > "$WORK/in1/.hidden.ndjson" <<'EOF'
{"v":1,"id":"HIDDEN","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":1.00,"currency":"USD"}
EOF
mkdir -p "$WORK/in1/subdir"
cat > "$WORK/in1/subdir/c.ndjson" <<'EOF'
{"v":1,"id":"SUBDIR","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u9","amount":1.00,"currency":"USD"}
EOF
ln -s "$WORK/in1/a.ndjson" "$WORK/in1/link_to_file.ndjson"
ln -s "$WORK/in1/subdir" "$WORK/in1/link_to_dir"

/app/eventq ingest --input-dir "$WORK/in1" --rates "$WORK/rates.json" --output "$WORK/out1.json" --rejects "$WORK/rej1.txt" --session-gap 1800 --watermark-lag 86400 >/tmp/p1.out 2>&1
rc=$?
if [ $rc -eq 0 ]; then record "p1_exit0" 1 ""; else record "p1_exit0" 0 "rc=$rc out=$(cat /tmp/p1.out)"; fi

python3 - "$WORK/out1.json" <<'PY' > /tmp/p1_check.out 2>&1
import json,sys
raw=open(sys.argv[1]).read()
assert raw.endswith("\n"), "missing trailing newline"
d=json.loads(raw)
# Hidden dotfile, symlinks, and subdir must be ignored; 5 events survive.
assert d["total_events"]==5, d
assert d["unique_users"]==3, d
bt=d["by_type"]
assert list(bt.keys())==["chargeback","login","purchase","refund","signup"]
assert bt["purchase"]["count"]==2
# purchase totals: 10 USD + 10 EUR * 1.10 = 21.00
assert bt["purchase"]["total_usd"]==21.00, bt["purchase"]
assert bt["purchase"]["avg_usd"]==10.50
# refund: 5 GBP * 1.27 = 6.35
assert abs(bt["refund"]["total_usd"]-6.35)<1e-9
assert bt["login"]["count"]==1 and bt["signup"]["count"]==1
assert bt["chargeback"]["count"]==0 and bt["chargeback"]["total_usd"]==0.00
# by_hour: 10:00 (e1,e2), 11:00 (e3), 12:00 (e4), 13:00 (e5)
bh=d["by_hour"]
assert [b["hour"] for b in bh]==[
  "2026-03-01T10:00:00Z","2026-03-01T11:00:00Z","2026-03-01T12:00:00Z","2026-03-01T13:00:00Z"
]
assert bh[0]["count"]==2 and bh[0]["total_usd"]==21.00
# sessions: u1 has e1(10:00), e3(11:15), e4(12:00). gaps: 75min, 45min with gap=1800(30min) -> 3 sessions
# u2: e2 alone -> 1 session
# u3: e5 alone -> 1 session
# total=5
assert d["sessions"]["total"]==5, d["sessions"]
by=d["sessions"]["by_user"]
assert [x["user"] for x in by]==["u1","u2","u3"]
u1=by[0]
assert u1["count"]==3
assert u1["first_ts"]=="2026-03-01T10:00:00Z" and u1["last_ts"]=="2026-03-01T12:00:00Z"
# u1 total_usd: purchase 10 + refund 6.35 = 16.35
assert abs(u1["total_usd"]-16.35)<1e-9, u1
assert d["time_range"]["min"]=="2026-03-01T10:00:00Z"
assert d["time_range"]["max"]=="2026-03-01T13:45:00Z"
# no rejects in happy path
assert d["anomalies"]=={"invalid":0,"late":0,"duplicate":0,"unresolved_chargeback":0}, d["anomalies"]
print("OK")
PY
if grep -q "^OK$" /tmp/p1_check.out; then record "p1_summary" 1 ""; else record "p1_summary" 0 "$(cat /tmp/p1_check.out)"; fi

# key order checks (top-level)
python3 - "$WORK/out1.json" <<'PY' > /tmp/p1_keys.out 2>&1
import re,sys
raw=open(sys.argv[1]).read()
top=[raw.index('"total_events"'),raw.index('"unique_users"'),raw.index('"by_type"'),raw.index('"by_hour"'),raw.index('"sessions"'),raw.index('"time_range"'),raw.index('"anomalies"')]
assert top==sorted(top),"top order wrong"
# anomalies inner key order
import re as _re
m=_re.search(r'"anomalies"\s*:\s*\{[^{}]*\}', raw)
assert m, "anomalies block missing"
abody=m.group(0)
aidx=[abody.index('"invalid"'),abody.index('"late"'),abody.index('"duplicate"'),abody.index('"unresolved_chargeback"')]
assert aidx==sorted(aidx), "anomalies inner order wrong"
order=[raw.index('"chargeback"'),raw.index('"login"'),raw.index('"purchase"'),raw.index('"refund"'),raw.index('"signup"')]
assert order==sorted(order),"by_type order wrong"
# money two decimals
for num in re.findall(r'"(total_usd|avg_usd)":\s*(\-?\d+\.\d+)', raw):
    assert re.match(r"^\-?\d+\.\d{2}$", num[1]), "bad money: "+num[1]
# session inner key order
for m in re.finditer(r'\{\s*"user"[^{}]*\}', raw):
    body=m.group(0)
    idxs=[body.index('"user"'),body.index('"count"'),body.index('"first_ts"'),body.index('"last_ts"'),body.index('"total_usd"')]
    assert idxs==sorted(idxs), "session inner order wrong"
print("OK")
PY
if grep -q "^OK$" /tmp/p1_keys.out; then record "p1_keys" 1 ""; else record "p1_keys" 0 "$(cat /tmp/p1_keys.out)"; fi

# no rejects
if [ -f "$WORK/rej1.txt" ] && [ ! -s "$WORK/rej1.txt" ]; then record "p1_rej_empty" 1 ""; else record "p1_rej_empty" 0 "size=$(wc -c < "$WORK/rej1.txt" 2>/dev/null)"; fi

# ---------- Phase 2: FX validation --------------
mkdir -p "$WORK/in2"
cp "$WORK/in1/a.ndjson" "$WORK/in2/"
cat > "$WORK/rates_badbase.json" <<'EOF'
{"base":"EUR","days":{"2026-03-01":{"USD":1.0}}}
EOF
rm -f "$WORK/b2.json" "$WORK/b2.txt"
/app/eventq ingest --input-dir "$WORK/in2" --rates "$WORK/rates_badbase.json" --output "$WORK/b2.json" --rejects "$WORK/b2.txt" --session-gap 1800 --watermark-lag 0 2>/tmp/p2a.err
rc=$?
if [ $rc -eq 2 ] && grep -q "fx base must be USD" /tmp/p2a.err && [ ! -e "$WORK/b2.json" ] && [ ! -e "$WORK/b2.txt" ]; then
    record "p2_bad_base" 1 ""
else
    record "p2_bad_base" 0 "rc=$rc err=$(cat /tmp/p2a.err)"
fi

cat > "$WORK/rates_nodays.json" <<'EOF'
{"base":"USD","days":{}}
EOF
/app/eventq ingest --input-dir "$WORK/in2" --rates "$WORK/rates_nodays.json" --output /tmp/x --rejects /tmp/y --session-gap 1800 --watermark-lag 0 2>/tmp/p2b.err
rc=$?
if [ $rc -eq 2 ] && grep -q "fx days invalid" /tmp/p2b.err; then
    record "p2_empty_days" 1 ""
else
    record "p2_empty_days" 0 "rc=$rc err=$(cat /tmp/p2b.err)"
fi

cat > "$WORK/rates_baddate.json" <<'EOF'
{"base":"USD","days":{"2026/03/01":{"USD":1.0}}}
EOF
/app/eventq ingest --input-dir "$WORK/in2" --rates "$WORK/rates_baddate.json" --output /tmp/x --rejects /tmp/y --session-gap 1800 --watermark-lag 0 2>/tmp/p2c.err
rc=$?
if [ $rc -eq 2 ] && grep -q "fx days invalid" /tmp/p2c.err; then
    record "p2_bad_date" 1 ""
else
    record "p2_bad_date" 0 "rc=$rc err=$(cat /tmp/p2c.err)"
fi

cat > "$WORK/rates_usd2.json" <<'EOF'
{"base":"USD","days":{"2026-03-01":{"USD":2.0,"EUR":1.10}}}
EOF
/app/eventq ingest --input-dir "$WORK/in2" --rates "$WORK/rates_usd2.json" --output /tmp/x --rejects /tmp/y --session-gap 1800 --watermark-lag 0 2>/tmp/p2d.err
rc=$?
if [ $rc -eq 2 ] && grep -q "fx rates must include USD=1.0" /tmp/p2d.err; then
    record "p2_usd_wrong" 1 ""
else
    record "p2_usd_wrong" 0 "rc=$rc err=$(cat /tmp/p2d.err)"
fi

cat > "$WORK/rates_neg.json" <<'EOF'
{"base":"USD","days":{"2026-03-01":{"USD":1.0,"EUR":-0.5}}}
EOF
/app/eventq ingest --input-dir "$WORK/in2" --rates "$WORK/rates_neg.json" --output /tmp/x --rejects /tmp/y --session-gap 1800 --watermark-lag 0 2>/tmp/p2e.err
rc=$?
if [ $rc -eq 2 ] && grep -q "fx rates must be positive finite" /tmp/p2e.err; then
    record "p2_neg_rate" 1 ""
else
    record "p2_neg_rate" 0 "rc=$rc err=$(cat /tmp/p2e.err)"
fi

# ---------- Phase 3: per-day rates applied correctly --------------
mkdir -p "$WORK/in3"
cat > "$WORK/in3/a.ndjson" <<'EOF'
{"v":1,"id":"day1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":100.00,"currency":"EUR"}
{"v":1,"id":"day2","ts":"2026-03-02T10:00:00Z","type":"purchase","user_id":"u","amount":100.00,"currency":"EUR"}
{"v":1,"id":"day3","ts":"2026-03-03T10:00:00Z","type":"purchase","user_id":"u","amount":100.00,"currency":"EUR"}
EOF
# day1 -> 1.10, day2 -> 1.12, day3 -> no rate entry -> rejected
/app/eventq ingest --input-dir "$WORK/in3" --rates "$WORK/rates.json" --output "$WORK/out3.json" --rejects "$WORK/rej3.txt" --session-gap 1800 --watermark-lag 604800 >/tmp/p3.out 2>&1
python3 - "$WORK/out3.json" "$WORK/rej3.txt" <<'PY' > /tmp/p3_check.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
assert d["total_events"]==2, d
assert abs(d["by_type"]["purchase"]["total_usd"]-(100*1.10+100*1.12))<1e-9, d["by_type"]["purchase"]
rej=open(sys.argv[2]).read().splitlines()
assert len(rej)==1 and '"id":"day3"' in rej[0]
print("OK")
PY
if grep -q "^OK$" /tmp/p3_check.out; then record "p3_per_day_fx" 1 ""; else record "p3_per_day_fx" 0 "$(cat /tmp/p3_check.out)"; fi

# ---------- Phase 4: validation rejects --------------
mkdir -p "$WORK/in4"
cat > "$WORK/in4/a.ndjson" <<'EOF'
{"v":1,"id":"ok","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"USD"}
{"v":3,"id":"x1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"USD"}
{"v":1,"id":"x2","ts":"2026-03-01T10:00:00Z","type":"transfer","user_id":"u","amount":1.00,"currency":"USD"}
{"v":1,"id":"x3","ts":"2026-03-01 10:00:00","type":"purchase","user_id":"u","amount":1.00,"currency":"USD"}
{"v":1,"id":"x5","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"","amount":1.00,"currency":"USD"}
{"v":1,"id":"x6","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":-1,"currency":"USD"}
{"v":1,"id":"x8","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"XYZ"}
{"v":2,"id":"x10","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"USD"}
{"v":1,"id":"x11","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"USD","amount_cents":100}
not json at all
{"v":1,"id":"x12","ts":"2026-03-01T10:00:00Z","type":"chargeback","user_id":"u"}
EOF
/app/eventq ingest --input-dir "$WORK/in4" --rates "$WORK/rates.json" --output "$WORK/out4.json" --rejects "$WORK/rej4.txt" --session-gap 1800 --watermark-lag 3600 >/tmp/p4.out 2>&1
rc=$?
python3 - "$WORK/out4.json" "$WORK/rej4.txt" <<'PY' > /tmp/p4_check.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
assert d["total_events"]==1, d
rej=open(sys.argv[2]).read().splitlines()
# all 10 bad lines (x1,x2,x3,x5,x6,x8,x10,x11,not json,x12) should be rejected
assert len(rej)==10, f"got {len(rej)}: {rej}"
assert rej[0].startswith('{"v":3,"id":"x1"')
assert rej[-2]=="not json at all"
assert rej[-1].startswith('{"v":1,"id":"x12"')
assert d["anomalies"]=={"invalid":10,"late":0,"duplicate":0,"unresolved_chargeback":0}, d["anomalies"]
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p4_check.out; then record "p4_validation" 1 ""; else record "p4_validation" 0 "rc=$rc $(cat /tmp/p4_check.out)"; fi

# ---------- Phase 5: watermark late events --------------
mkdir -p "$WORK/in5"
# Arrival order via shard name: a.ndjson then b.ndjson.
# a.ndjson advances max to 13:00; b.ndjson has 11:00 (late for lag=3600? cutoff=12:00, 11:00<12:00 -> late).
cat > "$WORK/in5/a.ndjson" <<'EOF'
{"v":1,"id":"early","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"USD"}
{"v":1,"id":"peak","ts":"2026-03-01T13:00:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"USD"}
EOF
cat > "$WORK/in5/b.ndjson" <<'EOF'
{"v":1,"id":"late1","ts":"2026-03-01T11:00:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"USD"}
{"v":1,"id":"ontime","ts":"2026-03-01T12:30:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in5" --rates "$WORK/rates.json" --output "$WORK/out5.json" --rejects "$WORK/rej5.txt" --session-gap 3600 --watermark-lag 3600 >/tmp/p5.out 2>&1
python3 - "$WORK/out5.json" "$WORK/rej5.txt" <<'PY' > /tmp/p5_check.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
# arrival: early, peak, late1, ontime
# after early: max=10:00. after peak: max=13:00. late1 at 11:00: 11:00 < 13:00-3600s=12:00 -> late.
# ontime at 12:30: >= 12:00 -> kept.
assert d["total_events"]==3, d["total_events"]
rej=open(sys.argv[2]).read().splitlines()
assert len(rej)==1 and '"id":"late1"' in rej[0]
assert d["anomalies"]=={"invalid":0,"late":1,"duplicate":0,"unresolved_chargeback":0}, d["anomalies"]
print("OK")
PY
if grep -q "^OK$" /tmp/p5_check.out; then record "p5_watermark" 1 ""; else record "p5_watermark" 0 "$(cat /tmp/p5_check.out)"; fi

# ---------- Phase 6: dedup across schemas --------------
mkdir -p "$WORK/in6"
cat > "$WORK/in6/a.ndjson" <<'EOF'
{"v":1,"id":"dup","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
{"v":2,"id":"dup","ts":"2026-03-01T11:00:00Z","event_type":"purchase","actor":"u2","amount_cents":2000,"currency":"USD"}
{"v":1,"id":"dup","ts":"2026-03-01T09:00:00Z","type":"purchase","user_id":"u3","amount":99.00,"currency":"USD"}
{"v":1,"id":"tie","ts":"2026-03-01T12:00:00Z","type":"refund","user_id":"a","amount":1.00,"currency":"USD"}
{"v":1,"id":"tie","ts":"2026-03-01T12:00:00Z","type":"refund","user_id":"b","amount":99.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in6" --rates "$WORK/rates.json" --output "$WORK/out6.json" --rejects "$WORK/rej6.txt" --session-gap 1800 --watermark-lag 604800 >/tmp/p6.out 2>&1
python3 - "$WORK/out6.json" <<'PY' > /tmp/p6_check.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
assert d["total_events"]==2
assert d["by_type"]["purchase"]["count"]==1 and d["by_type"]["purchase"]["total_usd"]==20.00
assert d["by_type"]["refund"]["count"]==1 and d["by_type"]["refund"]["total_usd"]==1.00
# 3 duplicate losers: 2 for "dup", 1 for "tie"
assert d["anomalies"]=={"invalid":0,"late":0,"duplicate":3,"unresolved_chargeback":0}, d["anomalies"]
print("OK")
PY
if grep -q "^OK$" /tmp/p6_check.out; then record "p6_dedup" 1 ""; else record "p6_dedup" 0 "$(cat /tmp/p6_check.out)"; fi

# ---------- Phase 7: chargebacks --------------
mkdir -p "$WORK/in7"
cat > "$WORK/in7/a.ndjson" <<'EOF'
{"v":1,"id":"p1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":100.00,"currency":"USD"}
{"v":1,"id":"p2","ts":"2026-03-01T10:30:00Z","type":"purchase","user_id":"u2","amount":50.00,"currency":"USD"}
{"v":1,"id":"cb1","ts":"2026-03-01T11:00:00Z","type":"chargeback","user_id":"u1","ref_id":"p1"}
{"v":1,"id":"cb2","ts":"2026-03-01T11:30:00Z","type":"chargeback","user_id":"u1","ref_id":"p1"}
{"v":1,"id":"cb3","ts":"2026-03-01T12:00:00Z","type":"chargeback","user_id":"u1","ref_id":"nonexistent"}
{"v":1,"id":"cb4","ts":"2026-03-01T13:00:00Z","type":"chargeback","user_id":"u2","ref_id":"p2"}
EOF
/app/eventq ingest --input-dir "$WORK/in7" --rates "$WORK/rates.json" --output "$WORK/out7.json" --rejects "$WORK/rej7.txt" --session-gap 1800 --watermark-lag 604800 >/tmp/p7.out 2>&1
rc=$?
python3 - "$WORK/out7.json" "$WORK/rej7.txt" <<'PY' > /tmp/p7_check.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
# survivors: p1, p2, cb1 (valid cb against p1), cb4 (valid cb against p2). cb2 (already cb'd) and cb3 (no match) rejected.
assert d["total_events"]==4, d
assert d["by_type"]["purchase"]["count"]==2
# purchase total_usd = 100+50 - 100 (cb1) - 50 (cb4) = 0.00
assert d["by_type"]["purchase"]["total_usd"]==0.00, d["by_type"]["purchase"]
assert d["by_type"]["chargeback"]["count"]==2
assert d["by_type"]["chargeback"]["total_usd"]==0.00
# u1: p1(100) cb'd + cb1 => count=2, total=0
# u2: p2(50) cb'd + cb4 => count=2, total=0
by=d["sessions"]["by_user"]
u1=[x for x in by if x["user"]=="u1"][0]
assert u1["count"]==2, u1
assert u1["total_usd"]==0.00, u1
u2=[x for x in by if x["user"]=="u2"][0]
assert u2["count"]==2 and u2["total_usd"]==0.00, u2
# rejects: cb2, cb3 in bucket 4
rej=open(sys.argv[2]).read().splitlines()
assert len(rej)==2
assert '"id":"cb2"' in rej[0]
assert '"id":"cb3"' in rej[1]
assert d["anomalies"]=={"invalid":0,"late":0,"duplicate":0,"unresolved_chargeback":2}, d["anomalies"]
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p7_check.out; then record "p7_chargeback" 1 ""; else record "p7_chargeback" 0 "rc=$rc $(cat /tmp/p7_check.out)"; fi

# ---------- Phase 8: sessions --------------
mkdir -p "$WORK/in8"
cat > "$WORK/in8/a.ndjson" <<'EOF'
{"v":1,"id":"e1","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u1"}
{"v":1,"id":"e2","ts":"2026-03-01T10:20:00Z","type":"purchase","user_id":"u1","amount":1.00,"currency":"USD"}
{"v":1,"id":"e3","ts":"2026-03-01T11:00:00Z","type":"login","user_id":"u1"}
{"v":1,"id":"e4","ts":"2026-03-01T13:00:00Z","type":"login","user_id":"u1"}
EOF
# gap 1800: 10:00->10:20 (1200s ok), 10:20->11:00 (2400s > 1800 new session), 11:00->13:00 (7200 new).
# 3 sessions for u1.
/app/eventq ingest --input-dir "$WORK/in8" --rates "$WORK/rates.json" --output "$WORK/out8.json" --rejects "$WORK/rej8.txt" --session-gap 1800 --watermark-lag 604800 >/tmp/p8.out 2>&1
python3 - "$WORK/out8.json" <<'PY' > /tmp/p8_check.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
assert d["sessions"]["total"]==3, d["sessions"]
assert d["sessions"]["by_user"][0]["count"]==4
# With gap=3600 -> test another scenario via different gap call
print("OK")
PY
if grep -q "^OK$" /tmp/p8_check.out; then record "p8_sessions" 1 ""; else record "p8_sessions" 0 "$(cat /tmp/p8_check.out)"; fi

# ---------- Phase 9: empty survivors --------------
mkdir -p "$WORK/in9"
cat > "$WORK/in9/a.ndjson" <<'EOF'
{"v":1,"id":"bad","ts":"nope","type":"purchase","user_id":"u","amount":1.00,"currency":"USD"}

EOF
/app/eventq ingest --input-dir "$WORK/in9" --rates "$WORK/rates.json" --output "$WORK/out9.json" --rejects "$WORK/rej9.txt" --session-gap 1800 --watermark-lag 0 >/tmp/p9.out 2>&1
python3 - "$WORK/out9.json" <<'PY' > /tmp/p9_check.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
assert d["total_events"]==0
assert d["unique_users"]==0
assert d["by_hour"]==[]
assert d["sessions"]=={"total":0,"by_user":[]}
assert d["time_range"]["min"] is None and d["time_range"]["max"] is None
# 1 invalid line (bad ts), blank line must not count
assert d["anomalies"]=={"invalid":1,"late":0,"duplicate":0,"unresolved_chargeback":0}, d["anomalies"]
print("OK")
PY
if grep -q "^OK$" /tmp/p9_check.out; then record "p9_empty" 1 ""; else record "p9_empty" 0 "$(cat /tmp/p9_check.out)"; fi

# ---------- Phase 10: determinism --------------
/app/eventq ingest --input-dir "$WORK/in1" --rates "$WORK/rates.json" --output "$WORK/det1.json" --rejects "$WORK/det1.txt" --session-gap 1800 --watermark-lag 86400 >/dev/null 2>&1
/app/eventq ingest --input-dir "$WORK/in1" --rates "$WORK/rates.json" --output "$WORK/det2.json" --rejects "$WORK/det2.txt" --session-gap 1800 --watermark-lag 86400 >/dev/null 2>&1
if cmp -s "$WORK/det1.json" "$WORK/det2.json" && cmp -s "$WORK/det1.txt" "$WORK/det2.txt"; then
    record "p10_determinism" 1 ""
else
    record "p10_determinism" 0 "outputs differ"
fi

# ---------- Phase 11: query --------------
qout=$(/app/eventq query --summary "$WORK/out1.json" --type purchase 2>&1)
qrc=$?
if [ $qrc -eq 0 ] && [ "$qout" = "purchase count=2 total=21.00 avg=10.50" ]; then
    record "p11_q_purchase" 1 ""
else
    record "p11_q_purchase" 0 "rc=$qrc out=$qout"
fi

qout=$(/app/eventq query --summary "$WORK/out1.json" --type chargeback 2>&1)
if [ "$qout" = "chargeback count=0 total=0.00 avg=0.00" ]; then
    record "p11_q_chargeback" 1 ""
else
    record "p11_q_chargeback" 0 "out=$qout"
fi

/app/eventq query --summary "$WORK/out1.json" --type bogus >/tmp/p11_bad.out 2>&1
qrc=$?
if [ $qrc -eq 2 ] && grep -q "unknown type: bogus" /tmp/p11_bad.out; then
    record "p11_q_bad" 1 ""
else
    record "p11_q_bad" 0 "rc=$qrc out=$(cat /tmp/p11_bad.out)"
fi

# ---------- Phase 12: volume --------------
mkdir -p "$WORK/big"
python3 - "$WORK/big" <<'PY'
import json,os,sys
d=sys.argv[1]
f=open(os.path.join(d,"shard1.ndjson"),"w")
for i in range(500):
    f.write(json.dumps({"v":1,"id":f"a{i}","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":f"u{i%50}","amount":1.00,"currency":"USD"})+"\n")
f.close()
f=open(os.path.join(d,"shard2.ndjson"),"w")
for i in range(500):
    f.write(json.dumps({"v":2,"id":f"b{i}","ts":"2026-03-01T11:00:00Z","event_type":"purchase","actor":f"u{i%50}","amount_cents":100,"currency":"EUR"})+"\n")
f.close()
PY
/app/eventq ingest --input-dir "$WORK/big" --rates "$WORK/rates.json" --output "$WORK/bigout.json" --rejects "$WORK/bigrej.txt" --session-gap 1800 --watermark-lag 7200 >/tmp/p12.out 2>&1
rc=$?
python3 - "$WORK/bigout.json" <<'PY' > /tmp/p12_check.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
assert d["total_events"]==1000
assert d["unique_users"]==50
assert d["by_type"]["purchase"]["total_usd"]==1050.00
assert d["by_type"]["purchase"]["count"]==1000
bh=d["by_hour"]
assert len(bh)==2
assert bh[0]["hour"]=="2026-03-01T10:00:00Z" and bh[0]["count"]==500
assert bh[1]["hour"]=="2026-03-01T11:00:00Z" and bh[1]["count"]==500
# each u{n} has 2 events 60min apart with gap=1800 -> 2 sessions per user -> 100 sessions total
assert d["sessions"]["total"]==100, d["sessions"]["total"]
assert len(d["sessions"]["by_user"])==50
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p12_check.out; then record "p12_volume" 1 ""; else record "p12_volume" 0 "rc=$rc $(cat /tmp/p12_check.out)"; fi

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
