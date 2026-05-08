#!/usr/bin/env bash
# Round 3 tests for flowr: retry policies (F12), conditional steps (F13),
# workflow hooks (F14), plus correction C1 for --only-step cell names, plus
# a regression subset of rounds 1 and 2.
# Accumulates PASS/FAIL and writes the final reward file.
# Intentionally does NOT use `set -e`.

mkdir -p /logs/verifier

FAIL=0
PASS=0
say()  { echo "[test] $*"; }
fail() { echo "FAIL: $*"; FAIL=$((FAIL+1)); }
pass() { echo "PASS: $*"; PASS=$((PASS+1)); }

WORK=$(mktemp -d /tmp/flowr_r3_XXXXXX)
cd "$WORK" || exit 99

FLOWR=$(command -v flowr || true)
if [ -z "$FLOWR" ] || [ ! -x "$FLOWR" ]; then
  fail "flowr binary missing from PATH"
  echo "0" > /logs/verifier/reward.txt
  exit 0
fi
RFC='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$'

##################################################################
# Regression subset from round 1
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

# R1-f: matrix expansion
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

# R1-j: retries scalar form succeeds after 3 attempts
cat > wf9.yaml <<'Y'
version: 1
steps:
  - name: flaky
    cmd: "f=/tmp/flaky_ctr_r3; c=$$(cat $$f 2>/dev/null || echo 0); c=$$((c+1)); echo $$c > $$f; test $$c -ge 3"
    retries: 3
Y
rm -f /tmp/flaky_ctr_r3
rm -rf .flowr
$FLOWR run wf9.yaml --run-id r9 > /tmp/r9.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "R1 retries scalar ok" || fail "R1 retries rc: $RC"
FATT=$(jq -r '.steps.flaky.attempts' .flowr/runs/r9/report.json)
[ "$FATT" = "3" ] && pass "R1 retries scalar attempts=3" || fail "R1 retries attempts: $FATT"

##################################################################
# Regression subset from round 2
##################################################################

# R2-a: cache hit on second run.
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
$FLOWR run cache_wf.yaml --run-id c1 > /dev/null 2>&1
rm -f marker.txt
$FLOWR run cache_wf.yaml --run-id c2 > /dev/null 2>&1
BSTAT=$(jq -r '.steps.build.status' .flowr/runs/c2/report.json)
[ "$BSTAT" = "cached" ] && pass "R2 second run cached" || fail "R2 cached: $BSTAT"
[ ! -f marker.txt ] && pass "R2 cached did not re-execute" || fail "R2 cached re-executed"

# R2-b: --no-cache
rm -f marker.txt
$FLOWR run cache_wf.yaml --run-id nc1 --no-cache > /dev/null 2>&1
NCSS=$(jq -r '.steps.build.status' .flowr/runs/nc1/report.json)
[ "$NCSS" = "ok" ] && pass "R2 --no-cache re-executes" || fail "R2 --no-cache status: $NCSS"

# R2-c: resource slot reservations serialize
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
$FLOWR run res_wf.yaml --max-parallel 4 --run-id res1 > /dev/null 2>&1
RC=$?
T1=$(date +%s%3N)
ELAPSED=$((T1-T0))
[ "$RC" = "0" ] && pass "R2 resources run ok" || fail "R2 resources rc: $RC"
if [ "$ELAPSED" -ge 1500 ]; then
  pass "R2 resources serialized (${ELAPSED}ms)"
else
  fail "R2 resources not serialized (${ELAPSED}ms)"
fi
PEAK=$(jq -r '.resource_stats.peak_cpu' .flowr/runs/res1/report.json)
[ "$PEAK" = "2" ] && pass "R2 peak_cpu=2" || fail "R2 peak_cpu: $PEAK"

# R2-d: pipelined cmd form
cat > pipe_wf.yaml <<'Y'
version: 1
steps:
  - name: count
    pipe:
      - "printf 'a\nb\nc\n'"
      - "wc -l"
Y
rm -rf .flowr
$FLOWR run pipe_wf.yaml --run-id p1 > /dev/null 2>&1
RC=$?
[ "$RC" = "0" ] && pass "R2 pipe run ok" || fail "R2 pipe rc: $RC"
POUT=$(cat .flowr/runs/p1/steps/count/stdout 2>/dev/null | tr -d ' ')
[ "$POUT" = "3" ] && pass "R2 pipe output=3" || fail "R2 pipe output: $POUT"

# R2-e: missing input => failed
cat > miss_in.yaml <<'Y'
version: 1
steps:
  - name: needs_missing
    cmd: "echo hi"
    inputs: ["nonexistent/file.txt"]
    outputs: ["out/x.txt"]
Y
$FLOWR run miss_in.yaml --run-id mi1 > /dev/null 2>&1
RC=$?
[ "$RC" = "1" ] && pass "R2 missing input overall exit 1" || fail "R2 missing input rc: $RC"
MISS=$(jq -r '.steps.needs_missing.status' .flowr/runs/mi1/report.json)
[ "$MISS" = "failed" ] && pass "R2 missing input -> failed" || fail "R2 missing input status: $MISS"

# R2-f: replay missing run_id -> exit 5
$FLOWR replay no-such-run-id > /dev/null 2>&1
[ "$?" = "5" ] && pass "R2 replay missing run_id exit 5" || fail "R2 replay missing code"

# R2-g: flowr cache prune
rm -rf .flowr/cache
mkdir -p out
echo "hello-1" > src/input.txt
rm -f marker.txt
$FLOWR run cache_wf.yaml --run-id p_prune > /dev/null 2>&1
KEY=$(jq -r '.steps.build.cache_key' .flowr/runs/p_prune/report.json)
rm -f out/build.txt
$FLOWR cache prune > /tmp/prune.out 2>&1
PRC=$?
[ "$PRC" = "0" ] && pass "R2 prune exit 0" || fail "R2 prune rc: $PRC"
grep -q "^$KEY$" /tmp/prune.out && pass "R2 prune printed key" || fail "R2 prune output"

##################################################################
# Round 3 — F12: Retry policies
##################################################################

# Helper: produces a cmd that fails until a counter hits N.
# Uses $$ to escape for the orchestrator interpolator ($$->$).
mkretry() {
  local ctrfile="$1"
  local need="$2"
  echo "f=$ctrfile; c=\$\$(cat \$\$f 2>/dev/null || echo 0); c=\$\$((c+1)); echo \$\$c > \$\$f; test \$\$c -ge $need"
}

# --- F12-a: structured retry.count success ---
cat > f12a.yaml <<Y
version: 1
steps:
  - name: flaky
    cmd: "$(mkretry /tmp/f12a_ctr 3)"
    retry:
      count: 3
      backoff: fixed
      initial_ms: 50
Y
rm -f /tmp/f12a_ctr
rm -rf .flowr
$FLOWR run f12a.yaml --run-id f12a > /tmp/f12a.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F12-a retry struct ok" || fail "F12-a rc: $RC (out: $(cat /tmp/f12a.out))"
ATT=$(jq -r '.steps.flaky.attempts' .flowr/runs/f12a/report.json)
[ "$ATT" = "3" ] && pass "F12-a attempts=3" || fail "F12-a attempts: $ATT"
RA=$(jq -rc '.steps.flaky.retry_attempts' .flowr/runs/f12a/report.json)
# Two delays slept, each ~50ms
CNT=$(echo "$RA" | jq 'length')
[ "$CNT" = "2" ] && pass "F12-a retry_attempts length=2" || fail "F12-a retry_attempts: $RA"

# --- F12-b: exponential backoff timing ---
# initial_ms=100, exponential, count=3: delays = 100, 200 -> total ~300ms lower bound.
cat > f12b.yaml <<Y
version: 1
steps:
  - name: flaky
    cmd: "$(mkretry /tmp/f12b_ctr 3)"
    retry:
      count: 3
      backoff: exponential
      initial_ms: 100
Y
rm -f /tmp/f12b_ctr
rm -rf .flowr
T0=$(date +%s%3N)
$FLOWR run f12b.yaml --run-id f12b > /dev/null 2>&1
RC=$?
T1=$(date +%s%3N)
ELAPSED=$((T1-T0))
[ "$RC" = "0" ] && pass "F12-b exponential ok" || fail "F12-b rc: $RC"
if [ "$ELAPSED" -ge 250 ] && [ "$ELAPSED" -lt 5000 ]; then
  pass "F12-b exponential elapsed in [250,5000) (${ELAPSED}ms)"
else
  fail "F12-b exponential elapsed outside [250,5000) (${ELAPSED}ms)"
fi
RA=$(jq -rc '.steps.flaky.retry_attempts' .flowr/runs/f12b/report.json)
D0=$(echo "$RA" | jq '.[0]')
D1=$(echo "$RA" | jq '.[1]')
# Expect ~100 and ~200
if [ "$D0" -ge 95 ] && [ "$D0" -le 180 ] && [ "$D1" -ge 190 ] && [ "$D1" -le 320 ]; then
  pass "F12-b exponential delays recorded correctly ($RA)"
else
  fail "F12-b exponential delays wrong: $RA"
fi

# --- F12-c: linear backoff ---
# initial_ms=80, linear, count=3: delays before attempt 2 = 80, before attempt 3 = 160.
cat > f12c.yaml <<Y
version: 1
steps:
  - name: flaky
    cmd: "$(mkretry /tmp/f12c_ctr 3)"
    retry:
      count: 3
      backoff: linear
      initial_ms: 80
Y
rm -f /tmp/f12c_ctr
rm -rf .flowr
$FLOWR run f12c.yaml --run-id f12c > /dev/null 2>&1
RA=$(jq -rc '.steps.flaky.retry_attempts' .flowr/runs/f12c/report.json)
D0=$(echo "$RA" | jq '.[0]')
D1=$(echo "$RA" | jq '.[1]')
if [ "$D0" -ge 75 ] && [ "$D0" -le 130 ] && [ "$D1" -ge 155 ] && [ "$D1" -le 220 ]; then
  pass "F12-c linear delays ($RA)"
else
  fail "F12-c linear delays wrong: $RA"
fi

# --- F12-d: retry_delay_ms in step_started events ---
EV=.flowr/runs/f12c/events.ndjson
[ -f "$EV" ] && pass "F12-d events exist" || fail "F12-d events missing"
# First step_started must NOT carry retry_delay_ms
ATT1LINE=$(grep '"event":"step_started"' "$EV" | head -n1)
echo "$ATT1LINE" | grep -q 'retry_delay_ms' && fail "F12-d attempt1 has retry_delay_ms" || pass "F12-d attempt1 no retry_delay_ms"
# Second step_started MUST carry it
ATT2LINE=$(grep '"event":"step_started"' "$EV" | sed -n '2p')
echo "$ATT2LINE" | grep -q '"retry_delay_ms":' && pass "F12-d attempt2 has retry_delay_ms" || fail "F12-d attempt2: $ATT2LINE"

# --- F12-e: mutual exclusion retry+retries ---
cat > f12e.yaml <<'Y'
version: 1
steps:
  - name: bad
    cmd: "true"
    retries: 1
    retry: {count: 1}
Y
$FLOWR run f12e.yaml --run-id f12e > /dev/null 2>&1
[ "$?" = "4" ] && pass "F12-e retry+retries exit 4" || fail "F12-e rc"

# --- F12-f: missing count inside retry ---
cat > f12f.yaml <<'Y'
version: 1
steps:
  - name: bad
    cmd: "true"
    retry: {backoff: fixed, initial_ms: 10}
Y
$FLOWR run f12f.yaml --run-id f12f > /dev/null 2>&1
[ "$?" = "4" ] && pass "F12-f missing count exit 4" || fail "F12-f rc"

# --- F12-g: unknown key inside retry ---
cat > f12g.yaml <<'Y'
version: 1
steps:
  - name: bad
    cmd: "true"
    retry: {count: 0, weird: 1}
Y
$FLOWR run f12g.yaml --run-id f12g > /dev/null 2>&1
[ "$?" = "4" ] && pass "F12-g unknown retry key exit 4" || fail "F12-g rc"

# --- F12-h: invalid backoff value ---
cat > f12h.yaml <<'Y'
version: 1
steps:
  - name: bad
    cmd: "true"
    retry: {count: 1, backoff: weird}
Y
$FLOWR run f12h.yaml --run-id f12h > /dev/null 2>&1
[ "$?" = "4" ] && pass "F12-h invalid backoff exit 4" || fail "F12-h rc"

# --- F12-i: negative count ---
cat > f12i.yaml <<'Y'
version: 1
steps:
  - name: bad
    cmd: "true"
    retry: {count: -1}
Y
$FLOWR run f12i.yaml --run-id f12i > /dev/null 2>&1
[ "$?" = "4" ] && pass "F12-i negative count exit 4" || fail "F12-i rc"

# --- F12-j: max_ms clamp ---
# exponential with initial_ms=100, count=4, max_ms=150 → each delay is clamped to 150.
cat > f12j.yaml <<Y
version: 1
steps:
  - name: flaky
    cmd: "$(mkretry /tmp/f12j_ctr 4)"
    retry:
      count: 4
      backoff: exponential
      initial_ms: 100
      max_ms: 150
Y
rm -f /tmp/f12j_ctr
rm -rf .flowr
$FLOWR run f12j.yaml --run-id f12j > /dev/null 2>&1
RA=$(jq -rc '.steps.flaky.retry_attempts' .flowr/runs/f12j/report.json)
# Three delays, each <= 150
D0=$(echo "$RA" | jq '.[0]')
D1=$(echo "$RA" | jq '.[1]')
D2=$(echo "$RA" | jq '.[2]')
if [ "$D0" -le 165 ] && [ "$D1" -le 165 ] && [ "$D2" -le 165 ]; then
  pass "F12-j max_ms clamp ($RA)"
else
  fail "F12-j max_ms clamp wrong: $RA"
fi

# --- F12-k: retry.count=0 yields single attempt ---
cat > f12k.yaml <<'Y'
version: 1
steps:
  - name: s
    cmd: "echo hi"
    retry: {count: 0}
Y
rm -rf .flowr
$FLOWR run f12k.yaml --run-id f12k > /dev/null 2>&1
ATT=$(jq -r '.steps.s.attempts' .flowr/runs/f12k/report.json)
[ "$ATT" = "1" ] && pass "F12-k count=0 attempts=1" || fail "F12-k attempts: $ATT"
RA=$(jq -rc '.steps.s.retry_attempts' .flowr/runs/f12k/report.json)
[ "$RA" = "[]" ] && pass "F12-k retry_attempts empty" || fail "F12-k retry_attempts: $RA"

# --- F12-l: no retry field at all, retry_attempts still [] ---
cat > f12l.yaml <<'Y'
version: 1
steps:
  - name: s
    cmd: "echo ok"
Y
rm -rf .flowr
$FLOWR run f12l.yaml --run-id f12l > /dev/null 2>&1
RA=$(jq -rc '.steps.s.retry_attempts' .flowr/runs/f12l/report.json)
[ "$RA" = "[]" ] && pass "F12-l retry_attempts empty when no retry" || fail "F12-l retry_attempts: $RA"

# --- F12-m: scalar retries: still uses fixed 100ms (back-compat) ---
# 3 attempts with scalar retries: delays between = 100, 100 -> ~200ms sleeping total.
cat > f12m.yaml <<Y
version: 1
steps:
  - name: flaky
    cmd: "$(mkretry /tmp/f12m_ctr 3)"
    retries: 3
Y
rm -f /tmp/f12m_ctr
rm -rf .flowr
$FLOWR run f12m.yaml --run-id f12m > /dev/null 2>&1
RA=$(jq -rc '.steps.flaky.retry_attempts' .flowr/runs/f12m/report.json)
D0=$(echo "$RA" | jq '.[0]')
D1=$(echo "$RA" | jq '.[1]')
if [ "$D0" -ge 95 ] && [ "$D0" -le 165 ] && [ "$D1" -ge 95 ] && [ "$D1" -le 165 ]; then
  pass "F12-m scalar retries delays ~100ms ($RA)"
else
  fail "F12-m scalar retries delays wrong: $RA"
fi

##################################################################
# Round 3 — F13: Conditional steps
##################################################################

# --- F13-a: when evaluates to true, step runs ---
cat > f13a.yaml <<'Y'
version: 1
env:
  ENV: prod
steps:
  - name: deploy
    cmd: "echo hi > deploy.out"
    when: "${ENV} == 'prod'"
Y
rm -rf .flowr deploy.out
$FLOWR run f13a.yaml --run-id f13a > /dev/null 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F13-a true when: run ok" || fail "F13-a rc: $RC"
ST=$(jq -r '.steps.deploy.status' .flowr/runs/f13a/report.json)
[ "$ST" = "ok" ] && pass "F13-a status=ok" || fail "F13-a status: $ST"
[ -f deploy.out ] && pass "F13-a cmd ran" || fail "F13-a cmd didn't run"

# --- F13-b: when evaluates to false, conditionally_skipped ---
cat > f13b.yaml <<'Y'
version: 1
env:
  ENV: dev
steps:
  - name: deploy
    cmd: "echo hi > deploy2.out"
    when: "${ENV} == 'prod'"
Y
rm -rf .flowr deploy2.out
$FLOWR run f13b.yaml --run-id f13b > /dev/null 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F13-b false when: run ok" || fail "F13-b rc: $RC"
ST=$(jq -r '.steps.deploy.status' .flowr/runs/f13b/report.json)
[ "$ST" = "conditionally_skipped" ] && pass "F13-b status=conditionally_skipped" || fail "F13-b status: $ST"
[ ! -f deploy2.out ] && pass "F13-b cmd did not run" || fail "F13-b cmd ran!"
ATT=$(jq -r '.steps.deploy.attempts' .flowr/runs/f13b/report.json)
EC=$(jq -r '.steps.deploy.exit_code' .flowr/runs/f13b/report.json)
DUR=$(jq -r '.steps.deploy.duration_ms' .flowr/runs/f13b/report.json)
ST0=$(jq -r '.steps.deploy.started_at' .flowr/runs/f13b/report.json)
[ "$ATT" = "0" ] && [ "$EC" = "null" ] && [ "$DUR" = "0" ] && [ "$ST0" = "null" ] && pass "F13-b null/zero shape" || fail "F13-b shape att=$ATT ec=$EC dur=$DUR st=$ST0"

# --- F13-c: dependent of conditionally_skipped still runs ---
cat > f13c.yaml <<'Y'
version: 1
env:
  ENV: dev
steps:
  - name: prep
    cmd: "echo p > prep_out.txt"
    when: "${ENV} == 'prod'"
  - name: after
    cmd: "echo A > after_out.txt"
    needs: [prep]
Y
rm -rf .flowr prep_out.txt after_out.txt
$FLOWR run f13c.yaml --run-id f13c > /dev/null 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F13-c dependent-of-cond-skip run ok" || fail "F13-c rc: $RC"
ASTAT=$(jq -r '.steps.after.status' .flowr/runs/f13c/report.json)
[ "$ASTAT" = "ok" ] && pass "F13-c after ran" || fail "F13-c after: $ASTAT"
PREPST=$(jq -r '.steps.prep.status' .flowr/runs/f13c/report.json)
[ "$PREPST" = "conditionally_skipped" ] && pass "F13-c prep cond_skipped" || fail "F13-c prep: $PREPST"
[ ! -f prep_out.txt ] && pass "F13-c prep cmd did not run" || fail "F13-c prep cmd ran"
[ -f after_out.txt ] && pass "F13-c after cmd ran" || fail "F13-c after cmd didn't run"

# --- F13-d: conditionally_skipped step not in order_attempted ---
ORD=$(jq -rc '.order_attempted' .flowr/runs/f13c/report.json)
echo "$ORD" | grep -q 'prep' && fail "F13-d prep in order_attempted: $ORD" || pass "F13-d prep NOT in order_attempted"

# --- F13-e: step_conditionally_skipped event emitted ---
EV=.flowr/runs/f13c/events.ndjson
grep -q '"event":"step_conditionally_skipped"' "$EV" && pass "F13-e event present" || fail "F13-e event missing"
# Should include when field
grep '"event":"step_conditionally_skipped"' "$EV" | head -n1 | grep -q '"when":' && pass "F13-e event has when" || fail "F13-e event no when field"

# --- F13-f: bare true literal ---
cat > f13f.yaml <<'Y'
version: 1
steps:
  - name: s
    cmd: "echo r > f13f_out.txt"
    when: "true"
Y
rm -rf .flowr f13f_out.txt
$FLOWR run f13f.yaml --run-id f13f > /dev/null 2>&1
[ -f f13f_out.txt ] && pass "F13-f bare true ran" || fail "F13-f bare true did not run"
ST=$(jq -r '.steps.s.status' .flowr/runs/f13f/report.json)
[ "$ST" = "ok" ] && pass "F13-f status=ok" || fail "F13-f status: $ST"

# --- F13-g: bare false literal ---
cat > f13g.yaml <<'Y'
version: 1
steps:
  - name: s
    cmd: "echo r > f13g_out.txt"
    when: "false"
Y
rm -rf .flowr f13g_out.txt
$FLOWR run f13g.yaml --run-id f13g > /dev/null 2>&1
[ ! -f f13g_out.txt ] && pass "F13-g bare false skipped" || fail "F13-g bare false ran!"
ST=$(jq -r '.steps.s.status' .flowr/runs/f13g/report.json)
[ "$ST" = "conditionally_skipped" ] && pass "F13-g bare false status" || fail "F13-g status: $ST"

# --- F13-h: numeric < comparison ---
cat > f13h.yaml <<'Y'
version: 1
env:
  N: "5"
steps:
  - name: s
    cmd: "echo r > f13h_out.txt"
    when: "${N} < 10"
Y
rm -rf .flowr f13h_out.txt
$FLOWR run f13h.yaml --run-id f13h > /dev/null 2>&1
ST=$(jq -r '.steps.s.status' .flowr/runs/f13h/report.json)
[ "$ST" = "ok" ] && pass "F13-h numeric < true status=ok" || fail "F13-h status: $ST"

# --- F13-i: numeric >= comparison false ---
cat > f13i.yaml <<'Y'
version: 1
env:
  N: "5"
steps:
  - name: s
    cmd: "echo r > f13i_out.txt"
    when: "${N} >= 10"
Y
rm -rf .flowr f13i_out.txt
$FLOWR run f13i.yaml --run-id f13i > /dev/null 2>&1
ST=$(jq -r '.steps.s.status' .flowr/runs/f13i/report.json)
[ "$ST" = "conditionally_skipped" ] && pass "F13-i numeric >= false" || fail "F13-i status: $ST"

# --- F13-j: invalid expression shape ---
cat > f13j.yaml <<'Y'
version: 1
steps:
  - name: s
    cmd: "true"
    when: "garbage && more"
Y
$FLOWR run f13j.yaml --run-id f13j > /dev/null 2>&1
[ "$?" = "4" ] && pass "F13-j invalid expr exit 4" || fail "F13-j invalid expr rc"

# --- F13-k: undefined variable in when -> exit 4 ---
cat > f13k.yaml <<'Y'
version: 1
steps:
  - name: s
    cmd: "true"
    when: "${NOPE_XYZ} == 'x'"
Y
$FLOWR run f13k.yaml --run-id f13k > /dev/null 2>&1
[ "$?" = "4" ] && pass "F13-k undefined var in when exit 4" || fail "F13-k rc"

# --- F13-l: when with FLOWR_MATRIX_ax builtin (selects only linux cell) ---
cat > f13l.yaml <<'Y'
version: 1
steps:
  - name: build
    cmd: "echo ran > build_${FLOWR_MATRIX_os}.out"
    matrix:
      os: [linux, darwin]
    when: "${FLOWR_MATRIX_os} == 'linux'"
Y
rm -rf .flowr build_linux.out build_darwin.out
$FLOWR run f13l.yaml --run-id f13l > /dev/null 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F13-l matrix when ok" || fail "F13-l rc"
LX=$(jq -r '.steps."build[os=linux]".status' .flowr/runs/f13l/report.json)
DX=$(jq -r '.steps."build[os=darwin]".status' .flowr/runs/f13l/report.json)
[ "$LX" = "ok" ] && pass "F13-l linux cell ran" || fail "F13-l linux: $LX"
[ "$DX" = "conditionally_skipped" ] && pass "F13-l darwin cell skipped" || fail "F13-l darwin: $DX"
[ -f build_linux.out ] && pass "F13-l linux side-effect" || fail "F13-l linux out missing"
[ ! -f build_darwin.out ] && pass "F13-l darwin no side-effect" || fail "F13-l darwin out exists"

# --- F13-m: retry_attempts=[] for conditionally_skipped ---
RA=$(jq -rc '.steps."build[os=darwin]".retry_attempts' .flowr/runs/f13l/report.json)
[ "$RA" = "[]" ] && pass "F13-m retry_attempts empty" || fail "F13-m retry_attempts: $RA"

# --- F13-n: global status=ok when all executed+conditionally_skipped ---
GS=$(jq -r '.status' .flowr/runs/f13l/report.json)
[ "$GS" = "ok" ] && pass "F13-n global ok with cond_skip" || fail "F13-n global: $GS"

# --- F13-o: conditionally_skipped not in cache_misses ---
cat > f13o.yaml <<'Y'
version: 1
steps:
  - name: s
    cmd: "mkdir -p out; echo hi > out/f13o.txt"
    inputs: ["f13o.yaml"]
    outputs: ["out/f13o.txt"]
    when: "false"
Y
rm -rf .flowr
mkdir -p out
$FLOWR run f13o.yaml --run-id f13o > /dev/null 2>&1
ST=$(jq -r '.steps.s.status' .flowr/runs/f13o/report.json)
[ "$ST" = "conditionally_skipped" ] && pass "F13-o cond skip even with inputs/outputs" || fail "F13-o: $ST"
MISSES=$(jq -rc '.cache_misses' .flowr/runs/f13o/report.json)
[ "$MISSES" = "[]" ] && pass "F13-o cache_misses empty" || fail "F13-o misses: $MISSES"
HITS=$(jq -rc '.cache_hits' .flowr/runs/f13o/report.json)
[ "$HITS" = "[]" ] && pass "F13-o cache_hits empty" || fail "F13-o hits: $HITS"
[ ! -f .flowr/runs/f13o/steps/s/cache_key ] && pass "F13-o no cache_key file" || fail "F13-o cache_key file exists"

##################################################################
# Round 3 — F14: Workflow hooks
##################################################################

# --- F14-a: on_start runs before steps ---
cat > f14a.yaml <<'Y'
version: 1
hooks:
  on_start: "echo STARTED > hook_start.log"
steps:
  - name: s
    cmd: "echo step > step_out.log"
Y
rm -rf .flowr hook_start.log step_out.log
$FLOWR run f14a.yaml --run-id f14a > /dev/null 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F14-a run ok" || fail "F14-a rc: $RC"
[ -f hook_start.log ] && pass "F14-a on_start ran" || fail "F14-a on_start didn't run"
HS=$(jq -r '.hooks.on_start.executed' .flowr/runs/f14a/report.json)
[ "$HS" = "true" ] && pass "F14-a hooks.on_start.executed=true" || fail "F14-a executed: $HS"
HSEC=$(jq -r '.hooks.on_start.exit_code' .flowr/runs/f14a/report.json)
[ "$HSEC" = "0" ] && pass "F14-a on_start exit_code=0" || fail "F14-a exit_code: $HSEC"

# --- F14-b: on_success runs on success ---
OSX=$(jq -r '.hooks.on_success.executed' .flowr/runs/f14a/report.json)
[ "$OSX" = "false" ] && pass "F14-b on_success not declared -> false" || fail "F14-b on_success: $OSX"

# --- F14-c: hooks block has all three keys ---
HK=$(jq -rc '.hooks | keys' .flowr/runs/f14a/report.json)
[ "$HK" = '["on_failure","on_start","on_success"]' ] && pass "F14-c hooks has all three keys" || fail "F14-c keys: $HK"

# --- F14-d: on_success fires on ok ---
cat > f14d.yaml <<'Y'
version: 1
hooks:
  on_start: "echo s > d_start.log"
  on_success: "echo OK > d_ok.log"
  on_failure: "echo F > d_fail.log"
steps:
  - name: s
    cmd: "true"
Y
rm -rf .flowr d_start.log d_ok.log d_fail.log
$FLOWR run f14d.yaml --run-id f14d > /dev/null 2>&1
[ -f d_ok.log ] && pass "F14-d on_success ran on ok" || fail "F14-d on_success didn't run"
[ ! -f d_fail.log ] && pass "F14-d on_failure did not run on ok" || fail "F14-d on_failure ran!"
OSE=$(jq -r '.hooks.on_success.executed' .flowr/runs/f14d/report.json)
OFE=$(jq -r '.hooks.on_failure.executed' .flowr/runs/f14d/report.json)
[ "$OSE" = "true" ] && pass "F14-d on_success.executed=true" || fail "F14-d oss: $OSE"
[ "$OFE" = "false" ] && pass "F14-d on_failure.executed=false" || fail "F14-d off: $OFE"

# --- F14-e: on_failure fires on failed run ---
cat > f14e.yaml <<'Y'
version: 1
hooks:
  on_start: "echo s > e_start.log"
  on_success: "echo OK > e_ok.log"
  on_failure: "echo F > e_fail.log"
steps:
  - name: bad
    cmd: "exit 7"
Y
rm -rf .flowr e_start.log e_ok.log e_fail.log
$FLOWR run f14e.yaml --run-id f14e > /dev/null 2>&1
RC=$?
[ "$RC" = "1" ] && pass "F14-e failed run rc=1" || fail "F14-e rc: $RC"
[ -f e_fail.log ] && pass "F14-e on_failure ran on failed" || fail "F14-e on_failure didn't run"
[ ! -f e_ok.log ] && pass "F14-e on_success did not run on failed" || fail "F14-e on_success ran!"
OFE=$(jq -r '.hooks.on_failure.executed' .flowr/runs/f14e/report.json)
[ "$OFE" = "true" ] && pass "F14-e on_failure.executed=true" || fail "F14-e off: $OFE"

# --- F14-f: on_start non-zero aborts run ---
cat > f14f.yaml <<'Y'
version: 1
hooks:
  on_start: "exit 9"
steps:
  - name: s
    cmd: "echo should-not-run > f14f_run.log"
Y
rm -rf .flowr f14f_run.log
$FLOWR run f14f.yaml --run-id f14f > /dev/null 2>&1
RC=$?
[ "$RC" = "1" ] && pass "F14-f on_start fail rc=1" || fail "F14-f rc: $RC"
[ ! -f f14f_run.log ] && pass "F14-f step did not run" || fail "F14-f step ran!"
GS=$(jq -r '.status' .flowr/runs/f14f/report.json)
[ "$GS" = "failed" ] && pass "F14-f global failed" || fail "F14-f global: $GS"
SST=$(jq -r '.steps.s.status' .flowr/runs/f14f/report.json)
[ "$SST" = "cancelled" ] && pass "F14-f step cancelled" || fail "F14-f step: $SST"
OSE=$(jq -r '.hooks.on_start.executed' .flowr/runs/f14f/report.json)
OSEC=$(jq -r '.hooks.on_start.exit_code' .flowr/runs/f14f/report.json)
[ "$OSE" = "true" ] && [ "$OSEC" = "9" ] && pass "F14-f on_start recorded exit=9" || fail "F14-f on_start: exec=$OSE ec=$OSEC"

# --- F14-g: invalid hook key ---
cat > f14g.yaml <<'Y'
version: 1
hooks:
  on_start: "true"
  weird_hook: "true"
steps:
  - name: s
    cmd: "true"
Y
$FLOWR run f14g.yaml --run-id f14g > /dev/null 2>&1
[ "$?" = "4" ] && pass "F14-g unknown hook key exit 4" || fail "F14-g rc"

# --- F14-h: undefined variable in hook exit 4 ---
cat > f14h.yaml <<'Y'
version: 1
hooks:
  on_start: "echo ${NOPE_ZZZ}"
steps:
  - name: s
    cmd: "true"
Y
$FLOWR run f14h.yaml --run-id f14h > /dev/null 2>&1
[ "$?" = "4" ] && pass "F14-h undefined var in hook exit 4" || fail "F14-h rc"

# --- F14-i: hook_started/finished events present ---
cat > f14i.yaml <<'Y'
version: 1
hooks:
  on_start: "true"
  on_success: "true"
steps:
  - name: s
    cmd: "true"
Y
rm -rf .flowr
$FLOWR run f14i.yaml --run-id f14i > /dev/null 2>&1
EV=.flowr/runs/f14i/events.ndjson
grep -q '"event":"hook_started".*"hook":"on_start"' "$EV" && pass "F14-i hook_started on_start" || fail "F14-i no hook_started on_start"
grep -q '"event":"hook_finished".*"hook":"on_start"' "$EV" && pass "F14-i hook_finished on_start" || fail "F14-i no hook_finished on_start"
grep -q '"event":"hook_started".*"hook":"on_success"' "$EV" && pass "F14-i hook_started on_success" || fail "F14-i no hook_started on_success"

# --- F14-j: hook stdout/stderr files exist ---
cat > f14j.yaml <<'Y'
version: 1
hooks:
  on_start: "echo STDOUT_MARKER; echo STDERR_MARKER >&2"
steps:
  - name: s
    cmd: "true"
Y
rm -rf .flowr
$FLOWR run f14j.yaml --run-id f14j > /dev/null 2>&1
HS=.flowr/runs/f14j/hooks/on_start.stdout
HE=.flowr/runs/f14j/hooks/on_start.stderr
[ -f "$HS" ] && grep -q STDOUT_MARKER "$HS" && pass "F14-j hook stdout captured" || fail "F14-j stdout missing"
[ -f "$HE" ] && grep -q STDERR_MARKER "$HE" && pass "F14-j hook stderr captured" || fail "F14-j stderr missing"
# undeclared hooks produce no files
[ ! -f .flowr/runs/f14j/hooks/on_success.stdout ] && pass "F14-j undeclared on_success no file" || fail "F14-j on_success.stdout exists"

# --- F14-k: FLOWR_RUN_ID builtin inside hook ---
cat > f14k.yaml <<'Y'
version: 1
hooks:
  on_start: "echo RID=${FLOWR_RUN_ID} > f14k_rid.log"
steps:
  - name: s
    cmd: "true"
Y
rm -rf .flowr f14k_rid.log
$FLOWR run f14k.yaml --run-id custom-hook-run > /dev/null 2>&1
[ "$(cat f14k_rid.log 2>/dev/null)" = "RID=custom-hook-run" ] && pass "F14-k FLOWR_RUN_ID in hook" || fail "F14-k got: $(cat f14k_rid.log 2>/dev/null)"

##################################################################
# Round 3 — C1: --only-step expanded-cell-name clarification
##################################################################

# --- C1-a: --only-step for a specific matrix cell ---
cat > c1a.yaml <<'Y'
version: 1
steps:
  - name: build
    cmd: "echo built-${FLOWR_MATRIX_os} > build_${FLOWR_MATRIX_os}.out"
    matrix:
      os: [linux, darwin]
Y
rm -rf .flowr build_linux.out build_darwin.out
$FLOWR run c1a.yaml --run-id c1a --only-step "build[os=linux]" > /tmp/c1a.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "C1-a cell --only-step run ok" || fail "C1-a rc: $RC (out: $(cat /tmp/c1a.out))"
LS=$(jq -r '.steps."build[os=linux]".status' .flowr/runs/c1a/report.json)
DS=$(jq -r '.steps."build[os=darwin]".status' .flowr/runs/c1a/report.json)
[ "$LS" = "ok" ] && pass "C1-a linux cell ran" || fail "C1-a linux: $LS"
[ "$DS" = "skipped" ] && pass "C1-a darwin cell skipped" || fail "C1-a darwin: $DS"
[ -f build_linux.out ] && pass "C1-a linux side-effect" || fail "C1-a no linux out"
[ ! -f build_darwin.out ] && pass "C1-a darwin no side-effect" || fail "C1-a darwin out exists"

# --- C1-b: --skip-step with specific cell ---
rm -rf .flowr build_linux.out build_darwin.out
$FLOWR run c1a.yaml --run-id c1b --skip-step "build[os=darwin]" > /dev/null 2>&1
LS=$(jq -r '.steps."build[os=linux]".status' .flowr/runs/c1b/report.json)
DS=$(jq -r '.steps."build[os=darwin]".status' .flowr/runs/c1b/report.json)
[ "$LS" = "ok" ] && [ "$DS" = "skipped" ] && pass "C1-b --skip-step cell name" || fail "C1-b ls=$LS ds=$DS"

# --- C1-c: unknown cell name -> exit 3 ---
$FLOWR run c1a.yaml --run-id c1c --only-step "build[os=plan9]" > /dev/null 2>&1
[ "$?" = "3" ] && pass "C1-c unknown cell exit 3" || fail "C1-c rc"

# --- C1-d: base name still works (shorthand) ---
rm -rf .flowr build_linux.out build_darwin.out
$FLOWR run c1a.yaml --run-id c1d --only-step build > /dev/null 2>&1
LS=$(jq -r '.steps."build[os=linux]".status' .flowr/runs/c1d/report.json)
DS=$(jq -r '.steps."build[os=darwin]".status' .flowr/runs/c1d/report.json)
[ "$LS" = "ok" ] && [ "$DS" = "ok" ] && pass "C1-d base name shorthand" || fail "C1-d ls=$LS ds=$DS"

##################################################################
# Cross-feature tests
##################################################################

# --- X-a: F12 + F13: retried step with when=true still respects retry ---
cat > xa.yaml <<Y
version: 1
env:
  RUN_IT: "yes"
steps:
  - name: flaky
    cmd: "$(mkretry /tmp/xa_ctr 3)"
    when: "\${RUN_IT} == 'yes'"
    retry:
      count: 3
      backoff: fixed
      initial_ms: 30
Y
rm -f /tmp/xa_ctr
rm -rf .flowr
$FLOWR run xa.yaml --run-id xa > /tmp/xa.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "X-a retry+when ok" || fail "X-a rc: $RC (out: $(cat /tmp/xa.out))"
ATT=$(jq -r '.steps.flaky.attempts' .flowr/runs/xa/report.json)
[ "$ATT" = "3" ] && pass "X-a attempts=3" || fail "X-a attempts: $ATT"

# --- X-b: F14 hook after halt via step failure ---
cat > xb.yaml <<'Y'
version: 1
hooks:
  on_failure: "echo X > xb_failure.log"
steps:
  - name: bad
    cmd: "exit 1"
  - name: after
    cmd: "echo never"
    needs: [bad]
Y
rm -rf .flowr xb_failure.log
$FLOWR run xb.yaml --run-id xb > /dev/null 2>&1
[ -f xb_failure.log ] && pass "X-b on_failure fired after halt" || fail "X-b on_failure not fired"

# --- X-c: retry_attempts on failed-after-all-retries step ---
cat > xc.yaml <<'Y'
version: 1
steps:
  - name: always_fail
    cmd: "exit 1"
    retry: {count: 2, backoff: fixed, initial_ms: 20}
    on_failure: continue
Y
rm -rf .flowr
$FLOWR run xc.yaml --run-id xc > /dev/null 2>&1
ATT=$(jq -r '.steps.always_fail.attempts' .flowr/runs/xc/report.json)
[ "$ATT" = "3" ] && pass "X-c failed after 3 attempts" || fail "X-c attempts: $ATT"
RA=$(jq -rc '.steps.always_fail.retry_attempts' .flowr/runs/xc/report.json)
L=$(echo "$RA" | jq 'length')
[ "$L" = "2" ] && pass "X-c failed retry_attempts length=2" || fail "X-c ra length: $L ($RA)"

##################################################################
# F15: foreach dynamic fan-out
##################################################################

# F15-a: literal items creates cells idx=0..n-1
cat > f15a.yaml <<'Y'
version: 1
steps:
  - name: fan
    foreach:
      items: [alpha, beta, gamma]
    cmd: "echo item=$FLOWR_FOREACH_ITEM idx=$FLOWR_FOREACH_IDX"
Y
rm -rf .flowr
$FLOWR run f15a.yaml --run-id f15a >/tmp/f15a.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F15-a literal items run ok" || fail "F15-a rc: $RC out: $(cat /tmp/f15a.out)"
S0=$(jq -r '.steps."fan[idx=0]".status' .flowr/runs/f15a/report.json)
S1=$(jq -r '.steps."fan[idx=1]".status' .flowr/runs/f15a/report.json)
S2=$(jq -r '.steps."fan[idx=2]".status' .flowr/runs/f15a/report.json)
[ "$S0" = "ok" ] && [ "$S1" = "ok" ] && [ "$S2" = "ok" ] && pass "F15-a all 3 cells ok" || fail "F15-a cells: $S0/$S1/$S2"
[ -f .flowr/runs/f15a/steps/fan\[idx=0\]/stdout ] && pass "F15-a cell 0 stdout exists" || fail "F15-a cell 0 stdout missing"
grep -q "item=alpha idx=0" .flowr/runs/f15a/steps/fan\[idx=0\]/stdout && pass "F15-a alpha idx=0" || fail "F15-a alpha idx=0"
grep -q "item=beta idx=1" .flowr/runs/f15a/steps/fan\[idx=1\]/stdout && pass "F15-a beta idx=1" || fail "F15-a beta idx=1"
grep -q "item=gamma idx=2" .flowr/runs/f15a/steps/fan\[idx=2\]/stdout && pass "F15-a gamma idx=2" || fail "F15-a gamma idx=2"

# F15-b: step_foreach_expanded event emitted
EV=$(grep -c '"event":"step_foreach_expanded"' .flowr/runs/f15a/events.ndjson)
[ "$EV" = "1" ] && pass "F15-b foreach_expanded event count=1" || fail "F15-b event count: $EV"
CELLS=$(jq -cr 'select(.event=="step_foreach_expanded") | .cells' .flowr/runs/f15a/events.ndjson)
[ "$CELLS" = '["fan[idx=0]","fan[idx=1]","fan[idx=2]"]' ] && pass "F15-b cells list correct" || fail "F15-b cells: $CELLS"

# F15-c: env-var items (CSV)
cat > f15c.yaml <<'Y'
version: 1
env:
  SHARDS: "u,v,w,x"
steps:
  - name: fan
    foreach:
      items: ${SHARDS}
    cmd: "echo $FLOWR_FOREACH_ITEM"
Y
rm -rf .flowr
$FLOWR run f15c.yaml --run-id f15c >/tmp/f15c.out 2>&1
[ "$?" = "0" ] && pass "F15-c env csv run ok" || fail "F15-c rc"
N=$(jq -r '[.steps | keys[] | select(startswith("fan[idx="))] | length' .flowr/runs/f15c/report.json)
[ "$N" = "4" ] && pass "F15-c 4 cells" || fail "F15-c cell count: $N"
grep -q "^u$" .flowr/runs/f15c/steps/fan\[idx=0\]/stdout && pass "F15-c u idx=0" || fail "F15-c u"

# F15-d: inspect shows base name only for foreach step
cat > f15d.yaml <<'Y'
version: 1
steps:
  - name: dofan
    foreach:
      items: [one, two]
    cmd: "echo hi"
Y
$FLOWR inspect f15d.yaml > /tmp/f15d.insp 2>&1
STEPS=$(jq -cr '.steps' /tmp/f15d.insp)
[ "$STEPS" = '["dofan"]' ] && pass "F15-d inspect base-only" || fail "F15-d inspect steps: $STEPS"

# F15-e: empty foreach: base + dependents skipped
cat > f15e.yaml <<'Y'
version: 1
env:
  LIST: ""
steps:
  - name: fan
    foreach:
      items: ${LIST}
    cmd: "echo $FLOWR_FOREACH_ITEM"
  - name: after
    needs: [fan]
    cmd: "echo done"
Y
rm -rf .flowr
$FLOWR run f15e.yaml --run-id f15e >/tmp/f15e.out 2>&1
FS=$(jq -r '.steps.fan.status' .flowr/runs/f15e/report.json)
AS=$(jq -r '.steps.after.status' .flowr/runs/f15e/report.json)
[ "$FS" = "skipped" ] && pass "F15-e empty foreach skipped" || fail "F15-e fan status: $FS"
[ "$AS" = "skipped" ] && pass "F15-e after skipped too" || fail "F15-e after: $AS"
EREASON=$(grep '"event":"step_skipped"' .flowr/runs/f15e/events.ndjson | grep '"step":"fan"' | head -1)
echo "$EREASON" | grep -q 'empty_foreach' && pass "F15-e reason=empty_foreach" || fail "F15-e event: $EREASON"

# F15-f: foreach + matrix mutually exclusive → exit 4
cat > f15f.yaml <<'Y'
version: 1
steps:
  - name: bad
    matrix: { a: [x,y] }
    foreach:
      items: [1,2]
    cmd: "true"
Y
$FLOWR run f15f.yaml --run-id f15f >/tmp/f15f.out 2>&1
RC=$?
[ "$RC" = "4" ] && pass "F15-f matrix+foreach exit 4" || fail "F15-f rc: $RC"

# F15-g: FLOWR_FOREACH_IDX and FLOWR_FOREACH_ITEM available
cat > f15g.yaml <<'Y'
version: 1
steps:
  - name: fan
    foreach:
      items: [first, second]
    cmd: "echo IDX=$FLOWR_FOREACH_IDX ITEM=$FLOWR_FOREACH_ITEM"
Y
rm -rf .flowr
$FLOWR run f15g.yaml --run-id f15g >/dev/null 2>&1
grep -q "IDX=0 ITEM=first" .flowr/runs/f15g/steps/fan\[idx=0\]/stdout && pass "F15-g builtins idx=0" || fail "F15-g idx=0"
grep -q "IDX=1 ITEM=second" .flowr/runs/f15g/steps/fan\[idx=1\]/stdout && pass "F15-g builtins idx=1" || fail "F15-g idx=1"

# F15-h: step_outputs-driven foreach
cat > f15h.yaml <<'Y'
version: 1
steps:
  - name: produce
    cmd: |
      mkdir -p .flowr/runs/$FLOWR_RUN_ID/steps/produce
      printf '%s' '{"shards":["a","b","c"]}' > .flowr/runs/$FLOWR_RUN_ID/steps/produce/output.json
  - name: fan
    needs: [produce]
    foreach:
      items: step.produce.output.shards
    cmd: "echo $FLOWR_FOREACH_ITEM"
Y
rm -rf .flowr
$FLOWR run f15h.yaml --run-id f15h >/tmp/f15h.out 2>&1
N=$(jq -r '[.steps | keys[] | select(startswith("fan[idx="))] | length' .flowr/runs/f15h/report.json)
[ "$N" = "3" ] && pass "F15-h stepref foreach 3 cells" || fail "F15-h cells: $N"
grep -q "^a$" .flowr/runs/f15h/steps/fan\[idx=0\]/stdout && pass "F15-h a idx=0" || fail "F15-h a idx=0"

# F15-i: foreach referencing foreach → validation error
cat > f15i.yaml <<'Y'
version: 1
steps:
  - name: first
    foreach:
      items: [a,b]
    cmd: "echo $FLOWR_FOREACH_ITEM"
  - name: second
    needs: [first]
    foreach:
      items: step.first.output.things
    cmd: "echo $FLOWR_FOREACH_ITEM"
Y
$FLOWR run f15i.yaml --run-id f15i >/tmp/f15i.out 2>&1
[ "$?" = "4" ] && pass "F15-i foreach-of-foreach exit 4" || fail "F15-i rc: $?"

# F15-j: foreach step in needs → rewired to cells
cat > f15j.yaml <<'Y'
version: 1
steps:
  - name: fan
    foreach:
      items: [a,b]
    cmd: "echo $FLOWR_FOREACH_ITEM"
  - name: collect
    needs: [fan]
    cmd: "echo done"
Y
rm -rf .flowr
timeout 30s $FLOWR run f15j.yaml --run-id f15j >/tmp/f15j.out 2>&1
CS=$(jq -r '.steps.collect.status' .flowr/runs/f15j/report.json)
[ "$CS" = "ok" ] && pass "F15-j collect after foreach ok" || fail "F15-j collect: $CS"

# F15-k: undefined env in foreach items fails base
cat > f15k.yaml <<'Y'
version: 1
steps:
  - name: fan
    foreach:
      items: ${MISSING_VAR}
    cmd: "echo $FLOWR_FOREACH_ITEM"
Y
rm -rf .flowr
$FLOWR run f15k.yaml --run-id f15k >/tmp/f15k.out 2>&1
# May fail either at validation (exit 4) or runtime; accept either non-zero.
RC=$?
[ "$RC" != "0" ] && pass "F15-k undefined env fails" || fail "F15-k rc: $RC"

##################################################################
# F16: structured step outputs
##################################################################

# F16-a: output.json loaded, step_output_loaded event emitted
cat > f16a.yaml <<'Y'
version: 1
steps:
  - name: p
    cmd: |
      mkdir -p .flowr/runs/$FLOWR_RUN_ID/steps/p
      printf '%s' '{"greeting":"hello","count":42}' > .flowr/runs/$FLOWR_RUN_ID/steps/p/output.json
Y
rm -rf .flowr
$FLOWR run f16a.yaml --run-id f16a >/dev/null 2>&1
jq -e '.step_outputs.p.greeting == "hello"' .flowr/runs/f16a/report.json >/dev/null && pass "F16-a greeting" || fail "F16-a greeting"
jq -e '.step_outputs.p.count == 42' .flowr/runs/f16a/report.json >/dev/null && pass "F16-a count=42" || fail "F16-a count"
grep -q '"event":"step_output_loaded"' .flowr/runs/f16a/events.ndjson && pass "F16-a event emitted" || fail "F16-a event missing"
KEYS=$(jq -cr 'select(.event=="step_output_loaded") | .keys' .flowr/runs/f16a/events.ndjson)
[ "$KEYS" = '["count","greeting"]' ] && pass "F16-a keys sorted" || fail "F16-a keys: $KEYS"

# F16-b: downstream reference via ${step.X.output.Y}
cat > f16b.yaml <<'Y'
version: 1
steps:
  - name: p
    cmd: |
      mkdir -p .flowr/runs/$FLOWR_RUN_ID/steps/p
      printf '%s' '{"name":"world"}' > .flowr/runs/$FLOWR_RUN_ID/steps/p/output.json
  - name: c
    needs: [p]
    cmd: "echo hello ${step.p.output.name} > greet.out"
Y
rm -rf .flowr
$FLOWR run f16b.yaml --run-id f16b >/dev/null 2>&1
[ -f greet.out ] && grep -q "hello world" greet.out && pass "F16-b downstream ref resolved" || fail "F16-b greet missing"

# F16-c: unknown ref → exit 4
cat > f16c.yaml <<'Y'
version: 1
steps:
  - name: c
    cmd: "echo ${step.nonex.output.k}"
Y
$FLOWR run f16c.yaml --run-id f16c >/tmp/f16c.out 2>&1
[ "$?" = "4" ] && pass "F16-c unknown step ref exit 4" || fail "F16-c rc: $?"

# F16-d: missing needs edge → exit 4
cat > f16d.yaml <<'Y'
version: 1
steps:
  - name: p
    cmd: "true"
  - name: c
    cmd: "echo ${step.p.output.k}"
Y
$FLOWR run f16d.yaml --run-id f16d >/tmp/f16d.out 2>&1
[ "$?" = "4" ] && pass "F16-d missing needs exit 4" || fail "F16-d rc: $?"

# F16-e: bad_output_json when file is not JSON
cat > f16e.yaml <<'Y'
version: 1
steps:
  - name: p
    cmd: |
      mkdir -p .flowr/runs/$FLOWR_RUN_ID/steps/p
      printf 'not json' > .flowr/runs/$FLOWR_RUN_ID/steps/p/output.json
Y
rm -rf .flowr
$FLOWR run f16e.yaml --run-id f16e >/tmp/f16e.out 2>&1
ST=$(jq -r '.steps.p.status' .flowr/runs/f16e/report.json)
ER=$(jq -r '.steps.p.error' .flowr/runs/f16e/report.json)
[ "$ST" = "failed" ] && [ "$ER" = "bad_output_json" ] && pass "F16-e bad json" || fail "F16-e st=$ST er=$ER"

# F16-f: step_outputs always present (default {})
cat > f16f.yaml <<'Y'
version: 1
steps:
  - name: simple
    cmd: "echo ok"
Y
rm -rf .flowr
$FLOWR run f16f.yaml --run-id f16f >/dev/null 2>&1
SO=$(jq -c '.step_outputs' .flowr/runs/f16f/report.json)
[ "$SO" = "{}" ] && pass "F16-f default empty step_outputs" || fail "F16-f: $SO"

# F16-g: array output indexed by jsonValueToString (join with comma)
cat > f16g.yaml <<'Y'
version: 1
steps:
  - name: p
    cmd: |
      mkdir -p .flowr/runs/$FLOWR_RUN_ID/steps/p
      printf '%s' '{"tags":["a","b","c"]}' > .flowr/runs/$FLOWR_RUN_ID/steps/p/output.json
  - name: c
    needs: [p]
    cmd: "echo tags=${step.p.output.tags} > tags.out"
Y
rm -rf .flowr
$FLOWR run f16g.yaml --run-id f16g >/dev/null 2>&1
[ -f tags.out ] && grep -q "tags=a,b,c" tags.out && pass "F16-g array csv" || fail "F16-g: $(cat tags.out 2>/dev/null)"

# F16-h: bool & number coerced to strings
cat > f16h.yaml <<'Y'
version: 1
steps:
  - name: p
    cmd: |
      mkdir -p .flowr/runs/$FLOWR_RUN_ID/steps/p
      printf '%s' '{"ok":true,"n":7}' > .flowr/runs/$FLOWR_RUN_ID/steps/p/output.json
  - name: c
    needs: [p]
    cmd: "echo ok=${step.p.output.ok} n=${step.p.output.n} > ok.out"
Y
rm -rf .flowr
$FLOWR run f16h.yaml --run-id f16h >/dev/null 2>&1
grep -q "ok=true n=7" ok.out && pass "F16-h bool/num" || fail "F16-h: $(cat ok.out 2>/dev/null)"

# F16-i: invalid key rejected
cat > f16i.yaml <<'Y'
version: 1
steps:
  - name: c
    cmd: "echo ${step.p.output.123bad}"
  - name: p
    cmd: "true"
Y
$FLOWR run f16i.yaml --run-id f16i >/tmp/f16i.out 2>&1
[ "$?" = "4" ] && pass "F16-i invalid key exit 4" || fail "F16-i rc: $?"

# F16-j: matrix producer requires matching matrix consumer
cat > f16j.yaml <<'Y'
version: 1
steps:
  - name: p
    matrix: { os: [linux, mac] }
    cmd: "true"
  - name: c
    needs: [p]
    cmd: "echo ${step.p.output.k}"
Y
$FLOWR run f16j.yaml --run-id f16j >/tmp/f16j.out 2>&1
[ "$?" = "4" ] && pass "F16-j matrix mismatch exit 4" || fail "F16-j rc: $?"

##################################################################
# F17: checkpoint / resume
##################################################################

# F17-a: resume flag requires --run-id
$FLOWR run --resume somerun >/tmp/f17a.out 2>&1
[ "$?" = "4" ] && pass "F17-a resume no run-id exit 4" || fail "F17-a rc: $?"

# F17-b: resume requires existing prior dir
rm -rf .flowr
$FLOWR run --run-id new --resume nonexistent >/tmp/f17b.out 2>&1
[ "$?" = "5" ] && pass "F17-b missing prior dir exit 5" || fail "F17-b rc: $?"

# F17-c: resume cannot share run-id
mkdir -p .flowr/runs/sameid/steps
cat > .flowr/runs/sameid/workflow.yaml.snapshot <<'Y'
version: 1
steps:
  - name: s
    cmd: "true"
Y
echo '{}' > .flowr/runs/sameid/report.json
$FLOWR run --run-id sameid --resume sameid >/tmp/f17c.out 2>&1
[ "$?" = "4" ] && pass "F17-c same run-id exit 4" || fail "F17-c rc: $?"
rm -rf .flowr

# F17-d: inherited step after resume
cat > f17d.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "echo A > a.out"
  - name: b
    needs: [a]
    cmd: "test -f /tmp/f17d_fail && exit 1 || echo B"
Y
touch /tmp/f17d_fail
$FLOWR run f17d.yaml --run-id f17d1 >/dev/null 2>&1
ST1=$(jq -r '.status' .flowr/runs/f17d1/report.json)
[ "$ST1" = "failed" ] && pass "F17-d first run failed" || fail "F17-d st1: $ST1"
rm -f /tmp/f17d_fail
$FLOWR run --run-id f17d2 --resume f17d1 >/tmp/f17d.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F17-d resume run ok" || fail "F17-d resume rc: $RC out: $(cat /tmp/f17d.out)"
AS=$(jq -r '.steps.a.status' .flowr/runs/f17d2/report.json)
AO=$(jq -r '.steps.a.original_status' .flowr/runs/f17d2/report.json)
BS=$(jq -r '.steps.b.status' .flowr/runs/f17d2/report.json)
[ "$AS" = "inherited" ] && pass "F17-d a inherited" || fail "F17-d as: $AS"
[ "$AO" = "ok" ] && pass "F17-d a original_status=ok" || fail "F17-d ao: $AO"
[ "$BS" = "ok" ] && pass "F17-d b re-ran ok" || fail "F17-d bs: $BS"

# F17-e: run_resumed event emitted with inherited/rerun lists
EV=$(grep -c '"event":"run_resumed"' .flowr/runs/f17d2/events.ndjson)
[ "$EV" = "1" ] && pass "F17-e run_resumed event" || fail "F17-e ev: $EV"
IH=$(jq -cr 'select(.event=="run_resumed") | .inherited_steps' .flowr/runs/f17d2/events.ndjson)
RE=$(jq -cr 'select(.event=="run_resumed") | .rerun_steps' .flowr/runs/f17d2/events.ndjson)
[ "$IH" = '["a"]' ] && pass "F17-e inherited_steps=[a]" || fail "F17-e ih: $IH"
[ "$RE" = '["b"]' ] && pass "F17-e rerun_steps=[b]" || fail "F17-e re: $RE"

# F17-f: run_started event NOT emitted on resume
RS=$(grep -c '"event":"run_started"' .flowr/runs/f17d2/events.ndjson)
[ "$RS" = "0" ] && pass "F17-f no run_started on resume" || fail "F17-f run_started count: $RS"

# F17-g: resumed_from in report
RF=$(jq -r '.resumed_from' .flowr/runs/f17d2/report.json)
[ "$RF" = "f17d1" ] && pass "F17-g resumed_from=f17d1" || fail "F17-g rf: $RF"
# fresh run: resumed_from null
rm -rf .flowr
cat > f17g2.yaml <<'Y'
version: 1
steps:
  - name: x
    cmd: "true"
Y
$FLOWR run f17g2.yaml --run-id f17g2 >/dev/null 2>&1
RF2=$(jq -r '.resumed_from' .flowr/runs/f17g2/report.json)
[ "$RF2" = "null" ] && pass "F17-g fresh run resumed_from null" || fail "F17-g rf2: $RF2"

# F17-h: inherited step has no retry_attempts, attempts=0
touch /tmp/f17h_fail
cat > f17h.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "echo ok"
  - name: b
    needs: [a]
    cmd: "test -f /tmp/f17h_fail && exit 1 || echo OK"
Y
rm -rf .flowr
$FLOWR run f17h.yaml --run-id f17h1 >/dev/null 2>&1
rm -f /tmp/f17h_fail
$FLOWR run --run-id f17h2 --resume f17h1 >/dev/null 2>&1
ATT=$(jq -r '.steps.a.attempts' .flowr/runs/f17h2/report.json)
RA=$(jq -cr '.steps.a.retry_attempts' .flowr/runs/f17h2/report.json)
[ "$ATT" = "0" ] && pass "F17-h inherited attempts=0" || fail "F17-h att: $ATT"
[ "$RA" = "[]" ] && pass "F17-h inherited retry_attempts=[]" || fail "F17-h ra: $RA"

# F17-i: inherited step's output.json is copied
cat > f17i.yaml <<'Y'
version: 1
steps:
  - name: p
    cmd: |
      mkdir -p .flowr/runs/$FLOWR_RUN_ID/steps/p
      printf '%s' '{"k":"v"}' > .flowr/runs/$FLOWR_RUN_ID/steps/p/output.json
  - name: q
    needs: [p]
    cmd: "test -f /tmp/f17i_fail && exit 1 || echo OK"
Y
touch /tmp/f17i_fail
rm -rf .flowr
$FLOWR run f17i.yaml --run-id f17i1 >/dev/null 2>&1
rm -f /tmp/f17i_fail
$FLOWR run --run-id f17i2 --resume f17i1 >/dev/null 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F17-i resume ok" || fail "F17-i rc: $RC"
V=$(jq -r '.step_outputs.p.k' .flowr/runs/f17i2/report.json)
[ "$V" = "v" ] && pass "F17-i prior output available" || fail "F17-i v: $V"
[ -f .flowr/runs/f17i2/steps/p/output.json ] && pass "F17-i output.json copied" || fail "F17-i output.json missing"

# F17-j: resume of successful prior run → everything inherited
cat > f17j.yaml <<'Y'
version: 1
steps:
  - name: x
    cmd: "echo x"
  - name: y
    needs: [x]
    cmd: "echo y"
Y
rm -rf .flowr
$FLOWR run f17j.yaml --run-id f17j1 >/dev/null 2>&1
$FLOWR run --run-id f17j2 --resume f17j1 >/dev/null 2>&1
XS=$(jq -r '.steps.x.status' .flowr/runs/f17j2/report.json)
YS=$(jq -r '.steps.y.status' .flowr/runs/f17j2/report.json)
[ "$XS" = "inherited" ] && [ "$YS" = "inherited" ] && pass "F17-j all inherited" || fail "F17-j: $XS $YS"

##################################################################
# Final reward
##################################################################
echo "SUMMARY: PASS=$PASS FAIL=$FAIL"
if [ "$FAIL" -eq 0 ]; then
  echo "1" > /logs/verifier/reward.txt
else
  echo "0" > /logs/verifier/reward.txt
fi
exit 0
