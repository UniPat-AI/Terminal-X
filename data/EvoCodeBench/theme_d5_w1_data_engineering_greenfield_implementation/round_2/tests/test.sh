#!/bin/bash
# Round 2 tests: incremental ingest with --state-in / --state-out.

mkdir -p /logs/verifier
WORK=/tmp/eventq_r2_test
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
  "2026-03-03":{"USD":1.0,"EUR":1.15}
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

# ---------- Phase 1: Round 1 compatibility (no state flags, must match Round 1 behavior) --------------
mkdir -p "$WORK/in1"
cat > "$WORK/in1/a.ndjson" <<'EOF'
{"v":1,"id":"e1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
{"v":1,"id":"e2","ts":"2026-03-01T11:00:00Z","type":"refund","user_id":"u1","amount":5.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in1" --rates "$WORK/rates.json" \
    --output "$WORK/r1_out.json" --rejects "$WORK/r1_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 >/tmp/p1.out 2>&1
rc=$?
python3 - "$WORK/r1_out.json" <<'PY' > /tmp/p1c.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
assert d["total_events"]==2
assert d["anomalies"]=={"invalid":0,"late":0,"duplicate":0,"unresolved_chargeback":0}
assert d["by_type"]["purchase"]["total_usd"]==10.00
assert d["by_type"]["refund"]["total_usd"]==5.00
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p1c.out; then record "p1_round1_compat" 1 ""; else record "p1_round1_compat" 0 "rc=$rc $(cat /tmp/p1c.out)"; fi

# ---------- Phase 2: --state-out on cold start --------------
/app/eventq ingest --input-dir "$WORK/in1" --rates "$WORK/rates.json" \
    --output "$WORK/p2_out.json" --rejects "$WORK/p2_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p2_state.json" >/tmp/p2.out 2>&1
rc=$?
python3 - "$WORK/p2_state.json" "$WORK/p2_out.json" "$WORK/r1_out.json" <<'PY' > /tmp/p2c.out 2>&1
import json,sys,re
raw=open(sys.argv[1]).read()
assert raw.endswith("\n")
s=json.loads(raw)
# key order: version, watermark, seen_ids, pending_purchases, open_sessions, run_index
assert list(s.keys())==["version","watermark","seen_ids","pending_purchases","open_sessions","run_index"], list(s.keys())
assert s["version"]==1
assert s["watermark"]["has_max"] is True
assert s["watermark"]["max_ts"]=="2026-03-01T11:00:00Z"
assert s["seen_ids"]==["e1","e2"]
assert len(s["pending_purchases"])==1
p=s["pending_purchases"][0]
assert p["id"]=="e1" and p["ts"]=="2026-03-01T10:00:00Z" and p["user"]=="u1" and p["usd"]==10.00 and p["origin_run"]==1
assert s["run_index"]==1
# watermark key order
wm=re.search(r'"watermark"\s*:\s*\{[^{}]*\}', raw).group(0)
assert wm.index('"has_max"')<wm.index('"max_ts"'), "watermark inner order"
# pending entry key order
pp=re.search(r'"pending_purchases"\s*:\s*\[\s*\{[^{}]*\}', raw, re.DOTALL)
if pp:
    body=pp.group(0)
    want=["id","ts","user","usd","origin_run"]
    idxs=[body.index(f'"{k}"') for k in want]
    assert idxs==sorted(idxs), "pending entry key order"
# state write must not leave tmp behind
import os
assert not os.path.exists(sys.argv[1]+".tmp")
# --output MUST contain a state_stats block (cold-start shape), AND must match
# the no-state run EXCEPT for that block.
d=json.load(open(sys.argv[2]))
assert "state_stats" in d, "state_stats missing from --output when --state-out supplied"
ss=d["state_stats"]
assert list(ss.keys())==["carry_in_pending","carry_out_pending","retired_this_run","ttl_dropped","cross_run_duplicates","open_sessions_carried","open_sessions_extended","open_sessions_evicted","run_index"], list(ss.keys())
assert ss=={"carry_in_pending":0,"carry_out_pending":1,"retired_this_run":0,"ttl_dropped":0,"cross_run_duplicates":0,"open_sessions_carried":0,"open_sessions_extended":0,"open_sessions_evicted":0,"run_index":1}, ss
# state_stats positioned immediately after anomalies
raw_out=open(sys.argv[2]).read()
ia=raw_out.index('"anomalies"'); iss=raw_out.index('"state_stats"')
assert ia<iss, "state_stats must follow anomalies"
# Strip state_stats; remainder must byte-match no-state run
d_no_ss={k:v for k,v in d.items() if k!="state_stats"}
d_r1=json.load(open(sys.argv[3]))
assert d_no_ss==d_r1, "removing state_stats must recover no-state --output"
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p2c.out; then record "p2_cold_state_out" 1 ""; else record "p2_cold_state_out" 0 "rc=$rc $(cat /tmp/p2c.out)"; fi

# ---------- Phase 3: --state-in missing file is cold start --------------
/app/eventq ingest --input-dir "$WORK/in1" --rates "$WORK/rates.json" \
    --output "$WORK/p3_out.json" --rejects "$WORK/p3_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-in "$WORK/does_not_exist.json" \
    --state-out "$WORK/p3_state.json" >/tmp/p3.out 2>&1
rc=$?
python3 - "$WORK/p3_state.json" "$WORK/p2_state.json" <<'PY' > /tmp/p3c.out 2>&1
import sys
a=open(sys.argv[1],"rb").read()
b=open(sys.argv[2],"rb").read()
assert a==b, "missing state-in must behave like cold start (byte-identical state-out)"
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p3c.out; then record "p3_state_in_missing" 1 ""; else record "p3_state_in_missing" 0 "rc=$rc $(cat /tmp/p3c.out)"; fi

# ---------- Phase 4: resume with cross-run dedup --------------
mkdir -p "$WORK/in4"
# run A: e1 purchase; produces state with seen_ids=[e1], pending=[e1].
cat > "$WORK/in4/a.ndjson" <<'EOF'
{"v":1,"id":"e1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in4" --rates "$WORK/rates.json" \
    --output "$WORK/p4a_out.json" --rejects "$WORK/p4a_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p4_state.json" >/dev/null 2>&1

# run B: resubmit e1 (duplicate) plus new e2 refund.
mkdir -p "$WORK/in4b"
cat > "$WORK/in4b/a.ndjson" <<'EOF'
{"v":1,"id":"e1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":10.00,"currency":"USD"}
{"v":1,"id":"e2","ts":"2026-03-01T11:00:00Z","type":"refund","user_id":"u1","amount":3.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in4b" --rates "$WORK/rates.json" \
    --output "$WORK/p4b_out.json" --rejects "$WORK/p4b_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-in "$WORK/p4_state.json" \
    --state-out "$WORK/p4b_state.json" >/tmp/p4.out 2>&1
rc=$?
python3 - "$WORK/p4b_out.json" "$WORK/p4b_rej.txt" "$WORK/p4b_state.json" <<'PY' > /tmp/p4c.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
# e1 is cross-run duplicate, e2 new refund survives.
assert d["total_events"]==1, d
assert d["by_type"]["refund"]["count"]==1 and d["by_type"]["refund"]["total_usd"]==3.00
assert d["by_type"]["purchase"]["count"]==0
assert d["anomalies"]=={"invalid":0,"late":0,"duplicate":1,"unresolved_chargeback":0}
assert d["state_stats"]=={"carry_in_pending":1,"carry_out_pending":1,"retired_this_run":0,"ttl_dropped":0,"cross_run_duplicates":1,"open_sessions_carried":1,"open_sessions_extended":0,"open_sessions_evicted":0,"run_index":2}, d["state_stats"]
# rejects: e1 in bucket 3
rej=open(sys.argv[2]).read().splitlines()
assert len(rej)==1 and '"id":"e1"' in rej[0]
# state: seen_ids = [e1, e2], pending still has e1.
s=json.load(open(sys.argv[3]))
assert s["seen_ids"]==["e1","e2"]
assert s["run_index"]==2
assert len(s["pending_purchases"])==1
assert s["pending_purchases"][0]["id"]=="e1" and s["pending_purchases"][0]["origin_run"]==1
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p4c.out; then record "p4_cross_run_dedup" 1 ""; else record "p4_cross_run_dedup" 0 "rc=$rc $(cat /tmp/p4c.out)"; fi

# ---------- Phase 5: cross-run chargeback resolution --------------
mkdir -p "$WORK/in5a"
cat > "$WORK/in5a/a.ndjson" <<'EOF'
{"v":1,"id":"p100","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u1","amount":100.00,"currency":"USD"}
{"v":1,"id":"p50","ts":"2026-03-01T11:00:00Z","type":"purchase","user_id":"u1","amount":50.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in5a" --rates "$WORK/rates.json" \
    --output "$WORK/p5a_out.json" --rejects "$WORK/p5a_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p5_state.json" >/dev/null 2>&1

mkdir -p "$WORK/in5b"
# cb100 targets p100 (carry-over), cb50_bad targets unknown, r1 new refund
cat > "$WORK/in5b/a.ndjson" <<'EOF'
{"v":1,"id":"cb100","ts":"2026-03-02T09:00:00Z","type":"chargeback","user_id":"u1","ref_id":"p100"}
{"v":1,"id":"cbX","ts":"2026-03-02T09:30:00Z","type":"chargeback","user_id":"u1","ref_id":"ghost"}
{"v":1,"id":"r1","ts":"2026-03-02T10:00:00Z","type":"refund","user_id":"u1","amount":2.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in5b" --rates "$WORK/rates.json" \
    --output "$WORK/p5b_out.json" --rejects "$WORK/p5b_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-in "$WORK/p5_state.json" \
    --state-out "$WORK/p5b_state.json" >/tmp/p5.out 2>&1
rc=$?
python3 - "$WORK/p5b_out.json" "$WORK/p5b_rej.txt" "$WORK/p5b_state.json" <<'PY' > /tmp/p5c.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
# Surviving: cb100 (cross-run), r1. cbX rejected (unresolved).
assert d["total_events"]==2, d
assert d["by_type"]["chargeback"]["count"]==1
assert d["by_type"]["chargeback"]["total_usd"]==0.00
# Purchases from prior run do NOT contribute to current run's purchase aggregate.
assert d["by_type"]["purchase"]["count"]==0
assert d["by_type"]["purchase"]["total_usd"]==0.00
assert d["by_type"]["refund"]["count"]==1 and d["by_type"]["refund"]["total_usd"]==2.00
assert d["anomalies"]=={"invalid":0,"late":0,"duplicate":0,"unresolved_chargeback":1}
assert d["state_stats"]=={"carry_in_pending":2,"carry_out_pending":1,"retired_this_run":1,"ttl_dropped":0,"cross_run_duplicates":0,"open_sessions_carried":1,"open_sessions_extended":0,"open_sessions_evicted":0,"run_index":2}, d["state_stats"]
rej=open(sys.argv[2]).read().splitlines()
assert len(rej)==1 and '"id":"cbX"' in rej[0]
# state: p100 removed from pending, p50 still pending. seen_ids += cb100, cbX, r1.
s=json.load(open(sys.argv[3]))
assert sorted(s["seen_ids"])==["cb100","cbX","p100","p50","r1"], s["seen_ids"]
assert len(s["pending_purchases"])==1 and s["pending_purchases"][0]["id"]=="p50"
assert s["pending_purchases"][0]["origin_run"]==1
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p5c.out; then record "p5_cross_run_chargeback" 1 ""; else record "p5_cross_run_chargeback" 0 "rc=$rc $(cat /tmp/p5c.out)"; fi

# ---------- Phase 6: watermark seeded across runs --------------
mkdir -p "$WORK/in6a"
cat > "$WORK/in6a/a.ndjson" <<'EOF'
{"v":1,"id":"late1","ts":"2026-03-01T13:00:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in6a" --rates "$WORK/rates.json" \
    --output "$WORK/p6a_out.json" --rejects "$WORK/p6a_rej.txt" \
    --session-gap 1800 --watermark-lag 3600 \
    --state-out "$WORK/p6_state.json" >/dev/null 2>&1

# Second run: event at 11:00 is late (cutoff=12:00 based on seeded 13:00 - 3600).
mkdir -p "$WORK/in6b"
cat > "$WORK/in6b/a.ndjson" <<'EOF'
{"v":1,"id":"late2","ts":"2026-03-01T11:00:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"USD"}
{"v":1,"id":"ok2","ts":"2026-03-01T12:30:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in6b" --rates "$WORK/rates.json" \
    --output "$WORK/p6b_out.json" --rejects "$WORK/p6b_rej.txt" \
    --session-gap 1800 --watermark-lag 3600 \
    --state-in "$WORK/p6_state.json" \
    --state-out "$WORK/p6b_state.json" >/tmp/p6.out 2>&1
python3 - "$WORK/p6b_out.json" "$WORK/p6b_rej.txt" <<'PY' > /tmp/p6c.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
assert d["total_events"]==1
assert d["anomalies"]=={"invalid":0,"late":1,"duplicate":0,"unresolved_chargeback":0}
rej=open(sys.argv[2]).read().splitlines()
assert len(rej)==1 and '"id":"late2"' in rej[0]
print("OK")
PY
if grep -q "^OK$" /tmp/p6c.out; then record "p6_watermark_seeded" 1 ""; else record "p6_watermark_seeded" 0 "$(cat /tmp/p6c.out)"; fi

# ---------- Phase 7: state version mismatch --------------
cat > "$WORK/p7_bad.json" <<'EOF'
{
  "version": 99,
  "watermark": {"has_max": false, "max_ts": null},
  "seen_ids": [],
  "pending_purchases": [],
  "open_sessions": [],
  "run_index": 0
}
EOF
/app/eventq ingest --input-dir "$WORK/in1" --rates "$WORK/rates.json" \
    --output "$WORK/p7_out.json" --rejects "$WORK/p7_rej.txt" \
    --session-gap 1800 --watermark-lag 0 \
    --state-in "$WORK/p7_bad.json" 2>/tmp/p7.err
rc=$?
if [ $rc -eq 2 ] && grep -q "state version unsupported" /tmp/p7.err; then
    record "p7_version_mismatch" 1 ""
else
    record "p7_version_mismatch" 0 "rc=$rc err=$(cat /tmp/p7.err)"
fi

# ---------- Phase 8: empty-state-out structure --------------
mkdir -p "$WORK/in8"
cat > "$WORK/in8/a.ndjson" <<'EOF'
{"v":1,"id":"bad","ts":"nope","type":"purchase","user_id":"u","amount":1.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in8" --rates "$WORK/rates.json" \
    --output "$WORK/p8_out.json" --rejects "$WORK/p8_rej.txt" \
    --session-gap 1800 --watermark-lag 0 \
    --state-out "$WORK/p8_state.json" >/dev/null 2>&1
python3 - "$WORK/p8_state.json" <<'PY' > /tmp/p8c.out 2>&1
import json,sys,re
raw=open(sys.argv[1]).read()
assert raw.endswith("\n")
s=json.loads(raw)
assert s["version"]==1
assert s["watermark"]=={"has_max":False,"max_ts":None}, s["watermark"]
assert s["seen_ids"]==[]
assert s["pending_purchases"]==[]
assert s["open_sessions"]==[]
assert s["run_index"]==1
# empty arrays must be on same line as key
assert '"seen_ids": []' in raw, raw
assert '"pending_purchases": []' in raw, raw
assert '"open_sessions": []' in raw, raw
# max_ts: null literal present
assert '"max_ts": null' in raw, raw
print("OK")
PY
if grep -q "^OK$" /tmp/p8c.out; then record "p8_empty_state_out" 1 ""; else record "p8_empty_state_out" 0 "$(cat /tmp/p8c.out)"; fi

# ---------- Phase 9: determinism across runs --------------
/app/eventq ingest --input-dir "$WORK/in5b" --rates "$WORK/rates.json" \
    --output "$WORK/det1_out.json" --rejects "$WORK/det1_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-in "$WORK/p5_state.json" \
    --state-out "$WORK/det1_state.json" >/dev/null 2>&1
/app/eventq ingest --input-dir "$WORK/in5b" --rates "$WORK/rates.json" \
    --output "$WORK/det2_out.json" --rejects "$WORK/det2_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-in "$WORK/p5_state.json" \
    --state-out "$WORK/det2_state.json" >/dev/null 2>&1
if cmp -s "$WORK/det1_out.json" "$WORK/det2_out.json" && cmp -s "$WORK/det1_state.json" "$WORK/det2_state.json" && cmp -s "$WORK/det1_rej.txt" "$WORK/det2_rej.txt"; then
    record "p9_determinism" 1 ""
else
    record "p9_determinism" 0 "outputs differ"
fi

# ---------- Phase 10: seen_ids ordering and dedup ---------------
mkdir -p "$WORK/in10a"
cat > "$WORK/in10a/a.ndjson" <<'EOF'
{"v":1,"id":"z1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":1.00,"currency":"USD"}
{"v":1,"id":"a2","ts":"2026-03-01T10:00:01Z","type":"login","user_id":"u"}
{"v":1,"id":"m3","ts":"2026-03-01T10:00:02Z","type":"purchase","user_id":"u","amount":1.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in10a" --rates "$WORK/rates.json" \
    --output "$WORK/p10_out.json" --rejects "$WORK/p10_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p10_state.json" >/dev/null 2>&1
python3 - "$WORK/p10_state.json" <<'PY' > /tmp/p10c.out 2>&1
import json,sys
s=json.load(open(sys.argv[1]))
# lex sort: a2,m3,z1
assert s["seen_ids"]==["a2","m3","z1"], s["seen_ids"]
# pending_purchases sorted by (ts asc, id asc): z1 then m3
ids=[p["id"] for p in s["pending_purchases"]]
assert ids==["z1","m3"], ids
print("OK")
PY
if grep -q "^OK$" /tmp/p10c.out; then record "p10_sort_orders" 1 ""; else record "p10_sort_orders" 0 "$(cat /tmp/p10c.out)"; fi

# ---------- Phase 11: carry-over purchase charged back then re-referenced in same run --------------
# After cross-run chargeback, the prior pending purchase is retired; a LATER chargeback in the same
# run targeting the same ref_id must be unresolved.
mkdir -p "$WORK/in11a"
cat > "$WORK/in11a/a.ndjson" <<'EOF'
{"v":1,"id":"P1","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":20.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in11a" --rates "$WORK/rates.json" \
    --output "$WORK/p11a_out.json" --rejects "$WORK/p11a_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p11_state.json" >/dev/null 2>&1

mkdir -p "$WORK/in11b"
cat > "$WORK/in11b/a.ndjson" <<'EOF'
{"v":1,"id":"CB1","ts":"2026-03-01T11:00:00Z","type":"chargeback","user_id":"u","ref_id":"P1"}
{"v":1,"id":"CB2","ts":"2026-03-01T12:00:00Z","type":"chargeback","user_id":"u","ref_id":"P1"}
EOF
/app/eventq ingest --input-dir "$WORK/in11b" --rates "$WORK/rates.json" \
    --output "$WORK/p11b_out.json" --rejects "$WORK/p11b_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-in "$WORK/p11_state.json" \
    --state-out "$WORK/p11b_state.json" >/dev/null 2>&1
python3 - "$WORK/p11b_out.json" "$WORK/p11b_rej.txt" "$WORK/p11b_state.json" <<'PY' > /tmp/p11c.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
# CB1 resolves via carry-over, CB2 is unresolved.
assert d["total_events"]==1
assert d["by_type"]["chargeback"]["count"]==1
assert d["anomalies"]["unresolved_chargeback"]==1
rej=open(sys.argv[2]).read().splitlines()
assert len(rej)==1 and '"id":"CB2"' in rej[0]
# state: P1 removed from pending, CB1+CB2 in seen_ids.
s=json.load(open(sys.argv[3]))
assert s["pending_purchases"]==[]
assert sorted(s["seen_ids"])==["CB1","CB2","P1"]
print("OK")
PY
if grep -q "^OK$" /tmp/p11c.out; then record "p11_double_cb_carry" 1 ""; else record "p11_double_cb_carry" 0 "$(cat /tmp/p11c.out)"; fi

# ---------- Phase 12: --pending-ttl drops stale carry-overs --------------
# Run A: produce pending purchase @10:00 with seeded watermark @10:00.
mkdir -p "$WORK/in12a"
cat > "$WORK/in12a/a.ndjson" <<'EOF'
{"v":1,"id":"OLD","ts":"2026-03-01T10:00:00Z","type":"purchase","user_id":"u","amount":20.00,"currency":"USD"}
EOF
/app/eventq ingest --input-dir "$WORK/in12a" --rates "$WORK/rates.json" \
    --output "$WORK/p12a_out.json" --rejects "$WORK/p12a_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p12_state.json" >/dev/null 2>&1

# Run B: watermark-lag large so nothing late; advance watermark to 2026-03-02 16:00.
# --pending-ttl 3600 → seeded_max_ts(10:00) - 3600 is 09:00, OLD@10:00 is NOT dropped yet because cutoff<ts.
# We need seeded_max_ts >= OLD.ts + ttl. So seed must be >= 11:00. TTL 3600 with seed 10:00 (loaded) — OLD not dropped.
# Instead: run B uses --state-in with seeded_max_ts=10:00 AND ttl=1; cutoff = 10:00:00 - 1s = 09:59:59, OLD@10:00:00 NOT dropped (ts >= cutoff is kept).
# We need ts < cutoff; so ttl must make cutoff strictly greater than OLD.ts.
# Concretely: run a middle run to advance the persisted watermark, THEN run B with ttl.
mkdir -p "$WORK/in12b"
cat > "$WORK/in12b/a.ndjson" <<'EOF'
{"v":1,"id":"MID","ts":"2026-03-02T16:00:00Z","type":"login","user_id":"u"}
EOF
/app/eventq ingest --input-dir "$WORK/in12b" --rates "$WORK/rates.json" \
    --output "$WORK/p12b_out.json" --rejects "$WORK/p12b_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-in "$WORK/p12_state.json" \
    --state-out "$WORK/p12b_state.json" >/dev/null 2>&1

# Run C: seeded_max_ts is now 2026-03-02T16:00:00Z. TTL 3600 → cutoff 2026-03-02T15:00:00Z.
# OLD@2026-03-01T10:00:00Z < cutoff → TTL-dropped.
# CB targeting OLD must land in bucket 4 (unresolved).
mkdir -p "$WORK/in12c"
cat > "$WORK/in12c/a.ndjson" <<'EOF'
{"v":1,"id":"CBOLD","ts":"2026-03-02T17:00:00Z","type":"chargeback","user_id":"u","ref_id":"OLD"}
EOF
/app/eventq ingest --input-dir "$WORK/in12c" --rates "$WORK/rates.json" \
    --output "$WORK/p12c_out.json" --rejects "$WORK/p12c_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --pending-ttl 3600 \
    --state-in "$WORK/p12b_state.json" \
    --state-out "$WORK/p12c_state.json" >/tmp/p12.out 2>&1
rc=$?
python3 - "$WORK/p12c_out.json" "$WORK/p12c_rej.txt" "$WORK/p12c_state.json" <<'PY' > /tmp/p12c.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
assert d["anomalies"]=={"invalid":0,"late":0,"duplicate":0,"unresolved_chargeback":1}, d["anomalies"]
assert d["state_stats"]["ttl_dropped"]==1, d["state_stats"]
assert d["state_stats"]["carry_in_pending"]==1, d["state_stats"]
assert d["state_stats"]["carry_out_pending"]==0, d["state_stats"]
assert d["state_stats"]["retired_this_run"]==0, d["state_stats"]
rej=open(sys.argv[2]).read().splitlines()
assert len(rej)==1 and '"id":"CBOLD"' in rej[0]
s=json.load(open(sys.argv[3]))
assert s["pending_purchases"]==[]
# OLD's id still present in seen_ids (TTL drop does not remove from seen_ids)
assert "OLD" in s["seen_ids"]
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p12c.out; then record "p12_pending_ttl" 1 ""; else record "p12_pending_ttl" 0 "rc=$rc $(cat /tmp/p12c.out)"; fi

# ---------- Phase 13: stale --state-out guard --------------
# Run A+B creates state with run_index=2 at $WORK/p13_final.json.
mkdir -p "$WORK/in13"
cat > "$WORK/in13/a.ndjson" <<'EOF'
{"v":1,"id":"a","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
EOF
/app/eventq ingest --input-dir "$WORK/in13" --rates "$WORK/rates.json" \
    --output "$WORK/p13a_out.json" --rejects "$WORK/p13a_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p13_state_run1.json" >/dev/null 2>&1
/app/eventq ingest --input-dir "$WORK/in13" --rates "$WORK/rates.json" \
    --output "$WORK/p13b_out.json" --rejects "$WORK/p13b_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-in "$WORK/p13_state_run1.json" \
    --state-out "$WORK/p13_final.json" >/dev/null 2>&1
# Now try to write run_index=2 into p13_final.json using state_run1 as input (would produce run_index=2).
# Existing p13_final.json has run_index=2. Threshold = loaded.run_index(1)+1 = 2. Existing >= 2 → must exit 2.
cp "$WORK/p13_final.json" "$WORK/p13_final_backup.json"
/app/eventq ingest --input-dir "$WORK/in13" --rates "$WORK/rates.json" \
    --output "$WORK/p13c_out.json" --rejects "$WORK/p13c_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-in "$WORK/p13_state_run1.json" \
    --state-out "$WORK/p13_final.json" 2>/tmp/p13.err
rc=$?
ok=1
if [ "$rc" != "2" ]; then ok=0; fi
if ! grep -q "state-out target is not older than input state" /tmp/p13.err; then ok=0; fi
if ! cmp -s "$WORK/p13_final.json" "$WORK/p13_final_backup.json"; then ok=0; fi
if [ -f "$WORK/p13_final.json.tmp" ]; then ok=0; fi
if [ "$ok" = "1" ]; then record "p13_stale_state_out_guard" 1 ""; else record "p13_stale_state_out_guard" 0 "rc=$rc err=$(cat /tmp/p13.err) tmp_exists=$([ -f "$WORK/p13_final.json.tmp" ] && echo yes || echo no)"; fi

# ---------- Phase 14: no state_stats when no state flags --------------
# Pure Round-1-compat output must NOT contain state_stats.
/app/eventq ingest --input-dir "$WORK/in1" --rates "$WORK/rates.json" \
    --output "$WORK/p14_out.json" --rejects "$WORK/p14_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 >/dev/null 2>&1
python3 - "$WORK/p14_out.json" <<'PY' > /tmp/p14c.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
assert "state_stats" not in d, "state_stats must NOT appear without state flags"
print("OK")
PY
if grep -q "^OK$" /tmp/p14c.out; then record "p14_no_state_stats_when_no_flags" 1 ""; else record "p14_no_state_stats_when_no_flags" 0 "$(cat /tmp/p14c.out)"; fi

# ---------- Phase 15: open-session extends across runs --------------
# Run A: user u has one login @10:00:00; session_index 1, last_ts=10:00:00.
mkdir -p "$WORK/in15a"
cat > "$WORK/in15a/a.ndjson" <<'EOF'
{"v":1,"id":"s1","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u","amount":0}
EOF
# Note: login is a non-monetary v1 event (no amount/currency) per Round 1; use a lightweight shape.
# Use login without amount:
cat > "$WORK/in15a/a.ndjson" <<'EOF'
{"v":1,"id":"s1","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u"}
EOF
/app/eventq ingest --input-dir "$WORK/in15a" --rates "$WORK/rates.json" \
    --output "$WORK/p15a_out.json" --rejects "$WORK/p15a_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p15_state.json" >/dev/null 2>&1

# Run B: event for u at 10:20:00 (gap 1200 <= session_gap 1800) → EXTENDS session 1.
mkdir -p "$WORK/in15b"
cat > "$WORK/in15b/a.ndjson" <<'EOF'
{"v":1,"id":"s2","ts":"2026-03-01T10:20:00Z","type":"login","user_id":"u"}
EOF
/app/eventq ingest --input-dir "$WORK/in15b" --rates "$WORK/rates.json" \
    --output "$WORK/p15b_out.json" --rejects "$WORK/p15b_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-in "$WORK/p15_state.json" \
    --state-out "$WORK/p15b_state.json" >/tmp/p15.out 2>&1
rc=$?
python3 - "$WORK/p15a_out.json" "$WORK/p15_state.json" "$WORK/p15b_out.json" "$WORK/p15b_state.json" <<'PY' > /tmp/p15c.out 2>&1
import json,sys
a_state=json.load(open(sys.argv[2]))
b_out=json.load(open(sys.argv[3]))
b_state=json.load(open(sys.argv[4]))
# Run A state.open_sessions has u with session_index=1, last_ts=10:00:00, start_ts=10:00:00
assert len(a_state["open_sessions"])==1
e=a_state["open_sessions"][0]
assert list(e.keys())==["user","last_ts","session_index","start_ts"], list(e.keys())
assert e=={"user":"u","last_ts":"2026-03-01T10:00:00Z","session_index":1,"start_ts":"2026-03-01T10:00:00Z"}, e
# Run B state_stats: open_sessions_carried=1, open_sessions_extended=1
assert b_out["state_stats"]["open_sessions_carried"]==1, b_out["state_stats"]
assert b_out["state_stats"]["open_sessions_extended"]==1, b_out["state_stats"]
# Run B post-state: open_sessions u has session_index 1, last_ts=10:20:00, start_ts=10:00:00 (carried)
assert len(b_state["open_sessions"])==1
e2=b_state["open_sessions"][0]
assert e2=={"user":"u","last_ts":"2026-03-01T10:20:00Z","session_index":1,"start_ts":"2026-03-01T10:00:00Z"}, e2
# Run B --output.sessions.total still equals 1 (one user, one session in the run)
assert b_out["sessions"]["total"]==1, b_out["sessions"]
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p15c.out; then record "p15_open_session_extends" 1 ""; else record "p15_open_session_extends" 0 "rc=$rc $(cat /tmp/p15c.out)"; fi

# ---------- Phase 16: open-session closes when gap exceeded --------------
# Run A: u login @10:00:00. Run B: u login @10:30:01 → gap 1801 > session_gap 1800 → CLOSED, new index 2.
mkdir -p "$WORK/in16b"
cat > "$WORK/in16b/a.ndjson" <<'EOF'
{"v":1,"id":"t1","ts":"2026-03-01T10:30:01Z","type":"login","user_id":"u"}
EOF
/app/eventq ingest --input-dir "$WORK/in16b" --rates "$WORK/rates.json" \
    --output "$WORK/p16b_out.json" --rejects "$WORK/p16b_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-in "$WORK/p15_state.json" \
    --state-out "$WORK/p16b_state.json" >/tmp/p16.out 2>&1
rc=$?
python3 - "$WORK/p16b_out.json" "$WORK/p16b_state.json" <<'PY' > /tmp/p16c.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
ss=d["state_stats"]
assert ss["open_sessions_carried"]==1, ss
assert ss["open_sessions_extended"]==0, ss
# post-state has one entry for u with session_index=2 (carried=1 +1 because CLOSE), last_ts=10:30:01, start_ts=10:30:01
s=json.load(open(sys.argv[2]))
assert len(s["open_sessions"])==1
e=s["open_sessions"][0]
assert e=={"user":"u","last_ts":"2026-03-01T10:30:01Z","session_index":2,"start_ts":"2026-03-01T10:30:01Z"}, e
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p16c.out; then record "p16_open_session_closes_on_gap" 1 ""; else record "p16_open_session_closes_on_gap" 0 "rc=$rc $(cat /tmp/p16c.out)"; fi

# ---------- Phase 17: carried user with no current-run event → dropped --------------
# Run A (reuse p15): u open. Run B: only a DIFFERENT user v. u's carried entry is dropped.
mkdir -p "$WORK/in17"
cat > "$WORK/in17/a.ndjson" <<'EOF'
{"v":1,"id":"vA","ts":"2026-03-01T12:00:00Z","type":"login","user_id":"v"}
EOF
/app/eventq ingest --input-dir "$WORK/in17" --rates "$WORK/rates.json" \
    --output "$WORK/p17_out.json" --rejects "$WORK/p17_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-in "$WORK/p15_state.json" \
    --state-out "$WORK/p17_state.json" >/tmp/p17.out 2>&1
python3 - "$WORK/p17_out.json" "$WORK/p17_state.json" <<'PY' > /tmp/p17c.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
ss=d["state_stats"]
assert ss["open_sessions_carried"]==1, ss
assert ss["open_sessions_extended"]==0, ss
s=json.load(open(sys.argv[2]))
# Post-state: only v, not u.
users=[e["user"] for e in s["open_sessions"]]
assert users==["v"], users
print("OK")
PY
if grep -q "^OK$" /tmp/p17c.out; then record "p17_carried_user_dropped" 1 ""; else record "p17_carried_user_dropped" 0 "$(cat /tmp/p17c.out)"; fi

# ---------- Phase 18: --max-open-sessions evicts oldest-by-last_ts --------------
# Run A: create a state with THREE open-session entries (users u1, u2, u3) with distinct last_ts.
# Use different arrival timestamps so each user's last_ts is unique.
mkdir -p "$WORK/in18a"
cat > "$WORK/in18a/a.ndjson" <<'EOF'
{"v":1,"id":"e1","ts":"2026-03-01T10:00:00Z","type":"login","user_id":"u1"}
{"v":1,"id":"e2","ts":"2026-03-01T10:10:00Z","type":"login","user_id":"u2"}
{"v":1,"id":"e3","ts":"2026-03-01T10:20:00Z","type":"login","user_id":"u3"}
EOF
/app/eventq ingest --input-dir "$WORK/in18a" --rates "$WORK/rates.json" \
    --output "$WORK/p18a_out.json" --rejects "$WORK/p18a_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --state-out "$WORK/p18_state.json" >/dev/null 2>&1

# Run B: feed one new event for u2 (extending), and apply --max-open-sessions 1.
# After rebuilding: u1 (last_ts=10:00, dropped: no event), u2 (last_ts=10:25 extended),
# u3 (last_ts=10:20, dropped: no event). Only u2 survives the rebuild to open_sessions[].
# Wait, rule 4 says carried users w/o current-run events are DROPPED.
# So post-rebuild list has only u2 → no eviction needed.
# We need all three users present in post-state. Feed events for u1, u2, u3 with distinct last_ts.
mkdir -p "$WORK/in18b"
cat > "$WORK/in18b/a.ndjson" <<'EOF'
{"v":1,"id":"f1","ts":"2026-03-01T11:00:00Z","type":"login","user_id":"u1"}
{"v":1,"id":"f2","ts":"2026-03-01T11:10:00Z","type":"login","user_id":"u2"}
{"v":1,"id":"f3","ts":"2026-03-01T11:20:00Z","type":"login","user_id":"u3"}
EOF
# First check: between the last event of each user in Run A (10:00/10:10/10:20) and first in Run B (11:00/11:10/11:20),
# gaps are 3600/3600/3600 each > session_gap(1800) → CLOSED, session_index becomes 2 for all three.
/app/eventq ingest --input-dir "$WORK/in18b" --rates "$WORK/rates.json" \
    --output "$WORK/p18b_out.json" --rejects "$WORK/p18b_rej.txt" \
    --session-gap 1800 --watermark-lag 604800 \
    --max-open-sessions 2 \
    --state-in "$WORK/p18_state.json" \
    --state-out "$WORK/p18b_state.json" >/tmp/p18.out 2>&1
rc=$?
python3 - "$WORK/p18b_out.json" "$WORK/p18b_state.json" <<'PY' > /tmp/p18c.out 2>&1
import json,sys
d=json.load(open(sys.argv[1]))
ss=d["state_stats"]
# 3 carried, 0 extended (all gaps > session_gap), 1 evicted (cap=2, rebuilt list size=3 → drop oldest).
assert ss["open_sessions_carried"]==3, ss
assert ss["open_sessions_extended"]==0, ss
assert ss["open_sessions_evicted"]==1, ss
s=json.load(open(sys.argv[2]))
# Post-rebuild: u1@11:00, u2@11:10, u3@11:20 → cap=2 → evict oldest-by-last_ts (u1).
# Remaining: u2, u3, sorted by user ascending.
users=[e["user"] for e in s["open_sessions"]]
assert users==["u2","u3"], users
assert s["open_sessions"][0]["last_ts"]=="2026-03-01T11:10:00Z"
assert s["open_sessions"][1]["last_ts"]=="2026-03-01T11:20:00Z"
print("OK")
PY
if [ $rc -eq 0 ] && grep -q "^OK$" /tmp/p18c.out; then record "p18_max_open_sessions_evict" 1 ""; else record "p18_max_open_sessions_evict" 0 "rc=$rc $(cat /tmp/p18c.out)"; fi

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
