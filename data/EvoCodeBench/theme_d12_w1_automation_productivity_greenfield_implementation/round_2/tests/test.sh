#!/usr/bin/env bash
# Round 2 tests for flowr: caching, resources, pipes, replay.
# Accumulates PASS/FAIL and writes the final reward file.
# Intentionally does NOT use `set -e`.

mkdir -p /logs/verifier

FAIL=0
PASS=0
say() { echo "[test] $*"; }
fail() { echo "FAIL: $*"; FAIL=$((FAIL+1)); }
pass() { echo "PASS: $*"; PASS=$((PASS+1)); }

WORK=$(mktemp -d /tmp/flowr_r2_XXXXXX)
cd "$WORK" || exit 99

FLOWR=$(command -v flowr || true)
if [ -z "$FLOWR" ] || [ ! -x "$FLOWR" ]; then
  fail "flowr binary missing from PATH"
  echo "0" > /logs/verifier/reward.txt
  exit 0
fi
RFC='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$'

##################################################################
# Regression subset from round 1 (representative coverage)
##################################################################

# R1-a: basic serial pipeline
cat > wf1.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "echo A > a.out"
  - name: b
    cmd: "cat a.out > b.out && echo B >> b.out"
    needs: [a]
Y
rm -rf .flowr
$FLOWR run wf1.yaml --run-id r1 >/tmp/r1.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "R1 basic run exited 0" || fail "R1 basic rc: $RC"
[ -f .flowr/runs/r1/report.json ] && pass "R1 report.json created" || fail "R1 report.json missing"

# R1-b: inspect layered order
cat > wf2.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
  - name: b
    cmd: "true"
    needs: [a]
  - name: c
    cmd: "true"
    needs: [a]
Y
$FLOWR inspect wf2.yaml > /tmp/insp2.json 2>&1
RC=$?
[ "$RC" = "0" ] && pass "R1 inspect clean exit 0" || fail "R1 inspect rc: $RC"
ORD=$(jq -rc .order /tmp/insp2.json 2>/dev/null)
[ "$ORD" = '[["a"],["b","c"]]' ] && pass "R1 layered order" || fail "R1 order: $ORD"

# R1-c: cycle exit 2
cat > wf3.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
    needs: [b]
  - name: b
    cmd: "true"
    needs: [a]
Y
$FLOWR inspect wf3.yaml > /dev/null 2>&1
[ "$?" = "2" ] && pass "R1 cycle exit 2" || fail "R1 cycle code"

# R1-d: unknown dep exit 3
cat > wf4.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
    needs: [ghost]
Y
$FLOWR inspect wf4.yaml > /dev/null 2>&1
[ "$?" = "3" ] && pass "R1 unknown dep exit 3" || fail "R1 unknown dep code"

# R1-e: halt cancels siblings
cat > wf7.yaml <<'Y'
version: 1
steps:
  - name: bad
    cmd: "exit 3"
  - name: after
    cmd: "echo no"
    needs: [bad]
Y
rm -rf .flowr
$FLOWR run wf7.yaml --run-id r7 > /tmp/r7.out 2>&1
RC=$?
[ "$RC" = "1" ] && pass "R1 halt exit 1" || fail "R1 halt rc: $RC"
ASTAT=$(jq -r '.steps.after.status' .flowr/runs/r7/report.json 2>/dev/null)
[ "$ASTAT" = "cancelled" ] && pass "R1 after cancelled" || fail "R1 after: $ASTAT"

# R1-f: matrix expansion + inspect
cat > wf15.yaml <<'Y'
version: 1
steps:
  - name: build
    cmd: "echo ok"
    matrix:
      os: [linux, darwin]
      arch: [amd64]
Y
$FLOWR inspect wf15.yaml > /tmp/m.json 2>&1
STEPS=$(jq -rc .steps /tmp/m.json)
[ "$STEPS" = '["build[arch=amd64,os=darwin]","build[arch=amd64,os=linux]"]' ] && pass "R1 matrix names lex" || fail "R1 matrix: $STEPS"

# R1-g: interpolation ${VAR}
cat > wf18.yaml <<'Y'
version: 1
env:
  GREETING: hello
steps:
  - name: interp
    cmd: "echo ${GREETING}-${NAME} > interp.out"
    env:
      NAME: world
Y
rm -rf .flowr interp.out
$FLOWR run wf18.yaml --run-id r18 > /dev/null 2>&1
[ "$(cat interp.out 2>/dev/null)" = "hello-world" ] && pass "R1 interp" || fail "R1 interp"

# R1-h: undefined variable exit 4
cat > wf19.yaml <<'Y'
version: 1
steps:
  - name: bad
    cmd: "echo ${NOPE_XYZ}"
Y
$FLOWR run wf19.yaml --run-id r19 > /dev/null 2>&1
[ "$?" = "4" ] && pass "R1 undefined var exit 4" || fail "R1 undefined var code"

# R1-i: exit 5 missing file
$FLOWR run /no/such.yaml > /dev/null 2>&1
[ "$?" = "5" ] && pass "R1 missing file exit 5" || fail "R1 missing rc"

# R1-j: events.ndjson well-formed
cat > wf21.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
  - name: b
    cmd: "true"
    needs: [a]
Y
rm -rf .flowr
$FLOWR run wf21.yaml --run-id r21 > /dev/null 2>&1
EV=.flowr/runs/r21/events.ndjson
if [ -f "$EV" ]; then
  FIRST=$(head -n1 "$EV" | jq -r .event)
  LAST=$(tail -n1 "$EV" | jq -r .event)
  [ "$FIRST" = "run_started" ] && [ "$LAST" = "run_finished" ] && pass "R1 events first/last" || fail "R1 events: $FIRST/$LAST"
else
  fail "R1 events.ndjson missing"
fi

##################################################################
# NEW round 2 tests
##################################################################

# --- F7: cache hit on second run ---
rm -rf .flowr src out
mkdir -p src
echo "hello-1" > src/input.txt
cat > cache_wf.yaml <<'Y'
version: 1
steps:
  - name: build
    cmd: "mkdir -p out; cp src/input.txt out/build.txt; echo ran > marker.txt"
    inputs: ["src/input.txt"]
    outputs: ["out/build.txt"]
Y
rm -f marker.txt
$FLOWR run cache_wf.yaml --run-id c1 > /tmp/c1.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F7 first run ok" || fail "F7 first run rc: $RC"
[ -f marker.txt ] && pass "F7 first run executed (marker present)" || fail "F7 first run marker missing"
BSTAT=$(jq -r '.steps.build.status' .flowr/runs/c1/report.json)
[ "$BSTAT" = "ok" ] && pass "F7 first run status=ok" || fail "F7 first run status: $BSTAT"
CK=$(jq -r '.steps.build.cache_key' .flowr/runs/c1/report.json)
if [ "$CK" != "null" ] && [ -n "$CK" ]; then
  pass "F7 first run cache_key present"
else
  fail "F7 first run cache_key: $CK"
fi
[ -f ".flowr/runs/c1/steps/build/cache_key" ] && pass "F7 step cache_key file" || fail "F7 step cache_key file missing"
CACHEFILES=$(ls .flowr/cache/ 2>/dev/null | wc -l)
[ "$CACHEFILES" -ge 1 ] && pass "F7 cache entry written" || fail "F7 cache files count: $CACHEFILES"

# Second run: should cache hit.
rm -f marker.txt
$FLOWR run cache_wf.yaml --run-id c2 > /tmp/c2.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F7 second run ok" || fail "F7 second run rc: $RC"
BSTAT2=$(jq -r '.steps.build.status' .flowr/runs/c2/report.json)
[ "$BSTAT2" = "cached" ] && pass "F7 second run status=cached" || fail "F7 second run status: $BSTAT2"
[ ! -f marker.txt ] && pass "F7 cached run did not re-execute" || fail "F7 cached run re-executed"
HITS=$(jq -rc '.cache_hits' .flowr/runs/c2/report.json)
[ "$HITS" = '["build"]' ] && pass "F7 cache_hits lists build" || fail "F7 cache_hits: $HITS"
MISSES=$(jq -rc '.cache_misses' .flowr/runs/c2/report.json)
[ "$MISSES" = '[]' ] && pass "F7 cache_misses empty on hit" || fail "F7 cache_misses: $MISSES"
BATT=$(jq -r '.steps.build.attempts' .flowr/runs/c2/report.json)
[ "$BATT" = "0" ] && pass "F7 cached attempts=0" || fail "F7 cached attempts: $BATT"
BEC=$(jq -r '.steps.build.exit_code' .flowr/runs/c2/report.json)
[ "$BEC" = "null" ] && pass "F7 cached exit_code null" || fail "F7 cached exit_code: $BEC"
BDUR=$(jq -r '.steps.build.duration_ms' .flowr/runs/c2/report.json)
[ "$BDUR" = "0" ] && pass "F7 cached duration_ms 0" || fail "F7 cached duration_ms: $BDUR"
BST=$(jq -r '.steps.build.started_at' .flowr/runs/c2/report.json)
echo "$BST" | grep -Eq "$RFC" && pass "F7 cached started_at RFC" || fail "F7 cached started_at: $BST"
[ ! -f .flowr/runs/c2/steps/build/stdout ] && pass "F7 cached no stdout file" || fail "F7 cached stdout exists"
# events.ndjson should have a step_cached entry
grep -q '"event":"step_cached"' .flowr/runs/c2/events.ndjson && pass "F7 step_cached event" || fail "F7 step_cached event missing"

# --- F7: cache miss when input changes ---
echo "hello-CHANGED" > src/input.txt
rm -f marker.txt
$FLOWR run cache_wf.yaml --run-id c3 > /tmp/c3.out 2>&1
BSTAT3=$(jq -r '.steps.build.status' .flowr/runs/c3/report.json)
[ "$BSTAT3" = "ok" ] && pass "F7 input change -> miss -> ok" || fail "F7 input change status: $BSTAT3"
[ -f marker.txt ] && pass "F7 input change re-executed" || fail "F7 no re-execution after input change"

# --- F7: cache miss when cmd changes ---
echo "hello-1" > src/input.txt
# Wipe marker and ensure the hello-1 cache hit first
rm -f marker.txt
$FLOWR run cache_wf.yaml --run-id c4a > /dev/null 2>&1
# Now change cmd
cat > cache_wf2.yaml <<'Y'
version: 1
steps:
  - name: build
    cmd: "mkdir -p out; cp src/input.txt out/build.txt; echo DIFFERENT > marker.txt"
    inputs: ["src/input.txt"]
    outputs: ["out/build.txt"]
Y
rm -f marker.txt
$FLOWR run cache_wf2.yaml --run-id c4 > /dev/null 2>&1
BSTAT4=$(jq -r '.steps.build.status' .flowr/runs/c4/report.json)
[ "$BSTAT4" = "ok" ] && pass "F7 cmd change -> miss" || fail "F7 cmd change status: $BSTAT4"
[ -f marker.txt ] && [ "$(cat marker.txt)" = "DIFFERENT" ] && pass "F7 cmd change ran new cmd" || fail "F7 cmd change marker"

# --- F7: cache miss when env changes ---
cat > cache_env.yaml <<'Y'
version: 1
env:
  MOD: "A"
steps:
  - name: build
    cmd: "mkdir -p out; cp src/input.txt out/build.txt; echo $MOD > marker_env.txt"
    inputs: ["src/input.txt"]
    outputs: ["out/build.txt"]
Y
rm -f marker_env.txt
$FLOWR run cache_env.yaml --run-id e1 > /dev/null 2>&1
E1S=$(jq -r '.steps.build.status' .flowr/runs/e1/report.json)
[ "$E1S" = "ok" ] && pass "F7 env-wf first ok" || fail "F7 env-wf first: $E1S"
rm -f marker_env.txt
$FLOWR run cache_env.yaml --run-id e2 > /dev/null 2>&1
E2S=$(jq -r '.steps.build.status' .flowr/runs/e2/report.json)
[ "$E2S" = "cached" ] && pass "F7 env same -> cached" || fail "F7 env same: $E2S"
# Change env value
sed -i 's/MOD: "A"/MOD: "B"/' cache_env.yaml
rm -f marker_env.txt
$FLOWR run cache_env.yaml --run-id e3 > /dev/null 2>&1
E3S=$(jq -r '.steps.build.status' .flowr/runs/e3/report.json)
[ "$E3S" = "ok" ] && pass "F7 env change -> miss" || fail "F7 env change: $E3S"

# --- F7: cache invalidation when output deleted on disk ---
rm -f marker.txt
$FLOWR run cache_wf.yaml --run-id cinv1 > /dev/null 2>&1
# Ensure cached behaviour works
rm -f marker.txt
$FLOWR run cache_wf.yaml --run-id cinv2 > /dev/null 2>&1
SS=$(jq -r '.steps.build.status' .flowr/runs/cinv2/report.json)
[ "$SS" = "cached" ] && pass "F7 pre-delete cached" || say "F7 pre-delete status: $SS"
# Delete output
rm -f out/build.txt
$FLOWR run cache_wf.yaml --run-id cinv3 > /dev/null 2>&1
INVS=$(jq -r '.steps.build.status' .flowr/runs/cinv3/report.json)
[ "$INVS" = "ok" ] && pass "F7 output deleted -> re-execute" || fail "F7 output deleted status: $INVS"

# --- F7: --no-cache disables cache ---
rm -f marker.txt
$FLOWR run cache_wf.yaml --run-id nc1 --no-cache > /dev/null 2>&1
NCSS=$(jq -r '.steps.build.status' .flowr/runs/nc1/report.json)
[ "$NCSS" = "ok" ] && pass "F7 --no-cache re-executes" || fail "F7 --no-cache status: $NCSS"
NCHITS=$(jq -rc '.cache_hits' .flowr/runs/nc1/report.json)
[ "$NCHITS" = '[]' ] && pass "F7 --no-cache cache_hits empty" || fail "F7 --no-cache hits: $NCHITS"
NCCK=$(jq -r '.steps.build.cache_key' .flowr/runs/nc1/report.json)
[ "$NCCK" != "null" ] && [ -n "$NCCK" ] && pass "F7 --no-cache still computes key" || fail "F7 --no-cache key: $NCCK"

# --- F7: missing input -> step failure ---
rm -rf .flowr/cache 2>/dev/null  # keep structure
cat > miss_in.yaml <<'Y'
version: 1
steps:
  - name: needs_missing
    cmd: "echo hi"
    inputs: ["nonexistent/file.txt"]
    outputs: ["out/x.txt"]
Y
$FLOWR run miss_in.yaml --run-id mi1 > /tmp/mi1.out 2>&1
RC=$?
[ "$RC" = "1" ] && pass "F7 missing input overall exit 1" || fail "F7 missing input rc: $RC"
MISS=$(jq -r '.steps.needs_missing.status' .flowr/runs/mi1/report.json)
[ "$MISS" = "failed" ] && pass "F7 missing input -> failed" || fail "F7 missing input status: $MISS"
MIEC=$(jq -r '.steps.needs_missing.exit_code' .flowr/runs/mi1/report.json)
[ "$MIEC" = "null" ] && pass "F7 missing input exit_code null" || fail "F7 missing input ec: $MIEC"

# --- F7: missing output after success -> failed with error ---
cat > miss_out.yaml <<'Y'
version: 1
steps:
  - name: bad_out
    cmd: "echo hi > /dev/null"
    inputs: ["src/input.txt"]
    outputs: ["out/missing_product.txt"]
Y
rm -f out/missing_product.txt
$FLOWR run miss_out.yaml --run-id mo1 > /tmp/mo1.out 2>&1
RC=$?
[ "$RC" = "1" ] && pass "F7 missing output overall exit 1" || fail "F7 missing output rc: $RC"
MOSTAT=$(jq -r '.steps.bad_out.status' .flowr/runs/mo1/report.json)
[ "$MOSTAT" = "failed" ] && pass "F7 missing output -> failed" || fail "F7 missing output status: $MOSTAT"
MOERR=$(jq -r '.steps.bad_out.error' .flowr/runs/mo1/report.json)
[ "$MOERR" = "missing_output" ] && pass "F7 missing_output error field" || fail "F7 missing_output err: $MOERR"
# No cache entry should be written for this.

# --- F7: flowr cache prune ---
# Ensure we have a cache entry whose output exists now, then delete the output
# and prune.
rm -rf .flowr/cache
mkdir -p out
echo "hello-1" > src/input.txt
rm -f marker.txt
$FLOWR run cache_wf.yaml --run-id p1 > /dev/null 2>&1
CACHE_BEFORE=$(ls .flowr/cache 2>/dev/null | wc -l)
[ "$CACHE_BEFORE" -ge 1 ] && pass "F7 prune: cache pre-populated" || fail "F7 prune: no cache files"
# Capture the key for comparison
KEY=$(jq -r '.steps.build.cache_key' .flowr/runs/p1/report.json)
# Delete the output file referenced by the cache
rm -f out/build.txt
$FLOWR cache prune > /tmp/prune.out 2>&1
PRC=$?
[ "$PRC" = "0" ] && pass "F7 prune exit 0" || fail "F7 prune rc: $PRC"
CACHE_AFTER=$(ls .flowr/cache 2>/dev/null | wc -l)
[ "$CACHE_AFTER" -eq 0 ] && pass "F7 prune removed orphan entries" || fail "F7 prune left: $CACHE_AFTER"
grep -q "^$KEY$" /tmp/prune.out && pass "F7 prune printed the key" || fail "F7 prune output: $(cat /tmp/prune.out)"

# --- F8: resource slot reservations serialize ---
cat > res_wf.yaml <<'Y'
version: 1
resources:
  cpu: 2
  memory_mb: 0
steps:
  - name: s1
    cmd: "sleep 0.8"
    uses: {cpu: 2}
  - name: s2
    cmd: "sleep 0.8"
    uses: {cpu: 2}
Y
rm -rf .flowr
T0=$(date +%s%3N)
$FLOWR run res_wf.yaml --max-parallel 4 --run-id res1 > /tmp/res1.out 2>&1
RC=$?
T1=$(date +%s%3N)
ELAPSED=$((T1-T0))
[ "$RC" = "0" ] && pass "F8 resources run ok" || fail "F8 resources rc: $RC"
if [ "$ELAPSED" -ge 1500 ]; then
  pass "F8 resources serialized s1+s2 (elapsed ${ELAPSED}ms >= 1500ms)"
else
  fail "F8 resources not serialized (elapsed ${ELAPSED}ms)"
fi
PEAK=$(jq -r '.resource_stats.peak_cpu' .flowr/runs/res1/report.json)
[ "$PEAK" = "2" ] && pass "F8 peak_cpu=2" || fail "F8 peak_cpu: $PEAK"

# --- F8: step_started carries slots_used ---
grep -q '"slots_used"' .flowr/runs/res1/events.ndjson && pass "F8 slots_used in events" || fail "F8 no slots_used"

# --- F8: unknown resource key -> exit 4 ---
cat > bad_res.yaml <<'Y'
version: 1
resources:
  cpu: 2
  weird_res: 1
steps:
  - name: s
    cmd: "true"
Y
$FLOWR run bad_res.yaml --run-id bres > /dev/null 2>&1
[ "$?" = "4" ] && pass "F8 unknown resources key exit 4" || fail "F8 unknown resources code"

cat > bad_uses.yaml <<'Y'
version: 1
resources:
  cpu: 2
steps:
  - name: s
    cmd: "true"
    uses: {gpu: 1}
Y
$FLOWR run bad_uses.yaml --run-id bus > /dev/null 2>&1
[ "$?" = "4" ] && pass "F8 unknown uses key exit 4" || fail "F8 unknown uses code"

# --- F8: over-budget step -> exit 4 ---
cat > over_budget.yaml <<'Y'
version: 1
resources:
  cpu: 2
steps:
  - name: heavy
    cmd: "true"
    uses: {cpu: 99}
Y
$FLOWR run over_budget.yaml --run-id ob > /dev/null 2>&1
[ "$?" = "4" ] && pass "F8 over-budget exit 4" || fail "F8 over-budget code"

# --- F8: --slots flag overrides YAML ---
cat > flag_slots.yaml <<'Y'
version: 1
resources:
  cpu: 1
steps:
  - name: a
    cmd: "sleep 0.3"
    uses: {cpu: 2}
Y
$FLOWR run flag_slots.yaml --run-id fs --slots "cpu=4,memory_mb=0" > /tmp/fs.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F8 --slots overrides (ok run)" || fail "F8 --slots override rc: $RC"

# --- F9: pipelined cmd form ---
cat > pipe_wf.yaml <<'Y'
version: 1
steps:
  - name: count
    pipe:
      - "printf 'a\nb\nc\n'"
      - "wc -l"
Y
$FLOWR run pipe_wf.yaml --run-id p1 > /tmp/p1.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F9 pipe run ok" || fail "F9 pipe rc: $RC"
OUT=$(cat .flowr/runs/p1/steps/count/stdout 2>/dev/null | tr -d ' ')
[ "$OUT" = "3" ] && pass "F9 pipe output=3" || fail "F9 pipe output: $OUT"

# --- F9: pipefail (middle fails) ---
cat > pipe_fail.yaml <<'Y'
version: 1
steps:
  - name: bad
    pipe:
      - "echo hi"
      - "false"
      - "cat"
Y
$FLOWR run pipe_fail.yaml --run-id pf > /tmp/pf.out 2>&1
RC=$?
[ "$RC" = "1" ] && pass "F9 pipefail -> overall failed" || fail "F9 pipefail rc: $RC"
PFSS=$(jq -r '.steps.bad.status' .flowr/runs/pf/report.json)
[ "$PFSS" = "failed" ] && pass "F9 pipefail step status" || fail "F9 pipefail status: $PFSS"

# --- F9: cmd + pipe mutual exclusion -> exit 4 ---
cat > pipe_mx.yaml <<'Y'
version: 1
steps:
  - name: both
    cmd: "true"
    pipe:
      - "true"
Y
$FLOWR run pipe_mx.yaml --run-id pmx > /dev/null 2>&1
[ "$?" = "4" ] && pass "F9 cmd+pipe mutual exclusion exit 4" || fail "F9 mx code"

# --- F10: report.json new top-level fields ---
TOP=$(jq -rc 'keys' .flowr/runs/res1/report.json)
echo "$TOP" | grep -q 'cache_hits' && pass "F10 report.cache_hits present" || fail "F10 no cache_hits: $TOP"
echo "$TOP" | grep -q 'cache_misses' && pass "F10 report.cache_misses present" || fail "F10 no cache_misses"
echo "$TOP" | grep -q 'resource_stats' && pass "F10 report.resource_stats present" || fail "F10 no resource_stats"

# cache_key field always present on step entries
CK1=$(jq '.steps.s1 | has("cache_key")' .flowr/runs/res1/report.json)
[ "$CK1" = "true" ] && pass "F10 non-cacheable step has cache_key (null)" || fail "F10 cache_key missing"
CK1V=$(jq -r '.steps.s1.cache_key' .flowr/runs/res1/report.json)
[ "$CK1V" = "null" ] && pass "F10 non-cacheable cache_key is null" || fail "F10 cache_key value: $CK1V"

# --- F11: workflow.yaml.snapshot is verbatim ---
rm -rf .flowr
cat > snap_wf.yaml <<'Y'
version: 1
steps:
  - name: s
    cmd: "echo hi > /dev/null"
Y
$FLOWR run snap_wf.yaml --run-id snap1 > /dev/null 2>&1
SNAP=.flowr/runs/snap1/workflow.yaml.snapshot
[ -f "$SNAP" ] && pass "F11 snapshot file exists" || fail "F11 snapshot missing"
if diff -q snap_wf.yaml "$SNAP" > /dev/null 2>&1; then
  pass "F11 snapshot verbatim"
else
  fail "F11 snapshot not verbatim"
fi

# --- F11: flowr replay happy path ---
# delete the workflow file; replay must still work from snapshot.
rm -f snap_wf.yaml
$FLOWR replay snap1 > /tmp/rep1.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F11 replay exit 0 (workflow file removed)" || fail "F11 replay rc: $RC"

# --- F11: replay missing run_id -> exit 5 ---
$FLOWR replay no-such-run-id > /dev/null 2>&1
[ "$?" = "5" ] && pass "F11 replay missing run_id exit 5" || fail "F11 replay missing code"

# --- F11: replay with broken snapshot -> exit 4 ---
mkdir -p .flowr/runs/broken1
chmod 000 .flowr/runs/broken1 2>/dev/null
# We cannot rely on chmod for exit 4 since readability varies for root.
# Instead: create a run dir with no snapshot.
chmod 755 .flowr/runs/broken1 2>/dev/null
rm -f .flowr/runs/broken1/workflow.yaml.snapshot
$FLOWR replay broken1 > /dev/null 2>&1
[ "$?" = "4" ] && pass "F11 replay missing snapshot exit 4" || fail "F11 replay broken code"

# --- Final reward ---
echo "SUMMARY: PASS=$PASS FAIL=$FAIL"
if [ "$FAIL" -eq 0 ]; then
  echo "1" > /logs/verifier/reward.txt
else
  echo "0" > /logs/verifier/reward.txt
fi
exit 0
