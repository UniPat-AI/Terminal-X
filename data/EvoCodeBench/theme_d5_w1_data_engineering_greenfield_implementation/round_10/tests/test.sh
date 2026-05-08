#!/bin/bash
# Round 10 tests: conflict — --session-policy <gap|fixed-window|hybrid>.
# Default "gap" is byte-identical with Rounds 1-9 on every output.
# --session-policy fixed-window / hybrid replace Round 1's sole-gap
# sessionization rule FOR THE PURPOSE of computing --output's
# summary.sessions.total. All other outputs remain byte-identical to
# the default-policy invocation (with the exception of --out-parquet-manifest
# and --manifest-signature, which track --output bytes when
# summary.sessions.total actually changes).
#
# Phase count: 20.

mkdir -p /logs/verifier
WORK=/tmp/eventq_r10_test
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

# ---- Fixture A: multi-user, mixed buckets (R9 baseline input).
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

# ---- Fixture B: single user, three events spanning a window boundary
# Designed so gap vs fixed-window produce DIFFERENT counts.
#
#   t=2026-03-01T12:00:00Z  (epoch = 1740830400)
#   t=2026-03-01T12:02:00Z  (epoch = 1740830520)  — +120s from t0
#   t=2026-03-01T12:05:00Z  (epoch = 1740830700)  — +180s from t0
#
# With --session-gap 600 and --fixed-window-seconds 180:
#   * gap rule: all three in one session (max gap 180 <= 600).
#     => sessions.total = 1
#   * fixed-window rule with W=180:
#       anchor = floor(1740830400/180)*180 = 1740830400 (multiple of 180)
#       t0 → k=0,  t1 → k=0 ((520-400=120)/180=0),  t2 → k=1 (300/180=1)
#     => 2 windows, sessions.total = 2
#   * hybrid (same gap/W): boundary at t1→t2 (window change), gap no.
#     => sessions.total = 2
mkdir -p "$WORK/in_splitA"
cat > "$WORK/in_splitA/a.ndjson" <<'EOF'
{"v":1,"id":"sa1","ts":"2026-03-01T12:00:00Z","type":"purchase","user_id":"u1","amount":1.00,"currency":"USD"}
{"v":1,"id":"sa2","ts":"2026-03-01T12:02:00Z","type":"login","user_id":"u1"}
{"v":1,"id":"sa3","ts":"2026-03-01T12:05:00Z","type":"purchase","user_id":"u1","amount":2.00,"currency":"USD"}
EOF

# ---- Fixture C: one user whose events never cross a window boundary.
# For this fixture fixed-window == gap on sessions.total.
#
#   t=2026-03-01T12:00:00Z, t=2026-03-01T12:00:30Z, t=2026-03-01T12:01:00Z
#   --session-gap 300 --fixed-window-seconds 3600
#   gap = 1 session (max gap 30 <= 300); fixed-window = 1 window (all within [12:00, 13:00)).
mkdir -p "$WORK/in_samebucket"
cat > "$WORK/in_samebucket/a.ndjson" <<'EOF'
{"v":1,"id":"sb1","ts":"2026-03-01T12:00:00Z","type":"purchase","user_id":"u1","amount":1.00,"currency":"USD"}
{"v":1,"id":"sb2","ts":"2026-03-01T12:00:30Z","type":"login","user_id":"u1"}
{"v":1,"id":"sb3","ts":"2026-03-01T12:01:00Z","type":"purchase","user_id":"u1","amount":2.00,"currency":"USD"}
EOF

# ---- Fixture D: hybrid-distinct fixture. Users chosen so that sum of
# sessions over users differs across gap/fixed-window/hybrid.
#
# u1 events (ts 0, 60, 180 offset from 12:00:00Z):
#   gap=120: 60 not>120, 120 not>120 → 1 session
#   fw W=180: k0=0, k1=0, k2=1 → 2 windows
#   hybrid: boundary t1→t2 (window) → 2 sessions
# u2 events (ts 0, 300 offset from 13:00:00Z):
#   gap=120: 300>120 → 2 sessions
#   fw W=180: k0=0, k1=1 → 2 sessions
#   hybrid: 2 sessions
# u3 events (ts 0, 130, 190, 260 offset from 14:00:00Z):
#   gap=120: 130>120 (split), 60 no, 70 no → 2 sessions
#   fw W=180: k0=0, k1=0, k2=1, k3=1 → 2 sessions
#   hybrid: 130>120 gap-split AND k1→k2 window split → 3 sessions
# Totals: gap=5, fw=6, hybrid=7.
mkdir -p "$WORK/in_hybrid_demo"
cat > "$WORK/in_hybrid_demo/a.ndjson" <<'EOF'
{"v":1,"id":"hu1a","ts":"2026-03-01T12:00:00Z","type":"purchase","user_id":"u1","amount":1.00,"currency":"USD"}
{"v":1,"id":"hu1b","ts":"2026-03-01T12:01:00Z","type":"login","user_id":"u1"}
{"v":1,"id":"hu1c","ts":"2026-03-01T12:03:00Z","type":"purchase","user_id":"u1","amount":2.00,"currency":"USD"}
{"v":1,"id":"hu2a","ts":"2026-03-01T13:00:00Z","type":"purchase","user_id":"u2","amount":3.00,"currency":"USD"}
{"v":1,"id":"hu2b","ts":"2026-03-01T13:05:00Z","type":"login","user_id":"u2"}
EOF
cat > "$WORK/in_hybrid_demo/b.ndjson" <<'EOF'
{"v":1,"id":"hu3a","ts":"2026-03-01T14:00:00Z","type":"purchase","user_id":"u3","amount":1.00,"currency":"USD"}
{"v":1,"id":"hu3b","ts":"2026-03-01T14:02:10Z","type":"login","user_id":"u3"}
{"v":1,"id":"hu3c","ts":"2026-03-01T14:03:10Z","type":"purchase","user_id":"u3","amount":1.00,"currency":"USD"}
{"v":1,"id":"hu3d","ts":"2026-03-01T14:04:20Z","type":"login","user_id":"u3"}
EOF

# ---- Phase 0: binary_exists ----------
if [ -x /app/eventq ]; then
    record "binary_exists" 1 ""
else
    record "binary_exists" 0 "/app/eventq missing"
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi

# ---- Phase 1: default_is_gap_byte_identical ----------
mkdir -p "$WORK/p1a" "$WORK/p1b"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p1a/out.json" --rejects "$WORK/p1a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 >/tmp/p1a.out 2>&1
rc1=$?
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p1b/out.json" --rejects "$WORK/p1b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --session-policy gap >/tmp/p1b.out 2>&1
rc2=$?
ok=1
[ "$rc1" = "0" ] || ok=0
[ "$rc2" = "0" ] || ok=0
cmp -s "$WORK/p1a/out.json" "$WORK/p1b/out.json" || { ok=0; echo "out.json diff" >&2; }
cmp -s "$WORK/p1a/rej.txt" "$WORK/p1b/rej.txt" || { ok=0; echo "rej.txt diff" >&2; }
record "default_is_gap_byte_identical" "$ok" "rc=$rc1/$rc2"

# ---- Phase 2: r9_baseline_regression_unchanged ----------
# Under default/gap, every R9-known output must be byte-identical across
# the --session-policy-absent run and a --session-policy gap run.
mkdir -p "$WORK/p2a" "$WORK/p2b"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p2a/out.json" --rejects "$WORK/p2a/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p2a/state.json" --audit-log "$WORK/p2a/audit.ndjson" \
    --audit-log-digest "$WORK/p2a/audit-digest.json" \
    --out-parquet-manifest "$WORK/p2a/manifest.json" \
    --manifest-signature "$WORK/p2a/sig.json" \
    --summary-schema-out "$WORK/p2a/schema.json" \
    --summary-schema-digest "$WORK/p2a/schema-digest.json" \
    --summary-schema-index "$WORK/p2a/schema-index.json" \
    --ingest-id "r10-run" >/tmp/p2a.out 2>&1
rc_a=$?
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p2b/out.json" --rejects "$WORK/p2b/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p2b/state.json" --audit-log "$WORK/p2b/audit.ndjson" \
    --audit-log-digest "$WORK/p2b/audit-digest.json" \
    --out-parquet-manifest "$WORK/p2b/manifest.json" \
    --manifest-signature "$WORK/p2b/sig.json" \
    --summary-schema-out "$WORK/p2b/schema.json" \
    --summary-schema-digest "$WORK/p2b/schema-digest.json" \
    --summary-schema-index "$WORK/p2b/schema-index.json" \
    --ingest-id "r10-run" \
    --session-policy gap >/tmp/p2b.out 2>&1
rc_b=$?
ok=1
[ "$rc_a" = "0" ] || { ok=0; echo "rc_a=$rc_a out=$(cat /tmp/p2a.out)" >&2; }
[ "$rc_b" = "0" ] || { ok=0; echo "rc_b=$rc_b" >&2; }
for f in out.json rej.txt state.json audit.ndjson audit-digest.json \
         manifest.json sig.json schema.json schema-digest.json schema-index.json; do
    cmp -s "$WORK/p2a/$f" "$WORK/p2b/$f" || { ok=0; echo "DIFF $f" >&2; }
done
record "r9_baseline_regression_unchanged" "$ok" ""

# ---- Phase 3: unknown_session_policy_usage_error ----------
mkdir -p "$WORK/p3"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p3/out.json" --rejects "$WORK/p3/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --session-policy Gap >/tmp/p3.out 2>/tmp/p3.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --session-policy: must be one of {gap, fixed-window, hybrid}' /tmp/p3.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p3.err)" >&2; }
[ ! -e "$WORK/p3/out.json" ] || { ok=0; echo "out.json leaked on error" >&2; }
[ ! -e "$WORK/p3/rej.txt" ] || { ok=0; echo "rej.txt leaked on error" >&2; }
record "unknown_session_policy_usage_error" "$ok" "rc=$rc"

# ---- Phase 4: fixed_window_without_seconds_usage_error ----------
mkdir -p "$WORK/p4"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p4/out.json" --rejects "$WORK/p4/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --session-policy fixed-window >/tmp/p4.out 2>/tmp/p4.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --session-policy fixed-window requires --fixed-window-seconds' /tmp/p4.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p4.err)" >&2; }
[ ! -e "$WORK/p4/out.json" ] || { ok=0; echo "out.json leaked" >&2; }
record "fixed_window_without_seconds_usage_error" "$ok" "rc=$rc"

# ---- Phase 5: hybrid_without_seconds_usage_error ----------
mkdir -p "$WORK/p5"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p5/out.json" --rejects "$WORK/p5/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --session-policy hybrid >/tmp/p5.out 2>/tmp/p5.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --session-policy hybrid requires --fixed-window-seconds' /tmp/p5.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p5.err)" >&2; }
[ ! -e "$WORK/p5/out.json" ] || { ok=0; echo "out.json leaked" >&2; }
record "hybrid_without_seconds_usage_error" "$ok" "rc=$rc"

# ---- Phase 6: seconds_requires_policy_usage_error ----------
mkdir -p "$WORK/p6"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p6/out.json" --rejects "$WORK/p6/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --fixed-window-seconds 3600 >/tmp/p6.out 2>/tmp/p6.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --fixed-window-seconds requires --session-policy fixed-window or hybrid' /tmp/p6.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p6.err)" >&2; }
record "seconds_requires_policy_usage_error" "$ok" "rc=$rc"

# ---- Phase 7: seconds_with_policy_gap_usage_error ----------
# Explicit --session-policy gap together with --fixed-window-seconds also rejects.
mkdir -p "$WORK/p7"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p7/out.json" --rejects "$WORK/p7/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --session-policy gap --fixed-window-seconds 300 >/tmp/p7.out 2>/tmp/p7.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --fixed-window-seconds requires --session-policy fixed-window or hybrid' /tmp/p7.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p7.err)" >&2; }
record "seconds_with_policy_gap_usage_error" "$ok" "rc=$rc"

# ---- Phase 8: seconds_zero_usage_error ----------
mkdir -p "$WORK/p8"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p8/out.json" --rejects "$WORK/p8/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --session-policy fixed-window --fixed-window-seconds 0 >/tmp/p8.out 2>/tmp/p8.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --fixed-window-seconds: must be a positive integer' /tmp/p8.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p8.err)" >&2; }
record "seconds_zero_usage_error" "$ok" "rc=$rc"

# ---- Phase 9: seconds_negative_hybrid_usage_error ----------
mkdir -p "$WORK/p9"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p9/out.json" --rejects "$WORK/p9/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --session-policy hybrid --fixed-window-seconds -5 >/tmp/p9.out 2>/tmp/p9.err
rc=$?
ok=1
[ "$rc" = "2" ] || { ok=0; echo "want rc=2 got=$rc" >&2; }
grep -qF 'ingest: --fixed-window-seconds: must be a positive integer' /tmp/p9.err || { ok=0; echo "stderr mismatch: $(cat /tmp/p9.err)" >&2; }
record "seconds_negative_hybrid_usage_error" "$ok" "rc=$rc"

# ---- Phase 10: fixed_window_differs_from_gap_summary_sessions_total ----------
mkdir -p "$WORK/p10g" "$WORK/p10fw"
/app/eventq ingest --input-dir "$WORK/in_splitA" --rates "$WORK/rates.json" \
    --output "$WORK/p10g/out.json" --rejects "$WORK/p10g/rej.txt" \
    --session-gap 600 --watermark-lag 60 >/tmp/p10g.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_splitA" --rates "$WORK/rates.json" \
    --output "$WORK/p10fw/out.json" --rejects "$WORK/p10fw/rej.txt" \
    --session-gap 600 --watermark-lag 60 \
    --session-policy fixed-window --fixed-window-seconds 180 >/tmp/p10fw.out 2>&1
ok=1
python3 - "$WORK/p10g/out.json" "$WORK/p10fw/out.json" <<'PY' > /tmp/p10py.out 2>&1
import json, sys
gap = json.load(open(sys.argv[1]))
fw  = json.load(open(sys.argv[2]))
gap_total = gap["sessions"]["total"]
fw_total  = fw["sessions"]["total"]
assert gap_total == 1, ("expected gap total=1", gap_total)
assert fw_total == 2, ("expected fw total=2", fw_total)
# All other top-level keys must match exactly.
for k in ("total_events","unique_users","by_type","by_hour","time_range","anomalies"):
    assert gap[k] == fw[k], (k, gap[k], fw[k])
# sessions.by_user must be identical (per-user aggregate over events, not sessions).
assert gap["sessions"]["by_user"] == fw["sessions"]["by_user"], \
    (gap["sessions"]["by_user"], fw["sessions"]["by_user"])
print("OK", gap_total, fw_total)
PY
grep -q "^OK " /tmp/p10py.out || ok=0
record "fixed_window_differs_from_gap_summary_sessions_total" "$ok" "$(cat /tmp/p10py.out)"

# ---- Phase 11: fixed_window_same_as_gap_when_no_boundary_crossed ----------
# In this fixture no user crosses a window boundary, so every output is
# byte-identical under gap and fixed-window.
mkdir -p "$WORK/p11g" "$WORK/p11fw"
/app/eventq ingest --input-dir "$WORK/in_samebucket" --rates "$WORK/rates.json" \
    --output "$WORK/p11g/out.json" --rejects "$WORK/p11g/rej.txt" \
    --session-gap 300 --watermark-lag 60 >/tmp/p11g.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_samebucket" --rates "$WORK/rates.json" \
    --output "$WORK/p11fw/out.json" --rejects "$WORK/p11fw/rej.txt" \
    --session-gap 300 --watermark-lag 60 \
    --session-policy fixed-window --fixed-window-seconds 3600 >/tmp/p11fw.out 2>&1
ok=1
cmp -s "$WORK/p11g/out.json" "$WORK/p11fw/out.json" || { ok=0; echo "out.json diff when no boundary crossed" >&2; }
cmp -s "$WORK/p11g/rej.txt" "$WORK/p11fw/rej.txt" || { ok=0; echo "rej.txt diff" >&2; }
record "fixed_window_same_as_gap_when_no_boundary_crossed" "$ok" ""

# ---- Phase 12: hybrid_matches_max_of_gap_and_fixed_window ----------
mkdir -p "$WORK/p12g" "$WORK/p12fw" "$WORK/p12h"
/app/eventq ingest --input-dir "$WORK/in_hybrid_demo" --rates "$WORK/rates.json" \
    --output "$WORK/p12g/out.json" --rejects "$WORK/p12g/rej.txt" \
    --session-gap 120 --watermark-lag 60 >/tmp/p12g.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_hybrid_demo" --rates "$WORK/rates.json" \
    --output "$WORK/p12fw/out.json" --rejects "$WORK/p12fw/rej.txt" \
    --session-gap 120 --watermark-lag 60 \
    --session-policy fixed-window --fixed-window-seconds 180 >/tmp/p12fw.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_hybrid_demo" --rates "$WORK/rates.json" \
    --output "$WORK/p12h/out.json" --rejects "$WORK/p12h/rej.txt" \
    --session-gap 120 --watermark-lag 60 \
    --session-policy hybrid --fixed-window-seconds 180 >/tmp/p12h.out 2>&1
ok=1
python3 - "$WORK/p12g/out.json" "$WORK/p12fw/out.json" "$WORK/p12h/out.json" <<'PY' > /tmp/p12py.out 2>&1
import json, sys
gap_t = json.load(open(sys.argv[1]))["sessions"]["total"]
fw_t  = json.load(open(sys.argv[2]))["sessions"]["total"]
hy_t  = json.load(open(sys.argv[3]))["sessions"]["total"]
# Expected per analysis: gap=5 fw=6 hybrid=7.
assert gap_t == 5, ("gap", gap_t)
assert fw_t == 6, ("fw", fw_t)
assert hy_t == 7, ("hybrid", hy_t)
assert hy_t >= max(gap_t, fw_t), (hy_t, gap_t, fw_t)
print("OK", gap_t, fw_t, hy_t)
PY
grep -q "^OK " /tmp/p12py.out || ok=0
record "hybrid_matches_max_of_gap_and_fixed_window" "$ok" "$(cat /tmp/p12py.out)"

# ---- Phase 13: non_sessions_fields_byte_identical_across_policies ----------
mkdir -p "$WORK/p13g" "$WORK/p13fw"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p13g/out.json" --rejects "$WORK/p13g/rej.txt" \
    --session-gap 1800 --watermark-lag 60 >/tmp/p13g.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p13fw/out.json" --rejects "$WORK/p13fw/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --session-policy fixed-window --fixed-window-seconds 600 >/tmp/p13fw.out 2>&1
ok=1
python3 - "$WORK/p13g/out.json" "$WORK/p13fw/out.json" <<'PY' > /tmp/p13py.out 2>&1
import json, sys
gap = json.load(open(sys.argv[1]))
fw  = json.load(open(sys.argv[2]))
for k in ("total_events","unique_users","by_type","by_hour","time_range","anomalies"):
    assert gap[k] == fw[k], (k, gap[k], fw[k])
assert gap["sessions"]["by_user"] == fw["sessions"]["by_user"], \
    (gap["sessions"]["by_user"], fw["sessions"]["by_user"])
print("OK")
PY
grep -q "^OK$" /tmp/p13py.out || ok=0
record "non_sessions_fields_byte_identical_across_policies" "$ok" "$(cat /tmp/p13py.out)"

# ---- Phase 14: rejects_byte_identical_across_policies ----------
ok=1
cmp -s "$WORK/p13g/rej.txt" "$WORK/p13fw/rej.txt" || { ok=0; echo "rejects diff" >&2; }
record "rejects_byte_identical_across_policies" "$ok" ""

# ---- Phase 15: state_and_audit_byte_identical_across_policies ----------
# State-out and audit-log MUST remain byte-identical to the default-policy
# invocation even when sessions.total changes under fixed-window, because
# the policy affects ONLY summary.sessions.total (state and audit use
# Round 1-9 gap-based numbering).
mkdir -p "$WORK/p15g" "$WORK/p15fw"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p15g/out.json" --rejects "$WORK/p15g/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p15g/state.json" \
    --audit-log "$WORK/p15g/audit.ndjson" \
    --audit-log-digest "$WORK/p15g/audit-digest.json" >/tmp/p15g.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p15fw/out.json" --rejects "$WORK/p15fw/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --state-out "$WORK/p15fw/state.json" \
    --audit-log "$WORK/p15fw/audit.ndjson" \
    --audit-log-digest "$WORK/p15fw/audit-digest.json" \
    --session-policy fixed-window --fixed-window-seconds 600 >/tmp/p15fw.out 2>&1
ok=1
cmp -s "$WORK/p15g/state.json" "$WORK/p15fw/state.json" || { ok=0; echo "DIFF state.json" >&2; }
cmp -s "$WORK/p15g/audit.ndjson" "$WORK/p15fw/audit.ndjson" || { ok=0; echo "DIFF audit.ndjson" >&2; }
cmp -s "$WORK/p15g/audit-digest.json" "$WORK/p15fw/audit-digest.json" || { ok=0; echo "DIFF audit-digest.json" >&2; }
record "state_and_audit_byte_identical_across_policies" "$ok" ""

# ---- Phase 16: summary_schema_sidecars_byte_identical_across_policies ----------
# summary-schema-* describe the schema/shape, not values. Since R10 does
# NOT add any new keys to --output under any policy, the schema sidecars
# must be byte-identical across policies.
mkdir -p "$WORK/p16g" "$WORK/p16fw"
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p16g/out.json" --rejects "$WORK/p16g/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p16g/schema.json" \
    --summary-schema-digest "$WORK/p16g/sd.json" \
    --summary-schema-index "$WORK/p16g/si.json" \
    --ingest-id "r10-sch" >/tmp/p16g.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_multi" --rates "$WORK/rates.json" \
    --output "$WORK/p16fw/out.json" --rejects "$WORK/p16fw/rej.txt" \
    --session-gap 1800 --watermark-lag 60 \
    --summary-schema-out "$WORK/p16fw/schema.json" \
    --summary-schema-digest "$WORK/p16fw/sd.json" \
    --summary-schema-index "$WORK/p16fw/si.json" \
    --ingest-id "r10-sch" \
    --session-policy fixed-window --fixed-window-seconds 600 >/tmp/p16fw.out 2>&1
ok=1
for f in schema.json sd.json si.json; do
    cmp -s "$WORK/p16g/$f" "$WORK/p16fw/$f" || { ok=0; echo "DIFF $f" >&2; }
done
record "summary_schema_sidecars_byte_identical_across_policies" "$ok" ""

# ---- Phase 17: manifest_tracks_output_bytes ----------
# Because --out-parquet-manifest embeds a content-addressed sha of
# --output, and fixed-window can change --output bytes when a user
# crosses a window boundary, the manifest must change in sync.
mkdir -p "$WORK/p17g" "$WORK/p17fw"
/app/eventq ingest --input-dir "$WORK/in_splitA" --rates "$WORK/rates.json" \
    --output "$WORK/p17g/out.json" --rejects "$WORK/p17g/rej.txt" \
    --session-gap 600 --watermark-lag 60 \
    --out-parquet-manifest "$WORK/p17g/manifest.json" \
    --manifest-signature "$WORK/p17g/sig.json" \
    --ingest-id "r10-man" >/tmp/p17g.out 2>&1
/app/eventq ingest --input-dir "$WORK/in_splitA" --rates "$WORK/rates.json" \
    --output "$WORK/p17fw/out.json" --rejects "$WORK/p17fw/rej.txt" \
    --session-gap 600 --watermark-lag 60 \
    --out-parquet-manifest "$WORK/p17fw/manifest.json" \
    --manifest-signature "$WORK/p17fw/sig.json" \
    --ingest-id "r10-man" \
    --session-policy fixed-window --fixed-window-seconds 180 >/tmp/p17fw.out 2>&1
ok=1
# --output differs (sessions.total 1 vs 2) and manifest must also differ.
cmp -s "$WORK/p17g/out.json" "$WORK/p17fw/out.json" && { ok=0; echo "out.json unexpectedly identical" >&2; }
cmp -s "$WORK/p17g/manifest.json" "$WORK/p17fw/manifest.json" && { ok=0; echo "manifest unexpectedly identical" >&2; }
cmp -s "$WORK/p17g/sig.json" "$WORK/p17fw/sig.json" && { ok=0; echo "signature unexpectedly identical" >&2; }
record "manifest_tracks_output_bytes" "$ok" ""

# ---- Phase 18: fixed_window_determinism ----------
mkdir -p "$WORK/p18a" "$WORK/p18b"
for D in p18a p18b; do
    /app/eventq ingest --input-dir "$WORK/in_splitA" --rates "$WORK/rates.json" \
        --output "$WORK/$D/out.json" --rejects "$WORK/$D/rej.txt" \
        --session-gap 600 --watermark-lag 60 \
        --session-policy fixed-window --fixed-window-seconds 180 >/tmp/$D.out 2>&1
done
ok=1
cmp -s "$WORK/p18a/out.json" "$WORK/p18b/out.json" || { ok=0; echo "repeat runs differ" >&2; }
record "fixed_window_determinism" "$ok" ""

# ---- Phase 19: policy_composes_with_rejects_format_tagged ----------
# R9's tagged rejects compose with R10 session-policy: the two flags
# are orthogonal. Under gap + tagged, verify tagged works; swap to
# fixed-window + tagged, rejects must be byte-identical, --output's
# sessions.total may differ. This checks no regression in R9 plumbing.
mkdir -p "$WORK/p19g" "$WORK/p19fw"
/app/eventq ingest --input-dir "$WORK/in_splitA" --rates "$WORK/rates.json" \
    --output "$WORK/p19g/out.json" --rejects "$WORK/p19g/rej.txt" \
    --session-gap 600 --watermark-lag 60 \
    --audit-log "$WORK/p19g/audit.ndjson" \
    --rejects-format tagged >/tmp/p19g.out 2>&1
rc_g=$?
/app/eventq ingest --input-dir "$WORK/in_splitA" --rates "$WORK/rates.json" \
    --output "$WORK/p19fw/out.json" --rejects "$WORK/p19fw/rej.txt" \
    --session-gap 600 --watermark-lag 60 \
    --audit-log "$WORK/p19fw/audit.ndjson" \
    --rejects-format tagged \
    --session-policy fixed-window --fixed-window-seconds 180 >/tmp/p19fw.out 2>&1
rc_fw=$?
ok=1
[ "$rc_g" = "0" ] || { ok=0; echo "rc_g=$rc_g" >&2; }
[ "$rc_fw" = "0" ] || { ok=0; echo "rc_fw=$rc_fw" >&2; }
# Rejects byte-identical (in_splitA has no rejects, so both files are 0 bytes).
cmp -s "$WORK/p19g/rej.txt" "$WORK/p19fw/rej.txt" || { ok=0; echo "rejects diff under tagged compose" >&2; }
# Audit-log byte-identical across policies (R10 does not change audit-log).
cmp -s "$WORK/p19g/audit.ndjson" "$WORK/p19fw/audit.ndjson" || { ok=0; echo "audit-log diff under tagged compose" >&2; }
# --output sessions.total differs (1 vs 2).
python3 - "$WORK/p19g/out.json" "$WORK/p19fw/out.json" <<'PY' > /tmp/p19py.out 2>&1
import json, sys
g = json.load(open(sys.argv[1]))["sessions"]["total"]
f = json.load(open(sys.argv[2]))["sessions"]["total"]
assert g == 1 and f == 2, (g, f)
print("OK", g, f)
PY
grep -q "^OK " /tmp/p19py.out || ok=0
record "policy_composes_with_rejects_format_tagged" "$ok" "$(cat /tmp/p19py.out)"

# ---- Finalize ----------
TOTAL=$((PASS+FAIL))
echo "---"
echo "Round 10 total: $PASS/$TOTAL"
if [ "$FAIL" = "0" ]; then
    echo "1.0" > /logs/verifier/reward.txt
    exit 0
else
    printf 'FAILED PHASES: %s\n' "${FAILED[*]}"
    if [ "$PASS" -eq "$TOTAL" ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
    exit 0
fi
